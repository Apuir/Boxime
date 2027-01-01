import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../ffi/boxime_ffi.dart';

@immutable
class SchemeItem {
  final String id;
  final String schemaId;
  final String name;
  final String kind; // rime_schema | bxlex
  final String path;
  final String compiledPath;
  final String relativePath;
  final int sizeBytes;
  final bool compiledReady;
  final bool active;

  const SchemeItem({
    required this.id,
    this.schemaId = '',
    required this.name,
    required this.kind,
    required this.path,
    this.compiledPath = '',
    this.relativePath = '',
    this.sizeBytes = 0,
    this.compiledReady = false,
    this.active = false,
  });

  factory SchemeItem.fromMap(Map<Object?, Object?> map) {
    return SchemeItem(
      id: map['id']?.toString() ?? '',
      schemaId: map['schemaId']?.toString() ?? '',
      name: map['name']?.toString() ?? '',
      kind: map['kind']?.toString() ?? 'rime_schema',
      path: map['path']?.toString() ?? '',
      compiledPath: map['compiledPath']?.toString() ?? '',
      relativePath: map['relativePath']?.toString() ?? '',
      sizeBytes: (map['sizeBytes'] as num?)?.toInt() ?? 0,
      compiledReady: map['compiledReady'] as bool? ?? false,
      active: map['active'] as bool? ?? false,
    );
  }
}

@immutable
class SchemeFileEntry {
  final String name;
  final String relativePath;
  final bool isDir;
  final int sizeBytes;
  final int modifiedMs;

  const SchemeFileEntry({
    required this.name,
    required this.relativePath,
    required this.isDir,
    required this.sizeBytes,
    required this.modifiedMs,
  });

  factory SchemeFileEntry.fromMap(Map<Object?, Object?> map) {
    return SchemeFileEntry(
      name: map['name']?.toString() ?? '',
      relativePath: map['relativePath']?.toString() ?? '',
      isDir: map['isDir'] as bool? ?? false,
      sizeBytes: (map['sizeBytes'] as num?)?.toInt() ?? 0,
      modifiedMs: (map['modifiedMs'] as num?)?.toInt() ?? 0,
    );
  }
}

@immutable
class SchemeStatus {
  final String rootDir;
  final String buildDir;
  final String defaultSchemaId;
  final String defaultSchemaName;
  final String compiledOutPath;
  final String activeSchemeId;
  final String activeSchemeName;
  final String activeLexiconPath;
  final String emojiMapPath;
  final int dictYamlCount;
  final int openccEmojiCount;
  final int lastDeployMs;
  final List<SchemeItem> schemes;

  const SchemeStatus({
    this.rootDir = '',
    this.buildDir = '',
    this.defaultSchemaId = '',
    this.defaultSchemaName = '',
    this.compiledOutPath = '',
    this.activeSchemeId = '',
    this.activeSchemeName = 'Rime 方案',
    this.activeLexiconPath = '',
    this.emojiMapPath = '',
    this.dictYamlCount = 0,
    this.openccEmojiCount = 0,
    this.lastDeployMs = 0,
    this.schemes = const [],
  });

  factory SchemeStatus.fromMap(Map<Object?, Object?> map) {
    final rawSchemes = map['schemes'];
    final parsed = <SchemeItem>[];
    if (rawSchemes is List) {
      for (final item in rawSchemes) {
        if (item is Map) parsed.add(SchemeItem.fromMap(item));
      }
    }
    return SchemeStatus(
      rootDir: map['rootDir']?.toString() ?? '',
      buildDir: map['buildDir']?.toString() ?? '',
      defaultSchemaId: map['defaultSchemaId']?.toString() ?? '',
      defaultSchemaName: map['defaultSchemaName']?.toString() ?? '',
      compiledOutPath: map['compiledOutPath']?.toString() ?? '',
      activeSchemeId: map['activeSchemeId']?.toString() ?? '',
      activeSchemeName: map['activeSchemeName']?.toString() ?? 'Rime 方案',
      activeLexiconPath: map['activeLexiconPath']?.toString() ?? '',
      emojiMapPath: map['emojiMapPath']?.toString() ?? '',
      dictYamlCount: (map['dictYamlCount'] as num?)?.toInt() ?? 0,
      openccEmojiCount: (map['openccEmojiCount'] as num?)?.toInt() ?? 0,
      lastDeployMs: (map['lastDeployMs'] as num?)?.toInt() ?? 0,
      schemes: List.unmodifiable(parsed),
    );
  }
}

@immutable
class SchemeBackupPreview {
  final String token;
  final int count;
  final int bytes;
  final int added;
  final int conflicts;
  final List<String> examples;

  SchemeBackupPreview.fromMap(Map<String, Object?> map)
      : token = map['token'] as String,
        count = map['count'] as int,
        bytes = map['bytes'] as int,
        added = map['added'] as int,
        conflicts = map['conflicts'] as int,
        examples = List.unmodifiable((map['examples'] as List).cast<String>());
}

class BoximeSchemeStore extends ChangeNotifier {
  static const _channel = MethodChannel('com.boxime.ime/schemes');

  final bool _bindPlatform;
  SchemeStatus _status = const SchemeStatus();
  bool _deploying = false;
  bool _disposed = false;
  int _statusVersion = 0;
  void Function(String lexiconPath, String emojiMapPath)? onSchemeReloaded;

  BoximeSchemeStore({bool? bindPlatform})
      : _bindPlatform = bindPlatform ?? Platform.isAndroid {
    if (_bindPlatform) {
      _channel.setMethodCallHandler(_handleCall);
    }
  }

  SchemeStatus get status => _status;
  bool get deploying => _deploying;

  Future<dynamic> _handleCall(MethodCall call) async {
    if (call.method == 'schemeReloaded' && call.arguments is Map) {
      final map = call.arguments as Map<Object?, Object?>;
      final lex = map['lexiconPath']?.toString() ?? '';
      final emoji = map['emojiMapPath']?.toString() ?? '';
      onSchemeReloaded?.call(lex, emoji);
      unawaited(refresh());
    }
  }

  Future<void> refresh() async {
    if (!_bindPlatform || _disposed) return;
    final version = _statusVersion;
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('getStatus');
      if (!_disposed && version == _statusVersion && raw != null) {
        _status = SchemeStatus.fromMap(raw);
        notifyListeners();
      }
    } on MissingPluginException {
      // Non-Android / unit test environment.
    }
  }

  /// Automatically compiles the active/default Rime schema from `<externalFilesDir>/rime/`
  /// into `rime/build/<schemaId>.bxlex` when no compiled lexicon exists yet (e.g. first launch
  /// right after extracting the Rime directory tree).
  Future<bool> ensureDeployedIfNeeded({bool force = false}) async {
    if (!_bindPlatform || _deploying) return false;
    await refresh();
    if (_disposed || _deploying) return false;
    final s = _status;
    if (s.rootDir.isEmpty || s.dictYamlCount <= 0) return false;
    // Android only reports a path for an existing, non-empty lexicon.
    if (s.activeLexiconPath.isNotEmpty && !force) return false;

    final activeItem = s.schemes.where((e) => e.active && e.kind == 'rime_schema').firstOrNull ??
        s.schemes.where((e) => e.kind == 'rime_schema').firstOrNull;
    final schemaId = activeItem?.schemaId.isNotEmpty == true
        ? activeItem!.schemaId
        : (s.defaultSchemaId.isNotEmpty ? s.defaultSchemaId : null);
    final schemeId = activeItem?.id.isNotEmpty == true
        ? activeItem!.id
        : (schemaId != null ? 'schema:$schemaId' : 'user');
    final schemeName = activeItem?.name.isNotEmpty == true
        ? activeItem!.name
        : (s.defaultSchemaName.isNotEmpty ? s.defaultSchemaName : 'Rime 方案');
    final outPath = activeItem?.compiledPath.isNotEmpty == true
        ? activeItem!.compiledPath
        : s.compiledOutPath;
    if (outPath.isEmpty) return false;

    _deploying = true;
    notifyListeners();
    try {
      final res = await NativeBoximeBridge.compileLexiconDirAsync(
        s.rootDir,
        outPath,
        schemaId: schemaId,
      );
      if (!_disposed && res['ok'] == true) {
        await activateScheme(
          id: schemeId,
          name: schemeName,
          lexiconPath: outPath,
        );
        return true;
      }
      return false;
    } finally {
      _deploying = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<List<SchemeFileEntry>> listFiles(String relativePath) async {
    if (!_bindPlatform) return const [];
    try {
      final raw = await _channel.invokeListMethod<Object?>(
        'listFiles',
        {'path': relativePath},
      );
      if (raw == null) return const [];
      return [
        for (final entry in raw)
          if (entry is Map) SchemeFileEntry.fromMap(entry),
      ];
    } on MissingPluginException {
      return const [];
    }
  }

  Future<String> readFile(String relativePath) async {
    if (!_bindPlatform) return '';
    return await _channel.invokeMethod<String>('readFile', {'path': relativePath}) ?? '';
  }

  Future<bool> writeFile(String relativePath, String content) async {
    if (!_bindPlatform) return false;
    return await _channel.invokeMethod<bool>('writeFile', {
          'path': relativePath,
          'content': content,
        }) ??
        false;
  }

  Future<bool> deleteFile(String relativePath) async {
    if (!_bindPlatform) return false;
    final ok = await _channel.invokeMethod<bool>('deleteFile', {'path': relativePath}) ?? false;
    if (ok) await refresh();
    return ok;
  }

  Future<bool> createDir(String relativePath) async {
    if (!_bindPlatform) return false;
    return await _channel.invokeMethod<bool>('createDir', {'path': relativePath}) ?? false;
  }

  Future<bool> openInFileManager() async {
    if (!_bindPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('openInFileManager') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> openFileExternal(String relativePath) async {
    if (!_bindPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('openFileExternal', {'path': relativePath}) ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<Map<String, Object?>> importFile() async {
    if (!_bindPlatform) return const {'ok': false, 'error': '仅支持 Android 设备'};
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('importFile');
      await refresh();
      return raw ?? const {'ok': false};
    } on MissingPluginException {
      return const {'ok': false};
    }
  }

  Future<Map<String, Object?>> importFolder() async {
    if (!_bindPlatform) return const {'ok': false, 'error': '仅支持 Android 设备'};
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('importFolder');
      await refresh();
      return raw ?? const {'ok': false};
    } on MissingPluginException {
      return const {'ok': false};
    }
  }

  Future<int?> exportBackup() => _channel.invokeMethod<int>('exportBackup');

  Future<SchemeBackupPreview?> previewBackup({bool starter = false}) async {
    final map = await _channel.invokeMapMethod<String, Object?>(
      starter ? 'previewStarter' : 'previewBackup',
    );
    return map == null ? null : SchemeBackupPreview.fromMap(map);
  }

  // Null releases the staged files. False only installs new paths.
  Future<int> finishBackup(SchemeBackupPreview preview, bool? overwrite) async {
    final count = await _channel.invokeMethod<int>('finishBackup', {
      'token': preview.token,
      'overwrite': overwrite,
    });
    if (count == null) throw StateError('无法确认恢复结果');
    return count;
  }

  Future<void> activateScheme({
    required String id,
    required String name,
    required String lexiconPath,
  }) async {
    if (!_bindPlatform) return;
    final raw = await _channel.invokeMapMethod<Object?, Object?>('activateScheme', {
      'id': id,
      'name': name,
      'lexiconPath': lexiconPath,
    });
    if (!_disposed && raw != null) {
      _statusVersion++;
      _status = SchemeStatus.fromMap(raw);
      notifyListeners();
    }
  }

  Future<void> reloadEngine() async {
    if (!_bindPlatform) return;
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('reloadEngine');
      if (!_disposed && raw != null) {
        _statusVersion++;
        _status = SchemeStatus.fromMap(raw);
        notifyListeners();
      }
    } on MissingPluginException {
      // Non-Android / unit test environment.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (_bindPlatform) {
      _channel.setMethodCallHandler(null);
    }
    super.dispose();
  }
}
