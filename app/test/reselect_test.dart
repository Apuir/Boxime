import 'dart:io';
import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/candidate_bar.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/keyboard/text_edit_panel.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final changed in [true, false]) {
    testWidgets('reselect committed input, host changed=$changed', (
      tester,
    ) async {
      final editor = SimulatorEditor(() {});
      final c = KeyboardController(
        BoximeBridge.open(userDbPath: ':memory:'),
        editor,
      );
      addTearDown(() {
        c.dispose();
        editor.dispose();
      });
      c.selectChineseSlot(KeyboardKind.qwerty);
      for (final ch in 'nihao'.split('')) {
        c.input({'kind': 'char', 'ch': ch});
      }
      c.input({'kind': 'space'});
      expect(editor.text, '你好');
      c.toggleTextEditPanel();
      expect(c.canReselect, isTrue);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (_, _) => Column(
                children: [
                  CandidateBar(c),
                  Expanded(child: TextEditPanelView(c)),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('重选原词'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('reselect_part_1')));
      await tester.pump();
      expect(c.originalCode, 'nihao');
      final option = c.replacements.first;
      if (changed) editor.text = '换过的内容';
      await tester.tap(find.text(option).first);
      await tester.pumpAndSettle();
      expect(editor.text, changed ? '换过的内容' : option);
      expect(c.canReselect, isFalse);
      await tester.pump(const Duration(seconds: 3));
    }, skip: !Platform.isLinux);
  }
}
