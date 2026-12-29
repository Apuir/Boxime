import 'dart:async';

import 'package:flutter/widgets.dart';

import '../ffi/boxime_ffi.dart';
import '../ime/ime_host_channel.dart';
import '../models/custom_theme.dart';
import '../models/engine.dart';
import '../models/layout.dart';
import '../models/settings.dart';
import '../settings/clipboard_store.dart';
import '../settings/log_buffer.dart';
import '../settings/phrase_store.dart';
import '../settings/settings_store.dart';
import '../settings/sms_code_store.dart';

enum ShiftMode { off, once, capsLock }

enum KeyboardOverlay {
  none,
  candidateGrid,
  toolDrawer,
  toolbarCustomize,
  clipboardPanel,
  phrasePanel,
  textEditPanel,
  resizeMode,
}

class KeyboardController extends ChangeNotifier {
  static const _capsDoubleTapWindow = Duration(milliseconds: 360);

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

  KeyboardController(
    this.bridge,
    this.editor, {
    bool dark = false,
    BoximeSettingsStore? settingsStore,
    BoximeClipboardStore? clipboardStore,
    BoximePhraseStore? phraseStore,
    BoximeSmsCodeStore? smsCodeStore,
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
        _hostMetrics = initialMetrics ?? const HostDisplayMetrics() {
    _applySettingsSnapshot(_settingsStore.settings, notify: false, syncNative: false);
    _settingsStore.addListener(_onSettingsStoreChanged);
    _clipboardStore.addListener(_onAuxStoreChanged);
    _phraseStore.addListener(_onAuxStoreChanged);
    _smsCodeStore.addListener(_onAuxStoreChanged);
    _loadLayout();
    snapshot = bridge.setMode(_mode);
  }

  KeyboardKind kind = KeyboardKind.t9;
  KeyboardKind _chinese = KeyboardKind.t9;
  final List<KeyboardKind> _navStack = [];
  bool english = false;
  ShiftMode shiftMode = ShiftMode.off;
  KeyboardOverlay overlay = KeyboardOverlay.none;
  bool symbolLocked = false;
  int category = 1;
  final recent = <String>[];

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
  String? _statusNotice;
  Timer? _noticeTimer;
  Timer? _poll;
  DateTime? _lastShiftTap;
  bool _disposed = false;

  BoximeSettingsStore get settingsStore => _settingsStore;
  BoximeClipboardStore get clipboardStore => _clipboardStore;
  BoximePhraseStore get phraseStore => _phraseStore;
  BoximeSmsCodeStore get smsCodeStore => _smsCodeStore;
  List<ClipboardEntry> get clipboardItems => _clipboardStore.items;
  List<PhraseEntry> get phraseItems => _phraseStore.items;
  ActiveSmsCode? get activeSmsCode => _smsCodeStore.activeCode;
  BoximeSettings get settings => _settingsStore.settings;
  HostDisplayMetrics get hostMetrics => _hostMetrics;
  bool get isLandscape => _hostMetrics.isLandscape;
  bool get dark => _dark;
  bool get shift => shiftMode != ShiftMode.off;
  bool get isCapsLock => shiftMode == ShiftMode.capsLock;
  bool get expanded => overlay == KeyboardOverlay.candidateGrid;
  bool get isComposingLayout => kind == KeyboardKind.t9 || kind == KeyboardKind.qwerty;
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
            : _chinese == KeyboardKind.t9
                ? 'pinyin_t9'
                : 'pinyin_qwerty',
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
        _lastAppliedInputBehavior.enableAbbreviation != s.inputBehavior.enableAbbreviation ||
            _lastAppliedInputBehavior.enableTypoCorrection != s.inputBehavior.enableTypoCorrection ||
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
      }
    }

    final slotChanged = _chinese != s.chineseSlot;
    _chinese = s.chineseSlot;
    if (slotChanged && !english && (kind == KeyboardKind.t9 || kind == KeyboardKind.qwerty)) {
      if (snapshot.rawInput.isNotEmpty) {
        _flushComposing(commitRawForAscii: false);
      }
      kind = _chinese;
      snapshot = bridge.setMode(_mode);
    }

    if (notify && (prefsChanged || slotChanged || halfWidthChanged)) {
      _loadLayout();
    }
    if (syncNative) {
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
      sessionDockOverride: _sessionDockOverride,
    );
  }

  void _loadLayout() {
    spec = bridge.layout(
      kind,
      preferences,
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

  void resetUserLearning() {
    final ok = bridge.resetLearning();
    BoximeLogBuffer.instance.log('Engine', 'reset_user_learning=$ok');
    showNotice(ok ? '本地学习词库已重置' : '重置失败');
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
      final action = snapshot.candidates.isEmpty ? 'enter' : 'space';
      final result = bridge.handleInput({'kind': action});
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
    final previousKind = kind;
    final leavingComposing = isComposingLayout && next != kind;
    if (next == KeyboardKind.symbol || next == KeyboardKind.number) {
      if (snapshot.rawInput.isNotEmpty) {
        _flushComposing(commitRawForAscii: false);
      }
      if (pushHistory && previousKind != next) {
        _pushNavOrigin(previousKind, next);
      }
      if (next == KeyboardKind.symbol && category == 0 && recent.isEmpty) {
        category = 1;
      }
    }
    if (next != KeyboardKind.symbol) {
      symbolLocked = false;
    }
    if (next == KeyboardKind.t9 || next == KeyboardKind.qwerty) {
      _navStack.clear();
      if (!preserveLanguage) {
        if (leavingComposing && snapshot.rawInput.isNotEmpty) {
          _flushComposing(commitRawForAscii: false);
        }
        english = false;
        if (_chinese != next) {
          _chinese = next;
          _settingsStore.update((s) => s.copyWith(chineseSlot: next));
        }
      }
      if (snapshot.mode['type'] != _mode['type']) {
        if (snapshot.rawInput.isNotEmpty) {
          _flushComposing(commitRawForAscii: false);
        }
        _poll?.cancel();
        snapshot = bridge.setMode(_mode);
      }
    }
    kind = next;
    shiftMode = ShiftMode.off;
    _lastShiftTap = null;
    if (overlay != KeyboardOverlay.none) {
      final wasResize = overlay == KeyboardOverlay.resizeMode;
      overlay = KeyboardOverlay.none;
      if (wasResize) _syncNativeWindow();
    }
    _loadLayout();
    notifyListeners();
  }

  void selectChineseSlot(KeyboardKind slot) {
    if (slot != KeyboardKind.t9 && slot != KeyboardKind.qwerty) return;
    switchLayout(slot, preserveLanguage: false, pushHistory: false);
  }

  void selectEnglishSlot() {
    if (snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: english || _chinese == KeyboardKind.qwerty);
    }
    english = true;
    switchLayout(KeyboardKind.qwerty, preserveLanguage: true, pushHistory: false);
  }

  void popLayout() {
    if (_navStack.isNotEmpty) {
      final previous = _navStack.removeLast();
      final target = (previous == KeyboardKind.t9 || previous == KeyboardKind.qwerty)
          ? baseLayout
          : previous;
      switchLayout(target, preserveLanguage: true, pushHistory: false);
      return;
    }
    switchLayout(baseLayout, preserveLanguage: true, pushHistory: false);
  }

  void resumeToBase() => popLayout();

  void toggleSymbolLock() {
    if (kind != KeyboardKind.symbol) return;
    symbolLocked = !symbolLocked;
    notifyListeners();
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
    if (overlay == next) return;
    _actionCandidateIndex = null;
    if (next != KeyboardOverlay.textEditPanel) {
      _textEditSelecting = false;
    }
    final wasResize = overlay == KeyboardOverlay.resizeMode;
    if (next != KeyboardOverlay.none &&
        next != KeyboardOverlay.candidateGrid &&
        snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: false);
    }
    overlay = next;
    final isResize = overlay == KeyboardOverlay.resizeMode;
    if (wasResize && !isResize) {
      _resizeBackupGeometry = null;
      unawaited(_settingsStore.flush());
    }
    if (wasResize != isResize) {
      _syncNativeWindow();
    }
    notifyListeners();
  }

  void openCandidateActions(int index) {
    if (index < 0 || index >= snapshot.candidates.length) return;
    editor.performHaptic();
    _actionCandidateIndex = index;
    notifyListeners();
  }

  void closeCandidateActions() {
    if (_actionCandidateIndex == null) return;
    _actionCandidateIndex = null;
    notifyListeners();
  }

  void demoteActionCandidate() {
    final idx = _actionCandidateIndex;
    final target = actionCandidate;
    if (idx == null || target == null) return;
    _actionCandidateIndex = null;
    editor.performHaptic();
    input({'kind': 'demote_candidate', 'index': idx});
    showNotice('已降权「${target.text}」');
  }

  void copyActionCandidate() {
    final target = actionCandidate;
    if (target == null) return;
    _actionCandidateIndex = null;
    editor.performHaptic();
    unawaited(_clipboardStore.copyText(target.text));
    showNotice('已复制「${target.text}」');
  }

  void toggleTextEditPanel() {
    if (overlay == KeyboardOverlay.textEditPanel) {
      setOverlay(KeyboardOverlay.none);
    } else {
      _textEditSelecting = false;
      setOverlay(KeyboardOverlay.textEditPanel);
    }
  }

  void toggleTextEditSelection() {
    editor.performHaptic();
    _textEditSelecting = !_textEditSelecting;
    notifyListeners();
  }

  void runTextEditCommand(String command) {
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

  void pasteClipboardEntry(ClipboardEntry entry) {
    editor.performHaptic();
    if (snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: false);
    }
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
    editor.commitSmsCode(active.code);
    unawaited(_smsCodeStore.consume());
    notifyListeners();
  }

  void dismissActiveSmsCode() {
    unawaited(_smsCodeStore.consume());
    notifyListeners();
  }

  void toggleClipboardPin(String id) => unawaited(_clipboardStore.togglePin(id));

  void deleteClipboardEntry(String id) => unawaited(_clipboardStore.deleteItem(id));

  void clearClipboardEntries({bool includePinned = false}) =>
      unawaited(_clipboardStore.clearItems(includePinned: includePinned));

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
      case BoximeToolId.layoutSwitch:
        if (english) {
          selectChineseSlot(_chinese);
        } else {
          selectChineseSlot(_chinese == KeyboardKind.t9 ? KeyboardKind.qwerty : KeyboardKind.t9);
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
      case BoximeToolId.theme:
        cycleThemeStyle();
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
        showNotice('离线语音输入将在下一阶段接入');
      case BoximeToolId.handwriting:
        showNotice('手写输入将在下一阶段接入');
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
    recent
      ..remove(text)
      ..insert(0, text);
    if (recent.length > 50) recent.removeLast();
    dispatch(symbolAction(text));
    if (!symbolLocked && kind == KeyboardKind.symbol) {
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
        category = action.value as int;
        notifyListeners();
      case 'shift':
        toggleShift();
    }
  }

  void moveCursor(int steps) {
    if (steps == 0) return;
    if (snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: english || _chinese == KeyboardKind.qwerty);
    }
    editor.moveCursor(steps);
  }

  void input(Json key) {
    final kindTag = key['kind'];
    final composing = snapshot.rawInput.isNotEmpty;
    _actionCandidateIndex = null;
    if (overlay == KeyboardOverlay.toolDrawer ||
        overlay == KeyboardOverlay.toolbarCustomize ||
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
    if (composing && (kindTag == 'commit_text' || kindTag == 'commit_pair')) {
      _commitPendingComposing();
    }
    final frame = bridge.handleInput(key);
    fastUs = frame.latencyUs;
    snapshot = frame;
    final commit = frame.committedText;
    if (commit != null && commit.isNotEmpty) {
      editor.commitText(commit);
      if (kindTag == 'commit_pair') {
        editor.moveCursor(-(key['close'] as String).characters.length);
      }
    }
    final previewMode = settings.inputBehavior.previewMode;
    if (frame.preedit.isNotEmpty || (composing && (commit == null || commit.isEmpty))) {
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
      }
    }
    notifyListeners();
    if (editor case final ImeHostChannel host) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) host.reportTelemetry(frame.latencyUs);
      });
    }
    final eligibleForAi = !isPreview &&
        isComposingLayout &&
        kindTag != 'clear' &&
        kindTag != 'commit_text' &&
        kindTag != 'commit_pair' &&
        (frame.rawInput.isNotEmpty ||
            (!english && (kindTag == 'select_candidate' || kindTag == 'space')));
    if (eligibleForAi) {
      _poll = Timer.periodic(const Duration(milliseconds: 5), (timer) {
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
  }

  void setLeftContext(String context) {
    if (snapshot.rawInput.isNotEmpty) return;
    bridge.handleInput({'kind': 'set_context', 'left_context': context});
  }

  void onExternalCursorMoved() {
    if (snapshot.rawInput.isEmpty) return;
    _poll?.cancel();
    _actionCandidateIndex = null;
    snapshot = bridge.handleInput({'kind': 'clear'});
    if (overlay == KeyboardOverlay.candidateGrid) {
      overlay = KeyboardOverlay.none;
    }
    notifyListeners();
  }

  void resetSession({bool clearEditorComposing = false, String? leftContext}) {
    _poll?.cancel();
    _actionCandidateIndex = null;
    _textEditSelecting = false;
    final wasResize = overlay == KeyboardOverlay.resizeMode;
    if (clearEditorComposing && snapshot.rawInput.isNotEmpty) {
      editor.setComposingText('');
    }
    bridge.handleInput({'kind': 'clear'});
    if (leftContext != null && leftContext.isNotEmpty) {
      bridge.handleInput({'kind': 'set_context', 'left_context': leftContext});
    }
    snapshot = EngineSnapshot(mode: _mode);
    overlay = KeyboardOverlay.none;
    shiftMode = ShiftMode.off;
    _lastShiftTap = null;
    symbolLocked = false;
    fastUs = 0;
    if (wasResize) {
      _syncNativeWindow();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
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
    bridge.dispose();
    super.dispose();
  }
}
