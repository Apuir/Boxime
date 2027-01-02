import 'dart:async';

import 'package:flutter/widgets.dart';

import '../ffi/boxime_ffi.dart';
import '../ime/ime_host_channel.dart';
import '../models/custom_theme.dart';
import '../models/engine.dart';
import '../models/layout.dart';
import '../models/settings.dart';
import '../settings/clipboard_store.dart';
import '../settings/handwriting_service.dart';
import '../settings/log_buffer.dart';
import '../settings/phrase_store.dart';
import '../settings/settings_store.dart';
import '../settings/sms_code_store.dart';
import '../settings/voice_service.dart';

enum ShiftMode { off, once, capsLock }

enum KeyboardOverlay {
  none,
  candidateGrid,
  toolDrawer,
  toolbarCustomize,
  themePicker,
  clipboardPanel,
  phrasePanel,
  textEditPanel,
  voiceOverlay,
  resizeMode,
}

class KeyboardController extends ChangeNotifier {
  static const _capsDoubleTapWindow = Duration(milliseconds: 360);
  static const handwritingFullScreenDockHeightDp = 152.0;

  final BoximeBridge bridge;
  final EditorHost editor;
  final BoximeSettingsStore _settingsStore;
  final bool _ownsSettingsStore;
  final BoximeClipboardStore _clipboardStore;
  final bool _ownsClipboardStore;
  final BoximePhraseStore _phraseStore;
  final bool _ownsPhraseStore;
  final BoximeSmsCodeStore _smsCodeStore;
  final bool _ownsSmsCodeStore;
  final BoximeHandwritingService _handwritingService;
  final bool _ownsHandwritingService;
  final BoximeVoiceService _voiceService;
  final bool _ownsVoiceService;

  KeyboardController(
    this.bridge,
    this.editor, {
    bool dark = false,
    BoximeSettingsStore? settingsStore,
    BoximeClipboardStore? clipboardStore,
    BoximePhraseStore? phraseStore,
    BoximeSmsCodeStore? smsCodeStore,
    BoximeHandwritingService? handwritingService,
    BoximeVoiceService? voiceService,
    HostDisplayMetrics? initialMetrics,
  })  : _platformDark = dark,
        _ownsSettingsStore = settingsStore == null,
        _settingsStore = settingsStore ??
            BoximeSettingsStore(
              transport: SharedMemorySettingsHub().connect('local'),
            ),
        _ownsClipboardStore = clipboardStore == null,
        _clipboardStore = clipboardStore ??
            BoximeClipboardStore(
              transport: SharedMemoryClipboardHub().connect('local'),
            ),
        _ownsPhraseStore = phraseStore == null,
        _phraseStore = phraseStore ??
            BoximePhraseStore(
              transport: SharedMemoryPhraseHub().connect('local'),
            ),
        _ownsSmsCodeStore = smsCodeStore == null,
        _smsCodeStore = smsCodeStore ?? BoximeSmsCodeStore(bindPlatform: false),
        _ownsHandwritingService = handwritingService == null,
        _handwritingService =
            handwritingService ?? BoximeHandwritingService(bindPlatform: bridge is! MockBoximeBridge),
        _ownsVoiceService = voiceService == null,
        _voiceService =
            voiceService ?? BoximeVoiceService(bindPlatform: bridge is! MockBoximeBridge),
        _hostMetrics = initialMetrics ?? const HostDisplayMetrics() {
    _applySettingsSnapshot(_settingsStore.settings, notify: false, syncNative: false);
    _settingsStore.addListener(_onSettingsStoreChanged);
    _clipboardStore.addListener(_onAuxStoreChanged);
    _phraseStore.addListener(_onAuxStoreChanged);
    _smsCodeStore.addListener(_onAuxStoreChanged);
    _handwritingService.addListener(_onAuxStoreChanged);
    _voiceService.addListener(_onAuxStoreChanged);
    _voiceService.onFinalText = _onVoiceFinalText;
    _voiceService.onCancelled = _onVoiceCancelled;
    _loadLayout();
    snapshot = bridge.setMode(_mode);
    if (privateSession) _beginSession();
  }

  KeyboardKind kind = KeyboardKind.t9;
  KeyboardKind _chinese = KeyboardKind.t9;
  final List<KeyboardKind> _navStack = [];
  bool english = false;
  ShiftMode shiftMode = ShiftMode.off;
  KeyboardOverlay overlay = KeyboardOverlay.none;
  bool symbolLocked = false;
  int category = 1;
  int emojiCategory = 1;
  final recent = <String>[];
  final recentEmojis = <String>[];
  bool candidateSingleOnly = false;

  LayoutPreferences preferences = const LayoutPreferences();
  ThemeStyle style = ThemeStyle.craft;
  String selectedThemeId = BuiltinThemePresets.craftId;
  bool _platformDark;
  bool _dark = false;
  late ThemePalette palette;
  late KeyboardSpec spec;
  EngineSnapshot snapshot = const EngineSnapshot();
  int fastUs = 0;

  HostDisplayMetrics _hostMetrics;
  InputBehaviorSettings _lastAppliedInputBehavior = const InputBehaviorSettings();
  bool _sessionDockOverride = false;
  OrientationGeometry? _resizeBackupGeometry;
  bool _resizeBackupLandscape = false;
  int? _actionCandidateIndex;
  bool _textEditSelecting = false;
  List<HandwritingCandidate> _handwritingCandidates = const [];
  bool _handwritingFullScreen = false;
  bool _handwritingTemporary = false;
  int _handwritingClearEpoch = 0;
  String? _statusNotice;
  Timer? _noticeTimer;
  Timer? _poll;
  Timer? _idlePredictionTimer;
  DateTime? _lastShiftTap;
  bool _disposed = false;
  String? _conversion;
  bool get converting => _conversion != null;
  List<String> conversions = const [];

  void finishConversion([String? text]) {
    _conversion = null;
    conversions = const [];
    if (text != null && text.isNotEmpty) editor.commitText(text);
    switchLayout(baseLayout, preserveLanguage: true, pushHistory: false);
  }

  void _convertInput(Json key) {
    final raw = _conversion!;
    if (key['kind'] == 'enter') {
      finishConversion(raw);
      return;
    }
    if (key['kind'] == 'backspace') {
      _conversion = raw.characters.skipLast(1).toString();
    } else if (key['kind'] == 'clear') {
      _conversion = '';
    } else {
      final next = raw + (literalInput(key) ?? '');
      if (next.length > 64) return;
      _conversion = next;
    }
    conversions = (bridge as NativeBoximeBridge).convert(_conversion!, DateTime.now());
    notifyListeners();
  }

  bool _passwordField = false;
  bool _editorPrivate = false;
  bool _hostIncognito = false;
  bool _sessionClosed = false;
  bool _voiceAllowed = false;
  int _sessionEpoch = 0;
  // Cursor context notifications advance the decoder generation between taps.
  // Only keyboard actions should break a double-space sequence.
  int _keySequence = 0;
  int get sessionEpoch => _sessionEpoch;
  bool? _restoreEnglish;
  String _fieldLayout = 'text';
  List<String>? _numberSymbols;
  bool get privateSession => _passwordField || _editorPrivate || _hostIncognito || settings.incognito || _sessionClosed;
  bool get passwordField => _passwordField;
  String get _privacy => _passwordField ? 'password' : privateSession ? 'private' : 'normal';
  String _appliedPrivacy = 'normal';

  void freezeCandidateOrder() {
    _poll?.cancel();
    _cancelIdlePredictionTimer();
  }

  void _beginSession() {
    _keySequence++;
    _forgetCommit();
    _handwritingCandidates = const [];
    _handwritingClearEpoch++;
    freezeCandidateOrder();
    _sessionEpoch++;
    _conversion = null;
    conversions = const [];
    _noticeTimer?.cancel();
    _statusNotice = null;
    _voiceAllowed = false;
    unawaited(_voiceService.stopListening(commit: false));
    _voiceService.clearPartialText();
    _appliedPrivacy = _privacy;
    snapshot = bridge.handleInput({'kind': 'begin_session', 'privacy': _privacy});
    _actionCandidateIndex = null;
  }
  VoidCallback? onReloadEngineRequested;

  BoximeSettingsStore get settingsStore => _settingsStore;
  BoximeClipboardStore get clipboardStore => _clipboardStore;
  BoximePhraseStore get phraseStore => _phraseStore;
  BoximeSmsCodeStore get smsCodeStore => _smsCodeStore;
  BoximeHandwritingService get handwritingService => _handwritingService;
  BoximeVoiceService get voiceService => _voiceService;
  List<HandwritingCandidate> get handwritingCandidates => _handwritingCandidates;
  bool get handwritingTemporary =>
      kind == KeyboardKind.handwriting && _handwritingTemporary;
  bool get handwritingFullScreen =>
      kind == KeyboardKind.handwriting &&
      _handwritingFullScreen &&
      overlay == KeyboardOverlay.none &&
      !isFloating;
  int get handwritingClearEpoch => _handwritingClearEpoch;
  int get activeCategory => kind == KeyboardKind.emoji ? emojiCategory : category;
  List<String> get activeRecents => kind == KeyboardKind.emoji ? recentEmojis : recent;
  List<ClipboardEntry> get clipboardItems => _clipboardStore.items;
  List<PhraseEntry> get phraseItems => _phraseStore.items;
  ActiveSmsCode? get activeSmsCode => _passwordField || _hostIncognito || settings.incognito ? null : _smsCodeStore.activeCode;
  QuickPaste? get quickPaste {
    if (privateSession || !settings.clipboard.enabled) return null;
    final clip = _clipboardStore.quickPaste;
    if (clip != null && clip.isCode && !settings.smsCode.enabled) return null;
    return clip;
  }
  BoximeSettings get settings => _settingsStore.settings;
  HostDisplayMetrics get hostMetrics => _hostMetrics;
  bool get isLandscape => _hostMetrics.isLandscape;
  bool get dark => _dark;
  bool get shift => shiftMode != ShiftMode.off;
  bool get isCapsLock => shiftMode == ShiftMode.capsLock;
  bool get expanded => overlay == KeyboardOverlay.candidateGrid;
  bool get isComposingLayout => kind == KeyboardKind.t9 || kind == KeyboardKind.qwerty;
  bool get _literalOnly => bridge is LiteralBoximeBridge ||
      (bridge is NativeBoximeBridge && !(bridge as NativeBoximeBridge).lexiconReady);
  String get _literalNotice => bridge is LiteralBoximeBridge
      ? '引擎不可用，已切换为直接输入' : '词库未就绪，暂用直接输入';
  bool get isPreview => bridge is MockBoximeBridge;
  KeyboardKind get chineseSlot => _chinese;
  KeyboardKind get baseLayout => english ? KeyboardKind.qwerty : _chinese;
  List<KeyboardKind> get navStack => List.unmodifiable(_navStack);
  String? get statusNotice => _statusNotice;
  int? get actionCandidateIndex => _actionCandidateIndex;
  Candidate? get actionCandidate {
    final idx = _actionCandidateIndex;
    if (idx == null || idx < 0 || idx >= snapshot.candidates.length) return null;
    return snapshot.candidates[idx];
  }
  bool get textEditSelecting => _textEditSelecting;

  double get activeFontScale {
    for (final t in settings.customThemes) {
      if (t.id == selectedThemeId) return t.fontScale;
    }
    return 1.0;
  }

  OrientationGeometry get activeGeometry =>
      settings.geometry.forOrientation(isLandscape: isLandscape);

  bool get isFloating => activeGeometry.isEffectivelyFloating(
        isLandscape: isLandscape,
        smallestWidthDp: _hostMetrics.smallestWidthDp,
        sessionDockOverride: _sessionDockOverride,
      );

  bool get isOneHanded => !isFloating && activeGeometry.isOneHanded;

  Json get _mode => {
        'type': english
            ? 'english'
            : _chinese == KeyboardKind.qwerty
                ? 'pinyin_qwerty'
                : 'pinyin_t9',
      };

  String get currentSymbolCategoryName {
    if (kind != KeyboardKind.symbol) return '符号';
    for (final row in spec.rows) {
      for (final key in row.keys) {
        if (key.visual.type == 'symbol_grid' &&
            category >= 0 &&
            category < key.visual.categories.length) {
          return key.visual.categories[category].name;
        }
      }
    }
    return '符号';
  }

  void _onSettingsStoreChanged() {
    if (_disposed) return;
    if (_appliedPrivacy != _privacy) resetSession(clearEditorComposing: true);
    _applySettingsSnapshot(_settingsStore.settings, notify: true, syncNative: true);
  }

  void _onAuxStoreChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  void _rebuildPalette() {
    palette = BuiltinThemePresets.resolve(
      themeId: selectedThemeId,
      dark: _dark,
      seedArgb: _hostMetrics.dynamicSeedArgb,
      customThemes: settings.customThemes,
      nativePalette: (st, d, {int seed = dynamicSeed}) => bridge.palette(st, d, seed: seed),
    );
  }

  void _applySettingsSnapshot(
    BoximeSettings s, {
    required bool notify,
    required bool syncNative,
  }) {
    final nextDark = s.resolveDark(_platformDark);
    style = s.themeStyle;
    selectedThemeId = s.selectedThemeId;
    _dark = nextDark;
    _rebuildPalette();

    final prefsChanged = preferences.schemaSwitchOnRight != s.layoutPreferences.schemaSwitchOnRight ||
        preferences.showDot != s.layoutPreferences.showDot ||
        preferences.showComma != s.layoutPreferences.showComma ||
        preferences.qwertyAltSymbols != s.layoutPreferences.qwertyAltSymbols ||
        preferences.t9LetterGroups != s.layoutPreferences.t9LetterGroups ||
        preferences.t9SidebarSymbols != s.layoutPreferences.t9SidebarSymbols ||
        preferences.numberSidebarSymbols != s.layoutPreferences.numberSidebarSymbols;
    preferences = s.layoutPreferences;

    final engineBehaviorChanged =
        _lastAppliedInputBehavior.shuangpin != s.inputBehavior.shuangpin ||
            _lastAppliedInputBehavior.enableAbbreviation != s.inputBehavior.enableAbbreviation ||
            _lastAppliedInputBehavior.enableTypoCorrection != s.inputBehavior.enableTypoCorrection ||
            _lastAppliedInputBehavior.enableEmojiCandidates !=
                s.inputBehavior.enableEmojiCandidates ||
            _lastAppliedInputBehavior.enablePrediction != s.inputBehavior.enablePrediction ||
            _lastAppliedInputBehavior.idlePredictionDelayMs !=
                s.inputBehavior.idlePredictionDelayMs ||
            _lastAppliedInputBehavior.fuzzyZhZ != s.inputBehavior.fuzzyZhZ ||
            _lastAppliedInputBehavior.fuzzyChC != s.inputBehavior.fuzzyChC ||
            _lastAppliedInputBehavior.fuzzyShS != s.inputBehavior.fuzzyShS ||
            _lastAppliedInputBehavior.fuzzyAnAng != s.inputBehavior.fuzzyAnAng ||
            _lastAppliedInputBehavior.fuzzyEnEng != s.inputBehavior.fuzzyEnEng ||
            _lastAppliedInputBehavior.fuzzyInIng != s.inputBehavior.fuzzyInIng ||
            _lastAppliedInputBehavior.fuzzyNL != s.inputBehavior.fuzzyNL;
    final halfWidthChanged =
        _lastAppliedInputBehavior.halfWidthPunctuation != s.inputBehavior.halfWidthPunctuation;
    if (engineBehaviorChanged || halfWidthChanged || !notify) {
      _lastAppliedInputBehavior = s.inputBehavior;
      if (engineBehaviorChanged || !notify) {
        bridge.updateConfig(s.inputBehavior.toEngineConfigPatch());
        if (!s.inputBehavior.enablePrediction) {
          _cancelIdlePredictionTimer();
          if (snapshot.rawInput.isEmpty && snapshot.candidates.isNotEmpty) {
            snapshot = EngineSnapshot(
              generation: snapshot.generation,
              mode: snapshot.mode,
              backendTag: 'idle',
            );
          }
        }
      }
    }

    final wasFullHw = handwritingFullScreen;
    final slotChanged = _chinese != s.chineseSlot;
    _chinese = s.chineseSlot;
    if (slotChanged &&
        !english &&
        !_handwritingTemporary &&
        (kind == KeyboardKind.t9 ||
            kind == KeyboardKind.qwerty ||
            kind == KeyboardKind.handwriting)) {
      if (snapshot.rawInput.isNotEmpty) {
        _flushComposing(commitRawForAscii: false);
      }
      kind = _chinese;
      _handwritingTemporary = false;
      _handwritingFullScreen =
          kind == KeyboardKind.handwriting && s.handwriting.fullScreenDefault;
      _handwritingCandidates = const [];
      snapshot = bridge.setMode(_mode);
    }

    if (notify && (prefsChanged || slotChanged || halfWidthChanged)) {
      _loadLayout();
    }
    if (syncNative || wasFullHw != handwritingFullScreen) {
      _syncNativeWindow();
    }
    if (notify) {
      notifyListeners();
    }
  }

  void _syncNativeWindow() {
    editor.syncWindowGeometry(
      geometry: activeGeometry,
      resizeEditing: overlay == KeyboardOverlay.resizeMode,
      handwritingFullScreen: handwritingFullScreen,
      handwritingDockHeightDp: handwritingFullScreenDockHeightDp,
      sessionDockOverride: _sessionDockOverride,
    );
  }

  /// Re-pushes the current window geometry and full-screen handwriting state to
  /// the native IMS host (e.g., when Android restarts an input view).
  void syncWindowState() => _syncNativeWindow();

  void _loadLayout() {
    final layoutKind = kind == KeyboardKind.handwriting ? KeyboardKind.t9 : kind;
    spec = bridge.layout(
      layoutKind,
      LayoutPreferences.fromJson({
        ...preferences.toJson(),
        if (_numberSymbols != null) 'number_sidebar_symbols': _numberSymbols,
        if (_fieldLayout == 'email' || _fieldLayout == 'url')
          'qwerty_alt_symbols': {
            ...?preferences.qwertyAltSymbols,
            'a': '@', 's': '/', 'd': '.', 'f': ':', 'g': '-',
          },
      }),
      halfWidth: english || settings.inputBehavior.halfWidthPunctuation,
    );
  }

  void setPlatformBrightness(bool isDark) {
    if (_platformDark == isDark) return;
    _platformDark = isDark;
    final nextDark = settings.resolveDark(_platformDark);
    if (nextDark != _dark) {
      _dark = nextDark;
      _rebuildPalette();
      notifyListeners();
    }
  }

  void updateHostMetrics(HostDisplayMetrics metrics) {
    if (_hostMetrics == metrics) return;
    final orientationChanged = _hostMetrics.isLandscape != metrics.isLandscape;
    final seedChanged = _hostMetrics.dynamicSeedArgb != metrics.dynamicSeedArgb;
    _hostMetrics = metrics;
    if (seedChanged) {
      _rebuildPalette();
    }
    if (orientationChanged) {
      _sessionDockOverride = false;
      if (overlay == KeyboardOverlay.resizeMode) {
        overlay = KeyboardOverlay.none;
      }
      BoximeLogBuffer.instance.log(
        'Viewport',
        'orientation=${metrics.isLandscape ? "landscape" : "portrait"} ${metrics.screenWidthDp.round()}x${metrics.screenHeightDp.round()}',
      );
      _syncNativeWindow();
    }
    notifyListeners();
  }

  void appearance(ThemeStyle value, bool night) {
    style = value;
    selectedThemeId = value.wire;
    _dark = night;
    _rebuildPalette();
    _settingsStore.update(
      (s) => s.copyWith(
        themeStyle: value,
        selectedThemeId: value.wire,
        darkMode: night ? BoximeThemeMode.dark : BoximeThemeMode.light,
      ),
    );
    notifyListeners();
  }

  void setThemeMode(BoximeThemeMode mode) {
    _settingsStore.update((s) => s.copyWith(darkMode: mode));
  }

  void setThemeStyle(ThemeStyle value) {
    _settingsStore.update((s) => s.copyWith(themeStyle: value, selectedThemeId: value.wire));
  }

  void selectThemeById(String themeId) {
    final matchingStyle = switch (themeId) {
      BuiltinThemePresets.classicId => ThemeStyle.classicCrisp,
      BuiltinThemePresets.dynamicId => ThemeStyle.dynamic,
      _ => ThemeStyle.craft,
    };
    _settingsStore.update(
      (s) => s.copyWith(themeStyle: matchingStyle, selectedThemeId: themeId),
    );
  }

  void cycleThemeStyle() {
    final ids = [
      ...BuiltinThemePresets.allIds,
      for (final t in settings.customThemes) t.id,
    ];
    final idx = ids.indexOf(selectedThemeId);
    final nextId = ids[(idx + 1) % ids.length];
    selectThemeById(nextId);
    showNotice('已切换主题：${BuiltinThemePresets.labelFor(nextId, settings.customThemes)}');
  }

  void customize(LayoutPreferences prefs) {
    preferences = prefs;
    _loadLayout();
    _settingsStore.update((s) => s.copyWith(layoutPreferences: prefs));
    notifyListeners();
  }

  bool resetUserLearning() {
    final ok = bridge.resetLearning();
    BoximeLogBuffer.instance.log('Engine', 'reset_user_learning=$ok');
    if (ok) resetSession(clearEditorComposing: true);
    showNotice(ok ? '本地学习词库已重置' : '重置失败');
    return ok;
  }

  void showNotice(String message) {
    _noticeTimer?.cancel();
    _statusNotice = message;
    notifyListeners();
    _noticeTimer = Timer(const Duration(seconds: 2), () {
      if (_disposed) return;
      _statusNotice = null;
      notifyListeners();
    });
  }

  void clearNotice() {
    if (_statusNotice == null) return;
    _noticeTimer?.cancel();
    _statusNotice = null;
    notifyListeners();
  }

  void _commitPendingComposing() {
    _poll?.cancel();
    for (var guard = 0; guard < 16 && snapshot.rawInput.isNotEmpty; guard++) {
      // A punctuation or layout change confirms the word without a space.
      final result = bridge.handleInput(
        snapshot.candidates.isEmpty
            ? const {'kind': 'enter'}
            : english
                ? const {'kind': 'select_candidate', 'index': 0}
                : const {'kind': 'space'},
      );
      snapshot = result;
      fastUs = result.latencyUs;
      final text = result.committedText;
      if (text != null && text.isNotEmpty) {
        editor.commitText(text);
      } else {
        break;
      }
    }
    if (snapshot.rawInput.isNotEmpty) {
      snapshot = bridge.handleInput({'kind': 'clear'});
      editor.setComposingText('');
    }
  }

  void _flushComposing({required bool commitRawForAscii}) {
    if (snapshot.rawInput.isEmpty) return;
    _poll?.cancel();
    if (!settings.inputBehavior.commitOnSwitch) {
      snapshot = bridge.handleInput({'kind': 'clear'});
      editor.setComposingText('');
      return;
    }
    // A chat may send and clear the visible word without a cursor callback.
    // Only end the span that still exists in the editor, never reinsert it.
    if (snapshot.mode['type'] == 'english' &&
        settings.inputBehavior.previewMode != ComposingPreviewMode.none) {
      snapshot = bridge.handleInput({'kind': 'clear'});
      editor.finishComposingText();
      return;
    }
    if (commitRawForAscii && (english || _chinese == KeyboardKind.qwerty)) {
      final result = bridge.handleInput({'kind': 'enter'});
      snapshot = result;
      fastUs = result.latencyUs;
      final text = result.committedText;
      if (text != null && text.isNotEmpty) {
        editor.commitText(text);
      } else {
        editor.setComposingText('');
      }
    } else {
      _commitPendingComposing();
    }
  }

  void _pushNavOrigin(KeyboardKind origin, KeyboardKind target) {
    if (origin == target) return;
    final existingIndex = _navStack.indexOf(target);
    if (existingIndex >= 0) {
      _navStack.removeRange(existingIndex, _navStack.length);
      return;
    }
    if (_navStack.isEmpty || _navStack.last != origin) {
      _navStack.add(origin);
    }
  }

  void switchLayout(
    KeyboardKind next, {
    bool preserveLanguage = false,
    bool pushHistory = true,
  }) {
    _cancelIdlePredictionTimer();
    _keySequence++;
    // Capture full-screen handwriting state BEFORE mutating `_handwritingFullScreen`,
    // `kind`, or `overlay`, so leaving full-screen handwriting ALWAYS syncs back to
    // the docked window height on Android.
    final wasFullHw = handwritingFullScreen;
    final wasResize = overlay == KeyboardOverlay.resizeMode;
    final previousKind = kind;
    final leavingComposing = isComposingLayout && next != kind;
    final returningFromSubPanel = previousKind == KeyboardKind.symbol ||
        previousKind == KeyboardKind.emoji ||
        previousKind == KeyboardKind.number;
    if (next == KeyboardKind.symbol ||
        next == KeyboardKind.emoji ||
        next == KeyboardKind.number) {
      if (snapshot.rawInput.isNotEmpty) {
        _flushComposing(commitRawForAscii: false);
      }
      if (pushHistory && previousKind != next) {
        _pushNavOrigin(previousKind, next);
      }
      if (next == KeyboardKind.symbol && category == 0 && recent.isEmpty) {
        category = 1;
      }
      if (next == KeyboardKind.emoji && emojiCategory == 0 && recentEmojis.isEmpty) {
        emojiCategory = 1;
      }
    }
    if (next != KeyboardKind.symbol && next != KeyboardKind.emoji) {
      symbolLocked = false;
    }
    var persistChineseSlot = false;
    if (next == KeyboardKind.t9 ||
        next == KeyboardKind.qwerty ||
        next == KeyboardKind.handwriting) {
      _navStack.clear();
      _handwritingTemporary = false;
      if (!preserveLanguage) {
        if (leavingComposing && snapshot.rawInput.isNotEmpty) {
          _flushComposing(commitRawForAscii: false);
        }
        english = false;
        if (_chinese != next) {
          _chinese = next;
          persistChineseSlot = true;
        }
      }
      if (next == KeyboardKind.handwriting) {
        if (snapshot.rawInput.isNotEmpty) {
          _flushComposing(commitRawForAscii: false);
        }
        _handwritingCandidates = const [];
        // Preserve the user's current half/full handwriting mode when returning
        // from temporary Symbol/Emoji/Number sub-panels; use default when entering fresh.
        if (!returningFromSubPanel && previousKind != KeyboardKind.handwriting) {
          _handwritingFullScreen = settings.handwriting.fullScreenDefault;
        }
      } else {
        _handwritingFullScreen = false;
        _handwritingCandidates = const [];
      }
      if (snapshot.mode['type'] != _mode['type']) {
        if (snapshot.rawInput.isNotEmpty) {
          _flushComposing(commitRawForAscii: false);
        }
        _poll?.cancel();
        snapshot = bridge.setMode(_mode);
      }
    } else {
      // Leaving temporarily for Symbol/Emoji/Number keeps `_handwritingFullScreen`
      // remembered while `handwritingFullScreen` getter immediately returns false.
      _handwritingCandidates = const [];
    }
    kind = next;
    candidateSingleOnly = false;
    shiftMode = ShiftMode.off;
    _lastShiftTap = null;
    if (overlay != KeyboardOverlay.none) {
      if (overlay == KeyboardOverlay.voiceOverlay) {
        unawaited(_voiceService.stopListening(commit: false));
      }
      overlay = KeyboardOverlay.none;
    }
    _loadLayout();
    if (persistChineseSlot) {
      _settingsStore.update((s) => s.copyWith(chineseSlot: next));
    }
    if (wasFullHw != handwritingFullScreen ||
        wasResize ||
        previousKind == KeyboardKind.handwriting ||
        next == KeyboardKind.handwriting) {
      _syncNativeWindow();
    }
    notifyListeners();
  }

  /// Opens temporary handwriting lookup without replacing the user's persistent
  /// Chinese keyboard slot; selecting a candidate automatically returns.
  void openTemporaryHandwriting({bool clearComposing = false}) {
    if (handwritingTemporary) {
      popLayout();
      return;
    }
    if (kind == KeyboardKind.handwriting && !_handwritingTemporary) {
      // Already on the dedicated persistent handwriting keyboard.
      setOverlay(KeyboardOverlay.none);
      return;
    }
    final wasResize = overlay == KeyboardOverlay.resizeMode;
    if (snapshot.rawInput.isNotEmpty) {
      if (clearComposing) {
        _poll?.cancel();
        snapshot = bridge.handleInput({'kind': 'clear'});
        editor.setComposingText('');
      } else {
        _flushComposing(commitRawForAscii: false);
      }
    }
    _pushNavOrigin(kind, KeyboardKind.handwriting);
    _handwritingTemporary = true;
    _handwritingFullScreen = false;
    _handwritingCandidates = const [];
    _handwritingClearEpoch += 1;
    kind = KeyboardKind.handwriting;
    candidateSingleOnly = false;
    overlay = KeyboardOverlay.none;
    _loadLayout();
    if (wasResize) _syncNativeWindow();
    notifyListeners();
  }

  void selectChineseSlot(KeyboardKind slot) {
    if (slot != KeyboardKind.t9 &&
        slot != KeyboardKind.qwerty &&
        slot != KeyboardKind.handwriting) {
      return;
    }
    _handwritingTemporary = false;
    switchLayout(slot, preserveLanguage: false, pushHistory: false);
  }

  void setHandwritingCandidates(List<HandwritingCandidate> candidates) {
    _handwritingCandidates = List.unmodifiable(candidates);
    notifyListeners();
  }

  void clearHandwriting() {
    _handwritingCandidates = const [];
    _handwritingClearEpoch += 1;
    notifyListeners();
  }

  /// Called when the user immediately starts drawing the next character on a
  /// clean canvas in persistent handwriting while previous candidates remain in
  /// the CandidateBar: commits candidate #0 seamlessly so continuous writing flows.
  void prepareNextHandwritingStroke() {
    if (_handwritingCandidates.isEmpty) return;
    if (!_handwritingTemporary) {
      final text = _handwritingCandidates.first.text;
      _handwritingCandidates = const [];
      if (text.isNotEmpty) {
        editor.commitText(text);
        bridge.handleInput({'kind': 'commit_text', 'text': text});
      }
    } else {
      _handwritingCandidates = const [];
    }
    notifyListeners();
  }

  void commitHandwritingCandidate(int index) {
    if (index < 0 || index >= _handwritingCandidates.length) return;
    final text = _handwritingCandidates[index].text;
    final shouldReturn = _handwritingTemporary;
    _handwritingCandidates = const [];
    _handwritingClearEpoch += 1;
    if (text.isNotEmpty) {
      editor.performHaptic();
      editor.commitText(text);
      bridge.handleInput({'kind': 'commit_text', 'text': text});
    }
    if (shouldReturn) {
      popLayout();
      return;
    }
    notifyListeners();
  }

  void commitHandwritingText(String text) {
    if (_handwritingCandidates.isNotEmpty) {
      commitHandwritingCandidate(0);
    } else {
      _handwritingClearEpoch += 1;
    }
    if (text.isEmpty) return;
    final action = symbolAction(text);
    dispatch(action);
  }

  void dismissPredictions() {
    _cancelIdlePredictionTimer();
    if (snapshot.rawInput.isNotEmpty || snapshot.candidates.isEmpty) return;
    _poll?.cancel();
    _actionCandidateIndex = null;
    snapshot = EngineSnapshot(
      generation: snapshot.generation,
      mode: snapshot.mode,
      backendTag: 'idle',
    );
    if (overlay == KeyboardOverlay.candidateGrid) {
      overlay = KeyboardOverlay.none;
    }
    notifyListeners();
  }

  @visibleForTesting
  void setSnapshotForTest(EngineSnapshot next) {
    snapshot = next;
    notifyListeners();
  }

  void toggleHandwritingFullScreen() {
    if (kind != KeyboardKind.handwriting) return;
    if (isFloating) {
      redockFloating();
    }
    _handwritingFullScreen = !_handwritingFullScreen;
    _syncNativeWindow();
    notifyListeners();
  }

  void selectEnglishSlot() {
    if (snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: english || _chinese == KeyboardKind.qwerty);
    }
    english = true;
    switchLayout(KeyboardKind.qwerty, preserveLanguage: true, pushHistory: false);
  }

  void popLayout() {
    _handwritingTemporary = false;
    if (_navStack.isNotEmpty) {
      final previous = _navStack.removeLast();
      final target = (previous == KeyboardKind.t9 ||
              previous == KeyboardKind.qwerty ||
              previous == KeyboardKind.handwriting)
          ? baseLayout
          : previous;
      switchLayout(target, preserveLanguage: true, pushHistory: false);
      return;
    }
    switchLayout(baseLayout, preserveLanguage: true, pushHistory: false);
  }

  void resumeToBase() => popLayout();

  void toggleSymbolLock() {
    if (kind != KeyboardKind.symbol && kind != KeyboardKind.emoji) return;
    symbolLocked = !symbolLocked;
    notifyListeners();
  }

  void toggleCandidateSingleOnly() {
    candidateSingleOnly = !candidateSingleOnly;
    if (candidateSingleOnly && snapshot.hasMoreSingles) {
      input({'kind': 'load_more_singles'});
    } else {
      notifyListeners();
    }
  }

  void toggleEmojiCandidates() {
    final next = !settings.inputBehavior.enableEmojiCandidates;
    _settingsStore.update(
      (s) => s.copyWith(
        inputBehavior: s.inputBehavior.copyWith(enableEmojiCandidates: next),
      ),
    );
    showNotice(next ? '表情输入已开启' : '表情输入已关闭');
  }

  void togglePrediction() {
    final next = !settings.inputBehavior.enablePrediction;
    _settingsStore.update(
      (s) => s.copyWith(
        inputBehavior: s.inputBehavior.copyWith(enablePrediction: next),
      ),
    );
    showNotice(next ? '候选预测已开启' : '候选预测已关闭');
  }

  void toggleCandidateComment() {
    final next = !settings.inputBehavior.showCandidateComment;
    _settingsStore.update(
      (s) => s.copyWith(
        inputBehavior: s.inputBehavior.copyWith(showCandidateComment: next),
      ),
    );
    showNotice(next ? '候选注释已开启' : '候选注释已关闭');
  }

  void toggleHalfWidthPunctuation() {
    final next = !settings.inputBehavior.halfWidthPunctuation;
    _settingsStore.update(
      (s) => s.copyWith(
        inputBehavior: s.inputBehavior.copyWith(halfWidthPunctuation: next),
      ),
    );
    showNotice(next ? '半角标点' : '全角标点');
  }

  void toggleAbbreviation() {
    final next = !settings.inputBehavior.enableAbbreviation;
    _settingsStore.update(
      (s) => s.copyWith(
        inputBehavior: s.inputBehavior.copyWith(enableAbbreviation: next),
      ),
    );
    showNotice(next ? '首字母简拼已开启' : '首字母简拼已关闭');
  }

  void requestReloadEngine() {
    if (onReloadEngineRequested != null) {
      onReloadEngineRequested!.call();
    } else {
      reloadLexicon();
    }
    setOverlay(KeyboardOverlay.none);
  }

  void reloadLexicon({String? lexiconPath, String? emojiMapPath}) {
    final recovering = _literalOnly;
    final ok = bridge.reloadLexicon(
      lexiconPath: lexiconPath,
      emojiMapPath: emojiMapPath,
    );
    if (!ok || _literalOnly) {
      showNotice(_literalOnly ? _literalNotice : '重载失败，保留原词库');
      return;
    }
    if (recovering && _fieldLayout == 'text' && _restoreEnglish != null) {
      english = _restoreEnglish!;
      _restoreEnglish = null;
      kind = baseLayout;
      _loadLayout();
    }
    snapshot = bridge.setMode(_mode);
    showNotice('引擎已重载');
  }

  /// Executes a single backspace step and reports whether editor text actually
  /// changed / more text remains, so long-press repeat stops cleanly when empty.
  Future<({bool deleted, bool hasMore})> backspaceStep({
    bool giveHapticOnEmpty = true,
  }) async {
    _cancelIdlePredictionTimer();
    if (converting || snapshot.rawInput.isNotEmpty) {
      if (converting && _conversion!.isEmpty) return (deleted: false, hasMore: false);
      editor.performHaptic();
      input({'kind': 'backspace'});
      return (deleted: true, hasMore: true);
    }
    final epoch = _sessionEpoch;
    final status = await editor.deleteSurroundingTextWithStatus();
    if (_disposed || epoch != _sessionEpoch) return (deleted: false, hasMore: false);
    if (status.deleted || giveHapticOnEmpty) {
      editor.performHaptic();
    }
    if (status.deleted) {
      final frame = bridge.handleInput({'kind': 'backspace'});
      fastUs = frame.latencyUs;
      snapshot = frame;
      if (frame.candidates.isEmpty && overlay == KeyboardOverlay.candidateGrid) {
        overlay = KeyboardOverlay.none;
        candidateSingleOnly = false;
      }
      notifyListeners();
    }
    return status;
  }

  void toggleShift() {
    final now = DateTime.now();
    switch (shiftMode) {
      case ShiftMode.off:
        shiftMode = ShiftMode.once;
        _lastShiftTap = now;
      case ShiftMode.once:
        if (_lastShiftTap != null && now.difference(_lastShiftTap!) <= _capsDoubleTapWindow) {
          shiftMode = ShiftMode.capsLock;
          _lastShiftTap = null;
        } else {
          shiftMode = ShiftMode.off;
          _lastShiftTap = null;
        }
      case ShiftMode.capsLock:
        shiftMode = ShiftMode.off;
        _lastShiftTap = null;
    }
    notifyListeners();
  }

  void lockCaps() {
    shiftMode = shiftMode == ShiftMode.capsLock ? ShiftMode.off : ShiftMode.capsLock;
    _lastShiftTap = null;
    editor.performHaptic();
    notifyListeners();
  }

  void expand(bool value) {
    if (!isComposingLayout || snapshot.candidates.isEmpty) {
      setOverlay(KeyboardOverlay.none);
    } else {
      setOverlay(value ? KeyboardOverlay.candidateGrid : KeyboardOverlay.none);
    }
  }

  void setOverlay(KeyboardOverlay next) {
    if (converting && next != KeyboardOverlay.none) finishConversion();
    if (overlay == next) return;
    if (next == KeyboardOverlay.candidateGrid) freezeCandidateOrder();
    _cancelIdlePredictionTimer();
    _actionCandidateIndex = null;
    if (next != KeyboardOverlay.textEditPanel) {
      _replacementList = null;
      _browsingCommit = false;
      _textEditSelecting = false;
    }
    if (overlay == KeyboardOverlay.voiceOverlay && next != KeyboardOverlay.voiceOverlay) {
      unawaited(_voiceService.stopListening(commit: false));
    }
    final wasResize = overlay == KeyboardOverlay.resizeMode;
    final wasFullHw = handwritingFullScreen;
    if (next != KeyboardOverlay.none &&
        next != KeyboardOverlay.candidateGrid &&
        snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: false);
    }
    if (next != KeyboardOverlay.candidateGrid) {
      candidateSingleOnly = false;
    }
    overlay = next;
    final isResize = overlay == KeyboardOverlay.resizeMode;
    if (wasResize && !isResize) {
      _resizeBackupGeometry = null;
      unawaited(_settingsStore.flush());
    }
    if (wasResize != isResize || wasFullHw != handwritingFullScreen) {
      _syncNativeWindow();
    }
    notifyListeners();
  }

  void openCandidateActions(int index) {
    if (index < 0 || index >= snapshot.candidates.length) return;
    editor.performHaptic();
    freezeCandidateOrder();
    _actionCandidateIndex = index;
    notifyListeners();
  }

  void closeCandidateActions() {
    if (_actionCandidateIndex == null) return;
    _actionCandidateIndex = null;
    notifyListeners();
  }

  Json personalWords(Json command) {
    final native = bridge;
    if (native is! NativeBoximeBridge) throw StateError('输入引擎不可用');
    final result = native.manageWords(command);
    final frame = result.remove('snapshot');
    if (command['action'] != 'list') {
      freezeCandidateOrder();
      _actionCandidateIndex = null;
      snapshot = EngineSnapshot.fromJson(frame as Json);
      notifyListeners();
    }
    return result;
  }

  void manageCandidate(bool forget) {
    final target = actionCandidate;
    if (target == null || privateSession) return;
    final code = target.pinyin ?? snapshot.rawInput;
    try {
      if (forget) {
        personalWords({'action': 'forget', 'words': [target.text]});
      } else {
        final words = personalWords({'action': 'list'})['entries'] as List;
        final old = words.cast<Json>().where((w) => w['word'] == target.text).firstOrNull;
        personalWords({'action': 'save', 'entry': {
          'word': target.text, 'code': code, ...?old,
          'pinned': !target.isPinned, 'automatic': false,
        }});
      }
      showNotice(forget ? '已忘记个人记录' : target.isPinned ? '已取消固定' : '已固定首选');
    } catch (_) {
      showNotice('未能更新个人词库');
    }
  }

  void demoteActionCandidate() {
    final idx = _actionCandidateIndex;
    final target = actionCandidate;
    if (privateSession || idx == null || target == null) return;
    _actionCandidateIndex = null;
    editor.performHaptic();
    input({'kind': 'demote_candidate', 'index': idx});
    showNotice('已减少推荐');
  }

  Future<void> copyActionCandidate() async {
    final target = actionCandidate;
    if (target == null) return;
    _actionCandidateIndex = null;
    editor.performHaptic();
    final epoch = _sessionEpoch;
    final copied = await _clipboardStore.copyText(target.text);
    if (!_disposed && epoch == _sessionEpoch) showNotice(copied ? '已复制' : '复制失败');
  }

  int? _commitGeneration;
  Json? _replacementList;
  int? _replacementIndex;
  bool _browsingCommit = false;

  bool get canReselect => !privateSession && _replacementList != null;
  bool get browsingCommit => canReselect && _browsingCommit;
  int? get replacementIndex => _replacementIndex;
  String get originalText => _replacementList?['text'] as String? ?? '';
  String get originalCode => _replacementList?['raw'] as String? ?? '';
  List<String> get originalSyllables =>
      (_replacementList?['pinyin'] as String?)?.split("'") ?? const [];
  List<String> get replacements =>
      (_replacementList?['options'] as List?)?.cast<String>() ?? const [];

  void _forgetCommit() {
    _commitGeneration = null;
    _replacementList = null;
    _replacementIndex = null;
    _browsingCommit = false;
  }

  void browseCommit([int? index]) {
    final id = _commitGeneration;
    if (privateSession || id == null || bridge is! NativeBoximeBridge) return;
    _replacementList = (bridge as NativeBoximeBridge).reselect(id, index: index);
    if (_replacementList == null) {
      _forgetCommit();
      showNotice('原词已过期');
      return;
    }
    _browsingCommit = true;
    _replacementIndex = index;
    notifyListeners();
  }

  Future<void> replaceCommit(String text) async {
    final id = _commitGeneration;
    final index = _replacementIndex;
    if (!browsingCommit || id == null || !replacements.contains(text)) return;
    final epoch = _sessionEpoch;
    final native = bridge as NativeBoximeBridge;
    final offer = native.reselect(id, index: index);
    _forgetCommit();
    notifyListeners();
    final changed = offer != null && (offer['options'] as List).contains(text) &&
        await (editor as RevisableEditor).replaceCandidate(id, text);
    if (_disposed || epoch != _sessionEpoch || privateSession) return;
    if (!changed) {
      showNotice('无法确认原词位置，未替换');
      return;
    }
    final result = native.reselect(id, index: index, replacement: text);
    if (result != null) snapshot = EngineSnapshot.fromJson(result);
    setOverlay(KeyboardOverlay.none);
  }

  void toggleTextEditPanel() {
    if (overlay == KeyboardOverlay.textEditPanel) {
      setOverlay(KeyboardOverlay.none);
    } else {
      _textEditSelecting = false;
      final id = _commitGeneration;
      if (id != null && !privateSession && bridge is NativeBoximeBridge) {
        _replacementList = (bridge as NativeBoximeBridge).reselect(id);
      }
      setOverlay(KeyboardOverlay.textEditPanel);
    }
  }

  void openVoiceOverlay() {
    if (_passwordField || _sessionClosed) return;
    _voiceAllowed = true;
    if (overlay == KeyboardOverlay.voiceOverlay) {
      finishVoiceOverlay();
      return;
    }
    if (snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: false);
    }
    setOverlay(KeyboardOverlay.voiceOverlay);
  }

  void cancelVoiceOverlay() {
    _voiceAllowed = false;
    unawaited(_voiceService.stopListening(commit: false));
    _voiceService.clearPartialText();
    if (overlay == KeyboardOverlay.voiceOverlay) {
      setOverlay(KeyboardOverlay.none);
    }
  }

  void finishVoiceOverlay() {
    final pending = _voiceService.partialText.trim();
    if (_voiceService.isListening) {
      unawaited(_voiceService.stopListening(commit: true));
      return;
    } else if (pending.isNotEmpty) {
      _voiceService.clearPartialText();
      editor.commitText(pending);
      setLeftContext(pending);
    }
    if (overlay == KeyboardOverlay.voiceOverlay) {
      setOverlay(KeyboardOverlay.none);
    }
  }

  void _onVoiceFinalText(String text) {
    if (_disposed || !_voiceAllowed || text.isEmpty || _passwordField) return;
    _voiceAllowed = false;
    editor.commitText(text);
    setLeftContext(text);
    _voiceService.clearPartialText();
    if (overlay == KeyboardOverlay.voiceOverlay) setOverlay(KeyboardOverlay.none);
    notifyListeners();
  }

  void _onVoiceCancelled() {
    if (_disposed) return;
    notifyListeners();
  }

  void clearEntireInputField() {
    if (converting) {
      _convertInput({'kind': 'clear'});
      return;
    }
    _cancelIdlePredictionTimer();
    _poll?.cancel();
    _actionCandidateIndex = null;
    if (snapshot.rawInput.isNotEmpty) {
      snapshot = bridge.handleInput({'kind': 'clear'});
      editor.setComposingText('');
    }
    editor.clearAllText();
    if (overlay == KeyboardOverlay.candidateGrid) {
      overlay = KeyboardOverlay.none;
    }
    showNotice('已清空输入框');
    notifyListeners();
  }

  void toggleTextEditSelection() {
    editor.performHaptic();
    _textEditSelecting = !_textEditSelecting;
    notifyListeners();
  }

  void runTextEditCommand(String command) {
    _forgetCommit();
    editor.performHaptic();
    if (snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: false);
    }
    final isNav = command == 'left' ||
        command == 'right' ||
        command == 'up' ||
        command == 'down' ||
        command == 'moveHome' ||
        command == 'moveEnd';
    editor.performTextEditCommand(command, extendSelection: isNav && _textEditSelecting);
    if (command == 'cut' || command == 'copy' || command == 'paste') {
      _textEditSelecting = false;
      notifyListeners();
    }
  }

  void toggleToolDrawer() {
    if (overlay == KeyboardOverlay.toolDrawer || overlay == KeyboardOverlay.toolbarCustomize) {
      setOverlay(KeyboardOverlay.none);
    } else {
      setOverlay(KeyboardOverlay.toolDrawer);
    }
  }

  void openToolbarCustomize() => setOverlay(KeyboardOverlay.toolbarCustomize);

  void toggleClipboardPanel() {
    if (overlay == KeyboardOverlay.clipboardPanel) {
      setOverlay(KeyboardOverlay.none);
    } else {
      unawaited(_clipboardStore.refresh());
      setOverlay(KeyboardOverlay.clipboardPanel);
    }
  }

  void togglePhrasePanel() {
    if (overlay == KeyboardOverlay.phrasePanel) {
      setOverlay(KeyboardOverlay.none);
    } else {
      unawaited(_phraseStore.refresh());
      setOverlay(KeyboardOverlay.phrasePanel);
    }
  }

  void commitQuickPaste() {
    final clip = quickPaste;
    if (clip == null || snapshot.rawInput.isNotEmpty) return;
    editor.performHaptic();
    dismissPredictions();
    _clipboardStore.dismissQuickPaste();
    if (clip.systemPaste) {
      editor.performTextEditCommand('paste');
    } else if (clip.isCode) {
      _editorPrivate = true;
      _beginSession();
      editor.commitSmsCode(clip.text);
    } else {
      editor.commitText(clip.text);
    }
  }

  void dismissQuickPaste() => _clipboardStore.dismissQuickPaste();

  void pasteClipboardEntry(ClipboardEntry entry) {
    editor.performHaptic();
    if (snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: false);
    }
    if (quickPaste?.text == entry.text) dismissQuickPaste();
    editor.commitText(entry.text);
    setOverlay(KeyboardOverlay.none);
  }

  void pastePhraseEntry(PhraseEntry entry) {
    editor.performHaptic();
    if (snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: false);
    }
    editor.commitText(entry.text);
    setOverlay(KeyboardOverlay.none);
  }

  void commitActiveSmsCode() {
    final active = activeSmsCode;
    if (active == null) return;
    editor.performHaptic();
    if (snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: false);
    }
    dismissPredictions();
    if (quickPaste?.text == active.code) dismissQuickPaste();
    _editorPrivate = true;
    _beginSession();
    editor.commitSmsCode(active.code);
    unawaited(_smsCodeStore.consume());
    notifyListeners();
  }

  void dismissActiveSmsCode() {
    if (quickPaste?.text == activeSmsCode?.code) dismissQuickPaste();
    unawaited(_smsCodeStore.consume());
    notifyListeners();
  }

  void toggleClipboardPin(String id) => unawaited(_clipboardStore.togglePin(id));

  void deleteClipboardEntry(String id) => unawaited(_clipboardStore.deleteItem(id));

  void clearClipboardEntries() => unawaited(_clipboardStore.clearItems());

  void enterResizeMode() {
    _resizeBackupGeometry = activeGeometry;
    _resizeBackupLandscape = isLandscape;
    setOverlay(KeyboardOverlay.resizeMode);
  }

  void cancelResizeMode() {
    final backup = _resizeBackupGeometry;
    final landscape = _resizeBackupLandscape;
    _resizeBackupGeometry = null;
    if (backup != null) {
      _settingsStore.update(
        (s) => s.copyWith(
          geometry: s.geometry.updateForOrientation(
            isLandscape: landscape,
            geometry: backup,
          ),
        ),
        persistImmediately: true,
      );
    }
    setOverlay(KeyboardOverlay.none);
    _syncNativeWindow();
  }

  void exitResizeMode() {
    _resizeBackupGeometry = null;
    setOverlay(KeyboardOverlay.none);
  }

  void executeNavBarAction(NavBarAction action) {
    switch (action) {
      case NavBarAction.switchIme:
        editor.performHaptic();
        editor.requestSwitchIme();
      case NavBarAction.clipboard:
        editor.performHaptic();
        toggleClipboardPanel();
      case NavBarAction.phrases:
        editor.performHaptic();
        togglePhrasePanel();
      case NavBarAction.textEdit:
        editor.performHaptic();
        toggleTextEditPanel();
      case NavBarAction.symbol:
        executeTool(BoximeToolId.symbol);
      case NavBarAction.number:
        executeTool(BoximeToolId.number);
      case NavBarAction.toolDrawer:
        editor.performHaptic();
        toggleToolDrawer();
      case NavBarAction.resize:
        executeTool(BoximeToolId.resize);
      case NavBarAction.dismiss:
        executeTool(BoximeToolId.dismiss);
      case NavBarAction.none:
        break;
    }
  }

  void executeTool(BoximeToolId tool) {
    editor.performHaptic();
    switch (tool) {
      case BoximeToolId.convert:
        if (_passwordField || bridge is! NativeBoximeBridge) {
          showNotice('当前无法使用转换');
          return;
        }
        if (snapshot.rawInput.isNotEmpty) _commitPendingComposing();
        freezeCandidateOrder();
        _conversion = '';
        conversions = const [];
        switchLayout(KeyboardKind.number, preserveLanguage: true);
      case BoximeToolId.incognito:
        _settingsStore.update((s) => s.copyWith(incognito: !s.incognito), persistImmediately: true);
        setOverlay(KeyboardOverlay.none);
        showNotice(settings.incognito ? '已开启无痕输入' : '已关闭全局无痕');
      case BoximeToolId.undo:
        if (snapshot.rawInput.isNotEmpty) {
          input({'kind': 'clear'});
          editor.setComposingText('');
        } else {
          editor.performTextEditCommand('undo');
        }
      case BoximeToolId.redo:
        if (snapshot.rawInput.isNotEmpty) {
          _flushComposing(commitRawForAscii: false);
        }
        editor.performTextEditCommand('redo');
      case BoximeToolId.layoutSwitch:
        if (english) {
          selectChineseSlot(_chinese);
        } else {
          final nextSlot = switch (_chinese) {
            KeyboardKind.t9 => KeyboardKind.qwerty,
            KeyboardKind.qwerty => KeyboardKind.handwriting,
            _ => KeyboardKind.t9,
          };
          selectChineseSlot(nextSlot);
        }
      case BoximeToolId.resize:
        enterResizeMode();
      case BoximeToolId.floating:
        toggleFloating();
      case BoximeToolId.oneHanded:
        toggleOneHanded();
      case BoximeToolId.symbol:
        if (kind == KeyboardKind.symbol) {
          popLayout();
        } else {
          switchLayout(KeyboardKind.symbol);
        }
      case BoximeToolId.number:
        if (kind == KeyboardKind.number) {
          popLayout();
        } else {
          switchLayout(KeyboardKind.number);
        }
      case BoximeToolId.emoji:
        if (kind == KeyboardKind.emoji) {
          popLayout();
        } else {
          switchLayout(KeyboardKind.emoji);
        }
      case BoximeToolId.emojiCandidates:
        toggleEmojiCandidates();
      case BoximeToolId.prediction:
        togglePrediction();
      case BoximeToolId.candidateComment:
        toggleCandidateComment();
      case BoximeToolId.halfWidthPunct:
        toggleHalfWidthPunctuation();
      case BoximeToolId.abbreviation:
        toggleAbbreviation();
      case BoximeToolId.reloadEngine:
        requestReloadEngine();
      case BoximeToolId.theme:
        if (overlay == KeyboardOverlay.themePicker) {
          setOverlay(KeyboardOverlay.none);
        } else {
          setOverlay(KeyboardOverlay.themePicker);
        }
      case BoximeToolId.settings:
        setOverlay(KeyboardOverlay.none);
        editor.openSettingsApp();
      case BoximeToolId.dismiss:
        setOverlay(KeyboardOverlay.none);
        editor.dismissKeyboard();
      case BoximeToolId.clipboard:
        toggleClipboardPanel();
      case BoximeToolId.phrases:
        togglePhrasePanel();
      case BoximeToolId.textEdit:
        toggleTextEditPanel();
      case BoximeToolId.voice:
        openVoiceOverlay();
      case BoximeToolId.handwriting:
        openTemporaryHandwriting();
    }
  }

  // --- Toolbar customization ---

  void setPinnedTools(List<BoximeToolId> tools) {
    _settingsStore.update((s) => s.copyWith(toolbar: s.toolbar.copyWith(pinnedTools: tools)));
  }

  void addPinnedTool(BoximeToolId tool) {
    final current = List<BoximeToolId>.from(settings.toolbar.pinnedTools);
    if (current.contains(tool) || current.length >= ToolbarSettings.maxPinnedCount) return;
    current.add(tool);
    setPinnedTools(current);
  }

  void removePinnedTool(BoximeToolId tool) {
    final current = List<BoximeToolId>.from(settings.toolbar.pinnedTools);
    if (current.length <= ToolbarSettings.minPinnedCount) {
      showNotice('工具栏至少保留 1 项工具');
      return;
    }
    if (current.remove(tool)) {
      setPinnedTools(current);
    }
  }

  void reorderPinnedTool(int oldIndex, int newIndex) {
    final current = List<BoximeToolId>.from(settings.toolbar.pinnedTools);
    if (oldIndex < 0 || oldIndex >= current.length) return;
    final item = current.removeAt(oldIndex);
    final target = newIndex.clamp(0, current.length);
    current.insert(target, item);
    setPinnedTools(current);
  }

  void resetToolbar() {
    _settingsStore.update((s) => s.copyWith(toolbar: const ToolbarSettings()));
    showNotice('工具栏已恢复默认');
  }

  // --- Geometry, one-handed, and floating keyboard controls ---

  void updateActiveGeometry(
    OrientationGeometry Function(OrientationGeometry current) mutate, {
    bool persistImmediately = false,
  }) {
    final landscape = isLandscape;
    _settingsStore.update(
      (s) => s.copyWith(
        geometry: s.geometry.updateForOrientation(
          isLandscape: landscape,
          geometry: mutate(s.geometry.forOrientation(isLandscape: landscape)),
        ),
      ),
      persistImmediately: persistImmediately,
    );
  }

  void resetActiveGeometry() {
    final landscape = isLandscape;
    _sessionDockOverride = false;
    final defaults = landscape
        ? const OrientationGeometry.landscapeDefault()
        : const OrientationGeometry.portraitDefault();
    _settingsStore.update(
      (s) => s.copyWith(
        geometry: s.geometry.updateForOrientation(
          isLandscape: landscape,
          geometry: defaults,
        ),
      ),
      persistImmediately: true,
    );
    _syncNativeWindow();
    showNotice(landscape ? '横屏尺寸已恢复默认' : '竖屏尺寸已恢复默认');
  }

  void toggleFloating() {
    if (isFloating) {
      redockFloating();
    } else {
      _sessionDockOverride = false;
      updateActiveGeometry(
        (g) => g.copyWith(floatingEnabled: true, isLandscape: isLandscape),
        persistImmediately: true,
      );
      if (overlay == KeyboardOverlay.toolDrawer) {
        overlay = KeyboardOverlay.none;
      }
      _syncNativeWindow();
    }
  }

  void redockFloating() {
    _sessionDockOverride = true;
    updateActiveGeometry(
      (g) => g.copyWith(floatingEnabled: false, isLandscape: isLandscape),
      persistImmediately: true,
    );
    if (overlay == KeyboardOverlay.toolDrawer) {
      overlay = KeyboardOverlay.none;
    }
    _syncNativeWindow();
    notifyListeners();
  }

  void setLandscapeAutoFloating(bool enabled) {
    if (enabled) {
      _sessionDockOverride = false;
    }
    _settingsStore.update(
      (s) => s.copyWith(
        geometry: s.geometry.updateForOrientation(
          isLandscape: true,
          geometry: s.geometry.landscape.copyWith(
            floatingAutoLandscape: enabled,
            floatingEnabled: enabled,
            isLandscape: true,
          ),
        ),
      ),
      persistImmediately: true,
    );
  }

  void toggleOneHanded() {
    if (isFloating) {
      redockFloating();
    }
    final current = activeGeometry;
    if (current.isOneHanded) {
      updateActiveGeometry(
        (g) => g.copyWith(
          widthFraction: 1.0,
          horizontalAlign: KeyboardHorizontalAlign.center,
          isLandscape: isLandscape,
        ),
        persistImmediately: true,
      );
    } else {
      updateActiveGeometry(
        (g) => g.copyWith(
          widthFraction: OrientationGeometry.oneHandedDefaultWidthFraction,
          horizontalAlign: KeyboardHorizontalAlign.right,
          isLandscape: isLandscape,
        ),
        persistImmediately: true,
      );
    }
    if (overlay == KeyboardOverlay.toolDrawer) {
      setOverlay(KeyboardOverlay.none);
    }
  }

  void setHorizontalAlign(KeyboardHorizontalAlign align, {bool persistImmediately = false}) {
    final current = activeGeometry;
    final nextWidth = align == KeyboardHorizontalAlign.center
        ? current.widthFraction
        : (current.widthFraction > 0.96
            ? OrientationGeometry.oneHandedDefaultWidthFraction
            : current.widthFraction);
    updateActiveGeometry(
      (g) => g.copyWith(
        horizontalAlign: align,
        widthFraction: nextWidth,
        isLandscape: isLandscape,
      ),
      persistImmediately: persistImmediately,
    );
  }

  void flipOneHandedSide() {
    final next = activeGeometry.horizontalAlign == KeyboardHorizontalAlign.left
        ? KeyboardHorizontalAlign.right
        : KeyboardHorizontalAlign.left;
    setHorizontalAlign(next, persistImmediately: true);
  }

  void restoreFullWidth() {
    updateActiveGeometry(
      (g) => g.copyWith(
        widthFraction: 1.0,
        horizontalAlign: KeyboardHorizontalAlign.center,
        isLandscape: isLandscape,
      ),
      persistImmediately: true,
    );
  }

  void commitFloatingPosition(
    double xFraction,
    double yFraction, {
    bool? isLandscapeOverride,
  }) {
    final landscape = isLandscapeOverride ?? isLandscape;
    _settingsStore.update(
      (s) => s.copyWith(
        geometry: s.geometry.updateForOrientation(
          isLandscape: landscape,
          geometry: s.geometry.forOrientation(isLandscape: landscape).copyWith(
                floatingXFraction: xFraction,
                floatingYFraction: yFraction,
                isLandscape: landscape,
              ),
        ),
      ),
      persistImmediately: true,
    );
  }

  void selectSymbol(String text) {
    final list = kind == KeyboardKind.emoji ? recentEmojis : recent;
    if (!privateSession) {
      list
        ..remove(text)
        ..insert(0, text);
      if (list.length > 50) list.removeLast();
    }
    dispatch(symbolAction(text));
    if (!symbolLocked && (kind == KeyboardKind.symbol || kind == KeyboardKind.emoji)) {
      popLayout();
    }
  }

  void dispatch(KeyAction action) {
    editor.performHaptic();
    switch (action.type) {
      case 'input':
        final data = action.value as Json;
        if (shift && data['kind'] == 'char') {
          final upper = (data['ch'] as String).toUpperCase();
          if (shiftMode == ShiftMode.once) {
            shiftMode = ShiftMode.off;
          }
          if (english) {
            input({...data, 'ch': upper});
          } else {
            input({'kind': 'commit_text', 'text': upper});
          }
        } else {
          input(data);
        }
      case 'switch_to':
        switchLayout(KeyboardKind.values.byName(action.value as String));
      case 'resume':
        popLayout();
      case 'schema_switch':
        _flushComposing(commitRawForAscii: english || _chinese == KeyboardKind.qwerty);
        english = !english;
        switchLayout(baseLayout, preserveLanguage: true, pushHistory: false);
      case 'select_category':
        if (kind == KeyboardKind.emoji) {
          emojiCategory = action.value as int;
        } else {
          category = action.value as int;
        }
        notifyListeners();
      case 'shift':
        toggleShift();
    }
  }

  void moveCursor(int steps) {
    if (steps == 0 || converting) return;
    _cancelIdlePredictionTimer();
    if (snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: english || _chinese == KeyboardKind.qwerty);
    }
    editor.moveCursor(steps);
  }

  void _cancelIdlePredictionTimer() {
    _idlePredictionTimer?.cancel();
    _idlePredictionTimer = null;
  }

  void _startAiPoll() {
    _poll?.cancel();
    if (privateSession || overlay == KeyboardOverlay.candidateGrid ||
        _actionCandidateIndex != null || snapshot.possibleSyllables.any((s) => s.selected)) return;
    _poll = Timer.periodic(const Duration(milliseconds: 5), (timer) {
      if (_disposed) {
        timer.cancel();
        return;
      }
      final refined = bridge.pollAi();
      if (timer.tick >= 24) timer.cancel();
      if (refined == null || refined.generation != snapshot.generation) return;
      timer.cancel();
      if (!isComposingLayout) return;
      snapshot = refined;
      if (refined.candidates.isEmpty && overlay == KeyboardOverlay.candidateGrid) {
        overlay = KeyboardOverlay.none;
      }
      notifyListeners();
    });
  }

  bool get _canScheduleIdlePrediction =>
      !_disposed &&
      !privateSession &&
      !isPreview &&
      isComposingLayout &&
      !english &&
      settings.inputBehavior.enablePrediction &&
      snapshot.rawInput.isEmpty &&
      overlay == KeyboardOverlay.none;

  void _scheduleIdlePrediction() {
    _cancelIdlePredictionTimer();
    if (!_canScheduleIdlePrediction) return;
    final delayMs = settings.inputBehavior.idlePredictionDelayMs;
    if (delayMs <= 0) {
      _triggerIdlePrediction();
    } else {
      _idlePredictionTimer = Timer(Duration(milliseconds: delayMs), _triggerIdlePrediction);
    }
  }

  void _triggerIdlePrediction() {
    _idlePredictionTimer = null;
    if (!_canScheduleIdlePrediction) return;
    final frame = bridge.handleInput(const {'kind': 'request_idle_prediction'});
    snapshot = frame;
    _startAiPoll();
  }

  void input(Json key) {
    _keySequence++;
    _forgetCommit();
    if (_sessionClosed && editor is ImeHostChannel) return;
    if (converting) {
      _convertInput(key);
      return;
    }
    _cancelIdlePredictionTimer();
    if (_passwordField || _literalOnly ||
        (english && (_fieldLayout == 'email' || _fieldLayout == 'url'))) {
      final literal = literalInput(key);
      if (literal != null) {
        editor.commitText(literal);
      } else if (key['kind'] == 'backspace') {
        editor.deleteSurroundingText();
      } else if (key['kind'] == 'enter') {
        editor.performEditorAction();
      }
      notifyListeners();
      return;
    }
    if (privateSession && key['kind'] == 'demote_candidate') return;
    if (kind == KeyboardKind.qwerty && !english && snapshot.rawInput.isNotEmpty &&
        key['kind'] == 'commit_text' &&
        (RegExp(r'^[0-9-]$').hasMatch(key['text'] as String) ||
            (key['text'] == ';' &&
                (settings.inputBehavior.shuangpin.contains(';=') ||
                    const {'mspy', 'sogou'}.contains(
                        settings.inputBehavior.shuangpin.split(':').first))))) {
      key = {'kind': 'char', 'ch': key['text']};
    }
    final kindTag = key['kind'];
    final composing = snapshot.rawInput.isNotEmpty;
    _actionCandidateIndex = null;
    if (overlay == KeyboardOverlay.toolDrawer ||
        overlay == KeyboardOverlay.toolbarCustomize ||
        overlay == KeyboardOverlay.themePicker ||
        overlay == KeyboardOverlay.clipboardPanel ||
        overlay == KeyboardOverlay.phrasePanel ||
        overlay == KeyboardOverlay.textEditPanel) {
      overlay = KeyboardOverlay.none;
    }
    if (!composing && kindTag == 'backspace') {
      editor.deleteSurroundingText();
    }
    if (!composing && kindTag == 'enter') {
      if (settings.inputBehavior.enterFollowsEditorAction) {
        editor.performEditorAction();
      } else {
        editor.commitText('\n');
      }
      return;
    }
    _poll?.cancel();
    final continuingAfterEdit = snapshot.backendTag == 'revised' &&
        (kindTag == 'char' || kindTag == 't9_digit');
    if (composing && (continuingAfterEdit || kindTag == 'commit_text' || kindTag == 'commit_pair')) {
      _commitPendingComposing();
    }
    final frame = bridge.handleInput(key);
    fastUs = frame.latencyUs;
    snapshot = frame;
    final commit = frame.committedText;
    if (commit != null && commit.isNotEmpty) {
      if (settings.gesture.doubleSpacePeriod && !privateSession && kindTag == 'space' &&
          (english || !composing) && commit.endsWith(' ') && isComposingLayout &&
          editor is RevisableEditor) {
        (editor as RevisableEditor).commitSpace(commit, _keySequence, english ? '. ' : '。');
      } else if (composing && !english && !privateSession && frame.rawInput.isEmpty &&
          (kindTag == 'select_candidate' || kindTag == 'space') &&
          editor is RevisableEditor && bridge is NativeBoximeBridge) {
        _commitGeneration = frame.generation;
        (editor as RevisableEditor).commitCandidate(commit, frame.generation);
      } else {
        editor.commitText(commit);
        if (english && composing && kindTag == 'select_candidate' &&
            settings.inputBehavior.previewMode != ComposingPreviewMode.none) {
          editor.finishComposingText();
        }
      }
      if (kindTag == 'commit_pair') {
        editor.moveCursor(-(key['close'] as String).characters.length);
      }
    }
    final previewMode = settings.inputBehavior.previewMode;
    if (frame.backendTag == 'revising') {
      notifyListeners();
      return;
    }
    if (frame.backendTag == 'revised' && previewMode != ComposingPreviewMode.none) {
      editor.setComposingText(frame.candidates.first.text);
    } else if (frame.preedit.isNotEmpty || (composing && (commit == null || commit.isEmpty))) {
      final previewText = switch (previewMode) {
        ComposingPreviewMode.none => '',
        ComposingPreviewMode.rawPinyin => frame.preedit,
        ComposingPreviewMode.firstCandidate =>
          frame.candidates.isNotEmpty ? frame.candidates.first.text : frame.preedit,
      };
      if (previewMode != ComposingPreviewMode.none || composing) {
        editor.setComposingText(previewText);
      }
    }
    if (frame.candidates.isEmpty || kindTag == 'select_candidate' || !isComposingLayout) {
      if (overlay == KeyboardOverlay.candidateGrid) {
        overlay = KeyboardOverlay.none;
        candidateSingleOnly = false;
      }
    }
    notifyListeners();
    if (editor case final ImeHostChannel host) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) host.reportTelemetry(frame.latencyUs);
      });
    }
    final canRescore = frame.backendTag != 'revised' && !isPreview &&
        isComposingLayout &&
        kindTag != 'clear' &&
        kindTag != 'commit_text' &&
        kindTag != 'commit_pair' &&
        frame.rawInput.isNotEmpty;
    final committedForIdleNwp = !isPreview &&
        isComposingLayout &&
        !english &&
        frame.rawInput.isEmpty &&
        commit != null &&
        commit.isNotEmpty &&
        (kindTag == 'select_candidate' || kindTag == 'space');
    if (canRescore) {
      _startAiPoll();
    } else if (committedForIdleNwp) {
      if (settings.inputBehavior.idlePredictionDelayMs <= 0) {
        _startAiPoll();
      } else {
        _scheduleIdlePrediction();
      }
    }
  }

  void setLeftContext(String context) {
    if (privateSession) return;
    _cancelIdlePredictionTimer();
    if (snapshot.rawInput.isNotEmpty) return;
    _poll?.cancel();
    final hadIdlePredictions = snapshot.candidates.isNotEmpty;
    final frame = bridge.handleInput({'kind': 'set_context', 'left_context': context});
    snapshot = frame;
    if (hadIdlePredictions) {
      notifyListeners();
    }
    if (context.trim().isNotEmpty) {
      if (settings.inputBehavior.idlePredictionDelayMs <= 0) {
        if (!isPreview && isComposingLayout && !english && settings.inputBehavior.enablePrediction) {
          _startAiPoll();
        }
      } else {
        _scheduleIdlePrediction();
      }
    }
  }

  void onCursorContextChanged(String context) => setLeftContext(context);

  void onExternalCursorMoved() {
    _forgetCommit();
    _cancelIdlePredictionTimer();
    if (snapshot.rawInput.isEmpty) return;
    _poll?.cancel();
    _actionCandidateIndex = null;
    snapshot = bridge.handleInput({'kind': 'clear'});
    if (overlay == KeyboardOverlay.candidateGrid) {
      overlay = KeyboardOverlay.none;
    }
    notifyListeners();
  }

  void onInputViewStarted({
    required bool password,
    bool noLearning = false,
    bool incognito = false,
    String layout = 'text',
    bool decimal = false,
    bool signed = false,
    bool reset = true,
  }) {
    _sessionClosed = false;
    _passwordField = password;
    _editorPrivate = noLearning;
    _hostIncognito = incognito;
    if (!reset && _appliedPrivacy == _privacy) return;
    _beginSession();
    if (_restoreEnglish != null) {
      english = _restoreEnglish!;
      kind = baseLayout;
      _restoreEnglish = null;
    }
    _fieldLayout = password && layout == 'text' ? 'ascii' : layout;
    _numberSymbols = null;
    if (_fieldLayout != 'text' || _literalOnly) {
      _restoreEnglish = english;
      english = true;
      switch (_fieldLayout) {
        case 'number' || 'phone' || 'amount' || 'identity' || 'otp':
          kind = KeyboardKind.number;
          _numberSymbols = [
            if (_fieldLayout == 'identity') 'X',
            if (_fieldLayout == 'phone') ...['+', '*', '#', '-'],
            if (decimal) '.',
            if (signed) ...['-', '+'],
            if (_fieldLayout == 'amount') '¥',
            '/', ':',
          ];
        default:
          kind = KeyboardKind.qwerty;
      }
    }
    _navStack.clear();
    _handwritingTemporary = false;
    _handwritingCandidates = const [];
    _handwritingClearEpoch++;
    overlay = KeyboardOverlay.none;
    snapshot = bridge.setMode(_mode);
    _loadLayout();
    if (_literalOnly && !_passwordField) showNotice(_literalNotice);
    if (!privateSession && settings.clipboard.enabled) unawaited(_clipboardStore.refreshQuickPaste());
    if (!privateSession || _fieldLayout == 'otp') unawaited(_smsCodeStore.initialize());
    notifyListeners();
  }

  void onSessionHidden() {
    _cancelIdlePredictionTimer();
    _poll?.cancel();
    _actionCandidateIndex = null;
    _textEditSelecting = false;
    if (overlay == KeyboardOverlay.voiceOverlay) {
      unawaited(_voiceService.stopListening(commit: false));
    }
    if (overlay == KeyboardOverlay.resizeMode) {
      _resizeBackupGeometry = null;
      overlay = KeyboardOverlay.none;
    }
    if (_handwritingFullScreen) {
      _handwritingFullScreen = kind == KeyboardKind.handwriting &&
          settings.handwriting.fullScreenDefault;
    }
    _handwritingCandidates = const [];
    _handwritingClearEpoch += 1;
    // The Flutter engine outlives its InputConnection. Never edit or re-commit
    // text into a host that may already have sent the message.
    _sessionClosed = true;
    _beginSession();
    overlay = KeyboardOverlay.none;
    candidateSingleOnly = false;
    notifyListeners();
  }

  void resetSession({bool clearEditorComposing = false, String? leftContext}) {
    _cancelIdlePredictionTimer();
    _poll?.cancel();
    _actionCandidateIndex = null;
    _textEditSelecting = false;
    if (clearEditorComposing && snapshot.rawInput.isNotEmpty) {
      editor.setComposingText('');
    }
    _beginSession();
    if (_literalOnly && !_passwordField) showNotice(_literalNotice);
    if (privateSession) leftContext = null;
    if (leftContext != null) {
      snapshot = bridge.handleInput({'kind': 'set_context', 'left_context': leftContext});
    }
    overlay = KeyboardOverlay.none;
    candidateSingleOnly = false;
    shiftMode = ShiftMode.off;
    _lastShiftTap = null;
    symbolLocked = false;
    _handwritingCandidates = const [];
    _handwritingClearEpoch += 1;
    fastUs = 0;
    // Always resync native window state when a new editor session starts so
    // full-screen handwriting or resize state can never drift from Android IMS.
    _syncNativeWindow();
    notifyListeners();
    if (leftContext != null && leftContext.trim().isNotEmpty) {
      if (settings.inputBehavior.idlePredictionDelayMs <= 0) {
        if (!isPreview && isComposingLayout && !english && settings.inputBehavior.enablePrediction) {
          _startAiPoll();
        }
      } else {
        _scheduleIdlePrediction();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelIdlePredictionTimer();
    _poll?.cancel();
    _noticeTimer?.cancel();
    _settingsStore.removeListener(_onSettingsStoreChanged);
    _clipboardStore.removeListener(_onAuxStoreChanged);
    _phraseStore.removeListener(_onAuxStoreChanged);
    _smsCodeStore.removeListener(_onAuxStoreChanged);
    if (_ownsSettingsStore) _settingsStore.dispose();
    if (_ownsClipboardStore) _clipboardStore.dispose();
    if (_ownsPhraseStore) _phraseStore.dispose();
    if (_ownsSmsCodeStore) _smsCodeStore.dispose();
    _handwritingService.removeListener(_onAuxStoreChanged);
    _voiceService.removeListener(_onAuxStoreChanged);
    if (_ownsHandwritingService) _handwritingService.dispose();
    if (_ownsVoiceService) _voiceService.dispose();
    bridge.dispose();
    super.dispose();
  }
}
