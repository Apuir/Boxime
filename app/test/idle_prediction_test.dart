import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/ime/ime_host_channel.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/engine.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:boxime_app/models/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoopEditorHost implements EditorHost {
  @override
  void beginFloatingDrag() {}
  @override
  void clearAllText() {}
  @override
  void commitSmsCode(String code) {}
  @override
  void commitText(String text) {}
  @override
  void deleteSurroundingText() {}
  @override
  Future<({bool deleted, bool hasMore})> deleteSurroundingTextWithStatus() async =>
      (deleted: true, hasMore: true);
  @override
  void dismissKeyboard() {}
  @override
  void endFloatingDrag({bool commit = true}) {}
  @override
  void moveCursor(int steps) {}
  @override
  void openSettingsApp() {}
  @override
  void performEditorAction() {}
  @override
  void performHaptic() {}
  @override
  void performTextEditCommand(String command, {bool extendSelection = false}) {}
  @override
  void requestSwitchIme() {}
  @override
  void setComposingText(String text) {}
  @override
  void finishComposingText() {}
  @override
  void syncWindowGeometry({
    required OrientationGeometry geometry,
    required bool resizeEditing,
    required bool sessionDockOverride,
    bool handwritingFullScreen = false,
    double handwritingDockHeightDp = 152.0,
  }) {}
}

/// Non-preview test bridge exercising the real idle-dwell & async AI Frame 1 loop.
class _FakeAiBridge implements BoximeBridge {
  final MockBoximeBridge _delegate = MockBoximeBridge();
  final List<Json> inputs = [];
  final List<Json> configPatches = [];
  int _gen = 0;
  String _context = '';
  EngineSnapshot? _pendingAi;

  @override
  EngineSnapshot setMode(Json mode) {
    _pendingAi = null;
    return EngineSnapshot(generation: ++_gen, mode: mode);
  }

  @override
  EngineSnapshot handleInput(Json input) {
    inputs.add(input);
    final kind = input['kind'] as String?;
    _pendingAi = null;
    if (kind == 'set_context') {
      _context = input['left_context'] as String? ?? '';
      return EngineSnapshot(generation: ++_gen, backendTag: 'idle');
    }
    if (kind == 'request_idle_prediction') {
      final gen = ++_gen;
      if (_context.isNotEmpty) {
        _pendingAi = EngineSnapshot(
          generation: gen,
          stage: 'ai_refined_frame1',
          backendTag: 'XNNPACK INT8',
          candidates: const [
            Candidate(id: 0, text: '真好', kind: 'prediction', source: 'neural_nwp'),
            Candidate(id: 1, text: '不错', kind: 'prediction', source: 'neural_nwp'),
          ],
        );
      }
      return EngineSnapshot(generation: gen, backendTag: 'idle');
    }
    if (kind == 'char') {
      final ch = input['ch'] as String;
      return EngineSnapshot(
        generation: ++_gen,
        rawInput: ch,
        preedit: ch,
        candidates: const [Candidate(id: 0, text: '好', consumedLen: 1)],
      );
    }
    return EngineSnapshot(generation: ++_gen, backendTag: 'idle');
  }

  @override
  EngineSnapshot? pollAi() {
    final out = _pendingAi;
    _pendingAi = null;
    return out;
  }

  @override
  bool updateConfig(Json configPatch) {
    configPatches.add(configPatch);
    return true;
  }

  @override
  bool attachAi(String modelDir, {String? ortLibPath}) => true;
  @override
  Json aiStatus() => const {'state': 'ready', 'backend': 'XNNPACK INT8', 'has_static_lm': false};
  @override
  KeyBubbleGeometry bubble(Rect key, double width, int count, {double cornerRadius = 0}) =>
      _delegate.bubble(key, width, count, cornerRadius: cornerRadius);
  @override
  Json compileLexiconDir(String sourceDir, String outBxlexPath) => const {'ok': false};
  @override
  Json compileLexiconSchema(String sourceDir, String? schemaId, String outBxlexPath) =>
      const {'ok': false};
  @override
  void dispose() {}
  @override
  bool isSwipeUp(double dx, double dy, double height,
          {double ratio = 1, double directionTan = 1.5, double slop = 8}) =>
      _delegate.isSwipeUp(dx, dy, height, ratio: ratio, directionTan: directionTan, slop: slop);
  @override
  KeyboardSpec layout(KeyboardKind kind, LayoutPreferences prefs, {bool halfWidth = false}) =>
      _delegate.layout(kind, prefs, halfWidth: halfWidth);
  @override
  ThemePalette palette(ThemeStyle style, bool dark, {int seed = dynamicSeed}) =>
      _delegate.palette(style, dark, seed: seed);
  @override
  bool reloadLexicon({String? lexiconPath, String? emojiMapPath}) => true;
  @override
  bool resetLearning() => true;
}

void main() {
  testWidgets('idle prediction waits for dwell delay and cancels if typing resumes', (tester) async {
    final bridge = _FakeAiBridge();
    final controller = KeyboardController(bridge, _NoopEditorHost());
    addTearDown(controller.dispose);

    expect(bridge.configPatches.last['defer_idle_prediction'], isTrue);

    // Cursor moves onto Chinese context -> silently warms up, does NOT pop predictions immediately.
    controller.onCursorContextChanged('今天天气');
    await tester.pump(const Duration(milliseconds: 200));
    expect(controller.snapshot.candidates, isEmpty);
    expect(bridge.inputs.where((e) => e['kind'] == 'request_idle_prediction'), isEmpty);

    // After full 350 ms dwell (+ 5 ms poll tick), predictions appear cleanly.
    await tester.pump(const Duration(milliseconds: 165));
    expect(bridge.inputs.where((e) => e['kind'] == 'request_idle_prediction').length, 1);
    expect(controller.snapshot.candidates.map((c) => c.text), ['真好', '不错']);

    // Moving cursor to new text clears stale predictions immediately and restarts the dwell timer.
    controller.onCursorContextChanged('写完代码');
    expect(controller.snapshot.candidates, isEmpty);

    // Typing before the 350 ms dwell finishes cancels the idle prediction request.
    await tester.pump(const Duration(milliseconds: 150));
    controller.input(const {'kind': 'char', 'ch': 'h'});
    await tester.pump(const Duration(milliseconds: 300));
    expect(bridge.inputs.where((e) => e['kind'] == 'request_idle_prediction').length, 1);
    expect(controller.snapshot.rawInput, 'h');
  });
}
