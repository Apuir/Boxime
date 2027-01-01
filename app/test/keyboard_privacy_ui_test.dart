import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/boxime_keyboard_view.dart';
import 'package:boxime_app/keyboard/bubble_painter.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:boxime_app/models/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('previously customized shortcuts are not replaced by the new defaults', () {
    final settings = BoximeSettings.fromJson({
      'toolbar': {
        'pinned_tools': ['undo', 'redo', 'text_edit', 'clipboard', 'emoji', 'handwriting'],
      },
      'nav_bar': {'right_action': 'clipboard'},
    });
    expect(settings.toolbar.pinnedTools, [
      BoximeToolId.undo,
      BoximeToolId.redo,
      BoximeToolId.textEdit,
      BoximeToolId.clipboard,
      BoximeToolId.emoji,
      BoximeToolId.handwriting,
    ]);
    expect(settings.navBar.rightAction, NavBarAction.clipboard);
    expect(BoximeSettings.fromJson(settings.toJson()), settings);
  });

  late SimulatorEditor editor;
  late KeyboardController c;

  Future<void> mount(WidgetTester tester) async {
    editor = SimulatorEditor(() {});
    c = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(() {
      c.dispose();
      editor.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Center(child: SizedBox(width: 320, height: 352, child: BoximeKeyboardView(c))),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('password has no preview, voice or delayed action from another field', (
    tester,
  ) async {
    await mount(tester);
    c.selectChineseSlot(KeyboardKind.qwerty);
    await tester.pumpAndSettle();
    final key = find.text('a');
    final normal = await tester.startGesture(tester.getCenter(key));
    await tester.pump();
    final magnification = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is BubblePainter,
    );
    expect(magnification, findsOneWidget);
    c.onInputViewStarted(password: true);
    await normal.up();
    await tester.pumpAndSettle();
    expect(editor.text, isEmpty);
    expect(find.text('密码输入'), findsOneWidget);
    expect(find.byKey(const Key('toolbar_item_voice')), findsNothing);
    expect(find.byKey(const Key('nav_right_action_btn')), findsNothing);
    expect(magnification, findsNothing);
    final secret = await tester.startGesture(tester.getCenter(key));
    await tester.pump(const Duration(milliseconds: 400));
    expect(magnification, findsNothing);
    await secret.up();
    await tester.longPress(find.byIcon(Icons.space_bar_rounded));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.none);
    expect(editor.text, 'a ');
    expect(c.snapshot.preedit, isEmpty);
    expect(c.snapshot.candidates, isEmpty);
    final heldDelete = await tester.startGesture(
      tester.getCenter(find.byIcon(Icons.backspace_outlined)),
    );
    c.onInputViewStarted(password: false);
    await tester.pump(const Duration(milliseconds: 600));
    await heldDelete.up();
    expect(editor.text, 'a ');
    expect(find.text('密码输入'), findsNothing);
  });

  testWidgets('private mode can be toggled in the drawer and stays visible', (tester) async {
    await mount(tester);
    for (final active in [true, false]) {
      await tester.tap(find.byKey(const Key('toolbar_expand_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('drawer_tool_incognito')));
      await tester.pumpAndSettle();
      expect(c.settings.incognito, active);
      expect(c.privateSession, active);
      await tester.pump(const Duration(seconds: 3));
      expect(find.byTooltip('无痕输入中，展开工具箱'), active ? findsOneWidget : findsNothing);
    }
  });

  testWidgets('full keyboard long press opens voice only when configured', (tester) async {
    await mount(tester);
    c.selectChineseSlot(KeyboardKind.qwerty);
    c.settingsStore.update(
      (s) => s.copyWith(gesture: s.gesture.copyWith(longPressSpaceVoice: false)),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.byIcon(Icons.space_bar_rounded));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.none);
    expect(editor.text, ' ');
    c.settingsStore.update(
      (s) => s.copyWith(gesture: s.gesture.copyWith(longPressSpaceVoice: true)),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.byIcon(Icons.space_bar_rounded));
    await tester.pump();
    expect(c.overlay, KeyboardOverlay.voiceOverlay);
  });
}
