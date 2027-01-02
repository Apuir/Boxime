import 'dart:convert';

import 'package:boxime_app/app_shell/simulator.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/ime/ime_host_channel.dart';
import 'package:boxime_app/keyboard/boxime_keyboard_view.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/custom_theme.dart';
import 'package:boxime_app/models/engine.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:boxime_app/models/settings.dart';
import 'package:boxime_app/settings/clipboard_store.dart';
import 'package:boxime_app/settings/handwriting_service.dart';
import 'package:boxime_app/settings/phrase_store.dart';
import 'package:boxime_app/settings/settings_store.dart';
import 'package:boxime_app/settings/sms_code_store.dart';
import 'package:boxime_app/settings/voice_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingEditorHost implements EditorHost {
  final List<String> commits = [];
  final List<String> smsCommits = [];
  int cursorDelta = 0;
  int switchImeCalls = 0;
  int dismissCalls = 0;
  int openSettingsCalls = 0;
  int windowSyncCalls = 0;
  int beginFloatingDragCalls = 0;
  int endFloatingDragCalls = 0;
  bool lastResizeEditing = false;
  bool lastHandwritingFullScreen = false;
  double lastHandwritingDockHeightDp = 0.0;
  bool lastSessionDockOverride = false;
  OrientationGeometry? lastSyncedGeometry;

  @override
  void commitText(String text) => commits.add(text);

  @override
  void commitSmsCode(String code) {
    smsCommits.add(code);
    commits.add(code);
  }

  @override
  void setComposingText(String text) {}

  @override
  void finishComposingText() {}

  @override
  void deleteSurroundingText() {}

  @override
  Future<({bool deleted, bool hasMore})> deleteSurroundingTextWithStatus() async =>
      (deleted: true, hasMore: true);

  int clearAllCalls = 0;

  @override
  void clearAllText() => clearAllCalls += 1;

  final List<String> textEditCommands = [];

  @override
  void performEditorAction() {}

  @override
  void performTextEditCommand(String command, {bool extendSelection = false}) {
    textEditCommands.add(extendSelection ? '$command:select' : command);
  }

  @override
  void moveCursor(int steps) => cursorDelta += steps;

  @override
  void performHaptic() {}

  @override
  void requestSwitchIme() => switchImeCalls += 1;

  @override
  void dismissKeyboard() => dismissCalls += 1;

  @override
  void openSettingsApp() => openSettingsCalls += 1;

  @override
  void syncWindowGeometry({
    required OrientationGeometry geometry,
    required bool resizeEditing,
    required bool sessionDockOverride,
    bool handwritingFullScreen = false,
    double handwritingDockHeightDp = 152.0,
  }) {
    windowSyncCalls += 1;
    lastSyncedGeometry = geometry;
    lastResizeEditing = resizeEditing;
    lastHandwritingFullScreen = handwritingFullScreen;
    lastHandwritingDockHeightDp = handwritingDockHeightDp;
    lastSessionDockOverride = sessionDockOverride;
  }

  @override
  void beginFloatingDrag() => beginFloatingDragCalls += 1;

  @override
  void endFloatingDrag({bool commit = true}) => endFloatingDragCalls += 1;
}

Widget _wrapKeyboard(
  KeyboardController controller, {
  double width = 412,
  double height = 420,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: width,
          height: height,
          child: BoximeKeyboardView(controller),
        ),
      ),
    ),
  );
}

void main() {
  test('settings JSON round-trips cleanly and clamps out-of-range values safely', () {
    final original = BoximeSettings(
      themeStyle: ThemeStyle.dynamic,
      darkMode: BoximeThemeMode.dark,
      chineseSlot: KeyboardKind.qwerty,
      layoutPreferences: const LayoutPreferences(
        schemaSwitchOnRight: true,
        showDot: false,
        showComma: true,
      ),
      toolbar: const ToolbarSettings(
        pinnedTools: [BoximeToolId.symbol, BoximeToolId.resize, BoximeToolId.floating],
        showDismissButton: false,
      ),
      geometry: KeyboardGeometrySettings(
        portrait: const OrientationGeometry.portraitDefault().copyWith(
          heightDp: 410,
          widthFraction: 0.82,
          bottomOffsetDp: 24,
          horizontalAlign: KeyboardHorizontalAlign.right,
          isLandscape: false,
        ),
        landscape: const OrientationGeometry.landscapeDefault().copyWith(
          floatingHeightDp: 290,
          floatingXFraction: 0.2,
          floatingYFraction: 0.75,
          isLandscape: true,
        ),
      ),
    );

    final encoded = jsonEncode(original.toJson());
    final decoded = BoximeSettings.fromJson(jsonDecode(encoded) as Map<String, dynamic>);
    expect(decoded, equals(original));

    // Extreme / malformed values must keep physical minimums without imposing arbitrary upper caps.
    final clamped = BoximeSettings.fromJson({
      'appearance': {'theme_style': 'unknown_style', 'dark_mode': 'invalid'},
      'toolbar': {'pinned_tools': <String>[]},
      'geometry': {
        'portrait': {
          'height_dp': 680,
          'width_fraction': 0.1,
          'bottom_offset_dp': -50,
          'floating_x_fraction': 42,
        },
        'landscape': {
          'height_dp': 10,
          'floating_height_dp': 480,
          'floating_y_fraction': -10,
        },
      },
    });
    expect(clamped.themeStyle, ThemeStyle.craft);
    expect(clamped.darkMode, BoximeThemeMode.system);
    expect(clamped.toolbar.pinnedTools, isNotEmpty);
    expect(clamped.geometry.portrait.heightDp, 680);
    expect(clamped.geometry.portrait.widthFraction, OrientationGeometry.minWidthFraction);
    expect(clamped.geometry.portrait.bottomOffsetDp, 0.0);
    expect(clamped.geometry.portrait.floatingXFraction, 1.0);
    expect(clamped.geometry.landscape.heightDp, OrientationGeometry.minHeightDp);
    expect(clamped.geometry.landscape.floatingHeightDp, 480);
    expect(clamped.geometry.landscape.floatingYFraction, 0.0);
  });

  test('two independent isolates hot-sync settings bidirectionally via shared store', () async {
    final hub = SharedMemorySettingsHub();
    final appStore = BoximeSettingsStore(transport: hub.connect('app'));
    final imeStore = BoximeSettingsStore(transport: hub.connect('ime'));
    await appStore.initialize();
    await imeStore.initialize();

    final appHost = _RecordingEditorHost();
    final imeHost = _RecordingEditorHost();
    final appController = KeyboardController(MockBoximeBridge(), appHost, settingsStore: appStore);
    final imeController = KeyboardController(MockBoximeBridge(), imeHost, settingsStore: imeStore);
    addTearDown(() {
      appController.dispose();
      imeController.dispose();
      appStore.dispose();
      imeStore.dispose();
    });

    // App settings isolate changes theme, dark mode, bottom row, chinese slot, and toolbar.
    appController.setThemeStyle(ThemeStyle.classicCrisp);
    appController.setThemeMode(BoximeThemeMode.dark);
    appController.customize(const LayoutPreferences(schemaSwitchOnRight: true, showDot: false));
    appController.selectChineseSlot(KeyboardKind.qwerty);
    appController.setPinnedTools([BoximeToolId.theme, BoximeToolId.resize]);

    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(imeController.style, ThemeStyle.classicCrisp);
    expect(imeController.dark, isTrue);
    expect(imeController.preferences.schemaSwitchOnRight, isTrue);
    expect(imeController.preferences.showDot, isFalse);
    expect(imeController.chineseSlot, KeyboardKind.qwerty);
    expect(imeController.kind, KeyboardKind.qwerty);
    expect(imeController.settings.toolbar.pinnedTools, [BoximeToolId.theme, BoximeToolId.resize]);
    expect(imeHost.windowSyncCalls, greaterThan(0));

    // IME isolate resizes portrait geometry -> app isolate receives the exact change immediately.
    imeController.updateActiveGeometry(
      (g) => g.copyWith(heightDp: 396, bottomOffsetDp: 18, isLandscape: false),
      persistImmediately: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(appController.settings.geometry.portrait.heightDp, 396);
    expect(appController.settings.geometry.portrait.bottomOffsetDp, 18);
  });

  test('keyboard slots and navigation stack pop accurately without losing language slot', () {
    final host = _RecordingEditorHost();
    final c = KeyboardController(MockBoximeBridge(), host);
    addTearDown(c.dispose);

    // Default Chinese T9 -> Number -> Symbol -> pop -> Number -> pop -> T9.
    expect(c.kind, KeyboardKind.t9);
    expect(c.chineseSlot, KeyboardKind.t9);
    expect(c.english, isFalse);

    c.switchLayout(KeyboardKind.number);
    c.switchLayout(KeyboardKind.symbol);
    expect(c.navStack, [KeyboardKind.t9, KeyboardKind.number]);

    c.popLayout();
    expect(c.kind, KeyboardKind.number);
    expect(c.navStack, [KeyboardKind.t9]);

    c.popLayout();
    expect(c.kind, KeyboardKind.t9);
    expect(c.navStack, isEmpty);

    // Switch to fixed English slot -> open tool drawer -> close -> English slot is intact.
    c.dispatch(const KeyAction('schema_switch'));
    expect(c.english, isTrue);
    expect(c.kind, KeyboardKind.qwerty);
    expect(c.chineseSlot, KeyboardKind.t9);

    c.toggleToolDrawer();
    expect(c.overlay, KeyboardOverlay.toolDrawer);
    expect(c.english, isTrue);
    c.toggleToolDrawer();
    expect(c.overlay, KeyboardOverlay.none);
    expect(c.english, isTrue);
    expect(c.kind, KeyboardKind.qwerty);

    // From English Qwerty -> Symbol -> select unlocked symbol -> returns to English Qwerty.
    c.switchLayout(KeyboardKind.symbol);
    c.selectSymbol('!');
    expect(c.kind, KeyboardKind.qwerty);
    expect(c.english, isTrue);

    // Toggling 中/英 from English returns precisely to Chinese T9 slot.
    c.dispatch(const KeyAction('schema_switch'));
    expect(c.english, isFalse);
    expect(c.kind, KeyboardKind.t9);
  });

  testWidgets('idle toolbar, expanded drawer, and toolbar customization work cleanly without overflow',
      (tester) async {
    final host = _RecordingEditorHost();
    final c = KeyboardController(MockBoximeBridge(), host);
    addTearDown(c.dispose);

    await tester.pumpWidget(_wrapKeyboard(c, width: 360, height: 352));
    await tester.pumpAndSettle();

    // Custom toolbar orders survive the new defaults.
    expect(find.byKey(const Key('toolbar_expand_btn')), findsOneWidget);
    expect(find.byKey(const Key('toolbar_dismiss_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar_item_emoji')), findsOneWidget);
    for (final tool in ['voice', 'clipboard', 'text_edit', 'layout_switch']) {
      expect(find.byKey(ValueKey('toolbar_item_$tool')), findsOneWidget);
    }
    expect(find.byKey(const Key('toolbar_item_undo')), findsNothing);
    expect(find.byKey(const Key('toolbar_item_redo')), findsNothing);

    await tester.tap(find.byKey(const Key('toolbar_dismiss_btn')));
    await tester.pump();
    expect(host.dismissCalls, 1);

    // Open expanded tool drawer -> layout strip & clean tool grid (no junk 符号/数字/收起 items).
    await tester.tap(find.byKey(const Key('toolbar_expand_btn')));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.toolDrawer);
    expect(find.text('九键'), findsOneWidget);
    expect(find.text('26键'), findsOneWidget);
    expect(find.text('手写'), findsOneWidget);
    expect(find.text('英文'), findsOneWidget);
    expect(find.text('表情输入'), findsOneWidget);
    for (final title in ['常用工具', '布局与外观', '输入辅助', '编辑与效率', '高级设置']) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.byKey(const Key('drawer_tool_incognito')), findsOneWidget);
    expect(find.byKey(const Key('drawer_tool_handwriting')), findsOneWidget);
    expect(find.text('符号'), findsNothing);
    expect(find.text('数字'), findsNothing);
    expect(find.text('收起'), findsNothing);
    expect(tester.takeException(), isNull);

    // Tapping 主题 opens the visual ThemePickerView instead of blindly cycling themes.
    await tester.tap(find.text('主题'));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.themePicker);
    expect(find.byKey(const Key('theme_picker_panel')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('theme_pick_warm_night')));
    await tester.pumpAndSettle();
    expect(c.selectedThemeId, 'warm_night');

    // Return to tool drawer -> open toolbar customization -> add OneHanded, reorder, and verify persisted update.
    await tester.tap(find.byTooltip('返回工具箱'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义'));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.toolbarCustomize);
    expect(tester.takeException(), isNull);

    final initialLen = c.settings.toolbar.pinnedTools.length;
    await tester.ensureVisible(find.text('单手'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('单手'));
    await tester.pumpAndSettle();
    expect(c.settings.toolbar.pinnedTools, contains(BoximeToolId.oneHanded));
    expect(c.settings.toolbar.pinnedTools.length, initialLen + 1);

    // Reorder last item to first via controller API (mirrors drag-reorder callback).
    c.reorderPinnedTool(c.settings.toolbar.pinnedTools.length - 1, 0);
    await tester.pumpAndSettle();
    expect(c.settings.toolbar.pinnedTools.first, BoximeToolId.oneHanded);

    // Finish customization -> idle toolbar reflects new leading tool.
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.none);
    expect(find.byKey(const ValueKey('toolbar_item_one_handed')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'in-keyboard resize mode shields keypresses, edits height/width/offset, keeps portrait & landscape separate, and supports one-handed rail',
      (tester) async {
    final host = _RecordingEditorHost();
    final c = KeyboardController(MockBoximeBridge(), host);
    addTearDown(c.dispose);

    await tester.pumpWidget(_wrapKeyboard(c, width: 412, height: 780));
    await tester.pumpAndSettle();

    // Enter resize mode from expanded tool drawer.
    await tester.tap(find.byKey(const Key('toolbar_expand_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('调大小'));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.resizeMode);
    expect(host.lastResizeEditing, isTrue);

    // Bottom handle must sit well above the system gesture strip (reachable inside keyboard bounds).
    final bottomHandleRect = tester.getRect(find.byKey(const Key('resize_bottom_handle')));
    expect(bottomHandleRect.bottom, lessThanOrEqualTo(780 - 34));

    // Tapping a shielded key preview must never trigger text input.
    await tester.tap(find.text('mno'), warnIfMissed: false);
    await tester.pump();
    expect(c.snapshot.rawInput, isEmpty);
    expect(host.commits, isEmpty);

    // Drag top handle far upwards -> portrait height grows freely beyond legacy 460dp cap.
    final beforeH = c.activeGeometry.heightDp;
    await tester.drag(find.byKey(const Key('resize_top_handle')), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(c.activeGeometry.heightDp, greaterThan(beforeH + 140));
    expect(c.activeGeometry.heightDp, greaterThan(480));

    // Drag bottom handle upwards -> bottom offset increases freely.
    await tester.drag(find.byKey(const Key('resize_bottom_handle')), const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(c.activeGeometry.bottomOffsetDp, greaterThan(40));

    // Tap right-align -> enables right one-handed mode.
    await tester.tap(find.text('靠右'));
    await tester.pumpAndSettle();
    expect(c.activeGeometry.horizontalAlign, KeyboardHorizontalAlign.right);
    expect(c.activeGeometry.widthFraction, lessThan(0.95));

    // Exit resize mode -> one-handed rail appears and flips side / restores full width cleanly.
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.none);
    expect(host.lastResizeEditing, isFalse);
    expect(find.byKey(const Key('one_handed_flip_btn')), findsOneWidget);
    expect(find.byKey(const Key('one_handed_expand_btn')), findsOneWidget);

    await tester.tap(find.byKey(const Key('one_handed_flip_btn')));
    await tester.pumpAndSettle();
    expect(c.activeGeometry.horizontalAlign, KeyboardHorizontalAlign.left);

    await tester.tap(find.byKey(const Key('one_handed_expand_btn')));
    await tester.pumpAndSettle();
    expect(c.activeGeometry.widthFraction, 1.0);
    expect(c.activeGeometry.horizontalAlign, KeyboardHorizontalAlign.center);

    // Verify landscape memory is independent of portrait height edit.
    final savedPortraitH = c.settings.geometry.portrait.heightDp;
    c.updateHostMetrics(const HostDisplayMetrics(
      screenWidthDp: 820,
      screenHeightDp: 390,
      isLandscape: true,
      smallestWidthDp: 390,
    ));
    expect(c.activeGeometry.heightDp, OrientationGeometry.landscapeDefaultHeightDp);
    expect(c.settings.geometry.portrait.heightDp, savedPortraitH);
  });

  testWidgets('landscape floating keyboard clamps inside safe bounds and redocks in one tap',
      (tester) async {
    final host = _RecordingEditorHost();
    final c = KeyboardController(
      MockBoximeBridge(),
      host,
      initialMetrics: const HostDisplayMetrics(
        screenWidthDp: 840,
        screenHeightDp: 390,
        isLandscape: true,
        smallestWidthDp: 390,
      ),
    );
    addTearDown(c.dispose);

    // Landscape automatically starts in floating mode.
    expect(c.isFloating, isTrue);

    await tester.pumpWidget(_wrapKeyboard(c, width: 420, height: 220));
    await tester.pumpAndSettle();
    // Floating footer contains ONLY a slim drag handle (no dock/resize side buttons).
    expect(find.byKey(const Key('floating_top_drag_handle')), findsNothing);
    expect(find.byKey(const Key('floating_redock_btn')), findsNothing);
    expect(find.byKey(const Key('floating_resize_btn')), findsNothing);
    expect(BoximeKeyboardView.floatingFooterHeight, lessThanOrEqualTo(20.0));
    final dragHandle = find.byKey(const Key('floating_drag_handle'));
    expect(dragHandle, findsOneWidget);
    expect(
      find.descendant(of: dragHandle, matching: find.byType(Container)),
      findsNothing,
    );
    expect(tester.takeException(), isNull);

    // Verify compact default floating height leaves generous vertical travel on a 400dp landscape screen.
    final g = c.activeGeometry;
    final rect = g.resolveFloatingRect(
      containerWidth: 869,
      containerHeight: 400,
      isLandscape: true,
      topInset: 24,
      bottomInset: 16,
    );
    final verticalTravel = (400 - 24 - 16 - 2 * OrientationGeometry.floatingEdgeMarginDp) - rect.height;
    expect(verticalTravel, greaterThan(120));
    // Floating keyboard can glide edge-to-edge across the entire screen with zero inset walls.
    final clampedTopLeft = g.clampDraggedFloating(
      current: rect,
      dx: -5000,
      dy: -5000,
      containerWidth: 840,
      containerHeight: 390,
      topInset: 24,
      bottomInset: 16,
    );
    expect(clampedTopLeft.rect.left, 0.0);
    expect(clampedTopLeft.rect.top, 0.0);
    expect(clampedTopLeft.xFraction, 0.0);
    expect(clampedTopLeft.yFraction, 0.0);

    final clampedBottomRight = g.clampDraggedFloating(
      current: rect,
      dx: 5000,
      dy: 5000,
      containerWidth: 840,
      containerHeight: 390,
      topInset: 24,
      bottomInset: 16,
    );
    expect(clampedBottomRight.rect.right, closeTo(840.0, 0.01));
    expect(clampedBottomRight.rect.bottom, closeTo(390.0, 0.01));
    expect(clampedBottomRight.xFraction, 1.0);
    expect(clampedBottomRight.yFraction, 1.0);

    // Redocking via the floating tool exits floating immediately even with auto-landscape enabled.
    c.executeTool(BoximeToolId.floating);
    await tester.pumpAndSettle();
    expect(c.isFloating, isFalse);
    expect(host.lastSessionDockOverride, isTrue);

    // Rotating to portrait and back to landscape re-enables auto-landscape floating.
    c.updateHostMetrics(const HostDisplayMetrics(
      screenWidthDp: 390,
      screenHeightDp: 840,
      isLandscape: false,
      smallestWidthDp: 390,
    ));
    expect(c.isFloating, isFalse);

    c.updateHostMetrics(const HostDisplayMetrics(
      screenWidthDp: 840,
      screenHeightDp: 390,
      isLandscape: true,
      smallestWidthDp: 390,
    ));
    expect(c.isFloating, isTrue);
  });

  testWidgets('extreme compact dimensions render every Phase 1 surface with zero overflow',
      (tester) async {
    final host = _RecordingEditorHost();
    final c = KeyboardController(MockBoximeBridge(), host);
    addTearDown(c.dispose);

    // Extreme narrow portrait one-handed (45% of 360dp) at compact height 240dp.
    c.updateActiveGeometry(
      (g) => g.copyWith(
        heightDp: 240,
        widthFraction: OrientationGeometry.minWidthFraction,
        horizontalAlign: KeyboardHorizontalAlign.right,
        isLandscape: false,
      ),
      persistImmediately: true,
    );
    await tester.pumpWidget(_wrapKeyboard(c, width: 360, height: 240));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Expanded tool drawer, toolbar customizer, and resize overlay at minimum landscape height (220dp).
    c.updateHostMetrics(const HostDisplayMetrics(
      screenWidthDp: 640,
      screenHeightDp: 320,
      isLandscape: true,
      smallestWidthDp: 320,
    ));
    c.redockFloating();
    await tester.pumpWidget(_wrapKeyboard(c, width: 320, height: 220));
    for (final overlay in [
      KeyboardOverlay.none,
      KeyboardOverlay.toolDrawer,
      KeyboardOverlay.toolbarCustomize,
      KeyboardOverlay.resizeMode,
    ]) {
      c.setOverlay(overlay);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'overflow on $overlay at 320x220');
    }

    // Floating resize stage at compact 320x240 floating bounds.
    c.toggleFloating();
    c.setOverlay(KeyboardOverlay.resizeMode);
    await tester.pumpWidget(_wrapKeyboard(c, width: 640, height: 320));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'nav bar has blank center cursor track, defaults to switch-IME + phrases, supports custom sides, and pastes/pins clipboard entries',
      (tester) async {
    final clipHub = SharedMemoryClipboardHub();
    clipHub.addSample('第一条剪贴内容');
    clipHub.addSample('常用地址文本');
    final imeClipStore = BoximeClipboardStore(transport: clipHub.connect('ime'));
    final appClipStore = BoximeClipboardStore(transport: clipHub.connect('app'));
    await imeClipStore.initialize();
    await appClipStore.initialize();

    final host = _RecordingEditorHost();
    final c = KeyboardController(
      MockBoximeBridge(),
      host,
      clipboardStore: imeClipStore,
    );
    addTearDown(() {
      c.dispose();
      imeClipStore.dispose();
      appClipStore.dispose();
    });

    await tester.pumpWidget(_wrapKeyboard(c, width: 412, height: 352));
    await tester.pumpAndSettle();

    // Center cursor track must be completely blank (no fake white gesture bar Container).
    final trackFinder = find.byKey(const Key('nav_cursor_track'));
    expect(trackFinder, findsOneWidget);
    expect(
      find.descendant(of: trackFinder, matching: find.byType(Container)),
      findsNothing,
    );

    // Horizontal drag on blank center track scrubs cursor cleanly.
    await tester.drag(trackFinder, const Offset(60, 0));
    await tester.pump();
    expect(host.cursorDelta, greaterThan(0));

    // Left button defaults to switching system IMEs.
    await tester.tap(find.byKey(const Key('nav_left_action_btn')));
    await tester.pump();
    expect(host.switchImeCalls, 1);

    expect(c.settings.navBar.rightAction, NavBarAction.phrases);
    c.settingsStore.update((s) => s.copyWith(
      navBar: s.navBar.copyWith(rightAction: NavBarAction.clipboard),
    ));
    await tester.pumpAndSettle();

    // The saved clipboard binding still opens the live clipboard panel.
    await tester.tap(find.byKey(const Key('nav_right_action_btn')));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.clipboardPanel);
    expect(find.text('常用地址文本'), findsOneWidget);

    // Pin top entry -> syncs to app clipboard store; clear unpinned keeps pinned entry.
    await tester.tap(find.byTooltip('置顶收藏').first);
    await tester.pumpAndSettle();
    expect(appClipStore.items.first.pinned, isTrue);

    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(c.clipboardItems.length, 1);
    expect(c.clipboardItems.first.text, '常用地址文本');

    // Tap entry -> commits text immediately and returns to keyboard.
    await tester.tap(find.text('常用地址文本'));
    await tester.pumpAndSettle();
    expect(host.commits, ['常用地址文本']);
    expect(c.overlay, KeyboardOverlay.none);

    // Customizing nav bar sides updates actions immediately.
    c.settingsStore.update(
      (s) => s.copyWith(
        navBar: const NavBarSettings(
          leftAction: NavBarAction.symbol,
          rightAction: NavBarAction.dismiss,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('nav_left_action_btn')));
    await tester.pumpAndSettle();
    expect(c.kind, KeyboardKind.symbol);

    await tester.tap(find.byKey(const Key('nav_right_action_btn')));
    await tester.pump();
    expect(host.dismissCalls, 1);
  });

  testWidgets('BoximeApp opens directly to Material 3 settings home and subpages hot-sync to IME',
      (tester) async {
    final settingsHub = SharedMemorySettingsHub();
    final clipHub = SharedMemoryClipboardHub();
    clipHub.addSample('同步剪贴板样例');

    final appStore = BoximeSettingsStore(transport: settingsHub.connect('app'));
    final imeStore = BoximeSettingsStore(transport: settingsHub.connect('ime'));
    final appClip = BoximeClipboardStore(transport: clipHub.connect('app'));
    await appStore.initialize();
    await imeStore.initialize();
    await appClip.initialize();

    final imeHost = _RecordingEditorHost();
    final imeController = KeyboardController(
      MockBoximeBridge(),
      imeHost,
      settingsStore: imeStore,
    );
    addTearDown(() {
      imeController.dispose();
      appStore.dispose();
      imeStore.dispose();
      appClip.dispose();
    });

    await tester.pumpWidget(
      BoximeApp(
        bridge: MockBoximeBridge(),
        settingsStore: appStore,
        clipboardStore: appClip,
      ),
    );
    await tester.pumpAndSettle();

    // Home screen is clean grouped settings, NOT a giant keyboard simulator.
    expect(find.text('纸箱输入法'), findsOneWidget);
    expect(find.byType(BoximeKeyboardView), findsNothing);

    // Open Appearance subpage -> switch to Classic Crisp -> hot-syncs to IME immediately.
    await tester.tap(find.byKey(const Key('settings_tile_appearance')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('经典利落'));
    await tester.pumpAndSettle();
    expect(imeController.style, ThemeStyle.classicCrisp);

    // Return home -> open Toolbar & Nav subpage -> add tool right inside subpage.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_tile_toolbar')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('单手模式'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('单手模式'));
    await tester.pumpAndSettle();
    expect(imeController.settings.toolbar.pinnedTools, contains(BoximeToolId.oneHanded));

    // Return home -> open Clipboard subpage -> entry is visible and manageable.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('settings_tile_clipboard')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byKey(const Key('settings_tile_clipboard')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_tile_clipboard')));
    await tester.pumpAndSettle();
    expect(find.text('同步剪贴板样例'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('quick paste follows the latest copy, expires and yields to compositions and SMS',
      (tester) async {
    final hub = SharedMemoryClipboardHub();
    final clips = BoximeClipboardStore(transport: hub.connect('ime'));
    final host = _RecordingEditorHost();
    final c = KeyboardController(MockBoximeBridge(), host, clipboardStore: clips);
    addTearDown(() {
      c.dispose();
      clips.dispose();
    });
    await tester.pumpWidget(_wrapKeyboard(c, width: 320, height: 350));
    hub.addSample('置顶', pinned: true);
    hub.addSample('第一行\n第二行');
    await tester.pumpAndSettle();
    final chip = find.byKey(const Key('quick_paste_chip'));
    expect(clips.items.first.text, '置顶');
    expect(find.text('第一行 ⏎ 第二行'), findsOneWidget);
    c.input({'kind': 't9_digit', 'digit': 6});
    await tester.pumpAndSettle();
    expect(chip, findsNothing);
    c.input({'kind': 'clear'});
    c.setSnapshotForTest(const EngineSnapshot(
      candidates: [Candidate(id: 9, text: '联想')],
    ));
    c.smsCodeStore.publishLocal('032914');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('sms_code_chip')), findsOneWidget);
    expect(chip, findsNothing);
    c.dismissActiveSmsCode();
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(host.commits, ['第一行\n第二行']);
    expect(chip, findsNothing);
    c.onInputViewStarted(password: false);
    await tester.pumpAndSettle();
    expect(chip, findsNothing);
    hub.addSample('第一行\n第二行');
    await tester.pumpAndSettle();
    expect(chip, findsOneWidget);
    c.onInputViewStarted(password: true);
    await tester.pumpAndSettle();
    expect(chip, findsNothing);
    c.onInputViewStarted(password: false);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('quick_paste_dismiss_btn')));
    await clips.refreshQuickPaste();
    await tester.pumpAndSettle();
    expect(chip, findsNothing);
    hub.addSample('已过期', copiedAtMs: DateTime.now().millisecondsSinceEpoch - 121000);
    await tester.pumpAndSettle();
    expect(chip, findsNothing);
    hub.addSample('过期测试');
    await tester.pumpAndSettle();
    expect(chip, findsOneWidget);
    await tester.pump(const Duration(minutes: 3));
    await tester.pumpAndSettle();
    expect(chip, findsNothing);
    expect(host.commits.length, 1);
  });

  testWidgets('Android clipboard editor receives only the id and the resolved custom palette',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <Object?>[];
    messenger.setMockMethodCallHandler(ImeHostChannel.channel, (call) async {
      if (call.method == 'editClipboardItem') calls.add(call.arguments);
      return null;
    });
    final c = KeyboardController(MockBoximeBridge(), ImeHostChannel());
    addTearDown(() {
      c.dispose();
      messenger.setMockMethodCallHandler(ImeHostChannel.channel, null);
    });
    final custom = CustomThemeSpec.fromPalette(id: 'mine', name: '测试', palette: c.palette)
        .copyWith(accent: 0xff10785b, keyOpacity: 0.75, cornerRadiusDp: 9.5);
    c.settingsStore.update((s) => s.copyWith(customThemes: [custom], selectedThemeId: custom.id));
    await c.clipboardStore.copyText('只在独立窗口读取');
    await c.clipboardStore.refresh();
    c.toggleClipboardPanel();
    await tester.pumpWidget(_wrapKeyboard(c));
    await tester.pumpAndSettle();
    final id = c.clipboardItems.single.id;
    await tester.tap(find.byKey(ValueKey('clipboard_edit_$id')));
    await tester.pump();
    expect(calls.single, {'id': id, 'palette': custom.toPalette().toJson()});
    expect(find.byType(TextField), findsNothing);
    await tester.pump(const Duration(minutes: 3));
  });

  testWidgets('editing history preserves pins, syncs peers, and does not paste into the host',
      (tester) async {
    final hub = SharedMemoryClipboardHub();
    final clips = BoximeClipboardStore(transport: hub.connect('ime'));
    final peer = BoximeClipboardStore(transport: hub.connect('app'));
    final host = _RecordingEditorHost();
    final c = KeyboardController(MockBoximeBridge(), host, clipboardStore: clips);
    addTearDown(() {
      c.dispose();
      clips.dispose();
      peer.dispose();
    });
    hub.addSample('旧内容', pinned: true);
    hub.addSample('当前内容');
    c.appearance(ThemeStyle.craft, true);
    c.toggleClipboardPanel();
    await tester.pumpWidget(_wrapKeyboard(c));
    await tester.pumpAndSettle();
    final original = clips.items.first;
    await tester.tap(find.byKey(ValueKey('clipboard_edit_${original.id}')));
    await tester.pumpAndSettle();
    final field = find.byKey(const Key('clipboard_editor'));
    expect(tester.widget<Dialog>(find.byType(Dialog)).backgroundColor, c.palette.keyboardBg);
    final input = tester.widget<TextField>(find.descendant(of: field, matching: find.byType(TextField)));
    expect(input.decoration!.fillColor, c.palette.keyBg);
    expect(input.decoration!.focusedBorder!.borderSide.color, c.palette.accent);
    expect(input.enableIMEPersonalizedLearning, isFalse);
    await tester.enterText(field, '   ');
    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(find.text('内容不能为空'), findsOneWidget);
    await tester.enterText(field, '更新\n内容');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(peer.items.first.id, original.id);
    expect(peer.items.first.pinned, isTrue);
    expect(peer.items.first.text, '更新\n内容');
    expect(clips.quickPaste?.text, '当前内容');
    expect(host.commits, isEmpty);
    expect(await peer.editItem(original, '覆盖'), isFalse);
    expect(await peer.editItem(peer.items.last, '更新\n内容'), isTrue);
    await tester.pumpAndSettle();
    expect(clips.items.length, 1);
    expect(clips.items.single.pinned, isTrue);
    expect(clips.quickPaste?.text, '更新\n内容');
    await clips.deleteItem(clips.items.single.id);
    await tester.pumpAndSettle();
    expect(clips.quickPaste, isNull);
    expect(host.commits, isEmpty);
  });

  testWidgets('ephemeral SMS OTP commits cleanly, disappears, and never enters clipboard history',
      (tester) async {
    final clipHub = SharedMemoryClipboardHub();
    final clipStore = BoximeClipboardStore(transport: clipHub.connect('ime'));
    final smsStore = BoximeSmsCodeStore(bindPlatform: false);
    await clipStore.initialize();

    final host = _RecordingEditorHost();
    final c = KeyboardController(
      MockBoximeBridge(),
      host,
      clipboardStore: clipStore,
      smsCodeStore: smsStore,
    );
    addTearDown(() {
      c.dispose();
      clipStore.dispose();
      smsStore.dispose();
    });

    // Enable SMS OTP feature and emit an ephemeral code.
    c.settingsStore.update((s) => s.copyWith(smsCode: const SmsCodeSettings(enabled: true)));
    smsStore.publishLocal('849203', source: '银行验证');

    await tester.pumpWidget(_wrapKeyboard(c, width: 412, height: 352));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sms_code_chip')), findsOneWidget);
    expect(find.textContaining('849203'), findsOneWidget);

    await tester.tap(find.byKey(const Key('sms_code_chip')));
    await tester.pumpAndSettle();

    expect(host.smsCommits, ['849203']);
    expect(find.byKey(const Key('sms_code_chip')), findsNothing);
    expect(clipStore.items.any((e) => e.text.contains('849203')), isFalse);
  });

  testWidgets('phrase panel switches from clipboard tab and commits quick phrases cleanly',
      (tester) async {
    final clipHub = SharedMemoryClipboardHub();
    final phraseHub = SharedMemoryPhraseHub();
    final clipStore = BoximeClipboardStore(transport: clipHub.connect('ime'));
    final phraseStore = BoximePhraseStore(transport: phraseHub.connect('ime'));
    await clipStore.initialize();
    await phraseStore.initialize();

    final host = _RecordingEditorHost();
    final c = KeyboardController(
      MockBoximeBridge(),
      host,
      clipboardStore: clipStore,
      phraseStore: phraseStore,
    );
    addTearDown(() {
      c.dispose();
      clipStore.dispose();
      phraseStore.dispose();
    });

    await tester.pumpWidget(_wrapKeyboard(c, width: 412, height: 352));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('nav_right_action_btn')));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.phrasePanel);
    await tester.tap(find.text('剪贴板'));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.clipboardPanel);

    await tester.tap(find.text('常用语'));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.phrasePanel);
    expect(find.text('好的，收到！'), findsOneWidget);

    await tester.tap(find.text('好的，收到！'));
    await tester.pumpAndSettle();
    expect(host.commits, ['好的，收到！']);
    expect(c.overlay, KeyboardOverlay.none);
  });

  testWidgets('GUI theme editor and all Phase 3 settings subpages work and hot-sync to IME',
      (tester) async {
    final settingsHub = SharedMemorySettingsHub();
    final clipHub = SharedMemoryClipboardHub();
    final phraseHub = SharedMemoryPhraseHub();
    final appStore = BoximeSettingsStore(transport: settingsHub.connect('app'));
    final imeStore = BoximeSettingsStore(transport: settingsHub.connect('ime'));
    final appClip = BoximeClipboardStore(transport: clipHub.connect('app'));
    final appPhrase = BoximePhraseStore(transport: phraseHub.connect('app'));
    final smsStore = BoximeSmsCodeStore(bindPlatform: false);
    await appStore.initialize();
    await imeStore.initialize();
    await appClip.initialize();
    await appPhrase.initialize();

    final imeHost = _RecordingEditorHost();
    final imeController = KeyboardController(
      MockBoximeBridge(),
      imeHost,
      settingsStore: imeStore,
    );
    addTearDown(() {
      imeController.dispose();
      appStore.dispose();
      imeStore.dispose();
      appClip.dispose();
      appPhrase.dispose();
      smsStore.dispose();
    });

    await tester.pumpWidget(
      BoximeApp(
        bridge: MockBoximeBridge(),
        settingsStore: appStore,
        clipboardStore: appClip,
        phraseStore: appPhrase,
        smsCodeStore: smsStore,
      ),
    );
    await tester.pumpAndSettle();

    // Create a custom theme via the GUI Theme Editor with pinned live preview and verify live IME sync.
    await tester.tap(find.byKey(const Key('settings_tile_appearance')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('create_custom_theme_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('theme_editor_live_preview')), findsOneWidget);
    await tester.tap(find.text('九键'));
    await tester.pumpAndSettle();
    expect(find.text('分词'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('theme_name_input')), '夜空极客');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(imeController.settings.customThemes.any((t) => t.name == '夜空极客'), isTrue);
    expect(imeController.settings.selectedThemeId, imeController.settings.customThemes.last.id);

    // Return home and visit Key Mapping, Feedback/Gesture, Input/Engine, SMS OTP, and Backup pages.
    await tester.pageBack();
    await tester.pumpAndSettle();

    for (final tileKey in const [
      Key('settings_tile_key_mapping'),
      Key('settings_tile_engine'),
      Key('settings_tile_feedback'),
      Key('settings_tile_privacy'),
      Key('settings_tile_sms_code'),
      Key('settings_tile_schemes'),
      Key('settings_tile_backup'),
    ]) {
      await tester.scrollUntilVisible(
        find.byKey(tileKey),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(tileKey));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'Failed opening $tileKey');
      await tester.pageBack();
      await tester.pumpAndSettle();
    }

    // Verify SettingsBackupCodec full round-trip including custom themes + validation guard.
    final exported = SettingsBackupCodec.exportJson(appStore.settings);
    final restored = SettingsBackupCodec.parseAndValidate(exported);
    expect(restored.error, isNull);
    expect(restored.settings, isNotNull);
    expect(restored.settings!.customThemes.length, 1);
    expect(restored.settings!.customThemes.first.name, '夜空极客');
    expect(restored.settings!.selectedThemeId, appStore.settings.selectedThemeId);
    final invalid = SettingsBackupCodec.parseAndValidate('{"not_boxime": true}');
    expect(invalid.settings, isNull);
    expect(invalid.error, isNotNull);
  });

  testWidgets(
      'docked lift renders opaque chin, resize cancel restores geometry, candidate long-press demotes, and text edit panel dispatches commands',
      (tester) async {
    final hub = SharedMemorySettingsHub();
    final store = BoximeSettingsStore(transport: hub.connect('ime'));
    final clipHub = SharedMemoryClipboardHub();
    final clipStore = BoximeClipboardStore(transport: clipHub.connect('ime'));
    await store.initialize();
    await clipStore.initialize();
    clipHub.addSample('需要删除的历史');
    await clipStore.refresh();

    final host = _RecordingEditorHost();
    final c = KeyboardController(
      MockBoximeBridge(),
      host,
      settingsStore: store,
      clipboardStore: clipStore,
      initialMetrics: const HostDisplayMetrics(
        screenWidthDp: 412,
        screenHeightDp: 869,
        isLandscape: false,
      ),
    );
    addTearDown(() {
      c.dispose();
      store.dispose();
      clipStore.dispose();
    });

    // 1. Lift docked keyboard by 80dp: opaque surface covers lifted height AND
    // NavShortcutBar lifts upward together with the keyboard (not stuck at bottom!).
    c.updateActiveGeometry(
      (g) => g.copyWith(heightDp: 352, bottomOffsetDp: 80, isLandscape: false),
      persistImmediately: true,
    );
    await tester.pumpWidget(_wrapKeyboard(c, width: 412, height: 432));
    await tester.pumpAndSettle();
    final surfaceRect = tester.getRect(find.byKey(const Key('docked_keyboard_surface')));
    expect(surfaceRect.height, closeTo(432 - 28, 1.0));
    final navLeftRect = tester.getRect(find.byKey(const Key('nav_left_action_btn')));
    expect(surfaceRect.bottom - navLeftRect.bottom, greaterThanOrEqualTo(78.0));

    // 2. Enter resize mode, modify height, tap Cancel -> restores exact backup geometry.
    c.enterResizeMode();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 412, height: 869, child: BoximeKeyboardView(c)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('resize_docked_chin_preview')), findsOneWidget);
    c.updateActiveGeometry((g) => g.copyWith(heightDp: 480, isLandscape: false));
    await tester.pumpAndSettle();
    expect(c.activeGeometry.heightDp, 480);

    await tester.tap(find.byKey(const Key('resize_cancel_btn')));
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.none);
    expect(c.activeGeometry.heightDp, 352);
    expect(c.activeGeometry.bottomOffsetDp, 80);

    // 3. Long-press candidate #0 ("你") -> tap "降权" -> drops immediately on Frame 0.
    await tester.pumpWidget(_wrapKeyboard(c, width: 412, height: 432));
    c.input({'kind': 't9_digit', 'digit': 6});
    c.input({'kind': 't9_digit', 'digit': 4});
    await tester.pumpAndSettle();
    final firstBefore = c.snapshot.candidates.first.text;
    await tester.longPress(find.text(firstBefore).first);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('candidate_action_bar')), findsOneWidget);
    await tester.tap(find.byKey(const Key('candidate_demote_btn')));
    await tester.pumpAndSettle();
    expect(c.snapshot.candidates.first.text, isNot(equals(firstBefore)));
    c.input({'kind': 'clear'});
    await tester.pumpAndSettle();

    // 4. Open Text Edit panel, toggle selection mode, and verify editor commands dispatch.
    c.executeTool(BoximeToolId.textEdit);
    await tester.pumpAndSettle();
    expect(c.overlay, KeyboardOverlay.textEditPanel);
    await tester.tap(find.byKey(const Key('text_edit_select_all')));
    await tester.tap(find.byKey(const Key('text_edit_select_toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('text_edit_right')));
    await tester.tap(find.byKey(const Key('text_edit_copy')));
    await tester.pumpAndSettle();
    expect(host.textEditCommands, ['selectAll', 'right:select', 'copy']);
    expect(c.textEditSelecting, isFalse);

    // 5. Open Clipboard panel and delete an item via the separated delete button without pasting.
    c.toggleClipboardPanel();
    await tester.pumpAndSettle();
    expect(find.text('需要删除的历史'), findsOneWidget);
    final itemId = c.clipboardItems.first.id;
    await tester.tap(find.byKey(ValueKey('clipboard_delete_$itemId')));
    await tester.pumpAndSettle();
    expect(c.clipboardItems, isEmpty);
    expect(host.commits, isEmpty);
  });

  testWidgets(
      'T9 spacebar gestures (icon, swipe-up 0, long-press voice), backspace swipe-up clear-all vs preedit-only clear, handwriting tone-pinyin & full-screen, and voice overlay',
      (tester) async {
    final hub = SharedMemorySettingsHub();
    final store = BoximeSettingsStore(transport: hub.connect('ime'));
    await store.initialize();

    final hwService = BoximeHandwritingService(
      bindPlatform: false,
      initialStatus: const HandwritingModelStatus(ready: true, diskBytes: 20 * 1024 * 1024),
      mockRecognizer: (strokes, w, h, pre) async => const [
        HandwritingCandidate(text: '饕', pinyin: 'tāo'),
        HandwritingCandidate(text: '餮', pinyin: 'tiè'),
      ],
    );
    final voiceService = BoximeVoiceService(
      bindPlatform: false,
      initialStatus: const VoiceModelStatus(
        permissionGranted: true,
        modelReady: true,
        provider: 'sherpa-onnx',
      ),
    );
    final host = _RecordingEditorHost();
    final c = KeyboardController(
      MockBoximeBridge(),
      host,
      settingsStore: store,
      handwritingService: hwService,
      voiceService: voiceService,
    );
    addTearDown(() {
      c.dispose();
      store.dispose();
      hwService.dispose();
      voiceService.dispose();
    });

    await tester.pumpWidget(_wrapKeyboard(c, width: 412, height: 420));
    await tester.pumpAndSettle();

    // 1. Spacebar shows symbol icon, never Chinese text "空格".
    expect(find.text('空格'), findsNothing);
    final spaceFinder = find.byIcon(Icons.space_bar_rounded);
    expect(spaceFinder, findsOneWidget);

    // 2. T9 Spacebar swipe-up inputs '0'.
    final spaceCenter = tester.getCenter(spaceFinder);
    final g0 = await tester.startGesture(spaceCenter);
    await tester.pump(const Duration(milliseconds: 25));
    await g0.moveBy(const Offset(0, -96));
    await tester.pump(const Duration(milliseconds: 25));
    await g0.up();
    await tester.pumpAndSettle();
    expect(host.commits, contains('0'));

    // 3. Dedicated T9 "清空" key clears preedit only, NEVER calling clearAllText().
    c.input({'kind': 't9_digit', 'digit': 6});
    c.input({'kind': 't9_digit', 'digit': 4});
    await tester.pumpAndSettle();
    expect(c.snapshot.rawInput, '64');
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(c.snapshot.rawInput, isEmpty);
    expect(host.clearAllCalls, 0);

    // 4. Backspace swipe-up clears the entire host input field (clearAllText()).
    final bsCenter = tester.getCenter(find.byIcon(Icons.backspace_outlined));
    final gBs = await tester.startGesture(bsCenter);
    await tester.pump(const Duration(milliseconds: 25));
    await gBs.moveBy(const Offset(0, -96));
    await tester.pump(const Duration(milliseconds: 25));
    await gBs.up();
    await tester.pumpAndSettle();
    expect(host.clearAllCalls, 1);

    // 5. T9 Spacebar stationary long-press opens VoiceOverlayView.
    final gVoice = await tester.startGesture(spaceCenter);
    await tester.pump(Duration(milliseconds: store.settings.gesture.longPressDelayMs + 80));
    await gVoice.up();
    await tester.pump(const Duration(milliseconds: 60));
    expect(c.overlay, KeyboardOverlay.voiceOverlay);
    expect(find.byKey(const Key('voice_overlay_panel')), findsOneWidget);

    voiceService.debugEmitPartial('测试语音上屏');
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.text('测试语音上屏'), findsOneWidget);
    await tester.tap(find.byKey(const Key('voice_done_btn')));
    await tester.pump(const Duration(milliseconds: 60));
    expect(host.commits, contains('测试语音上屏'));
    expect(c.overlay, KeyboardOverlay.none);

    // 6. Switch to Handwriting Chinese slot, draw stroke, verify tone-marked pinyin above candidates.
    c.selectChineseSlot(KeyboardKind.handwriting);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('handwriting_ink_canvas')), findsOneWidget);

    final canvasCenter = tester.getCenter(find.byKey(const Key('handwriting_ink_canvas')));
    final stroke = await tester.startGesture(canvasCenter - const Offset(20, 20));
    await stroke.moveBy(const Offset(40, 35));
    await stroke.up();
    await tester.pump(Duration(milliseconds: store.settings.handwriting.recognitionDelayMs + 80));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('handwriting_candidate_row')), findsOneWidget);
    expect(find.text('tāo'), findsOneWidget);
    expect(find.text('饕'), findsOneWidget);
    expect(find.text('tiè'), findsOneWidget);
    expect(find.text('餮'), findsOneWidget);

    // Tap handwritten candidate commits character and auto-clears candidates.
    await tester.tap(find.byKey(const Key('hw_cand_0')));
    await tester.pumpAndSettle();
    expect(host.commits, contains('饕'));
    expect(c.handwritingCandidates, isEmpty);

    // Toggle full-screen handwriting syncs handwritingFullScreen=true to native host.
    await tester.tap(find.byKey(const Key('hw_toggle_fullscreen_btn')));
    await tester.pumpAndSettle();
    expect(c.handwritingFullScreen, isTrue);
    expect(host.lastHandwritingFullScreen, isTrue);

    // Toggle back to half-screen.
    await tester.tap(find.byKey(const Key('hw_toggle_fullscreen_btn')));
    await tester.pumpAndSettle();
    expect(c.handwritingFullScreen, isFalse);
    expect(host.lastHandwritingFullScreen, isFalse);

    // Symbol panel returns back to Handwriting Chinese slot cleanly.
    c.switchLayout(KeyboardKind.symbol);
    await tester.pumpAndSettle();
    c.popLayout();
    await tester.pumpAndSettle();
    expect(c.kind, KeyboardKind.handwriting);
  });

  testWidgets('Handwriting and Voice settings pages open from M3 home and persist changes',
      (tester) async {
    final hub = SharedMemorySettingsHub();
    final appStore = BoximeSettingsStore(transport: hub.connect('app'));
    final imeStore = BoximeSettingsStore(transport: hub.connect('ime'));
    final clipHub = SharedMemoryClipboardHub();
    final clipStore = BoximeClipboardStore(transport: clipHub.connect('app'));
    final phraseHub = SharedMemoryPhraseHub();
    final phraseStore = BoximePhraseStore(transport: phraseHub.connect('app'));
    final smsStore = BoximeSmsCodeStore(bindPlatform: false);
    await appStore.initialize();
    await imeStore.initialize();
    await clipStore.initialize();
    await phraseStore.initialize();
    addTearDown(() {
      appStore.dispose();
      imeStore.dispose();
      clipStore.dispose();
      phraseStore.dispose();
      smsStore.dispose();
    });

    await tester.pumpWidget(
      BoximeApp(
        bridge: MockBoximeBridge(),
        settingsStore: appStore,
        clipboardStore: clipStore,
        phraseStore: phraseStore,
        smsCodeStore: smsStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const Key('settings_tile_handwriting')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byKey(const Key('settings_tile_handwriting')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_tile_handwriting')));
    await tester.pumpAndSettle();
    expect(find.text('手写输入设置'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('默认全屏手写'),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(find.text('默认全屏手写'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('默认全屏手写'));
    await tester.pumpAndSettle();
    expect(imeStore.settings.handwriting.fullScreenDefault, isTrue);

    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const Key('settings_tile_voice')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byKey(const Key('settings_tile_voice')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_tile_voice')));
    await tester.pumpAndSettle();
    expect(find.text('离线语音输入设置'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('声波曲线'),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(find.text('声波曲线'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('声波曲线'));
    await tester.pumpAndSettle();
    expect(imeStore.settings.voice.visualStyle, VoiceVisualStyle.waveform);
  });

  testWidgets(
      'leaving full-screen handwriting for T9, Qwerty, Symbol, or Number ALWAYS shrinks native window back to docked height',
      (tester) async {
    final hub = SharedMemorySettingsHub();
    final store = BoximeSettingsStore(transport: hub.connect('ime'));
    await store.initialize();
    final hwService = BoximeHandwritingService(
      bindPlatform: false,
      initialStatus: const HandwritingModelStatus(ready: true, diskBytes: 20 * 1024 * 1024),
    );
    final host = _RecordingEditorHost();
    final c = KeyboardController(
      MockBoximeBridge(),
      host,
      settingsStore: store,
      handwritingService: hwService,
      initialMetrics: const HostDisplayMetrics(
        screenWidthDp: 412,
        screenHeightDp: 869,
        isLandscape: false,
      ),
    );
    addTearDown(() {
      c.dispose();
      store.dispose();
      hwService.dispose();
    });

    // Mount inside a full-screen 869dp viewport to verify defensive docked height guard too.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 412, height: 869, child: BoximeKeyboardView(c)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Enter handwriting -> toggle full-screen -> native host receives handwritingFullScreen=true.
    c.selectChineseSlot(KeyboardKind.handwriting);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('hw_toggle_fullscreen_btn')));
    await tester.pumpAndSettle();
    expect(c.handwritingFullScreen, isTrue);
    expect(host.lastHandwritingFullScreen, isTrue);
    expect(host.lastHandwritingDockHeightDp, KeyboardController.handwritingFullScreenDockHeightDp);

    // 2. Switch directly from full-screen handwriting to T9 -> native MUST sync false AND
    // T9 keyboard surface must stay docked height (NOT stretched to 869dp full screen!).
    c.selectChineseSlot(KeyboardKind.t9);
    await tester.pumpAndSettle();
    expect(c.kind, KeyboardKind.t9);
    expect(c.handwritingFullScreen, isFalse);
    expect(host.lastHandwritingFullScreen, isFalse);
    final t9Surface = tester.getRect(find.byKey(const Key('docked_keyboard_surface')));
    expect(t9Surface.height, lessThan(400));

    // 3. Re-enter full-screen handwriting -> tap 符号 -> native syncs false -> pop restores full-screen!
    c.selectChineseSlot(KeyboardKind.handwriting);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('hw_toggle_fullscreen_btn')));
    await tester.pumpAndSettle();
    expect(host.lastHandwritingFullScreen, isTrue);

    await tester.tap(find.text('符号'));
    await tester.pumpAndSettle();
    expect(c.kind, KeyboardKind.symbol);
    expect(c.handwritingFullScreen, isFalse);
    expect(host.lastHandwritingFullScreen, isFalse);

    c.popLayout();
    await tester.pumpAndSettle();
    expect(c.kind, KeyboardKind.handwriting);
    expect(c.handwritingFullScreen, isTrue);
    expect(host.lastHandwritingFullScreen, isTrue);

    // 4. Tap 123 from full-screen handwriting -> shrinks cleanly -> 返回 restores full-screen!
    await tester.tap(find.text('123'));
    await tester.pumpAndSettle();
    expect(c.kind, KeyboardKind.number);
    expect(host.lastHandwritingFullScreen, isFalse);

    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(c.kind, KeyboardKind.handwriting);
    expect(c.handwritingFullScreen, isTrue);
    expect(host.lastHandwritingFullScreen, isTrue);

    // 5. Switch to English (中/英) from full-screen handwriting -> shrinks cleanly!
    c.dispatch(const KeyAction('schema_switch'));
    await tester.pumpAndSettle();
    expect(c.english, isTrue);
    expect(c.kind, KeyboardKind.qwerty);
    expect(c.handwritingFullScreen, isFalse);
    expect(host.lastHandwritingFullScreen, isFalse);
  });

  testWidgets('LayoutSizeSettingsPage renders cleanly when chineseSlot is handwriting, and toolbar undo/redo work',
      (tester) async {
    final hub = SharedMemorySettingsHub();
    final appStore = BoximeSettingsStore(
      transport: hub.connect('app'),
      initial: const BoximeSettings(chineseSlot: KeyboardKind.handwriting),
    );
    await appStore.initialize();
    final clipHub = SharedMemoryClipboardHub();
    final clipStore = BoximeClipboardStore(transport: clipHub.connect('app'));
    await clipStore.initialize();
    addTearDown(() {
      appStore.dispose();
      clipStore.dispose();
    });

    await tester.pumpWidget(
      BoximeApp(
        bridge: MockBoximeBridge(),
        settingsStore: appStore,
        clipboardStore: clipStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('settings_tile_layout')));
    await tester.pumpAndSettle();
    expect(find.text('手写'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Verify idle toolbar Undo / Redo dispatch editor commands cleanly.
    final host = _RecordingEditorHost();
    final c = KeyboardController(MockBoximeBridge(), host);
    addTearDown(c.dispose);
    await tester.pumpWidget(_wrapKeyboard(c, width: 412, height: 352));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('toolbar_item_text_edit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('text_edit_undo')));
    await tester.tap(find.byKey(const Key('text_edit_redo')));
    await tester.pump();
    expect(host.textEditCommands, ['undo', 'redo']);
    host.textEditCommands.clear();
    c.setOverlay(KeyboardOverlay.none);
    c.setPinnedTools([BoximeToolId.undo, BoximeToolId.redo]);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('toolbar_item_undo')));
    await tester.tap(find.byKey(const ValueKey('toolbar_item_redo')));
    await tester.pump();
    expect(host.textEditCommands, ['undo', 'redo']);
  });

  testWidgets('next-word prediction bar dismisses cleanly via close button and never leaks onto Number/Handwriting',
      (tester) async {
    final host = _RecordingEditorHost();
    final c = KeyboardController(MockBoximeBridge(), host);
    addTearDown(c.dispose);

    await tester.pumpWidget(_wrapKeyboard(c, width: 412, height: 352));
    await tester.pumpAndSettle();

    // Simulate next-word predictions (rawInput empty, candidates non-empty).
    c.setSnapshotForTest(
      const EngineSnapshot(
        generation: 99,
        mode: {'type': 'pinyin_t9'},
        candidates: [
          Candidate(id: 0, text: '是一个', consumedLen: 0, kind: 'prediction'),
          Candidate(id: 1, text: '意味着', consumedLen: 0, kind: 'prediction'),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('是一个'), findsOneWidget);
    expect(find.byKey(const Key('prediction_dismiss_btn')), findsOneWidget);

    // Switching to Number keyboard shows clean idle toolbar instead of stale predictions.
    c.switchLayout(KeyboardKind.number);
    await tester.pumpAndSettle();
    expect(find.text('是一个'), findsNothing);
    expect(find.byKey(const Key('toolbar_expand_btn')), findsOneWidget);

    // Returning to T9 and tapping X dismisses predictions back to idle toolbar.
    c.popLayout();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('prediction_dismiss_btn')), findsOneWidget);
    await tester.tap(find.byKey(const Key('prediction_dismiss_btn')));
    await tester.pumpAndSettle();
    expect(c.snapshot.candidates, isEmpty);
    expect(find.byKey(const Key('toolbar_expand_btn')), findsOneWidget);
  });

  testWidgets(
      'temporary handwriting lookup returns after commit, persistent handwriting auto-clears ink keeping candidates and auto-commits on next stroke, and Emoji page matches Symbol layout',
      (tester) async {
    final hub = SharedMemorySettingsHub();
    final store = BoximeSettingsStore(transport: hub.connect('ime'));
    await store.initialize();
    var callNum = 0;
    final hwService = BoximeHandwritingService(
      bindPlatform: false,
      initialStatus: const HandwritingModelStatus(ready: true, diskBytes: 20 * 1024 * 1024),
      mockRecognizer: (strokes, w, h, pre) async {
        callNum += 1;
        return callNum == 1
            ? const [HandwritingCandidate(text: '写', pinyin: 'xiě')]
            : const [HandwritingCandidate(text: '字', pinyin: 'zì')];
      },
    );
    final host = _RecordingEditorHost();
    final c = KeyboardController(
      MockBoximeBridge(),
      host,
      settingsStore: store,
      handwritingService: hwService,
    );
    addTearDown(() {
      c.dispose();
      store.dispose();
      hwService.dispose();
    });

    await tester.pumpWidget(_wrapKeyboard(c, width: 412, height: 420));
    await tester.pumpAndSettle();

    c.addPinnedTool(BoximeToolId.handwriting);
    await tester.pumpAndSettle();
    // 1. Tap toolbar handwriting icon -> temporary lookup (chineseSlot remains T9!).
    await tester.tap(find.byKey(const ValueKey('toolbar_item_handwriting')));
    await tester.pumpAndSettle();
    expect(c.kind, KeyboardKind.handwriting);
    expect(c.handwritingTemporary, isTrue);
    expect(c.chineseSlot, KeyboardKind.t9);
    expect(find.byKey(const Key('hw_temp_back_btn')), findsOneWidget);

    // Draw stroke -> candidates appear AND ink clears automatically (hw_clear_ink_btn disappears).
    final canvasCenter = tester.getCenter(find.byKey(const Key('handwriting_ink_canvas')));
    final s1 = await tester.startGesture(canvasCenter - const Offset(20, 20));
    await s1.moveBy(const Offset(40, 30));
    await s1.up();
    await tester.pump(Duration(milliseconds: store.settings.handwriting.recognitionDelayMs + 80));
    await tester.pumpAndSettle();
    expect(find.text('写'), findsOneWidget);
    expect(find.byKey(const Key('hw_clear_ink_btn')), findsNothing);

    // Selecting candidate in temporary mode commits AND auto-returns to T9!
    await tester.tap(find.byKey(const Key('hw_cand_0')));
    await tester.pumpAndSettle();
    expect(host.commits, ['写']);
    expect(c.kind, KeyboardKind.t9);
    expect(c.handwritingTemporary, isFalse);

    // 2. Switch to persistent Handwriting slot -> write char 1, then immediately write char 2 ->
    // char 1 auto-commits seamlessly while char 2 recognizes cleanly!
    callNum = 0;
    c.selectChineseSlot(KeyboardKind.handwriting);
    await tester.pumpAndSettle();
    expect(c.handwritingTemporary, isFalse);
    expect(c.chineseSlot, KeyboardKind.handwriting);

    final cCenter2 = tester.getCenter(find.byKey(const Key('handwriting_ink_canvas')));
    final p1 = await tester.startGesture(cCenter2 - const Offset(20, 20));
    await p1.moveBy(const Offset(35, 35));
    await p1.up();
    await tester.pump(Duration(milliseconds: store.settings.handwriting.recognitionDelayMs + 80));
    await tester.pumpAndSettle();
    expect(c.handwritingCandidates.first.text, '写');
    expect(find.byKey(const Key('hw_clear_ink_btn')), findsNothing);

    // Start writing char 2 without tapping candidate -> '写' auto-commits, then '字' appears!
    final p2 = await tester.startGesture(cCenter2 - const Offset(15, 15));
    await p2.moveBy(const Offset(35, 25));
    await p2.up();
    await tester.pump(Duration(milliseconds: store.settings.handwriting.recognitionDelayMs + 80));
    await tester.pumpAndSettle();
    expect(host.commits, ['写', '写']);
    expect(c.handwritingCandidates.first.text, '字');

    // 3. Emoji page opens from toolbar smiley icon with identical Symbol-page layout.
    c.selectChineseSlot(KeyboardKind.t9);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('toolbar_item_emoji')));
    await tester.pumpAndSettle();
    expect(c.kind, KeyboardKind.emoji);
    expect(find.byKey(const Key('symbol_lock_btn')), findsOneWidget);
    expect(find.byKey(const Key('symbol_backspace_btn')), findsOneWidget);
    expect(find.text('返回'), findsOneWidget);
    expect(find.text('表情'), findsOneWidget);
    expect(find.text('😀'), findsOneWidget);

    await tester.tap(find.text('😀'));
    await tester.pumpAndSettle();
    expect(host.commits.last, '😀');
    expect(c.kind, KeyboardKind.t9);
    expect(c.recentEmojis, contains('😀'));
  });

  testWidgets(
      'expanded tool drawer exposes all live toggles directly, key mapping renders live keyboard previews, and UI copy stays clean',
      (tester) async {
    final hub = SharedMemorySettingsHub();
    final store = BoximeSettingsStore(transport: hub.connect('ime'));
    final clipHub = SharedMemoryClipboardHub();
    final clipStore = BoximeClipboardStore(transport: clipHub.connect('app'));
    await store.initialize();
    await clipStore.initialize();
    final host = _RecordingEditorHost();
    final c = KeyboardController(MockBoximeBridge(), host, settingsStore: store);
    addTearDown(() {
      c.dispose();
      store.dispose();
      clipStore.dispose();
    });

    // 1. Expanded tool drawer directly toggles settings without pinning them first.
    await tester.pumpWidget(_wrapKeyboard(c, width: 412, height: 380));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('toolbar_expand_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('drawer_tool_prediction')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_tool_candidate_comment')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_tool_half_width_punct')), findsOneWidget);
    expect(find.byKey(const ValueKey('drawer_tool_abbreviation')), findsOneWidget);

    // Selected layout slot and active tool cards use solid accent fill (matching Enter key),
    // never a washed-out translucent tint.
    final t9SlotMat = tester.widget<Material>(find.byKey(const Key('drawer_slot_t9')));
    expect(t9SlotMat.color, equals(c.palette.accent));
    final activePredMat = tester.widget<Material>(
      find.byKey(const ValueKey('drawer_tool_prediction')),
    );
    expect(activePredMat.color, equals(c.palette.accent));

    await tester.ensureVisible(find.byKey(const ValueKey('drawer_tool_candidate_comment')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('drawer_tool_candidate_comment')));
    await tester.pumpAndSettle();
    expect(c.settings.inputBehavior.showCandidateComment, isTrue);
    final activeCommentMat = tester.widget<Material>(
      find.byKey(const ValueKey('drawer_tool_candidate_comment')),
    );
    expect(activeCommentMat.color, equals(c.palette.accent));

    await tester.tap(find.byKey(const ValueKey('drawer_tool_prediction')));
    await tester.pumpAndSettle();
    expect(c.settings.inputBehavior.enablePrediction, isFalse);
    final inactivePredMat = tester.widget<Material>(
      find.byKey(const ValueKey('drawer_tool_prediction')),
    );
    expect(inactivePredMat.color, equals(c.palette.keyBg));

    // 2. Key mapping page shows live interactive 26-key & T9 previews (zero '→').
    await tester.pumpWidget(
      BoximeApp(
        bridge: MockBoximeBridge(),
        settingsStore: store,
        clipboardStore: clipStore,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_tile_key_mapping')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('key_mapping_qwerty_preview')), findsOneWidget);
    expect(find.byKey(const ValueKey('mapping_qwerty_q')), findsOneWidget);
    expect(find.textContaining('→'), findsNothing);

    await tester.tap(find.text('九键'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('key_mapping_t9_preview')), findsOneWidget);
    expect(find.byKey(const ValueKey('mapping_t9_2')), findsOneWidget);

    // 3. Input engine page uses clean 'zh / z' (zero '↔') and Scheme manager has zero '万象'.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('settings_tile_engine')),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byKey(const Key('settings_tile_engine')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_tile_engine')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('zh / z'),
      180,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('zh / z'), findsOneWidget);
    expect(find.textContaining('↔'), findsNothing);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('settings_tile_schemes')),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byKey(const Key('settings_tile_schemes')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_tile_schemes')));
    await tester.pumpAndSettle();
    expect(find.textContaining('万象'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
