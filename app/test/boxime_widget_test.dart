import 'dart:io';

import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/ime/ime_host_channel.dart';
import 'package:boxime_app/keyboard/boxime_keyboard_view.dart';
import 'package:boxime_app/keyboard/candidate_bar.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestEditorHost implements EditorHost {
  final List<String> commits = [];
  String composing = '';
  int cursorDelta = 0;
  int haptics = 0;
  int deletes = 0;

  @override
  void commitText(String text) => commits.add(text);

  @override
  void deleteSurroundingText({int before = 1, int after = 0}) => deletes += before;

  @override
  void moveCursor(int steps) => cursorDelta += steps;

  @override
  void performEditorAction() {}

  @override
  void performHaptic() => haptics += 1;

  @override
  void requestSwitchIme() {}

  @override
  void setComposingText(String text) => composing = text;
}

Widget _wrapSurface(KeyboardController controller, {double width = 360, double height = 360}) {
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: width,
          height: height,
          child: BoximeKeyboardView(controller, showTelemetry: true),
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

      await tester.pumpWidget(_wrapSurface(controller, width: width));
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

  testWidgets('candidate bar renders, expands to 5x5 grid, and commits selection', (tester) async {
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

    final firstText = controller.snapshot.candidates.first.text;
    await tester.tap(find.text(firstText).first);
    await tester.pumpAndSettle();
    expect(editor.commits, contains(firstText));
    expect(controller.expanded, isFalse);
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

  testWidgets('Gboard-style long-press bubble delays on tap and anchors right-edge T9 key 6',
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

    // Hold key 6 and slide right 1 step -> commits "m".
    editor.commits.clear();
    final slide = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 260));
    await slide.moveBy(const Offset(36, 0));
    await tester.pump();
    await slide.up();
    await tester.pumpAndSettle();
    expect(editor.commits, contains('m'));
  });

  test('live dart:ffi NativeBoximeBridge integrates with release libboxime_ffi.so and Wanxiang lexicon',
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

      // Live T9 abbrev: 45 -> 后来 (preedit "h'l", sidebar starts with "h"),
      // 4444 -> 哈哈哈哈 ("h'h'h'h"), and unmatched digits NEVER leak digits into preedit.
      bridge.handleInput({'kind': 'clear'});
      for (final d in [4, 5]) {
        snap = bridge.handleInput({'kind': 't9_digit', 'digit': d});
      }
      expect(snap.candidates.first.text, '后来');
      expect(snap.preedit, "h'l");
      expect(snap.possibleSyllables.first.syllable, 'h');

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

      // Live English raw-head invariant: hel -> hel
      bridge.setMode({'type': 'english'});
      for (final ch in ['h', 'e', 'l']) {
        snap = bridge.handleInput({'kind': 'char', 'ch': ch});
      }
      expect(snap.candidates.first.text, 'hel');
      expect(snap.candidates.first.kind, 'raw');
      expect(snap.preedit, 'hel');
    } finally {
      bridge.dispose();
    }
  });
}
