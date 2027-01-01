import 'dart:io';

import 'package:boxime_app/app_shell/pages/input_engine_page.dart';
import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:boxime_app/settings/handwriting_service.dart';
import 'package:boxime_app/settings/voice_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('broken resources allow only direct input', () {
    final bridge = LiteralBoximeBridge();
    expect(bridge.handleInput({'kind': 'char', 'ch': 'n'}).committedText, 'n');
    expect(bridge.handleInput({'kind': 'char', 'ch': 'i'}).candidates, isEmpty);
    expect(bridge.resetLearning(), isFalse);
    expect(bridge.reloadLexicon(), isFalse);
  });

  testWidgets('settings reset requires a positive reply from the real engine', (
    tester,
  ) async {
    const channel = MethodChannel('com.boxime.ime/setup');
    final messenger = tester.binding.defaultBinaryMessenger;
    final editor = SimulatorEditor(() {});
    final c = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      c.dispose();
      editor.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: InputEngineSettingsPage(store: c.settingsStore, bridge: c.bridge),
      ),
    );
    for (final reply in [null, false, true]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (reply == null) throw MissingPluginException();
        expect(call.method, 'resetLearning');
        return reply;
      });
      final tile = find.text('重置用户词频');
      await tester.dragUntilVisible(
        tile,
        find.byType(ListView).last,
        const Offset(0, -320),
      );
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.tap(find.text('重置'));
      await tester.pumpAndSettle();
      expect(find.text('已重置'), reply == true ? findsOneWidget : findsNothing);
      expect(
        find.textContaining('重置失败'),
        reply == true ? findsNothing : findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    }
  });

  testWidgets(
    'password, private and ordinary English use separate native sessions',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('boxime-synthetic-');
      final db = '${dir.path}/test.db';
      final bridge = BoximeBridge.open(userDbPath: db);
      expect(bridge, isA<NativeBoximeBridge>());
      final editor = SimulatorEditor(() {});
      final c = KeyboardController(
        bridge,
        editor,
        handwritingService: BoximeHandwritingService(bindPlatform: false),
        voiceService: BoximeVoiceService(bindPlatform: false),
      );
      addTearDown(() {
        c.dispose();
        editor.dispose();
        dir.deleteSync(recursive: true);
      });
      void type(String text) {
        for (final ch in text.split('')) {
          c.input({'kind': 'char', 'ch': ch});
        }
      }

      c.onInputViewStarted(password: true);
      c.resetSession(leftContext: '');
      c.selectEnglishSlot();
      type('boximetestword');
      expect(c.snapshot.preedit, isEmpty);
      expect(c.snapshot.candidates, isEmpty);
      expect(editor.value.composing.isValid, isFalse);
      c.input({'kind': 'space'});
      expect(editor.text, 'boximetestword ');
      c.onSessionHidden();
      c.onInputViewStarted(password: false, layout: 'phone', noLearning: true);
      expect(c.kind, KeyboardKind.number);
      c.onInputViewStarted(password: false, noLearning: true);
      expect(c.kind, KeyboardKind.t9);
      c.selectEnglishSlot();
      type('privateword');
      c.input({'kind': 'space'});
      c.onInputViewStarted(password: false);
      type('ordinaryword');
      c.input({'kind': 'space'});
      String words() {
        final result = Process.runSync('python3', [
          '-c',
          'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute("select word from preferences").fetchall())',
          db,
        ]);
        expect(result.exitCode, 0);
        return result.stdout.toString().trim();
      }

      expect(words(), "[('ordinaryword',)]");
      expect(c.resetUserLearning(), isTrue);
      expect(words(), '[]');
      await tester.pump(const Duration(seconds: 3));
    },
    skip: !Platform.isLinux,
  );
}
