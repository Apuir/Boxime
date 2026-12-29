import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/engine.dart';
import '../models/settings.dart';

class SettingsEnvelope {
  final String? json;
  final int revision;

  const SettingsEnvelope({required this.json, required this.revision});
}

abstract interface class SettingsTransport {
  Future<SettingsEnvelope> load();
  Future<int> save(String encodedJson);
  Future<int> reset();
  Stream<SettingsEnvelope> get remoteUpdates;
  void dispose();
}

/// Bridges Dart settings persistence and cross-isolate broadcast via Android's
/// `com.boxime.ime/settings` channel, with graceful file fallback on Linux desktop.
class PlatformSettingsTransport implements SettingsTransport {
  static const channelName = 'com.boxime.ime/settings';
  final MethodChannel _channel = const MethodChannel(channelName);
  final StreamController<SettingsEnvelope> _updates = StreamController.broadcast();
  final String? desktopFilePath;
  int _desktopRev = 0;
  bool _disposed = false;

  PlatformSettingsTransport({this.desktopFilePath}) {
    if (Platform.isAndroid) {
      _channel.setMethodCallHandler(_handleIncoming);
    }
  }

  Future<void> _handleIncoming(MethodCall call) async {
    if (_disposed || call.method != 'onSettingsChanged') return;
    final args = call.arguments;
    if (args is Map) {
      final json = args['json'] as String?;
      final revision = (args['revision'] as num?)?.toInt() ?? 0;
      _updates.add(SettingsEnvelope(json: json, revision: revision));
    }
  }

  File? _resolveDesktopFile() {
    if (desktopFilePath != null && desktopFilePath!.isNotEmpty) {
      return File(desktopFilePath!);
    }
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return File('$home/.local/share/boxime/boxime_settings.json');
  }

  @override
  Future<SettingsEnvelope> load() async {
    if (Platform.isAndroid) {
      try {
        final raw = await _channel.invokeMapMethod<String, Object?>('loadSettings');
        if (raw != null) {
          return SettingsEnvelope(
            json: raw['json'] as String?,
            revision: (raw['revision'] as num?)?.toInt() ?? 0,
          );
        }
      } on MissingPluginException {
        // Fallback for tests or headless runtimes without Android host.
      }
      return const SettingsEnvelope(json: null, revision: 0);
    }
    final file = _resolveDesktopFile();
    if (file != null && await file.exists()) {
      try {
        final text = await file.readAsString();
        return SettingsEnvelope(json: text, revision: ++_desktopRev);
      } catch (_) {
        return const SettingsEnvelope(json: null, revision: 0);
      }
    }
    return const SettingsEnvelope(json: null, revision: 0);
  }

  @override
  Future<int> save(String encodedJson) async {
    if (Platform.isAndroid) {
      try {
        final raw = await _channel.invokeMapMethod<String, Object?>(
          'saveSettings',
          {'json': encodedJson},
        );
        return (raw?['revision'] as num?)?.toInt() ?? 0;
      } on MissingPluginException {
        return 0;
      }
    }
    final file = _resolveDesktopFile();
    if (file != null) {
      try {
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(encodedJson, flush: true);
        await tmp.rename(file.path);
      } catch (_) {
        // Non-fatal in sandboxed or read-only desktop environments.
      }
    }
    return ++_desktopRev;
  }

  @override
  Future<int> reset() async {
    if (Platform.isAndroid) {
      try {
        final raw = await _channel.invokeMapMethod<String, Object?>('resetSettings');
        return (raw?['revision'] as num?)?.toInt() ?? 0;
      } on MissingPluginException {
        return 0;
      }
    }
    final file = _resolveDesktopFile();
    if (file != null && await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
    }
    return ++_desktopRev;
  }

  @override
  Stream<SettingsEnvelope> get remoteUpdates => _updates.stream;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (Platform.isAndroid) {
      _channel.setMethodCallHandler(null);
    }
    _updates.close();
  }
}

/// Shared in-memory hub that simulates two independent isolates syncing through
/// a single native settings store in widget and unit tests.
class SharedMemorySettingsHub {
  String? _json;
  int _revision = 0;
  final Map<String, StreamController<SettingsEnvelope>> _peers = {};

  SettingsTransport connect(String origin) {
    return _HubTransport(this, origin);
  }

  void _register(String origin, StreamController<SettingsEnvelope> controller) {
    _peers[origin] = controller;
  }

  SettingsEnvelope _load() => SettingsEnvelope(json: _json, revision: _revision);

  int _save(String origin, String json) {
    if (_json == json) return _revision;
    _json = json;
    _revision += 1;
    final envelope = SettingsEnvelope(json: _json, revision: _revision);
    for (final entry in _peers.entries) {
      if (entry.key == origin || entry.value.isClosed) continue;
      entry.value.add(envelope);
    }
    return _revision;
  }

  int _reset(String origin) {
    _json = null;
    _revision += 1;
    final envelope = SettingsEnvelope(json: null, revision: _revision);
    for (final entry in _peers.entries) {
      if (entry.key == origin || entry.value.isClosed) continue;
      entry.value.add(envelope);
    }
    return _revision;
  }

  void _disconnect(String origin) {
    _peers.remove(origin);
  }
}

class _HubTransport implements SettingsTransport {
  final SharedMemorySettingsHub _hub;
  final String _origin;
  final StreamController<SettingsEnvelope> _controller = StreamController.broadcast();

  _HubTransport(this._hub, this._origin) {
    _hub._register(_origin, _controller);
  }

  @override
  Future<SettingsEnvelope> load() async => _hub._load();

  @override
  Future<int> save(String encodedJson) async => _hub._save(_origin, encodedJson);

  @override
  Future<int> reset() async => _hub._reset(_origin);

  @override
  Stream<SettingsEnvelope> get remoteUpdates => _controller.stream;

  @override
  void dispose() {
    _hub._disconnect(_origin);
    _controller.close();
  }
}

class BoximeSettingsStore extends ChangeNotifier {
  final SettingsTransport _transport;
  StreamSubscription<SettingsEnvelope>? _sub;
  Timer? _debounce;
  BoximeSettings _settings;
  int _revision = 0;
  String? _lastSerialized;
  bool _initialized = false;
  bool _disposed = false;

  BoximeSettingsStore({
    SettingsTransport? transport,
    BoximeSettings initial = const BoximeSettings(),
  })  : _transport = transport ?? PlatformSettingsTransport(),
        _settings = initial {
    _sub = _transport.remoteUpdates.listen(_applyRemote);
  }

  BoximeSettings get settings => _settings;
  int get revision => _revision;
  bool get initialized => _initialized;

  Future<void> initialize() async {
    final env = await _transport.load();
    if (_disposed) return;
    _initialized = true;
    if (env.json != null && env.revision >= _revision) {
      final decoded = _tryDecode(env.json!);
      if (decoded != null) {
        _revision = env.revision;
        _lastSerialized = env.json;
        if (decoded != _settings) {
          _settings = decoded;
          notifyListeners();
        }
      }
    }
  }

  void update(
    BoximeSettings Function(BoximeSettings current) mutate, {
    bool persistImmediately = true,
    Duration debounce = const Duration(milliseconds: 220),
  }) {
    if (_disposed) return;
    final next = mutate(_settings);
    if (next == _settings) return;
    _settings = next;
    notifyListeners();
    if (persistImmediately) {
      _debounce?.cancel();
      unawaited(_persistCurrent());
    } else {
      _debounce?.cancel();
      _debounce = Timer(debounce, () {
        if (!_disposed) unawaited(_persistCurrent());
      });
    }
  }

  Future<void> flush() async {
    _debounce?.cancel();
    if (!_disposed) {
      await _persistCurrent();
    }
  }

  Future<void> resetAll() async {
    if (_disposed) return;
    _debounce?.cancel();
    const defaults = BoximeSettings();
    _settings = defaults;
    _lastSerialized = null;
    notifyListeners();
    final rev = await _transport.reset();
    if (!_disposed && rev > _revision) {
      _revision = rev;
    }
  }

  Future<void> _persistCurrent() async {
    final encoded = jsonEncode(_settings.toJson());
    if (encoded == _lastSerialized) return;
    _lastSerialized = encoded;
    final rev = await _transport.save(encoded);
    if (!_disposed && rev > _revision) {
      _revision = rev;
    }
  }

  void _applyRemote(SettingsEnvelope envelope) {
    if (_disposed) return;
    if (envelope.revision > 0 && envelope.revision <= _revision) return;
    _revision = envelope.revision;
    if (envelope.json == null) {
      _lastSerialized = null;
      const defaults = BoximeSettings();
      if (_settings != defaults) {
        _settings = defaults;
        notifyListeners();
      }
      return;
    }
    if (envelope.json == _lastSerialized) return;
    final decoded = _tryDecode(envelope.json!);
    if (decoded == null) return;
    _lastSerialized = envelope.json;
    if (decoded != _settings) {
      _settings = decoded;
      notifyListeners();
    }
  }

  BoximeSettings? _tryDecode(String raw) {
    try {
      final parsed = jsonDecode(raw);
      if (parsed is Json) {
        return BoximeSettings.fromJson(parsed);
      }
    } catch (_) {
      // Ignore corrupt payloads cleanly; preserve current valid settings.
    }
    return null;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _debounce?.cancel();
    _sub?.cancel();
    _transport.dispose();
    super.dispose();
  }
}
