import 'dart:async';
import 'dart:io';

import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/boxime_keyboard_view.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:boxime_app/settings/handwriting_service.dart';
import 'package:boxime_app/settings/stroke_backend.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _StrokeBackend implements StrokeBackend {
  final codes = <String>[];
  @override
  Future<Map<String, dynamic>?> query(Map<String, Object> request) async {
    final code = request['code'] as String;
    codes.add(code);
    return {
      'code': code,
      'corrected': false,
      'candidates': [
        if (code == 'SZHS') {'text': '中', 'pinyin': 'zhōng'},
      ],
    };
  }
}

void main() {
  test(
    'live dart:ffi five strokes use real Wanxiang readings and fail closed for missing files',
    () async {
      const native = NativeStrokeBackend('android/app/src/main/assets/rime');
      final service = BoximeHandwritingService(bindPlatform: false, strokeBackend: native);
      addTearDown(service.dispose);
      final character = await service.lookupStrokes(character: '饕');
      expect(character?.candidates.single.pinyin, 'tāo');
      final result = await service.lookupStrokes(
        code: 'SZH',
        strokes: const [
          [HandwritingStrokePoint(8, 1, 20), HandwritingStrokePoint(8, 58, 50)],
        ],
      );
      expect(result?.code, 'SZHS');
      expect(result?.candidates.first.text, '中');
      expect(result?.candidates.first.pinyin, 'zhōng');
      expect(await const NativeStrokeBackend('no-such-path').query({}), isNull);
    },
    skip: !Platform.isLinux || !File('../rust/target/release/libboxime_ffi.so').existsSync(),
  );

  test('no platform does not simulate an ML Kit download', () async {
    final service = BoximeHandwritingService(bindPlatform: false);
    addTearDown(service.dispose);
    final status = await service.downloadModel();
    expect(status.ready, isFalse);
    expect(status.error, isNotNull);
  });

  late SimulatorEditor editor;
  late KeyboardController controller;
  Future<void> mount(WidgetTester tester, BoximeHandwritingService service) async {
    editor = SimulatorEditor(() {});
    controller = KeyboardController(MockBoximeBridge(), editor, handwritingService: service);
    addTearDown(() {
      controller.dispose();
      editor.dispose();
      service.dispose();
    });
    controller.selectChineseSlot(KeyboardKind.handwriting);
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(width: 320, height: 352, child: BoximeKeyboardView(controller)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('offline stroke keys work without Google and correct with backspace', (tester) async {
    final backend = _StrokeBackend();
    await mount(tester, BoximeHandwritingService(bindPlatform: false, strokeBackend: backend));
    await tester.tap(find.byKey(const Key('hw_mode_btn')));
    await tester.pumpAndSettle();
    for (final code in 'SZHN'.split('')) {
      await tester.tap(find.byKey(Key('hw_stroke_$code')));
      await tester.pump();
    }
    await tester.tap(find.byKey(const Key('hw_backspace_btn')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('hw_stroke_S')));
    await tester.pumpAndSettle();
    expect(backend.codes, ['S', 'SZ', 'SZH', 'SZHN', 'SZH', 'SZHS']);
    expect(controller.handwritingCandidates.single.pinyin, 'zhōng');
    controller.commitHandwritingCandidate(0);
    await tester.pumpAndSettle();
    expect(editor.text, '中');
    expect(find.byKey(const Key('hw_clear_ink_btn')), findsNothing);
  });

  testWidgets('late handwriting recognition cannot erase a newer stroke or cross editors', (
    tester,
  ) async {
    final pending = <Completer<List<HandwritingCandidate>>>[];
    final counts = <int>[];
    final service = BoximeHandwritingService(
      bindPlatform: false,
      initialStatus: const HandwritingModelStatus(ready: true),
      mockRecognizer: (strokes, _, _, _) {
        counts.add(strokes.length);
        pending.add(Completer());
        return pending.last.future;
      },
    );
    await mount(tester, service);
    final canvas = tester.getCenter(find.byKey(const Key('handwriting_ink_canvas')));
    await tester.tapAt(canvas);
    await tester.pump(const Duration(seconds: 1));
    final next = await tester.startGesture(canvas);
    pending.first.complete([const HandwritingCandidate(text: '旧')]);
    await tester.pump();
    expect(controller.handwritingCandidates, isEmpty);
    await next.up();
    await tester.pump(const Duration(seconds: 1));
    expect(counts, [1, 2]);
    controller.onInputViewStarted(password: true);
    pending.last.complete([const HandwritingCandidate(text: '旧')]);
    await tester.pumpAndSettle();
    expect(controller.handwritingCandidates, isEmpty);
    expect(editor.text, isEmpty);
  });
}
