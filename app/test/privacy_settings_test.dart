import 'package:boxime_app/app_shell/pages/legal_page.dart';
import 'package:boxime_app/app_shell/pages/privacy_page.dart';
import 'package:boxime_app/app_shell/simulator.dart';
import 'package:boxime_app/models/settings.dart';
import 'package:boxime_app/settings/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('privacy notice explains local history and backup exposure at 320dp', (t) async {
    t.view.physicalSize = const Size(320, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const MaterialApp(home: LegalNoticePage()));
    for (final text in ['无痕输入', '备份未加密', '离线笔画找字', 'Flutter 与 Dart 组件许可']) {
      await t.scrollUntilVisible(find.textContaining(text), 180);
      expect(t.takeException(), isNull);
    }
  });

  test('privacy defaults and settings import normalize app identifiers', () {
    final legacy = BoximeSettings.fromJson({'schema_version': 1});
    expect(legacy.incognito, isFalse);
    expect(legacy.incognitoPackages, isEmpty);
    final s = BoximeSettings.fromJson({
      'incognito': true,
      'incognito_packages': [
        ' com.example.safe ',
        7,
        'com.example.safe',
        'org.test_two.one2',
        'bad.app/*',
        'a..b',
      ],
    });
    expect(s.incognitoPackages, ['com.example.safe', 'org.test_two.one2']);
    expect(BoximeSettings.fromJson(s.toJson()), s);
    expect(s, isNot(s.copyWith(incognito: false)));
    expect(s, isNot(s.copyWith(incognitoPackages: [])));
    expect(() => s.incognitoPackages.add('test.app'), throwsUnsupportedError);
  });

  testWidgets('privacy controls propagate to IME and reject invalid or duplicate names', (
    tester,
  ) async {
    final hub = SharedMemorySettingsHub();
    final app = BoximeSettingsStore(transport: hub.connect('app'));
    final ime = BoximeSettingsStore(transport: hub.connect('ime'));
    await app.initialize();
    await ime.initialize();
    addTearDown(app.dispose);
    addTearDown(ime.dispose);
    await tester.pumpWidget(MaterialApp(home: PrivacyPage(store: app)));
    await tester.tap(find.byKey(const Key('incognito_switch')));
    await tester.pumpAndSettle();
    expect(ime.settings.incognito, isTrue);
    Future<void> submit(String value) async {
      await tester.enterText(find.byType(TextFormField), value);
      await tester.tap(find.text('添加'));
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byKey(const Key('incognito_add')));
    await tester.pumpAndSettle();
    await submit('app.*');
    expect(find.text('请输入完整的应用包名'), findsOneWidget);
    expect(ime.settings.incognitoPackages, isEmpty);
    await submit('test.chat');
    expect(ime.settings.incognitoPackages, ['test.chat']);
    await tester.tap(find.byKey(const Key('incognito_add')));
    await tester.pumpAndSettle();
    await submit('test.chat');
    expect(find.text('已添加这个应用'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('移除 test.chat'));
    await tester.pumpAndSettle();
    expect(ime.settings.incognitoPackages, isEmpty);
  });

  testWidgets('settings search filters by topic, opens privacy and restores the menu', (
    tester,
  ) async {
    final store = BoximeSettingsStore(transport: SharedMemorySettingsHub().connect('app'));
    addTearDown(store.dispose);
    await tester.pumpWidget(BoximeApp(settingsStore: store));
    await tester.pumpAndSettle();
    expect(find.text('输入测试'), findsOneWidget);
    await tester.tap(find.byTooltip('搜索设置'));
    await tester.pumpAndSettle();
    final field = find.byKey(const Key('settings_search_field'));
    await tester.enterText(field, '锁屏xxxxxxxx');
    await tester.pumpAndSettle();
    expect(find.textContaining('没有找到相关设置'), findsOneWidget);
    await tester.enterText(field, 'T9');
    await tester.pumpAndSettle();
    expect(find.text('布局与尺寸'), findsOneWidget);
    await tester.enterText(field, '无痕 包名');
    await tester.pumpAndSettle();
    expect(find.text('布局与尺寸'), findsNothing);
    await tester.tap(find.byKey(const Key('settings_tile_privacy')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('incognito_switch')), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('退出搜索'));
    await tester.pumpAndSettle();
    expect(find.text('布局与尺寸'), findsOneWidget);
  });
}
