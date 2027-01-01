import 'dart:io';
import 'package:boxime_app/app_shell/pages/personal_words_page.dart';
import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/engine.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'adding, searching and forgetting reach the real in-memory engine',
    (tester) async {
      final native = BoximeBridge.open(userDbPath: ':memory:');
      expect(native, isA<NativeBoximeBridge>());
      final editor = SimulatorEditor(() {});
      final keyboard = KeyboardController(native, editor);
      const channel = MethodChannel('com.boxime.ime/setup');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'personalWords');
        return keyboard.personalWords(Json.from(call.arguments as Map));
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        keyboard.dispose();
        editor.dispose();
      });
      await tester.pumpWidget(const MaterialApp(home: PersonalWordsPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('添加词语'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).at(0), '测试词条');
      await tester.enterText(
        find.byType(TextFormField).at(1),
        'ce shi ci tiao',
      );
      await tester.tap(find.text('固定首选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('测试词条'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '不存在');
      await tester.pump();
      expect(find.text('测试词条'), findsNothing);
      await tester.enterText(find.byType(TextField).first, '');
      await tester.pump();
      keyboard.selectChineseSlot(KeyboardKind.qwerty);
      for (final ch in 'csct'.split('')) {
        keyboard.input({'kind': 'char', 'ch': ch});
      }
      expect(keyboard.snapshot.candidates.first.text, '测试词条');
      expect(keyboard.snapshot.candidates.first.isPinned, isTrue);
      await tester.tap(find.byTooltip('忘记该词'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('忘记'));
      await tester.pumpAndSettle();
      expect(find.text('测试词条'), findsNothing);
      expect(keyboard.personalWords({'action': 'list'})['entries'], isEmpty);
    },
    skip: !Platform.isLinux,
  );
}
