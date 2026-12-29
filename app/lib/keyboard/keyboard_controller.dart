import 'dart:async';

import 'package:flutter/widgets.dart';

import '../ffi/boxime_ffi.dart';
import '../ime/ime_host_channel.dart';
import '../models/engine.dart';
import '../models/layout.dart';

enum ShiftMode { off, once, capsLock }

class KeyboardController extends ChangeNotifier {
  static const _capsDoubleTapWindow = Duration(milliseconds: 360);

  final BoximeBridge bridge;
  final EditorHost editor;

  KeyboardController(this.bridge, this.editor, {this.dark = false}) {
    palette = bridge.palette(style, dark);
    _loadLayout();
    snapshot = bridge.setMode(_mode);
  }

  KeyboardKind kind = KeyboardKind.t9;
  KeyboardKind _chinese = KeyboardKind.t9;
  bool english = false;
  ShiftMode shiftMode = ShiftMode.off;
  bool expanded = false;
  bool symbolLocked = false;
  int category = 1;
  final recent = <String>[];
  LayoutPreferences preferences = const LayoutPreferences();
  ThemeStyle style = ThemeStyle.craft;
  bool dark;
  late ThemePalette palette;
  late KeyboardSpec spec;
  EngineSnapshot snapshot = const EngineSnapshot();
  int fastUs = 0;
  Timer? _poll;
  DateTime? _lastShiftTap;

  bool get shift => shiftMode != ShiftMode.off;
  bool get isCapsLock => shiftMode == ShiftMode.capsLock;
  bool get isComposingLayout => kind == KeyboardKind.t9 || kind == KeyboardKind.qwerty;

  Json get _mode => {
        'type': english
            ? 'english'
            : _chinese == KeyboardKind.t9
                ? 'pinyin_t9'
                : 'pinyin_qwerty',
      };

  KeyboardKind get _base => english ? KeyboardKind.qwerty : _chinese;
  bool get isPreview => bridge is MockBoximeBridge;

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

  void _loadLayout() {
    spec = bridge.layout(kind, preferences, halfWidth: english);
  }

  void appearance(ThemeStyle value, bool night) {
    style = value;
    dark = night;
    palette = bridge.palette(style, dark);
    notifyListeners();
  }

  void customize(LayoutPreferences prefs) {
    preferences = prefs;
    _loadLayout();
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

  void switchLayout(KeyboardKind next, {bool preserveLanguage = false}) {
    final leavingComposing = isComposingLayout && next != kind;
    if (next == KeyboardKind.symbol || next == KeyboardKind.number) {
      if (snapshot.rawInput.isNotEmpty) {
        _flushComposing(commitRawForAscii: false);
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
      if (!preserveLanguage) {
        if (leavingComposing && snapshot.rawInput.isNotEmpty) {
          _flushComposing(commitRawForAscii: false);
        }
        english = false;
        _chinese = next;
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
    expanded = false;
    _loadLayout();
    notifyListeners();
  }

  void resumeToBase() => switchLayout(_base, preserveLanguage: true);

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
      expanded = false;
    } else {
      expanded = value;
    }
    notifyListeners();
  }

  void selectSymbol(String text) {
    recent
      ..remove(text)
      ..insert(0, text);
    if (recent.length > 50) recent.removeLast();
    dispatch(symbolAction(text));
    if (!symbolLocked && kind == KeyboardKind.symbol) {
      resumeToBase();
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
        resumeToBase();
      case 'schema_switch':
        _flushComposing(commitRawForAscii: english || _chinese == KeyboardKind.qwerty);
        english = !english;
        switchLayout(_base, preserveLanguage: true);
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
      expanded = false;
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
        if (refined.candidates.isEmpty) expanded = false;
        notifyListeners();
      });
    }
  }

  void resetSession({bool clearEditorComposing = false}) {
    _poll?.cancel();
    if (clearEditorComposing && snapshot.rawInput.isNotEmpty) {
      editor.setComposingText('');
    }
    bridge.handleInput({'kind': 'clear'});
    snapshot = EngineSnapshot(mode: _mode);
    expanded = false;
    shiftMode = ShiftMode.off;
    _lastShiftTap = null;
    symbolLocked = false;
    fastUs = 0;
    notifyListeners();
  }

  bool _disposed = false;
  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    bridge.dispose();
    super.dispose();
  }
}
