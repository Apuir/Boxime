import 'dart:io';
import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/candidate_bar.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final t9 in [false, true]) {
    testWidgets('local correction with actual lexicon, t9=$t9', (tester) async {
      final editor = SimulatorEditor(() {});
      final c = KeyboardController(
        BoximeBridge.open(userDbPath: ':memory:'),
        editor,
      );
      addTearDown(() {
        c.dispose();
        editor.dispose();
      });
      c.selectChineseSlot(t9 ? KeyboardKind.t9 : KeyboardKind.qwerty);
      for (final ch in (t9 ? '64426' : 'nihao').split('')) {
        c.input(
          t9
              ? {'kind': 't9_digit', 'digit': int.parse(ch)}
              : {'kind': 'char', 'ch': ch},
        );
      }
      expect(c.snapshot.candidates.first.text, '你好');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (_, _) =>
                  Column(children: [PreeditStrip(c), CandidateBar(c)]),
            ),
          ),
        ),
      );
      final original = editor.text;
      for (final undo in [true, false]) {
        await tester.tap(find.byKey(const ValueKey('edit_syllable_1')));
        await tester.pump();
        expect(c.snapshot.backendTag, 'revising');
        expect(editor.text, original);
        final option = c.snapshot.candidates.first;
        await tester.tap(find.text(option.comment!).first);
        await tester.pump();
        expect(c.snapshot.backendTag, 'revised');
        expect(c.snapshot.candidates.first.text, option.text);
        expect(option.text, isNot('你好'));
        if (undo) {
          await tester.tap(find.byTooltip('撤销改词'));
          await tester.pump();
          expect(c.snapshot.candidates.first.text, '你好');
        } else {
          c.input({'kind': 'space'});
          expect(editor.text, option.text);
          expect(c.snapshot.rawInput, isEmpty);
          await tester.pump(const Duration(milliseconds: 600));
          await tester.pump(const Duration(milliseconds: 150));
        }
      }
    }, skip: !Platform.isLinux);
  }
}
