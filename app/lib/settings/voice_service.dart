import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/settings.dart';

@immutable
class VoiceModelStatus {
  final bool permissionGranted;
  final bool modelReady;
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
      downloading: map['downloading'] as bool? ?? false,
      downloadProgress: (map['downloadProgress'] as num?)?.toDouble() ?? 0.0,
      listening: map['listening'] as bool? ?? false,
      modelDir: map['modelDir']?.toString() ?? '',
      diskBytes: (map['diskBytes'] as num?)?.toInt() ?? 0,
      provider: map['provider']?.toString() ?? '',
      error: map['error']?.toString(),
    );
  }
}

/// Bridges Sherpa-ONNX offline streaming voice recognition and live waveform/spectrum telemetry.
class BoximeVoiceService extends ChangeNotifier {
  static const MethodChannel _channel = MethodChannel('com.boxime.ime/voice');

  final bool _bindPlatform;
  VoiceModelStatus _status;
  double _rms = 0.0;
  List<double> _bands = const [0, 0, 0, 0, 0, 0, 0, 0];
  String _partialText = '';
  String? _lastError;
  ValueChanged<String>? onFinalText;
  VoidCallback? onCancelled;
  bool _disposed = false;

  BoximeVoiceService({
    bool bindPlatform = true,
    VoiceModelStatus? initialStatus,
  })  : _bindPlatform = bindPlatform,
        _status = initialStatus ?? const VoiceModelStatus() {
    if (_bindPlatform) {
      _channel.setMethodCallHandler(_handlePlatformCall);
    }
  }

  VoiceModelStatus get status => _status;
  double get rms => _rms;
  List<double> get bands => _bands;
  String get partialText => _partialText;
  String? get lastError => _lastError ?? _status.error;
  bool get isListening => _status.listening;

  Future<void> _handlePlatformCall(MethodCall call) async {
    if (_disposed) return;
    if (call.method == 'voiceStatusChanged' && call.arguments is Map) {
      _status = VoiceModelStatus.fromMap(call.arguments as Map<Object?, Object?>);
      if (!_status.listening) {
        _rms = 0.0;
        _bands = const [0, 0, 0, 0, 0, 0, 0, 0];
      }
      notifyListeners();
    } else if (call.method == 'voiceEvent' && call.arguments is Map) {
      final map = call.arguments as Map<Object?, Object?>;
      switch (map['type']?.toString()) {
        case 'started':
          _lastError = null;
          _partialText = '';
          notifyListeners();
        case 'level':
          _rms = (map['rms'] as num?)?.toDouble() ?? 0.0;
          final rawBands = map['bands'];
          if (rawBands is List && rawBands.length == 8) {
            _bands = [for (final v in rawBands) (v as num).toDouble()];
          }
          notifyListeners();
        case 'partial':
          _partialText = map['text']?.toString() ?? '';
          notifyListeners();
        case 'final':
          final text = (map['text']?.toString() ?? '').trim();
          _partialText = text;
          _rms = 0.0;
          _bands = const [0, 0, 0, 0, 0, 0, 0, 0];
          notifyListeners();
          if (text.isNotEmpty) {
            onFinalText?.call(text);
          }
        case 'cancelled':
          _partialText = '';
          _rms = 0.0;
          _bands = const [0, 0, 0, 0, 0, 0, 0, 0];
          notifyListeners();
          onCancelled?.call();
        case 'error':
          _lastError = map['message']?.toString() ?? '语音识别出错';
          _rms = 0.0;
          notifyListeners();
      }
    }
  }

  Future<VoiceModelStatus> refreshStatus() async {
    if (!_bindPlatform) return _status;
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('getStatus');
      if (!_disposed && raw != null) {
        _status = VoiceModelStatus.fromMap(raw);
        notifyListeners();
      }
    } on MissingPluginException {
      // Ignore in headless tests.
    } catch (_) {}
    return _status;
  }

  Future<void> requestPermission() async {
    if (!_bindPlatform) return;
    try {
      await _channel.invokeMethod<void>('requestPermission');
    } on MissingPluginException {
      // Ignore in headless tests.
    } catch (_) {}
  }

  Future<void> downloadModel() async {
    if (!_bindPlatform) {
      _status = VoiceModelStatus(
        permissionGranted: _status.permissionGranted,
        modelReady: true,
        diskBytes: 85 * 1024 * 1024,
        provider: 'sherpa-onnx',
      );
      notifyListeners();
      return;
    }
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('downloadModel');
      if (!_disposed && raw != null) {
        _status = VoiceModelStatus.fromMap(raw);
        notifyListeners();
      }
    } on MissingPluginException {
      // Ignore in headless tests.
    } catch (_) {}
  }

  Future<void> deleteModel() async {
    if (!_bindPlatform) {
      _status = VoiceModelStatus(permissionGranted: _status.permissionGranted, modelReady: false);
      notifyListeners();
      return;
    }
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('deleteModel');
      if (!_disposed && raw != null) {
        _status = VoiceModelStatus.fromMap(raw);
        notifyListeners();
      }
    } on MissingPluginException {
      // Ignore in headless tests.
    } catch (_) {}
  }

  Future<bool> startListening(VoiceSettings settings) async {
    _partialText = '';
    _lastError = null;
    if (!_bindPlatform) {
      _status = VoiceModelStatus(
        permissionGranted: _status.permissionGranted,
        modelReady: _status.modelReady,
        listening: _status.permissionGranted && _status.modelReady,
        provider: _status.provider,
      );
      notifyListeners();
      return _status.listening;
    }
    try {
      final started = await _channel.invokeMethod<bool>('startListening', {
        'silenceTimeoutMs': settings.silenceTimeoutMs,
        'autoStopOnSilence': settings.autoStopOnSilence,
        'autoPunctuation': settings.autoPunctuation,
      });
      await refreshStatus();
      return started ?? false;
    } on MissingPluginException {
      return false;
    } catch (e) {
      _lastError = '$e';
      notifyListeners();
      return false;
    }
  }

  Future<void> stopListening({bool commit = true}) async {
    if (!_bindPlatform) {
      final pending = _partialText.trim();
      _status = VoiceModelStatus(
        permissionGranted: _status.permissionGranted,
        modelReady: _status.modelReady,
        listening: false,
        provider: _status.provider,
      );
      _rms = 0.0;
      notifyListeners();
      if (commit && pending.isNotEmpty) {
        onFinalText?.call(pending);
      } else if (!commit) {
        _partialText = '';
        onCancelled?.call();
      }
      return;
    }
    try {
      await _channel.invokeMethod<void>('stopListening', {'commit': commit});
    } on MissingPluginException {
      // Ignore in headless tests.
    } catch (_) {}
  }

  void clearPartialText() {
    _partialText = '';
    notifyListeners();
  }

  /// Test helper to inject simulated partial speech text in widget tests.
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
    if (_bindPlatform) {
      _channel.setMethodCallHandler(null);
    }
    super.dispose();
  }
}
