import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/custom_theme.dart';
import '../models/engine.dart';
import '../models/settings.dart';
import 'settings_store.dart';

enum BackupSection {
  settings('常规设置'),
  themes('主题'),
  keys('键位映射'),
  phrases('常用语');

  const BackupSection(this.label);
  final String label;
}

class BackupSnapshot {
  final BoximeSettings settings;
  final List<Json> phrases;
  final int revision;
  final int phraseRevision;

  const BackupSnapshot({
    required this.settings,
    required this.phrases,
    required this.revision,
    required this.phraseRevision,
  });

  static const channel = MethodChannel(PlatformSettingsTransport.channelName);

  static Future<BackupSnapshot> load(BoximeSettingsStore store) async {
    if (store.revision != 0 || store.settings != const BoximeSettings()) {
      await store.flush();
    }
    final data = await channel.invokeMapMethod<String, dynamic>(
      'backupSnapshot',
    );
    if (data == null) throw StateError('Missing snapshot');
    final raw = data['json'] as String?;
    return BackupSnapshot(
      settings: raw == null
          ? const BoximeSettings()
          : BoximeSettings.fromJson(jsonDecode(raw) as Json),
      phrases: [
        for (final row in data['phrases'] as List) Json.from(row as Map),
      ],
      revision: data['revision'] as int,
      phraseRevision: data['phraseRevision'] as int,
    );
  }
}

/// The allowlist deliberately leaves per-device privacy choices and permission state local.
const _fields = {
  BackupSection.settings: {
    'toolbar',
    'nav_bar',
    'feedback',
    'gesture',
    'input_behavior',
    'handwriting',
    'voice',
    'geometry',
  },
  BackupSection.themes: {'appearance'},
  BackupSection.keys: {'input'},
};

Json _select(Json source, BackupSection section) => {
  for (final field in _fields[section]!)
    if (source.containsKey(field)) field: source[field],
};

void _require(bool valid) {
  if (!valid) throw const FormatException('备份数据不完整或超出范围');
}

// The settings decoder is intentionally forgiving during app upgrades. Imports must
// reject values that it would silently coerce, clamp, discard or substitute.
bool _matches(Object? value, Object? canonical, {bool partial = false}) {
  if (value is Map && canonical is Map) {
    return (partial || value.length == canonical.length) &&
        value.entries.every(
          (e) =>
              canonical.containsKey(e.key) &&
              _matches(e.value, canonical[e.key], partial: partial),
        );
  }
  if (value is List && canonical is List) {
    return value.length == canonical.length &&
        value.asMap().entries.every(
          (e) => _matches(e.value, canonical[e.key], partial: partial),
        );
  }
  if (value is num && !value.isFinite || canonical is int && value is! int)
    return false;
  return value == canonical;
}

void _validateSettings(BoximeSettings settings) {
  final ids = BuiltinThemePresets.allIds.toSet();
  _require(settings.customThemes.length <= 1000);
  for (final theme in settings.customThemes) {
    _require(
      ids.add(theme.id) && theme.id.length <= 128 && theme.name.length <= 256,
    );
    for (final color in theme.toJson().values.whereType<int>()) {
      _require(color >= 0 && color <= 0xffffffff);
    }
  }
  _require(ids.contains(settings.selectedThemeId));
  final prefs = settings.layoutPreferences;
  bool validSymbol(String value) =>
      value.trim().isNotEmpty && value.length <= 256;
  prefs.qwertyAltSymbols?.forEach((key, value) {
    _require(RegExp(r'^[a-z]$').hasMatch(key) && validSymbol(value));
  });
  prefs.t9LetterGroups?.forEach((key, value) {
    _require(key >= 2 && key <= 9 && validSymbol(value));
  });
  for (final symbols in [prefs.t9SidebarSymbols, prefs.numberSidebarSymbols]) {
    if (symbols != null)
      _require(
        symbols.isNotEmpty &&
            symbols.length <= 256 &&
            symbols.every(validSymbol),
      );
  }
  for (final orientation
      in settings.geometry.toJson().values.whereType<Json>()) {
    _require(
      orientation.values.whereType<num>().every(
        (v) => v.isFinite && v <= 10000,
      ),
    );
  }
}

List<Json> _validatePhrases(List values) {
  _require(values.length <= 10000);
  final ids = <String>{};
  for (final row in values) {
    final phrase = row as Json;
    final id = phrase['id'] as String;
    final text = phrase['text'] as String;
    final timestamp = phrase['created_at_ms'] as int;
    _require(
      phrase.length == 4 &&
          ids.add(id) &&
          id.trim().isNotEmpty &&
          id.length <= 128,
    );
    _require((phrase['label'] as String).length <= 1024);
    _require(text.trim().isNotEmpty && text.length <= 65536 && timestamp >= 0);
  }
  return values.cast<Json>();
}

class SectionBackup {
  static const _version = 2;
  static const _limit = 16 * 1024 * 1024;
  final Set<BackupSection> sections;
  final BoximeSettings settings;
  final List<Json> phrases;
  final int version;
  final Json? _legacySettings;

  const SectionBackup._(
    this.sections,
    this.settings,
    this.phrases,
    this.version,
    this._legacySettings,
  );

  static String encode(BackupSnapshot local, Set<BackupSection> selected) {
    _require(selected.isNotEmpty);
    final prefs = local.settings.toJson();
    final raw = jsonEncode({
      'format': SettingsBackupCodec.formatTag,
      'version': _version,
      'exported_at_ms': DateTime.now().millisecondsSinceEpoch,
      'sections': {
        for (final part in selected)
          part.name: part == BackupSection.phrases
              ? local.phrases
              : _select(prefs, part),
      },
    });
    decode(raw);
    return raw;
  }

  static SectionBackup decode(String raw) {
    try {
      _require(raw.length <= _limit && utf8.encode(raw).length <= _limit);
      final env = jsonDecode(raw) as Json;
      if (env['format'] != SettingsBackupCodec.formatTag) {
        throw const FormatException('请选择纸箱输入法设置备份');
      }
      final version = env['version'] as int;
      if (version != 1 && version != _version) {
        throw const FormatException('不支持此备份版本，请先更新应用');
      }
      final legacy = version == 1;
      final sections = <BackupSection>{};
      final merged = <String, dynamic>{};
      var phrases = <Json>[];
      if (legacy) {
        final body = env['settings'] as Json;
        _require(body['schema_version'] == BoximeSettings.currentSchemaVersion);
        _require(
          body.keys.toSet().containsAll({
            'appearance',
            'input',
            'toolbar',
            'feedback',
            'input_behavior',
            'geometry',
          }),
        );
        for (final part in _fields.keys) {
          final fields = _select(body, part);
          if (fields.isEmpty) continue;
          sections.add(part);
          merged.addAll(fields);
        }
      } else {
        _require(env.length == 4 && env['exported_at_ms'] is int);
        final parts = env['sections'] as Json;
        for (final item in parts.entries) {
          final part = BackupSection.values.byName(item.key);
          sections.add(part);
          if (part == BackupSection.phrases) {
            phrases = _validatePhrases(item.value as List);
          } else {
            final fields = item.value as Json;
            _require(setEquals(fields.keys.toSet(), _fields[part]));
            merged.addAll(fields);
          }
        }
      }
      _require(sections.isNotEmpty);
      final settings = BoximeSettings.fromJson(merged);
      _validateSettings(settings);
      final canonical = settings.toJson();
      _require(
        _matches(merged, {
          for (final part in sections)
            if (part != BackupSection.phrases) ..._select(canonical, part),
        }, partial: legacy),
      );
      if (legacy) {
        _require(_matches(merged['input'], canonical['input']));
        _require(_matches(merged['appearance'], canonical['appearance']));
      }
      return SectionBackup._(
        sections,
        settings,
        phrases,
        version,
        legacy ? _select(merged, BackupSection.settings) : null,
      );
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('备份格式无效，无法恢复');
    }
  }

  // Version 1 predates voice, handwriting and several input options. Missing
  // values in that format leave the corresponding local preferences untouched.
  Json _incoming(Json current) {
    final result = settings.toJson();
    if (_legacySettings != null) {
      Json overlay(Json base, Json patch) => {
        ...base,
        for (final entry in patch.entries)
          entry.key: entry.value is Json && base[entry.key] is Json
              ? overlay(base[entry.key] as Json, entry.value as Json)
              : entry.value,
      };
      result.addAll(
        overlay(_select(current, BackupSection.settings), _legacySettings),
      );
    }
    return result;
  }

  int conflicts(BackupSection part, BackupSnapshot local) {
    if (part == BackupSection.themes) {
      final old = {
        for (final theme in local.settings.customThemes) theme.id: theme,
      };
      return settings.customThemes
          .where((t) => old.containsKey(t.id) && old[t.id] != t)
          .length;
    }
    if (part == BackupSection.phrases) {
      final old = {for (final phrase in local.phrases) phrase['id']: phrase};
      return phrases
          .where((p) => old.containsKey(p['id']) && !mapEquals(old[p['id']], p))
          .length;
    }
    final old = local.settings.toJson();
    final incoming = _incoming(old);
    return _fields[part]!.where((k) => !_matches(old[k], incoming[k])).length;
  }

  Json changes(
    BackupSnapshot local,
    Set<BackupSection> selected, {
    required bool overwrite,
  }) {
    _require(selected.isNotEmpty && sections.containsAll(selected));
    final prefs = local.settings.toJson();
    final incoming = _incoming(prefs);
    for (final part in selected) {
      if (part != BackupSection.phrases) prefs.addAll(_select(incoming, part));
    }
    if (selected.contains(BackupSection.themes)) {
      final byId = {
        for (final item in local.settings.customThemes) item.id: item,
      };
      for (final theme in settings.customThemes) {
        if (overwrite || !byId.containsKey(theme.id)) byId[theme.id] = theme;
      }
      prefs['appearance']['custom_themes'] = [
        for (final theme in byId.values) theme.toJson(),
      ];
      _validateSettings(BoximeSettings.fromJson(prefs));
    }
    final command = <String, dynamic>{};
    if (!_matches(prefs, local.settings.toJson())) {
      command['json'] = jsonEncode(prefs);
      command['revision'] = local.revision;
    }
    if (selected.contains(BackupSection.phrases)) {
      final byId = {for (final row in local.phrases) row['id']: row};
      for (final phrase in phrases) {
        final id = phrase['id'];
        if (overwrite || !byId.containsKey(id)) byId[id] = phrase;
      }
      final merged = _validatePhrases(byId.values.toList());
      if (!_matches(merged, local.phrases)) {
        command['phrases'] = jsonEncode(merged);
        command['phraseRevision'] = local.phraseRevision;
      }
    }
    return command;
  }
}
