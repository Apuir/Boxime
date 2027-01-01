import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';

import '../models/settings.dart';

@immutable
class VoiceModelStatus {
  final bool permissionGranted;
  final bool modelReady;
  final bool managed;
  final bool downloading;
  final double downloadProgress;
  final bool listening;
  final String modelDir;
  final int diskBytes;
  final String provider;
  final String? error;

  const VoiceModelStatus({
    this.permissionGranted = false,
    this.modelReady = false,
    this.managed = false,
    this.downloading = false,
    this.downloadProgress = 0.0,
    this.listening = false,
    this.modelDir = '',
    this.diskBytes = 0,
    this.provider = '',
    this.error,
  });

  factory VoiceModelStatus.fromMap(Map<Object?, Object?>? map) {
    if (map == null) return const VoiceModelStatus();
    return VoiceModelStatus(
      permissionGranted: map['permissionGranted'] as bool? ?? false,
      modelReady: map['modelReady'] as bool? ?? false,
      managed: map['managed'] as bool? ?? false,
      downloading: map['downloading'] as bool? ?? false,
      downloadProgress: (map['downloadProgress'] as num?)?.toDouble() ?? 0.0,
      listening: map['listening'] as bool? ?? false,
      modelDir: map['modelDir']?.toString() ?? '',
      diskBytes: (map['diskBytes'] as num?)?.toInt() ?? 0,
      provider: map['provider']?.toString() ?? '',
      error: map['error']?.toString(),
    );
  }

  VoiceModelStatus withRecording(bool value) => VoiceModelStatus(
    permissionGranted: permissionGranted,
    modelReady: modelReady,
    managed: managed,
    downloading: downloading,
    downloadProgress: downloadProgress,
    listening: value,
    modelDir: modelDir,
    diskBytes: diskBytes,
    provider: provider,
    error: error,
  );
}

class BoximeVoiceService extends ChangeNotifier {
  static const _channel = MethodChannel('com.boxime.ime/voice');
  static const _quiet = <double>[0, 0, 0, 0, 0, 0, 0, 0];
  // The playground and settings pages share one messenger. Only the owner gets text.
  static final _clients = <BoximeVoiceService>{};
  static int _serial = 0;
  final bool _bindPlatform;
  VoiceModelStatus _status;
  int? _session;
  int? _window;
  bool _disposed = false;
  bool _review = false;
  bool _finishing = false;
  String _prefix = '';
  double _rms = 0.0;
  List<double> _bands = _quiet;
  String _partialText = '';
  String? _lastError;
  ValueChanged<String>? onFinalText;
  VoidCallback? onCancelled;

  BoximeVoiceService({bool bindPlatform = true, VoiceModelStatus? initialStatus})
    : _bindPlatform = bindPlatform,
      _status = initialStatus ?? const VoiceModelStatus() {
    if (_bindPlatform) {
      if (_clients.isEmpty) _channel.setMethodCallHandler(_dispatch);
      _clients.add(this);
    }
  }

  VoiceModelStatus get status => _status;
  double get rms => _rms;
  List<double> get bands => _bands;
  String get partialText => _partialText;
  String? get lastError => _lastError ?? _status.error;
  bool get isListening => _status.listening;
  bool get pending => _session != null;
  bool get finishing => _finishing;

  static Future<void> _dispatch(MethodCall call) async {
    final map = call.arguments;
    if (map is! Map) return;
    for (final client in _clients.toList()) {
      if (client._disposed) continue;
      if (call.method == 'voiceStatusChanged') {
        client._update(VoiceModelStatus.fromMap(map));
      } else if (call.method == 'voiceEvent' &&
          client._session != null &&
          client._session == map['session']) {
        client._event(map);
      }
    }
  }

  void _update(VoiceModelStatus status) {
    _status = status.withRecording(pending && status.listening);
    if (!_status.listening) {
      _rms = 0;
      _bands = _quiet;
    }
    if (!_disposed) notifyListeners();
  }

  void _end() {
    _session = null;
    _prefix = '';
    _finishing = false;
    _update(_status);
  }

  void _event(Map<Object?, Object?> map) {
    switch (map['type']) {
      case 'started':
        _update(_status.withRecording(true));
      case 'level':
        _rms = (map['rms'] as num?)?.toDouble() ?? 0.0;
        final raw = map['bands'];
        if (raw is List && raw.length == 8) {
          _bands = [for (final v in raw) (v as num).toDouble()];
        }
        notifyListeners();
      case 'partial':
        _partialText = _prefix + (map['text']?.toString() ?? '');
        notifyListeners();
      case 'final':
        final text = (_prefix + (map['text']?.toString() ?? '')).trim();
        _partialText = text;
        if (text.isEmpty) _lastError = '没有听清，请再说一次';
        final commit = !_review;
        _end();
        if (!_disposed && text.isNotEmpty && commit && _partialText == text) {
          onFinalText?.call(text);
        }
      case 'cancelled':
        _partialText = '';
        _end();
        onCancelled?.call();
      case 'error':
        _lastError = map['message']?.toString() ?? '语音识别出错';
        _partialText = _prefix;
        _end();
    }
  }

  Future<void> _command(String method) async {
    if (_disposed) return;
    if (!_bindPlatform) {
      if (method != 'getStatus') {
        _lastError = '当前环境没有可用的离线语音服务';
        notifyListeners();
      }
      return;
    }
    _lastError = null;
    try {
      final raw = await _channel.invokeMethod<Object?>(method);
      if (!_disposed && raw is Map) {
        if (method == 'getStatus') _window = (raw['window'] as num?)?.toInt();
        _update(VoiceModelStatus.fromMap(raw));
      }
    } on MissingPluginException {
      _lastError = '当前环境没有可用的离线语音服务';
    } on PlatformException catch (e) {
      _lastError = e.message ?? '语音服务暂时不可用，请重试';
    }
    if (!_disposed && _lastError != null) notifyListeners();
  }

  Future<VoiceModelStatus> refreshStatus() async {
    await _command('getStatus');
    return _status;
  }

  Future<void> requestPermission() => _command('requestPermission');
  Future<void> downloadModel() => _command('downloadModel');
  Future<void> importModel() => _command('importModel');
  Future<void> deleteModel() => _command('deleteModel');

  Future<bool> startListening(VoiceSettings settings) async {
    if (_disposed ||
        pending ||
        _status.downloading ||
        !_status.permissionGranted ||
        !_status.modelReady)
      return false;
    _prefix = _partialText;
    _lastError = null;
    _review = false;
    final id = _session = ++_serial;
    if (!_bindPlatform) {
      _event(const {'type': 'started'});
      return true;
    }
    notifyListeners();
    try {
      final accepted = await _channel.invokeMethod<bool>('startListening', {
        'session': id,
        'window': _window,
        'silenceTimeoutMs': settings.silenceTimeoutMs,
        'autoStopOnSilence': settings.autoStopOnSilence,
        'autoPunctuation': settings.autoPunctuation,
      });
      if (accepted == true) return _session == id;
    } on MissingPluginException {
      if (_session == id) _lastError = '语音服务不可用';
    } on PlatformException catch (e) {
      if (_session == id) _lastError = e.message;
    }
    if (_session == id) {
      _lastError ??= '无法打开麦克风，请重试';
      _end();
    }
    return false;
  }

  Future<void> stopListening({bool commit = true, bool review = false}) async {
    final id = _session;
    if (id == null || (commit && _finishing)) return;
    _review = review;
    if (!commit) {
      // Invalidate first. A queued native final may arrive before the stop acknowledgement.
      _partialText = '';
      _end();
    } else {
      _finishing = true;
      if (!_disposed) notifyListeners();
    }
    if (!_bindPlatform) {
      if (commit) _event({'type': 'final', 'text': _partialText.substring(_prefix.length)});
      return;
    }
    try {
      await _channel.invokeMethod<void>('stopListening', {'commit': commit, 'session': id});
    } on MissingPluginException {
      if (_session == id) _end();
    } on PlatformException {
      if (_session == id) {
        _lastError = '语音服务连接中断';
        _end();
      }
    }
  }

  void clearPartialText() {
    if (pending) unawaited(stopListening(commit: false));
    if (_partialText.isEmpty) return;
    _partialText = '';
    if (!_disposed) notifyListeners();
  }

  void deleteLastCharacter() {
    if (pending || _partialText.isEmpty) return;
    _partialText = _partialText.characters.skipLast(1).toString();
    notifyListeners();
  }

  @visibleForTesting
  void debugEmitPartial(String text, {double rms = 0.5}) {
    _partialText = text;
    _rms = rms;
    _bands = List<double>.filled(8, rms);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stopListening(commit: false));
    if (_bindPlatform) {
      _clients.remove(this);
      if (_clients.isEmpty) _channel.setMethodCallHandler(null);
    }
    super.dispose();
  }
}
