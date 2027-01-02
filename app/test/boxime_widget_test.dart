import 'dart:io';

import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/ime/ime_host_channel.dart';
import 'package:boxime_app/keyboard/boxime_keyboard_view.dart';
import 'package:boxime_app/keyboard/candidate_bar.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/keyboard/keyboard_keys.dart';
import 'package:boxime_app/models/engine.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:boxime_app/models/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestEditorHost implements EditorHost {
  final List<String> commits = [];
  String composing = '';
  int cursorDelta = 0;
  int haptics = 0;
  int deletes = 0;
  int? remainingChars;
  int clearAllCalls = 0;
  int editorActions = 0;
  int dismissCount = 0;
  int openSettingsCount = 0;
  int windowSyncCount = 0;
  bool lastResizeEditing = false;

  @override
  void commitText(String text) => commits.add(text);

  @override
  void commitSmsCode(String code) => commits.add(code);

  @override
  void deleteSurroundingText({int before = 1, int after = 0}) => deletes += before;

  @override
  Future<({bool deleted, bool hasMore})> deleteSurroundingTextWithStatus() async {
    if (remainingChars != null) {
      if (remainingChars! <= 0) {
        return (deleted: false, hasMore: false);
      }
      remainingChars = remainingChars! - 1;
      deletes += 1;
      return (deleted: true, hasMore: remainingChars! > 0);
    }
    deletes += 1;
    return (deleted: true, hasMore: true);
  }

  @override
  void clearAllText() => clearAllCalls += 1;

  @override
  void moveCursor(int steps) => cursorDelta += steps;

  @override
  void performEditorAction() => editorActions += 1;

  @override
  void performTextEditCommand(String command, {bool extendSelection = false}) {}

  @override
  void performHaptic() => haptics += 1;

  @override
  void requestSwitchIme() {}

  @override
  void dismissKeyboard() => dismissCount += 1;

  @override
  void openSettingsApp() => openSettingsCount += 1;

  @override
  void syncWindowGeometry({
    required OrientationGeometry geometry,
    required bool resizeEditing,
    required bool sessionDockOverride,
    bool handwritingFullScreen = false,
    double handwritingDockHeightDp = 152.0,
  }) {
    windowSyncCount += 1;
    lastResizeEditing = resizeEditing;
  }

  @override
  void beginFloatingDrag() {}

  @override
  void endFloatingDrag({bool commit = true}) {}

  @override
  void setComposingText(String text) => composing = text;

  @override
  void finishComposingText() => composing = '';
}

Widget _wrapSurface(
  KeyboardController controller, {
  double width = 360,
  double height = 360,
  bool showTelemetry = false,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: width,
          height: height,
          child: BoximeKeyboardView(controller, showTelemetry: showTelemetry),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('all four customized keyboards render cleanly at 360dp and 412dp without overflow',
      (tester) async {
    for (final width in [360.0, 412.0]) {
      final editor = _TestEditorHost();
      final controller = KeyboardController(MockBoximeBridge(), editor);
      addTearDown(controller.dispose);

      await tester.pumpWidget(_wrapSurface(controller, width: width, showTelemetry: true));
      for (final kind in [
        KeyboardKind.t9,
        KeyboardKind.qwerty,
        KeyboardKind.number,
        KeyboardKind.symbol,
      ]) {
        controller.switchLayout(kind);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'overflow on $kind at ${width}dp');
      }
    }
  });

  testWidgets('bottom row customization swaps switches, hides punctuation, and tracks Number Resume',
      (tester) async {
    final editor = _TestEditorHost();
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    controller.switchLayout(KeyboardKind.qwerty);
    controller.customize(const LayoutPreferences(
      schemaSwitchOnRight: true,
      showDot: false,
      showComma: false,
    ));
    await tester.pumpWidget(_wrapSurface(controller, width: 412));
    await tester.pumpAndSettle();

    final qwertyBottom = controller.spec.rows[3].keys;
    expect(qwertyBottom.length, 5);
    expect(qwertyBottom[1].width, closeTo(0.21, 1e-4));
    expect(qwertyBottom[3].width, closeTo(0.21, 1e-4));

    controller.switchLayout(KeyboardKind.number);
    await tester.pumpAndSettle();
    final numberBottom = controller.spec.rows[3].keys;
    expect(numberBottom[1].action?.type, 'resume');
    expect(tester.takeException(), isNull);
  });

  testWidgets('candidate bar expands, filters and commits selection', (tester) async {
    final editor = _TestEditorHost();
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    controller.switchLayout(KeyboardKind.qwerty);
    await tester.pumpWidget(_wrapSurface(controller, width: 412));

    controller.input({'kind': 'char', 'ch': 'n'});
    controller.input({'kind': 'char', 'ch': 'i'});
    await tester.pumpAndSettle();
    expect(controller.snapshot.candidates, isNotEmpty);

    await tester.tap(find.byIcon(Icons.expand_more));
    await tester.pumpAndSettle();
    expect(controller.expanded, isTrue);
    expect(find.byKey(const Key('expanded_candidate_panel')), findsOneWidget);
    expect(find.byKey(const Key('expanded_back_btn')), findsOneWidget);
    expect(find.byKey(const Key('expanded_single_filter_btn')), findsOneWidget);
    expect(find.byKey(const Key('expanded_hw_lookup_btn')), findsOneWidget);

    // Toggle 单/全 to filter out multi-char words like "倪好".
    expect(find.text('倪好'), findsOneWidget);
    await tester.tap(find.byKey(const Key('expanded_single_filter_btn')));
    await tester.pumpAndSettle();
    expect(controller.candidateSingleOnly, isTrue);
    expect(find.text('倪好'), findsNothing);
    await tester.tap(find.byKey(const Key('expanded_single_filter_btn')));
    await tester.pumpAndSettle();
    expect(controller.candidateSingleOnly, isFalse);

    final firstText = controller.snapshot.candidates.first.text;
    await tester.tap(find.text(firstText).first);
    await tester.pumpAndSettle();
    expect(editor.commits, contains(firstText));
    expect(controller.expanded, isFalse);
  });

  testWidgets('expanded candidates use keyboard keycaps and preserve actions on a narrow T9',
      (tester) async {
    final c = KeyboardController(MockBoximeBridge(), _TestEditorHost());
    addTearDown(c.dispose);
    c.settingsStore.update((s) => s.copyWith(
      feedback: s.feedback.copyWith(keyGapHorizontalDp: 4, keyGapVerticalDp: 2),
      inputBehavior: s.inputBehavior.copyWith(showCandidateIndex: true, showCandidateBorder: true),
    ));
    c.input({'kind': 't9_digit', 'digit': 6});
    c.input({'kind': 't9_digit', 'digit': 4});
    c.expand(true);
    await tester.pumpWidget(_wrapSurface(c, width: 320, height: 302));
    final first = find.text('1. 你');
    Container cap() => tester.widget<Container>(find.descendant(
      of: find.ancestor(of: first, matching: find.byType(KeyboardKeycap)),
      matching: find.byType(Container),
    ));
    BoxDecoration surface() => cap().decoration! as BoxDecoration;
    expect(find.byKey(const Key('t9_inferred')), findsOneWidget);
    expect(cap().margin, const EdgeInsets.symmetric(horizontal: 4, vertical: 2));
    expect(surface().border, isNotNull);
    expect(surface().boxShadow, isNotEmpty);
    final finger = await tester.startGesture(tester.getCenter(first));
    await tester.pump();
    expect(surface().color, c.palette.keyPressed);
    expect(surface().boxShadow, isNull);
    await finger.cancel();
    await tester.pumpAndSettle();
    c.appearance(ThemeStyle.classicCrisp, true);
    await tester.pumpAndSettle();
    expect(surface().color, c.palette.keyBg);
    expect(surface().borderRadius, BorderRadius.circular(c.palette.cornerRadiusDp));
    expect(surface().boxShadow, isNull);
    await tester.longPress(first);
    await tester.pumpAndSettle();
    expect(c.actionCandidateIndex, 0);
    expect(find.byKey(const Key('candidate_copy_btn')), findsOneWidget);
    c.closeCandidateActions();
    await tester.pump();
    await tester.tap(find.byKey(const Key('expanded_backspace_btn')));
    await tester.pumpAndSettle();
    expect(c.snapshot.rawInput, '6');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Boxime Craft, Classic Crisp, and Dynamic themes render in light and dark modes',
      (tester) async {
    final editor = _TestEditorHost();
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_wrapSurface(controller, width: 390));
    for (final style in ThemeStyle.values) {
      for (final dark in [false, true]) {
        controller.appearance(style, dark);
        await tester.pumpAndSettle();
        expect(controller.palette.keyPressed, isNot(equals(controller.palette.keyboardBg)));
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('preedit floats above candidate bar left-aligned and shows pinyin instead of digits',
      (tester) async {
    final editor = _TestEditorHost();
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    for (var i = 0; i < 4; i++) {
      controller.input({'kind': 't9_digit', 'digit': 6});
    }
    await tester.pumpAndSettle();

    expect(controller.snapshot.preedit, "mo'mo");
    final preeditFinder = find.byType(PreeditStrip);
    final candidateFinder = find.byType(CandidateBar);
    expect(preeditFinder, findsOneWidget);
    expect(candidateFinder, findsOneWidget);
    final preeditRect = tester.getRect(preeditFinder);
    final candidateRect = tester.getRect(candidateFinder);
    expect(preeditRect.bottom, lessThanOrEqualTo(candidateRect.top + 0.5));
    expect(find.textContaining("mo'mo", findRichText: true), findsOneWidget);
    expect(find.text('6666'), findsNothing);
  });

  testWidgets('Gboard-style long-press bubble delays on tap and centers symmetrically on T9 key 6',
      (tester) async {
    final editor = _TestEditorHost();
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    final key6 = find.text('mno');
    expect(key6, findsOneWidget);

    // Quick tap inputs T9 digit 6 without committing literal "6".
    await tester.tap(key6);
    await tester.pump(const Duration(milliseconds: 50));
    expect(controller.snapshot.rawInput, '6');
    expect(editor.commits, isEmpty);

    // Clear, then hold >= 220ms on key 6 and release -> commits default hint "6".
    controller.resetSession();
    await tester.pump();
    final center = tester.getCenter(key6);
    final gesture = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 260));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(editor.commits, contains('6'));

    // Hold key 6 and slide right smoothly with crisp 16dp steps past an 8dp deadzone:
    // +12dp -> "m", +28dp -> "n", +44dp -> "o".
    for (final (dx, expected) in const [(12.0, 'm'), (28.0, 'n'), (44.0, 'o')]) {
      editor.commits.clear();
      final slide = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 260));
      await slide.moveBy(Offset(dx, 0));
      await tester.pump();
      await slide.up();
      await tester.pumpAndSettle();
      expect(editor.commits, contains(expected), reason: 'T9 slide dx=$dx should select $expected');
    }

    // Qwerty 3-item bubble switches left/right with just a short 10dp flick.
    controller.switchLayout(KeyboardKind.qwerty);
    await tester.pumpAndSettle();
    final keyA = find.text('a');
    final aCenter = tester.getCenter(keyA);
    controller.resetSession();
    final flickRight = await tester.startGesture(aCenter);
    await tester.pump(const Duration(milliseconds: 260));
    await flickRight.moveBy(const Offset(10, 0));
    await tester.pump();
    await flickRight.up();
    await tester.pumpAndSettle();
    expect(controller.snapshot.rawInput, 'A');

    controller.resetSession();
    final flickLeft = await tester.startGesture(aCenter);
    await tester.pump(const Duration(milliseconds: 260));
    await flickLeft.moveBy(const Offset(-10, 0));
    await tester.pump();
    await flickLeft.up();
    await tester.pumpAndSettle();
    expect(controller.snapshot.rawInput, 'a');
  });

  testWidgets(
      'symbol panel shows dedicated toolbar, auto-returns when unlocked, locks for multi-entry, and never shows Chinese candidates',
      (tester) async {
    final editor = _TestEditorHost();
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    // Start from Qwerty so we verify returning restores Qwerty (not hardcoded T9).
    controller.switchLayout(KeyboardKind.qwerty);
    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    await tester.pumpAndSettle();

    controller.switchLayout(KeyboardKind.symbol);
    await tester.pumpAndSettle();
    expect(controller.category, 1); // Defaults to 中文, never empty 最近
    // Symbol top bar stays ultra-clean: icon-only lock + backspace, no redundant labels or X.
    expect(find.byKey(const Key('symbol_lock_btn')), findsOneWidget);
    expect(find.byKey(const Key('symbol_backspace_btn')), findsOneWidget);
    expect(find.text('锁定'), findsNothing);
    expect(find.text('点击自动返回'), findsNothing);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(find.text('F1 AI'), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsNothing);

    // Unlocked (default): tapping "（" commits pair "（）", puts cursor inside, and auto-returns to Qwerty.
    await tester.tap(find.text('（'));
    await tester.pumpAndSettle();
    expect(editor.commits, ['（）']);
    expect(editor.cursorDelta, -1);
    expect(controller.kind, KeyboardKind.qwerty);
    expect(controller.snapshot.candidates, isEmpty);

    // Locked mode: stays on Symbol page across multiple taps, then auto-unlocks when returning via bottom-left 返回.
    controller.switchLayout(KeyboardKind.symbol);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('symbol_lock_btn')));
    await tester.pumpAndSettle();
    expect(controller.symbolLocked, isTrue);
    expect(find.byIcon(Icons.lock_rounded), findsOneWidget);

    await tester.tap(find.text('，'));
    await tester.pumpAndSettle();
    expect(controller.kind, KeyboardKind.symbol);
    expect(controller.snapshot.candidates, isEmpty);

    await tester.tap(find.text('。'));
    await tester.pumpAndSettle();
    expect(controller.kind, KeyboardKind.symbol);
    expect(editor.commits, ['（）', '，', '。']);

    // Returning from Symbol page via bottom-left 返回 MUST auto-unlock.
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(controller.kind, KeyboardKind.qwerty);
    expect(controller.symbolLocked, isFalse);
  });

  testWidgets('paired bracket inserts cursor inside and subsequent Chinese input lands between pairs',
      (tester) async {
    late KeyboardController controller;
    final editor = SimulatorEditor(() {});
    controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(() {
      controller.dispose();
      editor.dispose();
    });

    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    controller.switchLayout(KeyboardKind.symbol);
    await tester.pumpAndSettle();
    await tester.tap(find.text('（'));
    await tester.pumpAndSettle();

    expect(editor.text, '（）');
    expect(editor.selection.baseOffset, 1);
    expect(controller.kind, KeyboardKind.t9);

    for (final d in [6, 4, 4, 2, 6]) {
      controller.input({'kind': 't9_digit', 'digit': d});
    }
    controller.input({'kind': 'space'});
    await tester.pumpAndSettle();
    expect(editor.text, '（你好）');
    expect(editor.selection.baseOffset, 3);
  });

  testWidgets('backspace single tap deletes once and long-press repeats continuously',
      (tester) async {
    final editor = _TestEditorHost();
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    final bs = find.byIcon(Icons.backspace_outlined);
    expect(bs, findsOneWidget);

    // Quick tap deletes exactly once (never double-fires).
    await tester.tap(bs);
    await tester.pump(const Duration(milliseconds: 50));
    expect(editor.deletes, 1);

    // Hold for 700ms triggers continuous repeat deletion.
    final hold = await tester.startGesture(tester.getCenter(bs));
    await tester.pump(const Duration(milliseconds: 700));
    await hold.up();
    await tester.pumpAndSettle();
    expect(editor.deletes, greaterThanOrEqualTo(5));
  });

  testWidgets('3-state Qwerty Shift/CapsLock commits uppercase ASCII in Chinese mode and preserves English case',
      (tester) async {
    final editor = _TestEditorHost();
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    controller.switchLayout(KeyboardKind.qwerty);
    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    await tester.pumpAndSettle();

    final shiftKey = find.byIcon(Icons.arrow_upward_rounded);
    // Single tap -> ShiftMode.once -> tapping 'a' commits literal "A" and auto-resets.
    await tester.tap(shiftKey);
    await tester.pump(const Duration(milliseconds: 40));
    expect(controller.shiftMode, ShiftMode.once);

    await tester.tap(find.text('A'));
    await tester.pumpAndSettle();
    expect(editor.commits, ['A']);
    expect(controller.shiftMode, ShiftMode.off);
    expect(controller.snapshot.rawInput, isEmpty);

    // Double-tap Shift within 360ms -> CapsLock -> stays uppercase across multiple letters.
    await tester.tap(shiftKey);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(shiftKey);
    await tester.pump(const Duration(milliseconds: 40));
    expect(controller.shiftMode, ShiftMode.capsLock);

    await tester.tap(find.text('O'));
    await tester.tap(find.text('K'));
    await tester.pumpAndSettle();
    expect(editor.commits, ['A', 'O', 'K']);
    expect(controller.shiftMode, ShiftMode.capsLock);

    // Tap Shift again unlocks CapsLock.
    await tester.tap(shiftKey);
    await tester.pumpAndSettle();
    expect(controller.shiftMode, ShiftMode.off);

    // English mode + Shift composes capitalized word ("H") instead of bypassing English decoder.
    controller.dispatch(const KeyAction('schema_switch'));
    await tester.pumpAndSettle();
    await tester.tap(shiftKey);
    await tester.pump(const Duration(milliseconds: 40));
    await tester.tap(find.text('H'));
    await tester.pumpAndSettle();
    expect(controller.snapshot.rawInput, 'H');
    expect(controller.shiftMode, ShiftMode.off);
  });

  testWidgets('spacebar horizontal drag scrubs cursor without inserting a space', (tester) async {
    final editor = _TestEditorHost();
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    expect(find.text('空格'), findsNothing);
    final space = find.byIcon(Icons.space_bar_rounded);
    final gesture = await tester.startGesture(tester.getCenter(space));
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.moveBy(const Offset(50, 0));
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(editor.cursorDelta, greaterThan(0));
    expect(editor.commits, isEmpty);
  });

  testWidgets('English space separates words while punctuation and layout changes only confirm',
      (tester) async {
    final host = SimulatorEditor(() {});
    addTearDown(host.dispose);
    final c = KeyboardController(MockBoximeBridge(), host);
    addTearDown(c.dispose);
    c.selectEnglishSlot();
    await tester.pumpWidget(_wrapSurface(c, width: 412, height: 360));
    void typeWord(String word) {
      for (final ch in word.split('')) {
        c.input({'kind': 'char', 'ch': ch});
      }
    }

    typeWord('Hello');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.space_bar_rounded));
    await tester.pumpAndSettle();
    expect(host.text, 'Hello ');
    expect(c.snapshot.preedit, isEmpty);
    c.onCursorContextChanged('Hello ');
    typeWord('world');
    expect(c.snapshot.preedit, 'world');
    c.input({'kind': 'commit_text', 'text': '!'});
    expect(host.text, 'Hello world!');
    c.input({'kind': 'space'});
    typeWord('OK');
    c.switchLayout(KeyboardKind.symbol);
    expect(host.text, 'Hello world! OK');
    expect(host.value.composing, TextRange.empty);
  });

  testWidgets('a chat can send the visible English preview without a cursor callback',
      (tester) async {
    final host = SimulatorEditor(() {});
    final c = KeyboardController(MockBoximeBridge(), host);
    addTearDown(() {
      c.dispose();
      host.dispose();
    });
    for (final slot in [KeyboardKind.t9, KeyboardKind.qwerty]) {
      c.selectChineseSlot(slot);
      c.selectEnglishSlot();
      for (final ch in 'hello'.split('')) {
        c.input({'kind': 'char', 'ch': ch});
      }
      expect(host.text, 'hello');
      host.clear();
      c.dispatch(const KeyAction('schema_switch'));
      expect(host.text, isEmpty);
      expect(c.snapshot.rawInput, isEmpty);
      expect(c.kind, slot);
    }
    for (final mode in ComposingPreviewMode.values) {
      c.settingsStore.update((s) => s.copyWith(
        inputBehavior: s.inputBehavior.copyWith(previewMode: mode),
      ));
      c.selectEnglishSlot();
      c.input({'kind': 'char', 'ch': 'a'});
      c.selectChineseSlot(KeyboardKind.t9);
      expect(host.text, 'a');
      expect(host.value.composing, TextRange.empty);
      host.clear();
    }
    c.settingsStore.update((s) => s.copyWith(
      inputBehavior: s.inputBehavior.copyWith(commitOnSwitch: false),
    ));
    c.selectEnglishSlot();
    c.input({'kind': 'char', 'ch': 'b'});
    c.dispatch(const KeyAction('schema_switch'));
    expect(host.text, isEmpty);
  });

  testWidgets('tapping an English candidate ends the preview before a chat sends it',
      (tester) async {
    final host = _TestEditorHost();
    final c = KeyboardController(BoximeBridge.open(userDbPath: ':memory:'), host);
    addTearDown(c.dispose);
    c.selectEnglishSlot();
    await tester.pumpWidget(_wrapSurface(c, width: 412));
    for (final expanded in [false, true]) {
      for (final ch in 'hel'.split('')) {
        c.input({'kind': 'char', 'ch': ch});
      }
      c.expand(expanded);
      await tester.pumpAndSettle();
      final word = expanded ? c.snapshot.candidates[1].text : 'hel';
      final candidate = find.descendant(of: find.byType(CandidateBar), matching: find.text(word));
      await tester.tap(candidate.first);
      await tester.pumpAndSettle();
      expect(host.commits, [word]);
      expect(host.composing, isEmpty);
      expect(c.snapshot.rawInput, isEmpty);
      expect(c.snapshot.preedit, isEmpty);
      host.commits.clear();
      await tester.tap(find.text('中/英'));
      await tester.pumpAndSettle();
      expect(c.english, isFalse);
      expect(host.commits, isEmpty);
      c.selectEnglishSlot();
    }
  }, skip: !Platform.isLinux);

  testWidgets('sending English outside the keyboard never replays a stale composition',
      (tester) async {
    final host = _TestEditorHost();
    final c = KeyboardController(MockBoximeBridge(), host);
    addTearDown(c.dispose);
    c.selectEnglishSlot();
    for (final ch in 'hello'.split('')) {
      c.input({'kind': 'char', 'ch': ch});
    }
    expect(c.snapshot.preedit, 'hello');
    expect(host.composing, 'hello');
    host.composing = '';
    c.onExternalCursorMoved();
    c.onCursorContextChanged('');
    c.switchLayout(KeyboardKind.t9);
    expect(host.commits, isEmpty);
    expect(c.snapshot.rawInput, isEmpty);

    c.selectEnglishSlot();
    c.input({'kind': 'char', 'ch': 'a'});
    c.expand(true);
    c.onSessionHidden();
    expect(c.snapshot.preedit, isEmpty);
    expect(c.snapshot.candidates, isEmpty);
    expect(c.expanded, isFalse);
    expect(host.composing, 'a', reason: 'closing must not overwrite the host');
    c.setLeftContext('');
    c.input({'kind': 'char', 'ch': 'b'});
    expect(c.snapshot.preedit, 'b');
    expect(host.commits, isEmpty);
  });

  testWidgets('switching layouts mid-composition commits cleanly without leaking preedit or T9 digits',
      (tester) async {
    final editor = _TestEditorHost();
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    for (final d in [6, 4, 4, 2, 6]) {
      controller.input({'kind': 't9_digit', 'digit': d});
    }
    await tester.pumpAndSettle();
    expect(controller.snapshot.candidates.first.text, '你好');

    // Switching to Symbol while composing commits "你好" and leaves Symbol page clean.
    controller.switchLayout(KeyboardKind.symbol);
    await tester.pumpAndSettle();
    expect(editor.commits, ['你好']);
    expect(controller.snapshot.rawInput, isEmpty);
    expect(controller.snapshot.candidates, isEmpty);
    expect(find.text("ni'hao"), findsNothing);

    // T9 Enter while composing commits Chinese candidate, never "64426".
    controller.resumeToBase();
    await tester.pumpAndSettle();
    for (final d in [6, 4, 4, 2, 6]) {
      controller.input({'kind': 't9_digit', 'digit': d});
    }
    controller.input({'kind': 'enter'});
    await tester.pumpAndSettle();
    expect(editor.commits, ['你好', '你好']);

    // Qwerty Chinese -> English mid-composition commits raw ASCII letters ("nihao").
    controller.switchLayout(KeyboardKind.qwerty);
    for (final ch in ['n', 'i', 'h', 'a', 'o']) {
      controller.input({'kind': 'char', 'ch': ch});
    }
    controller.dispatch(const KeyAction('schema_switch'));
    await tester.pumpAndSettle();
    expect(controller.english, isTrue);
    expect(editor.commits.last, 'nihao');
  });

  test('live dart:ffi NativeBoximeBridge enforces commercial IME invariants with Wanxiang lexicon',
      () {
    if (!Platform.isLinux) return;
    final libExists = File('../rust/target/release/libboxime_ffi.so').existsSync();
    final lexExists = File('../bench/work/wanxiang.bxlex').existsSync();
    if (!libExists || !lexExists) return;

    final bridge = BoximeBridge.open();
    expect(bridge, isA<NativeBoximeBridge>());
    try {
      // Layout & theme parity via dart:ffi
      final t9 = bridge.layout(KeyboardKind.t9, const LayoutPreferences());
      expect(t9.rows.length, 4);
      expect(t9.rows[2].keys[3].rowSpan, 2);
      expect(t9.rows[1].keys[2].bubble.map((b) => b.label).toList(), ['6', 'm', 'n', 'o']);

      final craft = bridge.palette(ThemeStyle.craft, false);
      expect(craft.accent.toARGB32(), 0xffd97724);

      // Gesture & centered Gboard bubble geometry via dart:ffi
      expect(bridge.isSwipeUp(4, 72, 60), isTrue);
      expect(bridge.isSwipeUp(60, 72, 60), isFalse);
      final qBubble = bridge.bubble(const Rect.fromLTWH(180, 0, 40, 52), 400, 3);
      expect(qBubble.body.top, lessThan(0));
      expect(qBubble.body.center.dx, closeTo(200, 0.5));
      expect(qBubble.defaultIndex, 1);

      final t9Bubble = bridge.bubble(const Rect.fromLTWH(165, 60, 70, 52), 400, 4);
      expect(t9Bubble.body.center.dx, closeTo(200, 0.5));
      expect(t9Bubble.reversed, isFalse);
      expect(t9Bubble.defaultIndex, 0);

      // Commercial invariant: committing symbols/pairs NEVER triggers fake AI Chinese candidates!
      bridge.setMode({'type': 'pinyin_t9'});
      final pairSnap = bridge.handleInput({'kind': 'commit_pair', 'open': '(', 'close': ')'});
      expect(pairSnap.committedText, '()');
      expect(pairSnap.candidates, isEmpty);
      expect(pairSnap.preedit, isEmpty);
      sleep(const Duration(milliseconds: 25));
      expect(bridge.pollAi(), isNull);

      final punctSnap = bridge.handleInput({'kind': 'commit_text', 'text': '。'});
      expect(punctSnap.candidates, isEmpty);
      sleep(const Duration(milliseconds: 25));
      expect(bridge.pollAi(), isNull);

      // Live Qwerty decoding: nihao -> 你好 with segmented pinyin preedit
      bridge.setMode({'type': 'pinyin_qwerty'});
      var snap = bridge.handleInput({'kind': 'clear'});
      for (final ch in ['n', 'i', 'h', 'a', 'o']) {
        snap = bridge.handleInput({'kind': 'char', 'ch': ch});
      }
      expect(snap.candidates.first.text, '你好');
      expect(snap.preedit, "ni'hao");
      expect(snap.latencyUs, lessThan(5000));

      // Live T9 decoding: 6666 -> 默默 with preedit mo'mo and sidebar starting with "mo"
      bridge.setMode({'type': 'pinyin_t9'});
      for (var i = 0; i < 4; i++) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': 6});
      }
      expect(snap.candidates.first.text, '默默');
      expect(snap.preedit, "mo'mo");
      expect(snap.possibleSyllables.first.syllable, 'mo');

      // Live T9 Enter while composing commits "默默", never "6666"!
      final enterSnap = bridge.handleInput({'kind': 'enter'});
      expect(enterSnap.committedText, '默默');
      expect(enterSnap.rawInput, isEmpty);

      // Live T9 sidebar initial pinning: 45 -> pin 'h' keeps only h-words, pin 'g' keeps g-words!
      bridge.handleInput({'kind': 'clear'});
      for (final d in [4, 5]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      expect(snap.candidates.first.text, '后来');
      expect(snap.preedit, "h'l");
      expect(snap.possibleSyllables.first.syllable, 'g');

      final gIdx = snap.possibleSyllables.indexWhere((s) => s.syllable == 'g');
      expect(gIdx, greaterThanOrEqualTo(0));
      final pinnedG = bridge.handleInput({'kind': 'select_possible_syllable', 'index': gIdx});
      expect(pinnedG.candidates, isNotEmpty);
      expect(pinnedG.candidates.any((c) => c.text == '后来'), isFalse);
      expect(pinnedG.candidates.any((c) => c.text == '根据' || c.text == '国家'), isTrue);
      expect(pinnedG.preedit.startsWith('g'), isTrue);
      expect(RegExp(r'[2-9]').hasMatch(pinnedG.preedit), isFalse);
      expect(pinnedG.possibleSyllables, isNotEmpty);

      // Live T9 65 -> pin 'm' (a 1-letter valid syllable) still matches abbrev words ("美丽"/"没有")!
      bridge.handleInput({'kind': 'clear'});
      for (final d in [6, 5]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      final mIdx = snap.possibleSyllables.indexWhere((s) => s.syllable == 'm');
      if (mIdx >= 0) {
        final pinnedM = bridge.handleInput({'kind': 'select_possible_syllable', 'index': mIdx});
        expect(pinnedM.candidates, isNotEmpty);
        expect(RegExp(r'[2-9]').hasMatch(pinnedM.preedit), isFalse);
      }

      // Live T9 4444 -> 哈哈哈哈 ("h'h'h'h"), and unmatched digits NEVER leak digits into preedit.
      bridge.handleInput({'kind': 'clear'});
      for (final d in [4, 4, 4, 4]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      expect(snap.candidates.first.text, '哈哈哈哈');
      expect(snap.preedit, "h'h'h'h");

      bridge.handleInput({'kind': 'clear'});
      for (final d in [4, 5, 7, 8, 9]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      expect(RegExp(r'[2-9]').hasMatch(snap.preedit), isFalse,
          reason: 'T9 preedit must never contain raw digits: ${snap.preedit}');

      // Live T9 sidebar shows complete keycap letters on key 8 (t, u, v) and key 4 (g, h, i).
      bridge.handleInput({'kind': 'clear'});
      snap = bridge.handleInput({'kind': 't9_digit', 'digit': 8});
      expect(snap.possibleSyllables.map((s) => s.syllable).toList(), ['t', 'u', 'v']);

      bridge.handleInput({'kind': 'clear'});
      for (final d in [5, 4, 2, 6]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      expect(snap.possibleSyllables.map((s) => s.syllable).take(4),
          ['jian', 'jiao', 'lian', 'liao']);

      // Live T9 8426: selecting a full syllable highlights it in place without moving it to index 0;
      // selecting "ti" advances to "26", and selecting "ao" highlights "ao" in place.
      bridge.handleInput({'kind': 'clear'});
      for (final d in [8, 4, 2, 6]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      final before8426 = snap.possibleSyllables.map((s) => s.syllable).toList();
      final tiaoIdx = before8426.indexOf('tiao');
      expect(tiaoIdx, greaterThan(0));
      final pinnedTiao = bridge.handleInput({'kind': 'select_possible_syllable', 'index': tiaoIdx});
      expect(pinnedTiao.latencyUs, lessThan(5000));
      expect(pinnedTiao.possibleSyllables.map((s) => s.syllable).toList(), before8426);
      expect(pinnedTiao.possibleSyllables[tiaoIdx].selected, isTrue);
      expect(pinnedTiao.possibleSyllables.where((s) => s.selected).length, 1);

      final tiIdx = pinnedTiao.possibleSyllables.indexWhere((s) => s.syllable == 'ti');
      expect(tiIdx, greaterThanOrEqualTo(0));
      final afterTi = bridge.handleInput({'kind': 'select_possible_syllable', 'index': tiIdx});
      expect(afterTi.possibleSyllables.first.rawStart, 2);
      final before26 = afterTi.possibleSyllables.map((s) => s.syllable).toList();
      final aoIdx = before26.indexOf('ao');
      expect(aoIdx, greaterThan(0));
      final pinnedAo = bridge.handleInput({'kind': 'select_possible_syllable', 'index': aoIdx});
      expect(pinnedAo.latencyUs, lessThan(5000));
      expect(pinnedAo.possibleSyllables.map((s) => s.syllable).toList(), before26);
      expect(pinnedAo.possibleSyllables[aoIdx].selected, isTrue);
      expect(pinnedAo.possibleSyllables.where((s) => s.selected).length, 1);

      bridge.handleInput({'kind': 'clear'});
      snap = bridge.handleInput({'kind': 't9_digit', 'digit': 4});
      expect(snap.possibleSyllables.map((s) => s.syllable).toList(), containsAll(['g', 'h', 'i']));

      // Live T9 96 ("我"): sidebar must expose BOTH full syllables (wo/yo) AND all key-9 initials (w/x/y/z)!
      bridge.handleInput({'kind': 'clear'});
      for (final d in [9, 6]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      expect(snap.candidates.first.text, '我');
      final syl96 = snap.possibleSyllables.map((s) => s.syllable).toList();
      expect(syl96, containsAll(['wo', 'yo', 'w', 'x', 'y', 'z']));
      final zIdx = syl96.indexOf('z');
      final pinnedZ = bridge.handleInput({'kind': 'select_possible_syllable', 'index': zIdx});
      expect(pinnedZ.candidates, isNotEmpty);
      expect(pinnedZ.candidates.any((c) => c.text == '怎么' || c.text == '智能' || c.text == '咱们'), isTrue);
      expect(pinnedZ.possibleSyllables.map((s) => s.syllable).toList(), containsAll(['m', 'n', 'o']));

      // Regression: 96 + pin 'y' must keep preedit as pinned "y'..." and NEVER rewrite to "you'o"!
      bridge.handleInput({'kind': 'clear'});
      for (final d in [9, 6]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      final yIdx = snap.possibleSyllables.indexWhere((s) => s.syllable == 'y');
      expect(yIdx, greaterThanOrEqualTo(0));
      final pinnedY = bridge.handleInput({'kind': 'select_possible_syllable', 'index': yIdx});
      expect(pinnedY.candidates, isNotEmpty);
      expect(pinnedY.preedit, startsWith("y'"));
      expect(pinnedY.preedit, isNot(equals("you'o")));
      expect(pinnedY.candidates.first.text, isNot(equals('有哦')));

      // Live T9 decoding: 64426 -> 你好 (ni'hao), 9436 -> 真 (zhen)
      bridge.handleInput({'kind': 'clear'});
      for (final d in [6, 4, 4, 2, 6]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      expect(snap.candidates.first.text, '你好');
      expect(snap.preedit, "ni'hao");

      bridge.handleInput({'kind': 'clear'});
      for (final d in [9, 4, 3, 6]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      expect(snap.candidates.first.text, '真');
      expect(snap.preedit, 'zhen');

      // Live T9 3-key restraint: 766 / 966 must NEVER output 1-digit sentence junk ("破嗯"/"我嗯").
      bridge.handleInput({'kind': 'clear'});
      for (final d in [7, 6, 6]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      expect(snap.candidates.any((c) => c.text == '破嗯' || c.text == '破哦'), isFalse);

      bridge.handleInput({'kind': 'clear'});
      for (final d in [9, 6, 6]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      expect(snap.candidates.any((c) => c.text == '我嗯' || c.text == '我哦'), isFalse);

      // Live Qwerty honest preedit & exact single-syllable typo protection.
      bridge.setMode({'type': 'pinyin_qwerty'});
      for (final (word, expectedTop, expectedPreedit) in const [
        ('bo', '播', 'bo'),
        ('pi', '皮', 'pi'),
        ('ga', '尬', 'ga'),
        ('zongguo', '中国', "zong'guo"),
        ('jtian', '今天', "j'tian"),
        ('pom', '破灭', "po'm"),
      ]) {
        bridge.handleInput({'kind': 'clear'});
        for (final ch in word.split('')) {
          snap = bridge.handleInput({'kind': 'char', 'ch': ch});
        }
        expect(snap.candidates.first.text, expectedTop, reason: 'Qwerty $word top candidate');
        expect(snap.preedit, expectedPreedit, reason: 'Qwerty $word honest preedit');
      }

      // Live English raw-head invariant: hel -> hel
      bridge.setMode({'type': 'english'});
      for (final ch in ['h', 'e', 'l']) {
        snap = bridge.handleInput({'kind': 'char', 'ch': ch});
      }
      expect(snap.candidates.first.text, 'hel');
      expect(snap.candidates.first.kind, 'raw');
      expect(snap.preedit, 'hel');
      expect(bridge.handleInput({'kind': 'space'}).committedText, 'hel ');

      // Live emoji candidates toggle: enabled injects emoji for "xie" ("写" -> "✍️"), disabled removes it.
      bridge.setMode({'type': 'pinyin_qwerty'});
      bridge.updateConfig({'enable_emoji_candidates': true});
      bridge.handleInput({'kind': 'clear'});
      for (final ch in ['x', 'i', 'e']) {
        snap = bridge.handleInput({'kind': 'char', 'ch': ch});
      }
      expect(snap.candidates.any((c) => c.kind == 'emoji' && c.text == '✍️'), isTrue);

      bridge.updateConfig({'enable_emoji_candidates': false});
      bridge.handleInput({'kind': 'clear'});
      for (final ch in ['x', 'i', 'e']) {
        snap = bridge.handleInput({'kind': 'char', 'ch': ch});
      }
      expect(snap.candidates.any((c) => c.kind == 'emoji'), isFalse);
      bridge.updateConfig({'enable_emoji_candidates': true});

      // Live on-device scheme compilation & hot lexicon reload via FFI.
      final tmpDir = Directory.systemTemp.createTempSync('boxime_scheme_test_');
      try {
        final dictFile = File('${tmpDir.path}/custom.dict.yaml');
        dictFile.writeAsStringSync(
          '---\nname: test\nversion: "1"\n...\n纸箱测试词\tzhi xiang\t99999\n',
        );
        final outBxlex = '${tmpDir.path}/out.bxlex';
        final compileRes = bridge.compileLexiconDir(tmpDir.path, outBxlex);
        expect(compileRes['ok'], isTrue);
        expect(File(outBxlex).existsSync(), isTrue);
        expect(bridge.reloadLexicon(lexiconPath: outBxlex), isTrue);
        bridge.setMode({'type': 'pinyin_qwerty'});
        for (final ch in 'zhixiang'.split('')) {
          snap = bridge.handleInput({'kind': 'char', 'ch': ch});
        }
        expect(snap.candidates.first.text, '纸箱测试词');
      } finally {
        tmpDir.deleteSync(recursive: true);
      }
    } finally {
      bridge.dispose();
    }
  });

  testWidgets('full-stack UI + live Rust FFI: symbol tap never shows Chinese candidates or F1 AI',
      (tester) async {
    if (!Platform.isLinux) return;
    if (!File('../rust/target/release/libboxime_ffi.so').existsSync() ||
        !File('../bench/work/wanxiang.bxlex').existsSync()) {
      return;
    }

    final editor = SimulatorEditor(() {});
    final controller = KeyboardController(BoximeBridge.open(), editor);
    addTearDown(() {
      controller.dispose();
      editor.dispose();
    });

    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    controller.switchLayout(KeyboardKind.symbol);
    await tester.pumpAndSettle();

    // Lock symbol panel, tap English category -> tap "(", verify zero Chinese candidates appear even after poll interval!
    await tester.tap(find.byKey(const Key('symbol_lock_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('英文'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('('));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    expect(editor.text, '()');
    expect(editor.selection.baseOffset, 1);
    expect(controller.snapshot.candidates, isEmpty);
    expect(find.text('的'), findsNothing);
    expect(find.text('了'), findsNothing);
    expect(find.text('是'), findsNothing);
    expect(find.text('F1 AI'), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsNothing);
  });

  testWidgets('two-thumb rollover typing commits first key without dropping overlapping second key',
      (tester) async {
    final editor = _TestEditorHost();
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    controller.switchLayout(KeyboardKind.qwerty);
    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    await tester.pumpAndSettle();

    final nPos = tester.getCenter(find.text('n'));
    final iPos = tester.getCenter(find.text('i'));

    // Thumb 1 presses 'n', Thumb 2 presses 'i' BEFORE Thumb 1 lifts.
    final thumb1 = await tester.startGesture(nPos, pointer: 11);
    await tester.pump(const Duration(milliseconds: 20));
    final thumb2 = await tester.startGesture(iPos, pointer: 12);
    await tester.pump(const Duration(milliseconds: 20));
    await thumb1.up();
    await tester.pump(const Duration(milliseconds: 10));
    await thumb2.up();
    await tester.pumpAndSettle();

    expect(controller.snapshot.rawInput, 'ni');
    expect(controller.snapshot.candidates.first.text, '你');
  });

  testWidgets(
      'long-press backspace stops repeating and stops vibrating once the editor field is empty',
      (tester) async {
    final editor = _TestEditorHost()..remainingChars = 2;
    final controller = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    final bs = find.byIcon(Icons.backspace_outlined);

    // Hold Backspace on a 2-char field for 900ms: deletes exactly 2 chars, 2 haptics, then STOPS!
    final hold = await tester.startGesture(tester.getCenter(bs));
    await tester.pump(const Duration(milliseconds: 900));
    await hold.up();
    await tester.pumpAndSettle();
    expect(editor.deletes, 2);
    expect(editor.haptics, 2);

    // Hold Backspace again on the now-empty field for 900ms: gives 1 tactile cue, 0 deletes, stops immediately!
    editor.haptics = 0;
    final holdEmpty = await tester.startGesture(tester.getCenter(bs));
    await tester.pump(const Duration(milliseconds: 900));
    await holdEmpty.up();
    await tester.pumpAndSettle();
    expect(editor.deletes, 2);
    expect(editor.haptics, 1);
  });

  testWidgets(
      'T9 sidebar resets scroll to top on next syllable and keeps scroll on in-place highlight',
      (tester) async {
    final bridge = _T9SidebarFlowBridge();
    final editor = _TestEditorHost();
    final controller = KeyboardController(bridge, editor);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    for (final d in [8, 4, 2, 6]) {
      controller.dispatch(KeyAction.input('t9_digit', {'digit': d}));
    }
    await tester.pumpAndSettle();

    Finder sidebarText(String label) => find.descendant(
          of: find.byType(RawScrollbar),
          matching: find.text(label),
        );

    ScrollableState sidebarScrollable(String label) => tester.state<ScrollableState>(
          find.ancestor(of: sidebarText(label), matching: find.byType(Scrollable)).first,
        );

    expect(sidebarText('tian'), findsOneWidget);
    expect(find.byKey(const Key('t9_inferred')), findsOneWidget);
    expect(find.byKey(const Key('t9_locked')), findsNothing);
    expect(sidebarText('tiao'), findsOneWidget);

    // Scroll sidebar down to reveal "ti t u v".
    await tester.drag(sidebarText('ti'), const Offset(0, -140));
    await tester.pumpAndSettle();
    expect(sidebarScrollable('ti').position.pixels, greaterThan(0));
    expect(sidebarText('v'), findsOneWidget);

    // Selecting "ti" advances to the "26" slot ("an bo ao a b c") and must reset scroll to top.
    await tester.tap(sidebarText('ti'));
    await tester.pumpAndSettle();
    expect(controller.snapshot.possibleSyllables.first.syllable, 'an');
    expect(sidebarScrollable('an').position.pixels, equals(0.0));
    expect(sidebarText('an'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('t9_inferred')), matching: find.text('an')),
        findsOneWidget);
    expect(sidebarText('bo'), findsOneWidget);

    // Scroll down to "ao a b c" and select "ao" (final segment): stays at the same scroll offset
    // and highlights "ao" in place without moving it to index 0.
    await tester.drag(sidebarText('ao'), const Offset(0, -140));
    await tester.pumpAndSettle();
    final offsetBeforeSelect = sidebarScrollable('ao').position.pixels;
    expect(offsetBeforeSelect, greaterThan(0));

    await tester.tap(sidebarText('ao'));
    await tester.pumpAndSettle();
    expect(
      controller.snapshot.possibleSyllables.map((s) => s.syllable).toList(),
      ['an', 'bo', 'ao', 'a', 'b', 'c'],
    );
    expect(controller.snapshot.possibleSyllables[2].selected, isTrue);
    expect(sidebarScrollable('ao').position.pixels, closeTo(offsetBeforeSelect, 0.5));
    expect(find.byKey(const Key('t9_inferred')), findsNothing);
    expect(find.byKey(const Key('t9_locked')), findsOneWidget);
  });

  testWidgets('expanded candidate panel T9 syllable rail resets scroll on next syllable',
      (tester) async {
    final bridge = _T9SidebarFlowBridge(extraItems: true);
    final editor = _TestEditorHost();
    final controller = KeyboardController(bridge, editor);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_wrapSurface(controller, width: 412, height: 360));
    for (final d in [8, 4, 2, 6]) {
      controller.dispatch(KeyAction.input('t9_digit', {'digit': d}));
    }
    controller.setOverlay(KeyboardOverlay.candidateGrid);
    await tester.pumpAndSettle();

    ScrollableState railScrollable(String label) => tester.state<ScrollableState>(
          find.ancestor(of: find.text(label), matching: find.byType(Scrollable)).first,
        );

    await tester.drag(find.text('ti'), const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(railScrollable('ti').position.pixels, greaterThan(0));

    await tester.tap(find.text('ti'));
    await tester.pumpAndSettle();
    expect(controller.snapshot.possibleSyllables.first.syllable, 'an');
    expect(railScrollable('an').position.pixels, equals(0.0));

    await tester.drag(find.text('ao'), const Offset(0, -160));
    await tester.pumpAndSettle();
    final offsetBeforeSelect = railScrollable('ao').position.pixels;
    expect(offsetBeforeSelect, greaterThan(0));

    await tester.tap(find.text('ao'));
    await tester.pumpAndSettle();
    expect(controller.snapshot.possibleSyllables[2].selected, isTrue);
    expect(railScrollable('ao').position.pixels, closeTo(offsetBeforeSelect, 0.5));
  });
}

class _T9SidebarFlowBridge extends MockBoximeBridge {
  final bool extraItems;
  int _gen = 0;
  String _raw = '';
  bool _pinnedTi = false;
  int? _selectedTailIdx;

  _T9SidebarFlowBridge({this.extraItems = false});

  List<PossibleSyllable> _slot0() => [
        const PossibleSyllable(0, 4, 'tian', 10),
        const PossibleSyllable(0, 4, 'tiao', 9),
        const PossibleSyllable(0, 2, 'ti', 8),
        const PossibleSyllable(0, 1, 't', 1),
        const PossibleSyllable(0, 1, 'u', 0.9),
        const PossibleSyllable(0, 1, 'v', 0.8),
        if (extraItems) ...[
          const PossibleSyllable(0, 1, 'ta', 0.7),
          const PossibleSyllable(0, 1, 'te', 0.6),
        ],
      ];

  List<PossibleSyllable> _slot2() {
    final base = [
      const PossibleSyllable(2, 4, 'an', 10),
      const PossibleSyllable(2, 4, 'bo', 9),
      const PossibleSyllable(2, 4, 'ao', 8),
      const PossibleSyllable(2, 3, 'a', 1),
      const PossibleSyllable(2, 3, 'b', 0.9),
      const PossibleSyllable(2, 3, 'c', 0.8),
      if (extraItems) ...[
        const PossibleSyllable(2, 3, 'ba', 0.7),
        const PossibleSyllable(2, 3, 'bi', 0.6),
      ],
    ];
    return [
      for (final (i, s) in base.indexed)
        PossibleSyllable(
          s.rawStart,
          s.rawEnd,
          s.syllable,
          s.score,
          selected: _selectedTailIdx == i,
        ),
    ];
  }

  @override
  EngineSnapshot handleInput(Json input) {
    final kind = input['kind'];
    if (kind == 't9_digit') {
      _raw += input['digit'].toString();
      _pinnedTi = false;
      _selectedTailIdx = null;
    } else if (kind == 'clear') {
      _raw = '';
      _pinnedTi = false;
      _selectedTailIdx = null;
    } else if (kind == 'select_possible_syllable') {
      final idx = input['index'] as int;
      if (!_pinnedTi && idx == 2) {
        _pinnedTi = true;
        _selectedTailIdx = null;
      } else if (_pinnedTi) {
        _selectedTailIdx = idx;
      }
    }
    final syllables = _raw == '8426' ? (_pinnedTi ? _slot2() : _slot0()) : const <PossibleSyllable>[];
    return EngineSnapshot(
      generation: ++_gen,
      mode: const {'type': 'pinyin_t9'},
      rawInput: _raw,
      preedit: _raw == '8426' ? (_pinnedTi ? "ti'an" : 'tian') : _raw,
      candidates: _raw == '8426'
          ? const [Candidate(id: 0, text: '提案', consumedLen: 4), Candidate(id: 1, text: '天', consumedLen: 4)]
          : const [],
      possibleSyllables: syllables,
      backendTag: 'test',
    );
  }
}
