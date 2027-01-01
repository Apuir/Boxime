import 'dart:io';
import 'package:boxime_app/app_shell/pages/models_page.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('invalid model is reported, unload clears the actual backend', () async {
    final bridge =
        BoximeBridge.open(userDbPath: ':memory:') as NativeBoximeBridge;
    addTearDown(bridge.dispose);
    final dir = Directory.systemTemp.createTempSync('boxime-model-');
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(bridge.replaceModels(dir.path, null, null), isTrue);
    for (var i = 0; i < 100 && bridge.aiStatus()['state'] == 'loading'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(bridge.aiStatus()['state'], 'error');
    expect(bridge.aiStatus()['error'], isNotNull);
    expect(bridge.replaceModels(null, null, null), isTrue);
    expect(bridge.aiStatus()['state'], 'idle');
  }, skip: !Platform.isLinux);

  testWidgets('file presence does not imply backend readiness', (t) async {
    const setup = MethodChannel('com.boxime.ime/setup');
    final messenger = t.binding.defaultBinaryMessenger;
    var imported = false;
    var applied = false;
    messenger.setMockMethodCallHandler(setup, (call) async {
      switch (call.method) {
        case 'modelStatus':
          return {
            'managed': imported,
            'nwpInstalled': imported,
            'nwpDir': 'test',
          };
        case 'aiStatus':
          return {'state': applied ? 'error' : 'idle'};
        case 'importModel':
          imported = true;
          return true;
        case 'applyModels':
          applied = true;
          return true;
      }
      throw StateError(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(setup, null));
    await t.pumpWidget(const MaterialApp(home: ModelsPage()));
    await t.pumpAndSettle();
    await t.tap(find.text('从文件夹导入'));
    await t.pumpAndSettle();
    expect(find.text('模型加载失败'), findsOneWidget);
    expect(find.text('重新加载'), findsOneWidget);
    expect(find.text('从文件夹更新'), findsOneWidget);
  });
}
