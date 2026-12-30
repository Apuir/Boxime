import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

@immutable
class HandwritingStrokePoint {
  final double x;
  final double y;
  final int t;

  const HandwritingStrokePoint(this.x, this.y, this.t);

  Map<String, dynamic> toJson() => {'x': x, 'y': y, 't': t};
}

@immutable
class HandwritingCandidate {
  final String text;
  final String pinyin;

  const HandwritingCandidate({required this.text, this.pinyin = ''});

  factory HandwritingCandidate.fromMap(Map<Object?, Object?> map) => HandwritingCandidate(
        text: map['text']?.toString() ?? '',
        pinyin: map['pinyin']?.toString() ?? '',
      );
}

@immutable
class HandwritingModelStatus {
  final bool ready;
  final bool downloading;
  final String modelTag;
  final int diskBytes;
  final String? error;

  const HandwritingModelStatus({
    this.ready = false,
    this.downloading = false,
    this.modelTag = 'zh-Hani-CN',
    this.diskBytes = 0,
    this.error,
  });

  factory HandwritingModelStatus.fromMap(Map<Object?, Object?>? map) {
    if (map == null) return const HandwritingModelStatus();
    return HandwritingModelStatus(
      ready: map['ready'] as bool? ?? false,
      downloading: map['downloading'] as bool? ?? false,
      modelTag: map['modelTag']?.toString() ?? 'zh-Hani-CN',
      diskBytes: (map['diskBytes'] as num?)?.toInt() ?? 0,
      error: map['error']?.toString(),
    );
  }
}

typedef HandwritingRecognizerCallback = Future<List<HandwritingCandidate>> Function(
  List<List<HandwritingStrokePoint>> strokes,
  double width,
  double height,
  String preContext,
);

/// Bridges Google ML Kit Digital Ink Recognition & tone-marked pinyin lookup.
class BoximeHandwritingService extends ChangeNotifier {
  static const MethodChannel _channel = MethodChannel('com.boxime.ime/handwriting');

  final bool _bindPlatform;
  final HandwritingRecognizerCallback? _mockRecognizer;
  HandwritingModelStatus _status;
  bool _disposed = false;

  BoximeHandwritingService({
    bool bindPlatform = true,
    HandwritingModelStatus? initialStatus,
    HandwritingRecognizerCallback? mockRecognizer,
  })  : _bindPlatform = bindPlatform,
        _mockRecognizer = mockRecognizer,
        _status = initialStatus ?? const HandwritingModelStatus() {
    if (_bindPlatform) {
      _channel.setMethodCallHandler(_handlePlatformCall);
    }
  }

  HandwritingModelStatus get status => _status;

  Future<void> _handlePlatformCall(MethodCall call) async {
    if (_disposed) return;
    if (call.method == 'handwritingStatusChanged' && call.arguments is Map) {
      _status = HandwritingModelStatus.fromMap(call.arguments as Map<Object?, Object?>);
      notifyListeners();
    }
  }

  Future<HandwritingModelStatus> refreshStatus() async {
    if (!_bindPlatform) return _status;
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('getStatus');
      if (!_disposed && raw != null) {
        _status = HandwritingModelStatus.fromMap(raw);
        notifyListeners();
      }
    } on MissingPluginException {
      // Desktop / headless test environment.
    } catch (_) {}
    return _status;
  }

  Future<HandwritingModelStatus> downloadModel() async {
    if (!_bindPlatform) {
      _status = const HandwritingModelStatus(ready: true, diskBytes: 20 * 1024 * 1024);
      notifyListeners();
      return _status;
    }
    try {
      _status = HandwritingModelStatus(
        ready: _status.ready,
        downloading: true,
        modelTag: _status.modelTag,
        diskBytes: _status.diskBytes,
      );
      notifyListeners();
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('downloadModel');
      if (!_disposed && raw != null) {
        _status = HandwritingModelStatus.fromMap(raw);
        notifyListeners();
      }
    } on MissingPluginException {
      // Ignore in headless tests.
    } catch (e) {
      if (!_disposed) {
        _status = HandwritingModelStatus(
          ready: false,
          downloading: false,
          modelTag: _status.modelTag,
          diskBytes: _status.diskBytes,
          error: '$e',
        );
        notifyListeners();
      }
    }
    return _status;
  }

  Future<HandwritingModelStatus> deleteModel() async {
    if (!_bindPlatform) {
      _status = const HandwritingModelStatus(ready: false, diskBytes: 0);
      notifyListeners();
      return _status;
    }
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('deleteModel');
      if (!_disposed && raw != null) {
        _status = HandwritingModelStatus.fromMap(raw);
        notifyListeners();
      }
    } on MissingPluginException {
      // Ignore in headless tests.
    } catch (_) {}
    return _status;
  }

  Future<List<HandwritingCandidate>> recognize({
    required List<List<HandwritingStrokePoint>> strokes,
    required double width,
    required double height,
    String preContext = '',
  }) async {
    if (strokes.isEmpty) return const [];
    if (_mockRecognizer != null) {
      return _mockRecognizer(strokes, width, height, preContext);
    }
    if (!_bindPlatform) return const [];
    try {
      final payload = [
        for (final s in strokes) [for (final p in s) p.toJson()],
      ];
      final raw = await _channel.invokeMethod<List<Object?>>('recognize', {
        'strokes': payload,
        'width': width,
        'height': height,
        'preContext': preContext,
      });
      if (raw == null) return const [];
      return [
        for (final entry in raw)
          if (entry is Map) HandwritingCandidate.fromMap(entry),
      ];
    } on MissingPluginException {
      return const [];
    } catch (_) {
      return const [];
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
