import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

@immutable
class ClipboardEntry {
  final String id;
  final String text;
  final int createdAtMs;
  final bool pinned;

  const ClipboardEntry({
    required this.id,
    required this.text,
    required this.createdAtMs,
    this.pinned = false,
  });

  factory ClipboardEntry.fromMap(Map<Object?, Object?> map) {
    return ClipboardEntry(
      id: map['id']?.toString() ?? '',
      text: map['text']?.toString() ?? '',
      createdAtMs: (map['created_at_ms'] as num?)?.toInt() ?? 0,
      pinned: map['pinned'] as bool? ?? false,
    );
  }

  ClipboardEntry copyWith({bool? pinned, int? createdAtMs}) => ClipboardEntry(
        id: id,
        text: text,
        createdAtMs: createdAtMs ?? this.createdAtMs,
        pinned: pinned ?? this.pinned,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ClipboardEntry &&
          id == other.id &&
          text == other.text &&
          createdAtMs == other.createdAtMs &&
          pinned == other.pinned;

  @override
  int get hashCode => Object.hash(id, text, createdAtMs, pinned);
}

abstract interface class ClipboardTransport {
  Future<List<ClipboardEntry>> listItems();
  Future<List<ClipboardEntry>> togglePin(String id);
  Future<List<ClipboardEntry>> deleteItem(String id);
  Future<List<ClipboardEntry>> clearItems({bool includePinned = false});
  Future<void> copyText(String text);
  Stream<List<ClipboardEntry>> get remoteUpdates;
  void dispose();
}

class PlatformClipboardTransport implements ClipboardTransport {
  static const channelName = 'com.boxime.ime/clipboard';
  final MethodChannel _channel = const MethodChannel(channelName);
  final StreamController<List<ClipboardEntry>> _updates = StreamController.broadcast();
  bool _disposed = false;

  PlatformClipboardTransport() {
    if (Platform.isAndroid) {
      _channel.setMethodCallHandler(_handleIncoming);
    }
  }

  Future<void> _handleIncoming(MethodCall call) async {
    if (_disposed || call.method != 'onClipboardChanged') return;
    _updates.add(_decodeList(call.arguments));
  }

  static List<ClipboardEntry> _decodeList(Object? raw) {
    if (raw is! List) return const [];
    final out = <ClipboardEntry>[];
    for (final item in raw) {
      if (item is Map<Object?, Object?>) {
        final entry = ClipboardEntry.fromMap(item);
        if (entry.id.isNotEmpty && entry.text.isNotEmpty) {
          out.add(entry);
        }
      }
    }
    return List.unmodifiable(out);
  }

  @override
  Future<List<ClipboardEntry>> listItems() async {
    if (!Platform.isAndroid) return const [];
    try {
      return _decodeList(await _channel.invokeMethod<Object?>('listItems'));
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<List<ClipboardEntry>> togglePin(String id) async {
    if (!Platform.isAndroid) return const [];
    try {
      return _decodeList(await _channel.invokeMethod<Object?>('togglePin', {'id': id}));
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<List<ClipboardEntry>> deleteItem(String id) async {
    if (!Platform.isAndroid) return const [];
    try {
      return _decodeList(await _channel.invokeMethod<Object?>('deleteItem', {'id': id}));
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<List<ClipboardEntry>> clearItems({bool includePinned = false}) async {
    if (!Platform.isAndroid) return const [];
    try {
      return _decodeList(
        await _channel.invokeMethod<Object?>('clearItems', {'includePinned': includePinned}),
      );
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<void> copyText(String text) async {
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<void>('copyText', {'text': text});
        return;
      } on MissingPluginException {
        // Fallback below.
      }
    }
    await Clipboard.setData(ClipboardData(text: text));
  }

  @override
  Stream<List<ClipboardEntry>> get remoteUpdates => _updates.stream;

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

/// Shared in-memory hub for testing cross-isolate clipboard sync and desktop previews.
class SharedMemoryClipboardHub {
  final List<ClipboardEntry> _entries = [];
  final Map<String, StreamController<List<ClipboardEntry>>> _peers = {};
  int _seq = 0;

  ClipboardTransport connect(String origin) => _ClipboardHubTransport(this, origin);

  void _register(String origin, StreamController<List<ClipboardEntry>> controller) {
    _peers[origin] = controller;
  }

  void _disconnect(String origin) {
    _peers.remove(origin);
  }

  void addSample(String text, {bool pinned = false, String origin = 'system'}) {
    if (text.trim().isEmpty) return;
    _entries.removeWhere((e) => e.text == text);
    _entries.insert(
      0,
      ClipboardEntry(
        id: 'clip_${++_seq}',
        text: text,
        createdAtMs: DateTime.now().millisecondsSinceEpoch + _seq,
        pinned: pinned,
      ),
    );
    _sort();
    _broadcast(origin);
  }

  List<ClipboardEntry> _list() => List.unmodifiable(_entries);

  List<ClipboardEntry> _togglePin(String origin, String id) {
    final idx = _entries.indexWhere((e) => e.id == id);
    if (idx >= 0) {
      _entries[idx] = _entries[idx].copyWith(pinned: !_entries[idx].pinned);
      _sort();
      _broadcast(origin);
    }
    return _list();
  }

  List<ClipboardEntry> _delete(String origin, String id) {
    _entries.removeWhere((e) => e.id == id);
    _broadcast(origin);
    return _list();
  }

  List<ClipboardEntry> _clear(String origin, {bool includePinned = false}) {
    if (includePinned) {
      _entries.clear();
    } else {
      _entries.removeWhere((e) => !e.pinned);
    }
    _broadcast(origin);
    return _list();
  }

  void _sort() {
    _entries.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.createdAtMs.compareTo(a.createdAtMs);
    });
  }

  void _broadcast(String senderOrigin) {
    final snapshot = _list();
    for (final peer in _peers.entries) {
      if (peer.key == senderOrigin || peer.value.isClosed) continue;
      peer.value.add(snapshot);
    }
  }
}

class _ClipboardHubTransport implements ClipboardTransport {
  final SharedMemoryClipboardHub _hub;
  final String _origin;
  final StreamController<List<ClipboardEntry>> _controller = StreamController.broadcast();

  _ClipboardHubTransport(this._hub, this._origin) {
    _hub._register(_origin, _controller);
  }

  @override
  Future<List<ClipboardEntry>> listItems() async => _hub._list();

  @override
  Future<List<ClipboardEntry>> togglePin(String id) async => _hub._togglePin(_origin, id);

  @override
  Future<List<ClipboardEntry>> deleteItem(String id) async => _hub._delete(_origin, id);

  @override
  Future<List<ClipboardEntry>> clearItems({bool includePinned = false}) async =>
      _hub._clear(_origin, includePinned: includePinned);

  @override
  Future<void> copyText(String text) async => _hub.addSample(text, origin: _origin);

  @override
  Stream<List<ClipboardEntry>> get remoteUpdates => _controller.stream;

  @override
  void dispose() {
    _hub._disconnect(_origin);
    _controller.close();
  }
}

class BoximeClipboardStore extends ChangeNotifier {
  final ClipboardTransport _transport;
  StreamSubscription<List<ClipboardEntry>>? _sub;
  List<ClipboardEntry> _items = const [];
  bool _disposed = false;

  BoximeClipboardStore({ClipboardTransport? transport})
      : _transport = transport ?? PlatformClipboardTransport() {
    _sub = _transport.remoteUpdates.listen(_setItems);
  }

  List<ClipboardEntry> get items => _items;

  Future<void> initialize() => refresh();

  Future<void> refresh() async {
    final next = await _transport.listItems();
    _setItems(next);
  }

  Future<void> togglePin(String id) async {
    final next = await _transport.togglePin(id);
    _setItems(next);
  }

  Future<void> deleteItem(String id) async {
    final next = await _transport.deleteItem(id);
    _setItems(next);
  }

  Future<void> clearItems({bool includePinned = false}) async {
    final next = await _transport.clearItems(includePinned: includePinned);
    _setItems(next);
  }

  Future<void> copyText(String text) => _transport.copyText(text);

  void _setItems(List<ClipboardEntry> next) {
    if (_disposed) return;
    if (listEquals(_items, next)) return;
    _items = List.unmodifiable(next);
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sub?.cancel();
    _transport.dispose();
    super.dispose();
  }
}
