import 'dart:async';

import 'package:flutter/widgets.dart';

import '../ffi/boxime_ffi.dart';
import '../ime/ime_host_channel.dart';
import '../models/engine.dart';
import '../models/layout.dart';
import '../models/settings.dart';
import '../settings/clipboard_store.dart';
import '../settings/settings_store.dart';

enum ShiftMode { off, once, capsLock }

enum KeyboardOverlay {
  none,
  candidateGrid,
  toolDrawer,
  toolbarCustomize,
  clipboardPanel,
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

  KeyboardController(
    this.bridge,
    this.editor, {
    bool dark = false,
    BoximeSettingsStore? settingsStore,
    BoximeClipboardStore? clipboardStore,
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
        _hostMetrics = initialMetrics ?? const HostDisplayMetrics() {
    _applySettingsSnapshot(_settingsStore.settings, notify: false, syncNative: false);
    _settingsStore.addListener(_onSettingsStoreChanged);
    _clipboardStore.addListener(_onClipboardStoreChanged);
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
  bool _platformDark;
  bool _dark = false;
  late ThemePalette palette;
  late KeyboardSpec spec;
  EngineSnapshot snapshot = const EngineSnapshot();
  int fastUs = 0;

  HostDisplayMetrics _hostMetrics;
  bool _sessionDockOverride = false;
  String? _statusNotice;
  Timer? _noticeTimer;
  Timer? _poll;
  DateTime? _lastShiftTap;
  bool _disposed = false;

  BoximeSettingsStore get settingsStore => _settingsStore;
  BoximeClipboardStore get clipboardStore => _clipboardStore;
  List<ClipboardEntry> get clipboardItems => _clipboardStore.items;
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

  void _onClipboardStoreChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  void _applySettingsSnapshot(
    BoximeSettings s, {
    required bool notify,
    required bool syncNative,
  }) {
    final nextDark = s.resolveDark(_platformDark);
    final styleChanged = style != s.themeStyle || _dark != nextDark;
    style = s.themeStyle;
    _dark = nextDark;
    if (styleChanged || !notify) {
      palette = bridge.palette(style, _dark);
    }

    final prefsChanged = preferences.schemaSwitchOnRight != s.layoutPreferences.schemaSwitchOnRight ||
        preferences.showDot != s.layoutPreferences.showDot ||
        preferences.showComma != s.layoutPreferences.showComma ||
        preferences.qwertyAltSymbols != s.layoutPreferences.qwertyAltSymbols ||
        preferences.t9LetterGroups != s.layoutPreferences.t9LetterGroups ||
        preferences.t9SidebarSymbols != s.layoutPreferences.t9SidebarSymbols ||
        preferences.numberSidebarSymbols != s.layoutPreferences.numberSidebarSymbols;
    preferences = s.layoutPreferences;

    final slotChanged = _chinese != s.chineseSlot;
    _chinese = s.chineseSlot;
    if (slotChanged && !english && (kind == KeyboardKind.t9 || kind == KeyboardKind.qwerty)) {
      if (snapshot.rawInput.isNotEmpty) {
        _flushComposing(commitRawForAscii: false);
      }
      kind = _chinese;
      snapshot = bridge.setMode(_mode);
    }

    if (notify && (prefsChanged || slotChanged)) {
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
    spec = bridge.layout(kind, preferences, halfWidth: english);
  }

  void setPlatformBrightness(bool isDark) {
    if (_platformDark == isDark) return;
    _platformDark = isDark;
    final nextDark = settings.resolveDark(_platformDark);
    if (nextDark != _dark) {
      _dark = nextDark;
      palette = bridge.palette(style, _dark);
      notifyListeners();
    }
  }

  void updateHostMetrics(HostDisplayMetrics metrics) {
    if (_hostMetrics == metrics) return;
    final orientationChanged = _hostMetrics.isLandscape != metrics.isLandscape;
    _hostMetrics = metrics;
    if (orientationChanged) {
      _sessionDockOverride = false;
      if (overlay == KeyboardOverlay.resizeMode) {
        overlay = KeyboardOverlay.none;
      }
      _syncNativeWindow();
    }
    notifyListeners();
  }

  void appearance(ThemeStyle value, bool night) {
    style = value;
    _dark = night;
    palette = bridge.palette(style, _dark);
    _settingsStore.update(
      (s) => s.copyWith(
        themeStyle: value,
        darkMode: night ? BoximeThemeMode.dark : BoximeThemeMode.light,
      ),
    );
    notifyListeners();
  }

  void setThemeMode(BoximeThemeMode mode) {
    _settingsStore.update((s) => s.copyWith(darkMode: mode));
  }

  void setThemeStyle(ThemeStyle value) {
    _settingsStore.update((s) => s.copyWith(themeStyle: value));
  }

  void cycleThemeStyle() {
    const order = [ThemeStyle.craft, ThemeStyle.classicCrisp, ThemeStyle.dynamic];
    final next = order[(order.indexOf(style) + 1) % order.length];
    setThemeStyle(next);
    final label = switch (next) {
      ThemeStyle.craft => '纸箱质感',
      ThemeStyle.classicCrisp => '经典利落',
      ThemeStyle.dynamic => '动态取色',
    };
    showNotice('已切换主题：$label');
  }

  void customize(LayoutPreferences prefs) {
    preferences = prefs;
    _loadLayout();
    _settingsStore.update((s) => s.copyWith(layoutPreferences: prefs));
    notifyListeners();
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

  /// Commits all pending composed segments cleanly without ever dumping raw T9
  /// keypad digits into the target text field.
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
      // Commercial IME safety rule: leaving the symbol panel always resets lock.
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

  /// Pops one level along the keyboard navigation stack without losing the active
  /// Chinese/English language slot.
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

  /// Opens or closes an overlay panel without modifying the active language slot
  /// or keyboard navigation stack.
  void setOverlay(KeyboardOverlay next) {
    if (overlay == next) return;
    final wasResize = overlay == KeyboardOverlay.resizeMode;
    if (next != KeyboardOverlay.none &&
        next != KeyboardOverlay.candidateGrid &&
        snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: false);
    }
    overlay = next;
    final isResize = overlay == KeyboardOverlay.resizeMode;
    if (wasResize && !isResize) {
      unawaited(_settingsStore.flush());
    }
    if (wasResize != isResize) {
      _syncNativeWindow();
    }
    notifyListeners();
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

  void pasteClipboardEntry(ClipboardEntry entry) {
    editor.performHaptic();
    if (snapshot.rawInput.isNotEmpty) {
      _flushComposing(commitRawForAscii: false);
    }
    editor.commitText(entry.text);
    setOverlay(KeyboardOverlay.none);
  }

  void toggleClipboardPin(String id) => unawaited(_clipboardStore.togglePin(id));

  void deleteClipboardEntry(String id) => unawaited(_clipboardStore.deleteItem(id));

  void clearClipboardEntries({bool includePinned = false}) =>
      unawaited(_clipboardStore.clearItems(includePinned: includePinned));

  void enterResizeMode() => setOverlay(KeyboardOverlay.resizeMode);

  void exitResizeMode() => setOverlay(KeyboardOverlay.none);

  void executeNavBarAction(NavBarAction action) {
    switch (action) {
      case NavBarAction.switchIme:
        editor.performHaptic();
        editor.requestSwitchIme();
      case NavBarAction.clipboard:
        editor.performHaptic();
        toggleClipboardPanel();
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
      case BoximeToolId.voice:
        showNotice('离线语音输入将在阶段 4 接入');
      case BoximeToolId.handwriting:
        showNotice('手写输入将在阶段 4 接入');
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
            // Commercial Chinese 26-key invariant: Shift/CapsLock + letter
            // commits literal uppercase ASCII instead of decoding into pinyin.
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
    if (overlay == KeyboardOverlay.toolDrawer ||
        overlay == KeyboardOverlay.toolbarCustomize ||
        overlay == KeyboardOverlay.clipboardPanel) {
      overlay = KeyboardOverlay.none;
    }
    if (!composing && kindTag == 'backspace') {
      editor.deleteSurroundingText();
    }
    if (!composing && kindTag == 'enter') {
      editor.performEditorAction();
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
    if (frame.preedit.isNotEmpty || (composing && (commit == null || commit.isEmpty))) {
      editor.setComposingText(frame.preedit);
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
        // A refinement may update ranks but must never replay a commit.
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

  void resetSession({bool clearEditorComposing = false}) {
    _poll?.cancel();
    final wasResize = overlay == KeyboardOverlay.resizeMode;
    if (clearEditorComposing && snapshot.rawInput.isNotEmpty) {
      editor.setComposingText('');
    }
    bridge.handleInput({'kind': 'clear'});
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
    _clipboardStore.removeListener(_onClipboardStoreChanged);
    if (_ownsSettingsStore) {
      _settingsStore.dispose();
    }
    if (_ownsClipboardStore) {
      _clipboardStore.dispose();
    }
    bridge.dispose();
    super.dispose();
  }
}
