// Run from app/ with flutter test --no-pub tool/ui_screens_test.dart.
// BOXIME_UI_FONT is a local Chinese font, BOXIME_EMOJI_FONT a local emoji font.
// Optional BOXIME_UI_OUTPUT and BOXIME_LEXICON override the working paths.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:boxime_app/app_shell/simulator.dart';
import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/boxime_keyboard_view.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:boxime_app/models/settings.dart';
import 'package:boxime_app/settings/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const boundary = Key('ui_review');

Future<void> _loadFonts() async {
  final chinese = Platform.environment['BOXIME_UI_FONT'];
  final emoji = Platform.environment['BOXIME_EMOJI_FONT'];
  if (chinese == null || emoji == null) {
    throw ArgumentError('请指定 BOXIME_UI_FONT 和 BOXIME_EMOJI_FONT 本地字体文件');
  }
  final font = ByteData.sublistView(File(chinese).readAsBytesSync());
  final emojiFont = ByteData.sublistView(File(emoji).readAsBytesSync());
  await (FontLoader('Roboto')..addFont(Future.value(font))).load();
  await (FontLoader('Emoji')..addFont(Future.value(emojiFont))).load();
  await (FontLoader(
    'MaterialIcons',
  )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final output = Directory(Platform.environment['BOXIME_UI_OUTPUT'] ?? 'build/ui-review');
  final lexicon = Platform.environment['BOXIME_LEXICON'] ?? '../bench/work/wanxiang.bxlex';
  setUpAll(() async {
    await _loadFonts();
    output.createSync(recursive: true);
  });

  testWidgets('render native keyboard and settings across form factors', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final db = Directory.systemTemp.createTempSync('boxime-screen-test-');
    final editor = SimulatorEditor(() {});
    final bridge = BoximeBridge.open(lexiconPath: lexicon, userDbPath: '${db.path}/user.db');
    expect(bridge, isA<NativeBoximeBridge>());
    final c = KeyboardController(bridge, editor);
    Future<void> capture(String name) async {
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: name);
      final view = tester.renderObject<RenderRepaintBoundary>(find.byKey(boundary));
      await tester.runAsync(() async {
        final image = await view.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        File('${output.path}/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }

    Future<void> keyboard(
      String name, {
      double width = 360,
      double height = 352,
      double scale = 1,
    }) async {
      tester.view.physicalSize = Size(width, height);
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(fontFamily: 'Roboto', fontFamilyFallback: const ['Emoji']),
            home: MediaQuery(
              data: MediaQueryData(size: Size(width, height), textScaler: TextScaler.linear(scale)),
              child: BoximeKeyboardView(c),
            ),
          ),
        ),
      );
      await capture(name);
    }

    void type(String value) {
      for (final ch in value.split('')) {
        c.input(
          c.kind == KeyboardKind.t9
              ? {'kind': 't9_digit', 'digit': int.parse(ch)}
              : {'kind': 'char', 'ch': ch},
        );
      }
      expect(c.snapshot.candidates, isNotEmpty);
    }

    try {
      await keyboard('t9');
      c.toggleToolDrawer();
      await keyboard('drawer');
      c.toggleToolDrawer();
      type('5426');
      await keyboard('pinyin');
      c.expand(true);
      await keyboard('expanded');
      c.expand(false);
      c.input({'kind': 'select_possible_syllable', 'index': 0});
      await keyboard('locked');
      c.input({'kind': 'clear'});
      c.selectChineseSlot(KeyboardKind.qwerty);
      await keyboard('qwerty');
      await keyboard('compact', width: 320, scale: 1.5);
      type('daojialegenwoshuoyisheng');
      await keyboard('long');
      c.openCandidateActions(0);
      await keyboard('actions');
      c.closeCandidateActions();
      c.input({'kind': 'clear'});
      type('bangwogaiyixiappt');
      await keyboard('mixed');
      c.input({'kind': 'clear'});
      c.selectEnglishSlot();
      await keyboard('english', width: 390);
      c.switchLayout(KeyboardKind.number);
      await keyboard('number', width: 412);
      c.switchLayout(KeyboardKind.symbol);
      await keyboard('symbol', width: 360);
      c.selectChineseSlot(KeyboardKind.handwriting);
      await keyboard('handwriting', width: 390);
      c.selectChineseSlot(KeyboardKind.t9);
      c.setThemeMode(BoximeThemeMode.dark);
      await keyboard('dark', width: 390);
      c.setThemeMode(BoximeThemeMode.light);
      c.toggleOneHanded();
      await keyboard('one_handed', width: 412);
      c.restoreFullWidth();
      c.selectChineseSlot(KeyboardKind.qwerty);
      c.onInputViewStarted(password: true);
      await keyboard('password', width: 320);
      c.onInputViewStarted(password: false);
      c.updateHostMetrics(
        const HostDisplayMetrics(
          screenWidthDp: 820,
          screenHeightDp: 390,
          isLandscape: true,
          smallestWidthDp: 390,
        ),
      );
      if (!c.isFloating) c.toggleFloating();
      await keyboard('floating', width: 412, height: 220);
      c.redockFloating();
      await keyboard('landscape', width: 820, height: 240);
      c.updateHostMetrics(
        const HostDisplayMetrics(
          screenWidthDp: 1024,
          screenHeightDp: 1366,
          isLandscape: false,
          smallestWidthDp: 1024,
        ),
      );
      c.setThemeStyle(ThemeStyle.dynamic);
      await keyboard('large_dynamic', width: 1024, height: 390);
    } finally {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      editor.dispose();
      db.deleteSync(recursive: true);
    }

    tester.view.physicalSize = const Size(360, 800);
    final store = BoximeSettingsStore(transport: SharedMemorySettingsHub().connect('ui-review'));
    addTearDown(store.dispose);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: BoximeApp(settingsStore: store),
      ),
    );
    await capture('home');
    await tester.tap(find.byTooltip('搜索设置'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('settings_search_field')), '无痕');
    await capture('search');
    await tester.tap(find.byKey(const Key('settings_tile_privacy')));
    await capture('privacy');
    await tester.pumpWidget(const SizedBox());
  });
}
