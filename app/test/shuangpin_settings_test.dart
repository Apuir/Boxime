import 'dart:io';

import 'package:boxime_app/app_shell/pages/input_engine_page.dart';
import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:boxime_app/models/settings.dart';
import 'package:boxime_app/settings/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const behavior = InputBehaviorSettings();
  final hasLibrary =
      Platform.isLinux &&
      File('../rust/target/release/libboxime_ffi.so').existsSync();

  test(
    'full Pinyin stays the default and custom pair codes survive backup',
    () {
      expect(InputBehaviorSettings.fromJson({}).shuangpin, isEmpty);
      expect(
        InputBehaviorSettings.fromJson({'shuangpin': 19}).shuangpin,
        isEmpty,
      );
      final custom = behavior.copyWith(shuangpin: 'flypy:xx=han,mp=yue');
      expect(custom, isNot(behavior));
      expect(InputBehaviorSettings.fromJson(custom.toJson()), custom);
      expect(custom.toEngineConfigPatch()['shuangpin'], custom.shuangpin);
      expect(custom.copyWith(shuangpin: ''), behavior);
    },
  );

  Future<void> showPage(WidgetTester tester, BoximeBridge bridge) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = BoximeSettingsStore(
      transport: SharedMemorySettingsHub().connect('app'),
    );
    await store.initialize();
    addTearDown(store.dispose);
    addTearDown(bridge.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: InputEngineSettingsPage(store: store, bridge: bridge),
      ),
    );
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String label) async {
    await tap(tester, find.text('26 键拼音方案'));
    await tap(tester, find.byKey(const Key('pinyin_scheme')));
    await tap(tester, find.text(label).last);
  }

  testWidgets(
    'narrow settings page switches presets, cancels and restores full Pinyin',
    (tester) async {
      await showPage(tester, MockBoximeBridge());
      expect(find.text('全拼'), findsOneWidget);
      await choose(tester, '微软双拼');
      expect(find.textContaining('bzj;'), findsOneWidget);
      await tap(tester, find.text('取消'));
      expect(find.text('全拼'), findsOneWidget);
      await choose(tester, '自然码双拼');
      await tap(tester, find.text('保存'));
      expect(find.text('自然码双拼'), findsOneWidget);
      await choose(tester, '全拼');
      await tap(tester, find.text('保存'));
      expect(find.text('全拼'), findsOneWidget);
    },
  );

  testWidgets(
    'Rust rejects unknown syllables and duplicate keys before saving overrides',
    (tester) async {
      await showPage(tester, BoximeBridge.open(userDbPath: ':memory:'));
      await choose(tester, '小鹤双拼');
      final overrides = find.byKey(const Key('shuangpin_overrides'));
      for (final invalid in ['xx=qqq', 'xx=ni\nxx=hao']) {
        await tester.enterText(overrides, invalid);
        await tap(tester, find.text('保存'));
        expect(find.textContaining('请检查双键码'), findsOneWidget);
      }
      await tester.enterText(overrides, 'xx=han\nmp=yue');
      await tap(tester, find.text('保存'));
      expect(find.text('小鹤双拼 · 自定义'), findsOneWidget);
      final page = tester.widget<InputEngineSettingsPage>(
        find.byType(InputEngineSettingsPage),
      );
      expect(
        page.store.settings.inputBehavior.shuangpin,
        'flypy:xx=han,mp=yue',
      );
    },
    skip: !hasLibrary,
  );

  testWidgets(
    'live controller reloads layouts and forwards the Qwerty semicolon gesture',
    (tester) async {
      final bridge =
          BoximeBridge.open(userDbPath: ':memory:') as NativeBoximeBridge;
      final editor = SimulatorEditor(() {});
      final controller = KeyboardController(bridge, editor);
      addTearDown(() {
        controller.dispose();
        editor.dispose();
      });
      controller.switchLayout(KeyboardKind.qwerty);
      for (final (scheme, code) in [
        ('flypy', 'bwjk'),
        ('zrm', 'bzjy'),
        ('mspy', 'bzj;'),
        ('sogou', 'bzj;'),
        ('flypy:xx=bei,yy=jing', 'xxyy'),
        ('', 'beijing'),
      ]) {
        expect(bridge.validateShuangpin(scheme), isTrue);
        controller.settingsStore.update(
          (s) => s.copyWith(
            inputBehavior: s.inputBehavior.copyWith(shuangpin: scheme),
          ),
        );
        final keys = controller.spec.rows.expand((row) => row.keys);
        for (final ch in code.split('')) {
          final action = ch == ';'
              ? keys.firstWhere((k) => k.alt == ';').swipeUp
              : keys.firstWhere((k) => k.label == ch).action;
          controller.dispatch(action!);
        }
        final frame = controller.snapshot;
        expect(frame.rawInput, code);
        expect(frame.candidates.first.text, '北京', reason: scheme);
        expect(frame.candidates.first.consumedLen, code.length);
        controller.input({'kind': 'clear'});
      }
      await tester.pump(const Duration(seconds: 2));
    },
    skip: !hasLibrary || !File('../bench/work/wanxiang.bxlex').existsSync(),
  );
}
