import 'dart:async';

import 'package:boxime_app/app_shell/pages/scheme_manager_page.dart';
import 'package:boxime_app/settings/scheme_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel('com.boxime.ime/schemes');
  const preview = {
    'token': 'session-A',
    'bytes': 4100,
    'count': 3,
    'added': 1,
    'conflicts': 1,
    'examples': ['custom/拼音.custom.yaml'],
  };
  Future<void> mount(
    WidgetTester t,
    Future<Object?> Function(MethodCall) handle,
  ) async {
    t.view.physicalSize = const Size(320, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final store = BoximeSchemeStore(bindPlatform: true);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getStatus') return {};
      if (call.method == 'listFiles') return [];
      return handle(call);
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      store.dispose();
    });
    await t.pumpWidget(
      MaterialApp(home: SchemeManagerPage(schemeStore: store)),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String title) async {
    final label = find.text(title);
    await t.ensureVisible(label);
    await t.pumpAndSettle();
    await t.tap(label);
    await t.pumpAndSettle();
  }

  testWidgets('export only confirms a count returned by the document picker', (
    t,
  ) async {
    int? count;
    await mount(t, (call) async {
      expect(call.method, 'exportBackup');
      return count;
    });
    expect(find.textContaining('不执行 Rime 脚本'), findsOneWidget);
    await tap(t, '备份方案文件');
    expect(find.textContaining('已备份'), findsNothing);
    count = 3;
    await tap(t, '备份方案文件');
    expect(find.text('已备份 3 个方案文件'), findsOneWidget);
  });

  for (final overwrite in <bool?>[null, false, true]) {
    testWidgets(
      'restore requires preview and sends explicit policy $overwrite',
      (t) async {
        final applied = <Object?>[];
        await mount(t, (call) async {
          if (call.method == 'previewBackup') return preview;
          expect(call.method, 'finishBackup');
          expect(call.arguments, {
            'token': 'session-A',
            'overwrite': overwrite,
          });
          applied.add(call.arguments);
          return overwrite == null ? 0 : (overwrite ? 2 : 1);
        });
        await tap(t, '恢复方案备份');
        expect(find.text('custom/拼音.custom.yaml'), findsOneWidget);
        expect(applied, isEmpty);
        expect(find.text('恢复 1 个文件'), findsOneWidget);
        if (overwrite == true) await tap(t, '覆盖同名文件');
        final count = overwrite == true ? 2 : 1;
        await tap(t, overwrite == null ? '取消' : '恢复 $count 个文件');
        expect(applied, hasLength(1));
        expect(
          find.text('已恢复 $count 个文件，请重新部署方案'),
          overwrite == null ? findsNothing : findsOneWidget,
        );
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('a stale preview never shows success', (t) async {
    await mount(t, (call) async {
      if (call.method == 'previewBackup') return preview;
      throw PlatformException(code: 'STALE', message: '预览已失效');
    });
    await tap(t, '恢复方案备份');
    await tap(t, '恢复 1 个文件');
    expect(find.textContaining('已恢复'), findsNothing);
    expect(find.text('预览已失效'), findsOneWidget);
  });

  testWidgets(
    'starter defaults to preserving local edits and defers deployment',
    (t) async {
      final calls = <String>[];
      await mount(t, (call) async {
        calls.add(call.method);
        if (call.method == 'previewStarter') return preview;
        expect(call.method, 'finishBackup');
        expect(call.arguments, {'token': 'session-A', 'overwrite': false});
        return 1;
      });
      await tap(t, '恢复初始方案文件');
      expect(calls, ['previewStarter']);
      await tap(t, '恢复 1 个文件');
      expect(calls, ['previewStarter', 'finishBackup']);
      expect(find.text('已恢复 1 个文件，请重新部署方案'), findsOneWidget);
    },
  );

  testWidgets('a pending directory query cannot replace a newer activation', (
    t,
  ) async {
    final messenger = t.binding.defaultBinaryMessenger;
    final store = BoximeSchemeStore(bindPlatform: true);
    final pending = Completer<Object?>();
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      store.dispose();
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getStatus') return pending.future;
      expect(call.method, 'activateScheme');
      return {'activeSchemeId': 'new'};
    });
    final first = store.refresh();
    await store.activateScheme(
      id: 'new',
      name: 'new',
      lexiconPath: 'new.bxlex',
    );
    pending.complete({'activeSchemeId': 'old'});
    await first;
    expect(store.status.activeSchemeId, 'new');
  });
}
