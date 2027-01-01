import 'dart:convert';

import 'package:boxime_app/app_shell/pages/backup_diagnostics_page.dart';
import 'package:boxime_app/models/custom_theme.dart';
import 'package:boxime_app/models/engine.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:boxime_app/models/settings.dart';
import 'package:boxime_app/settings/section_backup.dart';
import 'package:boxime_app/settings/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Json phrase(String id, String text) => {
  'id': id,
  'text': text,
  'label': '回复',
  'created_at_ms': 12,
};

BackupSnapshot snapshot({
  BoximeSettings settings = const BoximeSettings(),
  List<Json> phrases = const [],
}) => BackupSnapshot(
  settings: settings,
  phrases: phrases,
  revision: 8,
  phraseRevision: 3,
);

final _theme = CustomThemeSpec.fromJson({'id': 'user', 'name': '蓝色'});
final _incoming = snapshot(
  settings: BoximeSettings(
    incognito: true,
    incognitoPackages: const ['org.example.private'],
    clipboard: const ClipboardSettings(enabled: true),
    smsCode: const SmsCodeSettings(enabled: true),
    darkMode: BoximeThemeMode.dark,
    selectedThemeId: 'user',
    customThemes: [_theme],
    chineseSlot: KeyboardKind.qwerty,
    layoutPreferences: const LayoutPreferences(
      qwertyAltSymbols: {'t': '*'},
      t9LetterGroups: {2: 'cba'},
      t9SidebarSymbols: ['！', '…'],
    ),
    inputBehavior: const InputBehaviorSettings(enableTypoCorrection: false),
  ),
  phrases: [phrase('p', '备份内容'), phrase('new', '新短语')],
);
final _local = snapshot(
  settings: BoximeSettings(customThemes: [_theme.copyWith(name: '红色')]),
  phrases: [phrase('p', '本机内容'), phrase('keep', '本机独有')],
);
final _parts = BackupSection.values.toSet();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('selective export excludes local privacy state and unselected data', () {
    final raw = SectionBackup.encode(_incoming, {BackupSection.settings});
    for (final secret in [
      'org.example.private',
      'incognito',
      'sms_code',
      '备份内容',
      '蓝色',
      'cba',
    ]) {
      expect(raw, isNot(contains(secret)));
    }
    final incoming = SectionBackup.decode(raw);
    expect(incoming.sections, {BackupSection.settings});
    final patch = incoming.changes(_local, incoming.sections, overwrite: false);
    final restored = BoximeSettings.fromJson(
      jsonDecode(patch['json'] as String) as Json,
    );
    expect(
      restored,
      _local.settings.copyWith(inputBehavior: _incoming.settings.inputBehavior),
    );
    expect(patch.keys, unorderedEquals(['revision', 'json']));
    expect(patch['revision'], 8);
    expect(
      () => incoming.changes(_local, _parts, overwrite: false),
      throwsFormatException,
    );
  });

  test(
    'legacy migration leaves local permissions and unrelated sections intact',
    () {
      final old = SettingsBackupCodec.exportJson(_incoming.settings);
      final incoming = SectionBackup.decode(old);
      expect(incoming.version, 1);
      expect(incoming.sections, {
        BackupSection.settings,
        BackupSection.keys,
        BackupSection.themes,
      });
      final patch = incoming.changes(_local, {
        BackupSection.keys,
      }, overwrite: true);
      final restored = BoximeSettings.fromJson(
        jsonDecode(patch['json'] as String) as Json,
      );
      expect(
        restored,
        _local.settings.copyWith(
          chineseSlot: KeyboardKind.qwerty,
          layoutPreferences: _incoming.settings.layoutPreferences,
        ),
      );
      expect(restored.incognitoPackages, isEmpty);
      expect(restored.smsCode.enabled, isFalse);
      expect(patch.containsKey('phrases'), isFalse);
    },
  );

  test(
    'merge by stable id, conflict choice and repeat import are deterministic',
    () {
      final source = SectionBackup.decode(
        SectionBackup.encode(_incoming, _parts),
      );
      expect(source.conflicts(BackupSection.themes, _local), 1);
      expect(source.conflicts(BackupSection.phrases, _local), 1);
      expect(source.conflicts(BackupSection.settings, _local), 1);
      for (final overwrite in [true, false]) {
        final changes = source.changes(_local, _parts, overwrite: overwrite);
        expect(changes['phraseRevision'], 3);
        final settings = BoximeSettings.fromJson(
          jsonDecode(changes['json'] as String) as Json,
        );
        expect(settings.incognito, isFalse);
        expect(settings.selectedThemeId, 'user');
        expect(settings.customThemes.single.name, overwrite ? '蓝色' : '红色');
        final phrases = (jsonDecode(changes['phrases'] as String) as List)
            .cast<Json>();
        expect(phrases.map((p) => p['text']), [
          overwrite ? '备份内容' : '本机内容',
          '本机独有',
          '新短语',
        ]);
        final applied = snapshot(settings: settings, phrases: phrases);
        expect(source.changes(applied, _parts, overwrite: overwrite), isEmpty);
      }
    },
  );

  test('missing legacy settings preserve newer local options', () {
    final env =
        jsonDecode(SettingsBackupCodec.exportJson(_incoming.settings)) as Json;
    final body = env['settings'] as Json;
    body.remove('voice');
    (body['input_behavior'] as Json).remove('idle_prediction_delay_ms');
    final existing = snapshot(
      settings: const BoximeSettings(
        inputBehavior: InputBehaviorSettings(idlePredictionDelayMs: 900),
        voice: VoiceSettings(autoPunctuation: false),
      ),
    );
    final patch = SectionBackup.decode(
      jsonEncode(env),
    ).changes(existing, {BackupSection.settings}, overwrite: false);
    final result = BoximeSettings.fromJson(
      jsonDecode(patch['json'] as String) as Json,
    );
    expect(result.voice.autoPunctuation, isFalse);
    expect(result.inputBehavior.idlePredictionDelayMs, 900);
    expect(result.inputBehavior.enableTypoCorrection, isFalse);
  });

  test('bad documents fail before any usable patch is returned', () {
    final raw = SectionBackup.encode(_incoming, _parts);
    for (final mutate in <void Function(Json)>[
      (env) => env['version'] = 42,
      (env) => env['format'] = 'boxime-words',
      (env) => env['sections'] = {},
      (env) => env['sections']['settings']['incognito'] = false,
      (env) => env['sections']['settings']['voice']['silence_timeout_ms'] = -1,
      (env) => env['sections']['themes']['appearance']['selected_theme_id'] =
          'missing',
      (env) =>
          env['sections']['keys']['input']['layout_preferences']['qwerty_alt_symbols'] =
              {'abc': 'X'},
      (env) =>
          env['sections']['keys']['input']['layout_preferences']['t9_sidebar_symbols'] =
              [1],
      (env) => env['sections']['phrases'] = [
        phrase('same', 'a'),
        phrase('same', 'b'),
      ],
      (env) => env['sections']['phrases'] = [phrase('p', '  ')],
      (env) => env['sections']['phrases'][0]['created_at_ms'] = '0',
    ]) {
      final env = jsonDecode(raw) as Json;
      mutate(env);
      expect(
        () => SectionBackup.decode(jsonEncode(env)),
        throwsFormatException,
      );
    }
    expect(() => SectionBackup.decode('{'), throwsFormatException);
  });

  group('SAF backup screen', () {
    const documents = MethodChannel('com.boxime.ime/setup');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late BoximeSettingsStore store;
    String? input, output, error;
    final writes = <Json>[];
    setUp(() {
      input = SectionBackup.encode(_incoming, {BackupSection.phrases});
      output = null;
      error = null;
      writes.clear();
      store = BoximeSettingsStore(
        transport: SharedMemorySettingsHub().connect('activity'),
      );
      messenger.setMockMethodCallHandler(documents, (call) async {
        if (call.method == 'readBackup') return input;
        expect(call.method, 'writeBackup');
        output = call.arguments as String;
        return true;
      });
      messenger.setMockMethodCallHandler(BackupSnapshot.channel, (call) async {
        if (call.method == 'backupSnapshot') {
          return {
            'json': jsonEncode(_local.settings.toJson()),
            'revision': _local.revision,
            'phraseRevision': _local.phraseRevision,
            'phrases': _local.phrases,
          };
        }
        expect(call.method, 'restoreSections');
        writes.add(Json.from(call.arguments as Map));
        if (error != null) throw PlatformException(code: error!);
        return true;
      });
    });
    tearDown(() {
      store.dispose();
      messenger.setMockMethodCallHandler(documents, null);
      messenger.setMockMethodCallHandler(BackupSnapshot.channel, null);
    });
    Future<void> tap(WidgetTester tester, String key) async {
      final tile = find.byKey(Key(key));
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }

    Future<void> launch(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(home: BackupDiagnosticsPage(store: store)),
      );
    }

    testWidgets(
      'export requires a destination and excludes phrases by default',
      (tester) async {
        await launch(tester);
        await tap(tester, 'backup_export_tile');
        expect(output, isNull);
        await tap(tester, 'backup_keys');
        await tap(tester, 'backup_confirm');
        expect(SectionBackup.decode(output!).sections, {
          BackupSection.settings,
          BackupSection.themes,
        });
      },
    );

    testWidgets('cancel picker, preview and opt in to replacing conflicts', (
      tester,
    ) async {
      await launch(tester);
      final saved = input;
      input = null;
      await tap(tester, 'backup_import_tile');
      expect(find.text('恢复预览'), findsNothing);
      input = saved;
      await tap(tester, 'backup_import_tile');
      expect(find.text('2 条，1 个冲突'), findsOneWidget);
      expect(writes, isEmpty);
      await tap(tester, 'backup_phrases');
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('backup_confirm')))
            .onPressed,
        isNull,
      );
      await tap(tester, 'backup_phrases');
      await tap(tester, 'backup_overwrite');
      await tap(tester, 'backup_confirm');
      expect(
        writes.single.keys,
        unorderedEquals(['phrases', 'phraseRevision']),
      );
      expect(writes.single['phrases'], contains('备份内容'));
      expect(find.text('已恢复所选内容'), findsOneWidget);
    });

    testWidgets('revision mismatch does not claim success', (tester) async {
      error = 'STALE';
      await launch(tester);
      await tap(tester, 'backup_import_tile');
      await tap(tester, 'backup_confirm');
      expect(find.textContaining('预览后本机数据有变化'), findsOneWidget);
      expect(find.text('已恢复所选内容'), findsNothing);
    });
  });
}
