import 'dart:async';

import 'package:boxime_app/app_shell/pages/clipboard_page.dart';
import 'package:boxime_app/settings/clipboard_store.dart';
import 'package:boxime_app/settings/phrase_store.dart';
import 'package:boxime_app/settings/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel(PlatformClipboardTransport.channelName);
  testWidgets(
    'missing/negative acknowledgments and platform failures cannot report success',
    (t) async {
      final store = BoximeClipboardStore();
      final messenger = t.binding.defaultBinaryMessenger;
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        store.dispose();
      });
      for (final reply in [false, null, true]) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'copyText');
          expect(call.arguments, {'text': '测试剪贴板'});
          return reply;
        });
        expect(await store.copyText('测试剪贴板'), reply == true);
      }
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'REJECTED'),
      );
      expect(await store.copyText('测试剪贴板'), isFalse);
      final pending = Completer<bool>();
      messenger.setMockMethodCallHandler(channel, (_) => pending.future);
      final delayed = store.copyText('测试剪贴板');
      await t.pump(const Duration(seconds: 4));
      expect(await delayed, isFalse);
      pending.complete(true);
      await t.pump();
    },
  );

  testWidgets('settings wait for real confirmation before showing the result', (
    t,
  ) async {
    final clips = _PendingStore();
    final phrases = BoximePhraseStore();
    final settings = BoximeSettingsStore();
    addTearDown(() {
      clips.dispose();
      phrases.dispose();
      settings.dispose();
    });
    await t.pumpWidget(
      MaterialApp(
        home: ClipboardSettingsPage(
          settingsStore: settings,
          clipboardStore: clips,
          phraseStore: phrases,
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('复制'));
    await t.pump();
    expect(find.text('已复制到系统剪贴板'), findsNothing);
    clips.response.complete(false);
    await t.pumpAndSettle();
    expect(find.text('未能确认复制，请重试'), findsOneWidget);
    expect(find.text('已复制到系统剪贴板'), findsNothing);
  });
}

class _PendingStore extends BoximeClipboardStore {
  final response = Completer<bool>();

  _PendingStore()
    : super(
        transport: (SharedMemoryClipboardHub()..addSample('示例')).connect('app'),
      );

  @override
  Future<bool> copyText(String text) => response.future;
}
