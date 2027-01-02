import 'package:boxime_app/app_shell/pages/clipboard_page.dart';
import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/boxime_keyboard_view.dart';
import 'package:boxime_app/keyboard/clipboard_panel.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/settings/clipboard_store.dart';
import 'package:boxime_app/settings/clipboard_tools.dart';
import 'package:boxime_app/settings/phrase_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'compact keyboard keeps pins after clearing, settings require explicit confirmation',
    (t) async {
      final editor = SimulatorEditor(() {});
      final c = KeyboardController(MockBoximeBridge(), editor);
      addTearDown(() {
        c.dispose();
        editor.dispose();
      });
      await c.clipboardStore.copyText('置顶内容');
      await c.clipboardStore.refresh();
      await c.clipboardStore.togglePin(c.clipboardItems.single.id);
      await c.clipboardStore.copyText('https://example.test');
      c.toggleClipboardPanel();
      await t.pumpWidget(
        MaterialApp(
          home: Center(
            child: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
              child: SizedBox(
                width: 320,
                height: 352,
                child: BoximeKeyboardView(c),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final clear = find.byKey(const Key('clipboard_clear_btn'));
      await t.tap(clear);
      await t.pumpAndSettle();
      expect(c.clipboardItems.single.text, '置顶内容');
      expect(clear, findsNothing);
      await t.pumpWidget(
        MaterialApp(
          home: ClipboardSettingsPage(
            settingsStore: c.settingsStore,
            clipboardStore: c.clipboardStore,
            phraseStore: c.phraseStore,
          ),
        ),
      );
      for (final decision in ['取消', '确认清空']) {
        await t.pumpAndSettle();
        await t.tap(find.text('清空'));
        await t.pumpAndSettle();
        await t.tap(find.text('全部清空（含置顶）'));
        await t.pumpAndSettle();
        expect(c.clipboardItems.single.pinned, isTrue);
        await t.tap(find.text(decision));
        await t.pumpAndSettle();
        expect(c.clipboardItems.isEmpty, decision == '确认清空');
      }
    },
  );

  test(
    'local classification avoids links containing credentials, keeps pinned items in both groups',
    () {
      const item = ClipboardEntry(
        id: '1',
        text: 'https://example.test/a',
        createdAtMs: 1,
        pinned: true,
      );
      expect(groupClipboard([item]), {
        '置顶': [item],
        '链接': [item],
      });
      expect(
        ClipboardGroup.detect('https://user@example.test/'),
        ClipboardGroup.plain,
      );
      expect(
        ClipboardGroup.detect('file:///tmp/document'),
        ClipboardGroup.plain,
      );
      expect(ClipboardGroup.detect('a@example.test'), ClipboardGroup.email);
      expect(
        ClipboardGroup.detect('a@example.test\nmore'),
        ClipboardGroup.multiline,
      );
    },
  );
  test(
    'phrase expansion uses one local timestamp and leaves template intact',
    () {
      const item = PhraseEntry(
        id: '2',
        label: '工作',
        text:
            r'{{boxime.date}} {{boxime.time}} {{boxime.weekday}} {{date}} \{{boxime.date}}',
        createdAtMs: 2,
      );
      expect(
        item.forPaste(DateTime(2026, 12, 31, 9, 2)).text,
        '2026-12-31 09:02 星期四 {{date}} {{boxime.date}}',
      );
      expect(
        item.forPaste(DateTime(2027, 1, 1)).text,
        startsWith('2027-01-01 00:00 星期五'),
      );
      expect(item.text, startsWith('{{boxime.date}}'));
    },
  );
  testWidgets(
    'filtering by label uses keyboard buttons and does not expose items in passwords',
    (t) async {
      final editor = SimulatorEditor(() {});
      final c = KeyboardController(MockBoximeBridge(), editor);
      addTearDown(() {
        c.dispose();
        editor.dispose();
      });
      await c.phraseStore.upsert(label: '工作', text: '时间 {{boxime.time}}');
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (_, _) => PhrasePanelView(c),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      await t.tap(find.text('工作').first);
      await t.pumpAndSettle();
      expect(find.text('好的，收到！'), findsNothing);
      await t.tap(find.textContaining('时间 '));
      await t.pumpAndSettle();
      expect(editor.text, matches(RegExp(r'^时间 \d\d:\d\d$')));
      c.onInputViewStarted(password: true);
      await t.pumpAndSettle();
      expect(find.textContaining('时间 '), findsNothing);
      await t.pump(const Duration(seconds: 3));
    },
  );
  testWidgets('settings can search by phrase body and group without learning', (
    t,
  ) async {
    final editor = SimulatorEditor(() {});
    final c = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(() {
      c.dispose();
      editor.dispose();
    });
    await c.phraseStore.upsert(label: '工作组', text: '会议纪要');
    await t.pumpWidget(
      MaterialApp(
        home: ClipboardSettingsPage(
          settingsStore: c.settingsStore,
          clipboardStore: c.clipboardStore,
          phraseStore: c.phraseStore,
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.textContaining('常用语 ('));
    await t.pumpAndSettle();
    final search = find.byType(TextField).first;
    expect(t.widget<TextField>(search).enableIMEPersonalizedLearning, isFalse);
    for (final query in ['工作组', '纪要', '未知']) {
      await t.enterText(search, query);
      await t.pumpAndSettle();
      expect(find.text('会议纪要'), query == '未知' ? findsNothing : findsOneWidget);
      expect(find.text('好的，收到！'), findsNothing);
    }
  });
}
