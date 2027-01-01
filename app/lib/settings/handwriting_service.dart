import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'stroke_backend.dart';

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

typedef HandwritingRecognizerCallback =
    Future<List<HandwritingCandidate>> Function(
      List<List<HandwritingStrokePoint>> strokes,
      double width,
      double height,
      String preContext,
    );

typedef StrokeMatches = ({String code, bool corrected, List<HandwritingCandidate> candidates});

/// ML Kit and the local stroke dictionary can be used independently.

class BoximeHandwritingService extends ChangeNotifier {
  static const MethodChannel _channel = MethodChannel('com.boxime.ime/handwriting');

  static final _clients = <BoximeHandwritingService>{};
  StrokeBackend? _backend;
  final bool _bindPlatform;
  final HandwritingRecognizerCallback? _mockRecognizer;
  HandwritingModelStatus _status;
  bool _disposed = false;

  BoximeHandwritingService({
    bool bindPlatform = true,
    HandwritingModelStatus? initialStatus,
    HandwritingRecognizerCallback? mockRecognizer,
    StrokeBackend? strokeBackend,
  }) : _bindPlatform = bindPlatform,
       _mockRecognizer = mockRecognizer,
       _backend = strokeBackend,
       _status = initialStatus ?? const HandwritingModelStatus() {
    if (_bindPlatform) {
      if (_clients.isEmpty) _channel.setMethodCallHandler(_handlePlatformCall);
      _clients.add(this);
    }
  }

  HandwritingModelStatus get status => _status;
  static Future<void> _handlePlatformCall(MethodCall call) async {
    if (call.method != 'handwritingStatusChanged' || call.arguments is! Map) return;
    final status = HandwritingModelStatus.fromMap(call.arguments as Map<Object?, Object?>);
    for (final client in _clients.toList()) {
      client._setStatus(status);
    }
  }

  void _setStatus(HandwritingModelStatus value) {
    if (_disposed) return;
    _status = value;
    notifyListeners();
  }

  void _unavailable([String? message]) {
    _setStatus(HandwritingModelStatus(error: message ?? '中文手写服务不可用，可切换至离线笔画'));
  }

  Future<HandwritingModelStatus> _action(String method) async {
    if (_disposed) return _status;
    if (!_bindPlatform) {
      if (method != 'getStatus') _unavailable();
      return _status;
    }
    if (method == 'downloadModel') {
      _setStatus(HandwritingModelStatus(ready: _status.ready, downloading: true));
    }
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(method);
      raw == null ? _unavailable() : _setStatus(HandwritingModelStatus.fromMap(raw));
    } on MissingPluginException {
      _unavailable();
    } on PlatformException catch (e) {
      _unavailable(e.message);
    }
    return _status;
  }

  Future<HandwritingModelStatus> refreshStatus() => _action('getStatus');
  Future<HandwritingModelStatus> downloadModel() => _action('downloadModel');
  Future<HandwritingModelStatus> deleteModel() => _action('deleteModel');

  Future<StrokeMatches?> lookupStrokes({
    String code = '',
    List<List<HandwritingStrokePoint>> strokes = const [],
    String? character,
  }) async {
    try {
      if (_backend == null && _bindPlatform) {
        final root = await _channel.invokeMethod<String>('getStrokeRoot');
        if (root == null || root.isEmpty) return null;
        _backend = NativeStrokeBackend(root);
      }
      final result = await _backend?.query({
        'code': code,
        if (character != null) 'character': character,
        if (strokes.isNotEmpty)
          'ink': [
            for (final s in strokes)
              [
                for (final pt in s) [pt.x, pt.y],
              ],
          ],
      });
      if (_disposed || result == null) return null;
      return (
        code: result['code'] as String,
        corrected: result['corrected'] == true,
        candidates: [
          for (final entry in result['candidates'] as List)
            if (entry is Map) HandwritingCandidate.fromMap(entry),
        ],
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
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
      _unavailable();
      return const [];
    } on PlatformException catch (e) {
      _unavailable(e.message);
      return const [];
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (_bindPlatform) {
      _clients.remove(this);
      if (_clients.isEmpty) _channel.setMethodCallHandler(null);
    }
    super.dispose();
  }
}
