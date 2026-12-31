import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

@immutable
class ActiveSmsCode {
  final String code;
  final String source;
  final int expiresAtMs;

  const ActiveSmsCode({
    required this.code,
    required this.source,
    required this.expiresAtMs,
  });

  factory ActiveSmsCode.fromMap(Map<Object?, Object?> map) => ActiveSmsCode(
        code: map['code']?.toString() ?? '',
        source: map['source']?.toString() ?? '短信',
        expiresAtMs: (map['expires_at_ms'] as num?)?.toInt() ?? 0,
      );

  bool get isExpired =>
      expiresAtMs > 0 && DateTime.now().millisecondsSinceEpoch >= expiresAtMs;
}

/// Volatile in-memory SMS verification code listener.
/// Never writes verification codes into persistent clipboard history.
class BoximeSmsCodeStore extends ChangeNotifier {
  static const channelName = 'com.boxime.ime/sms_code';
  final MethodChannel _channel = const MethodChannel(channelName);
  final bool _bindPlatform;
  ActiveSmsCode? _active;
  Timer? _expiryTimer;
  bool _disposed = false;
  int _revision = 0;

  BoximeSmsCodeStore({bool? bindPlatform}) : _bindPlatform = bindPlatform ?? Platform.isAndroid {
    if (_bindPlatform) {
      _channel.setMethodCallHandler(_handleIncoming);
    }
  }

  ActiveSmsCode? get activeCode {
    final cur = _active;
    if (cur == null || cur.isExpired) return null;
    return cur;
  }

  Future<void> initialize() async {
    if (!_bindPlatform) return;
    try {
      final revision = _revision;
      final raw = await _channel.invokeMapMethod<Object?, Object?>('getActiveCode');
      if (revision == _revision) _setFromMap(raw);
    } on MissingPluginException {
      // Ignore in tests.
    }
  }

  Future<void> simulateCode({String code = '628491', String source = '模拟测试'}) async {
    if (_bindPlatform) {
      try {
        final raw = await _channel.invokeMapMethod<Object?, Object?>('simulateCode', {
          'code': code,
          'source': source,
        });
        _setFromMap(raw);
        return;
      } on MissingPluginException {
        // Fall through to local volatile state.
      }
    }
    publishLocal(code, source: source);
  }

  void publishLocal(String code, {String source = '短信', Duration ttl = const Duration(minutes: 3)}) {
    final expires = DateTime.now().add(ttl).millisecondsSinceEpoch;
    _setActive(ActiveSmsCode(code: code, source: source, expiresAtMs: expires));
  }

  Future<void> consume() async {
    final expiresAt = _active?.expiresAtMs;
    if (expiresAt == null) return;
    _setActive(null);
    if (_bindPlatform) {
      try {
        await _channel.invokeMethod<void>('consumeCode', {'expires_at_ms': expiresAt});
      } on MissingPluginException {
        // Ignore.
      }
    }
  }

  Future<void> _handleIncoming(MethodCall call) async {
    if (_disposed || call.method != 'onSmsCodeChanged') return;
    if (call.arguments is Map<Object?, Object?>) {
      _setFromMap(call.arguments as Map<Object?, Object?>);
    } else {
      _setActive(null);
    }
  }

  void _setFromMap(Map<Object?, Object?>? map) {
    if (map == null) {
      _setActive(null);
      return;
    }
    final parsed = ActiveSmsCode.fromMap(map);
    _setActive(parsed.code.isEmpty || parsed.isExpired ? null : parsed);
  }

  void _setActive(ActiveSmsCode? next) {
    if (_disposed) return;
    _revision++;
    _expiryTimer?.cancel();
    _active = next;
    if (next != null && next.expiresAtMs > 0) {
      final remaining = next.expiresAtMs - DateTime.now().millisecondsSinceEpoch;
      if (remaining > 0) {
        _expiryTimer = Timer(Duration(milliseconds: remaining), () => _setActive(null));
      } else {
        _active = null;
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _expiryTimer?.cancel();
    if (_bindPlatform) _channel.setMethodCallHandler(null);
    super.dispose();
  }
}
