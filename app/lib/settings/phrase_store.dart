import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

@immutable
class PhraseEntry {
  final String id;
  final String label;
  final String text;
  final int createdAtMs;

  const PhraseEntry({
    required this.id,
    required this.label,
    required this.text,
    required this.createdAtMs,
  });

  factory PhraseEntry.fromMap(Map<Object?, Object?> map) => PhraseEntry(
        id: map['id']?.toString() ?? '',
        label: map['label']?.toString() ?? '',
        text: map['text']?.toString() ?? '',
        createdAtMs: (map['created_at_ms'] as num?)?.toInt() ?? 0,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhraseEntry &&
          id == other.id &&
          label == other.label &&
          text == other.text &&
          createdAtMs == other.createdAtMs;

  @override
  int get hashCode => Object.hash(id, label, text, createdAtMs);
}

abstract interface class PhraseTransport {
  Future<List<PhraseEntry>> listPhrases();
  Future<List<PhraseEntry>> upsertPhrase({String? id, required String label, required String text});
  Future<List<PhraseEntry>> deletePhrase(String id);
  Stream<List<PhraseEntry>> get remoteUpdates;
  void dispose();
}

class PlatformPhraseTransport implements PhraseTransport {
  static const channelName = 'com.boxime.ime/phrases';
  final MethodChannel _channel = const MethodChannel(channelName);
  final StreamController<List<PhraseEntry>> _updates = StreamController.broadcast();
  bool _disposed = false;

  PlatformPhraseTransport() {
    if (Platform.isAndroid) {
      _channel.setMethodCallHandler(_handleIncoming);
    }
  }

  Future<void> _handleIncoming(MethodCall call) async {
    if (_disposed || call.method != 'onPhrasesChanged') return;
    _updates.add(_decodeList(call.arguments));
  }

  static List<PhraseEntry> _decodeList(Object? raw) {
    if (raw is! List) return const [];
    final out = <PhraseEntry>[];
    for (final item in raw) {
      if (item is Map<Object?, Object?>) {
        final entry = PhraseEntry.fromMap(item);
        if (entry.id.isNotEmpty && entry.text.isNotEmpty) out.add(entry);
      }
    }
    return List.unmodifiable(out);
  }

  @override
  Future<List<PhraseEntry>> listPhrases() async {
    if (!Platform.isAndroid) return const [];
    try {
      return _decodeList(await _channel.invokeMethod<Object?>('listPhrases'));
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<List<PhraseEntry>> upsertPhrase({
    String? id,
    required String label,
    required String text,
  }) async {
    if (!Platform.isAndroid) return const [];
    try {
      return _decodeList(
        await _channel.invokeMethod<Object?>('upsertPhrase', {
          if (id != null) 'id': id,
          'label': label,
          'text': text,
        }),
      );
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<List<PhraseEntry>> deletePhrase(String id) async {
    if (!Platform.isAndroid) return const [];
    try {
      return _decodeList(await _channel.invokeMethod<Object?>('deletePhrase', {'id': id}));
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Stream<List<PhraseEntry>> get remoteUpdates => _updates.stream;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (Platform.isAndroid) _channel.setMethodCallHandler(null);
    _updates.close();
  }
}

class SharedMemoryPhraseHub {
  final List<PhraseEntry> _items = [
    const PhraseEntry(id: 'seed_1', label: '回复', text: '好的，收到！', createdAtMs: 2),
    const PhraseEntry(id: 'seed_2', label: '稍等', text: '稍等一下，我马上回复你。', createdAtMs: 1),
  ];
  final Map<String, StreamController<List<PhraseEntry>>> _peers = {};
  int _seq = 10;

  PhraseTransport connect(String origin) => _PhraseHubTransport(this, origin);

  void _register(String origin, StreamController<List<PhraseEntry>> c) => _peers[origin] = c;
  void _disconnect(String origin) => _peers.remove(origin);

  List<PhraseEntry> _list() => List.unmodifiable(_items);

  List<PhraseEntry> _upsert(String origin, String? id, String label, String text) {
    final clean = text.trim();
    if (clean.isEmpty) return _list();
    if (id != null) {
      final idx = _items.indexWhere((e) => e.id == id);
      if (idx >= 0) {
        _items[idx] = PhraseEntry(
          id: id,
          label: label.trim(),
          text: clean,
          createdAtMs: _items[idx].createdAtMs,
        );
      }
    } else {
      _items.insert(
        0,
        PhraseEntry(
          id: 'phrase_${++_seq}',
          label: label.trim(),
          text: clean,
          createdAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    _broadcast(origin);
    return _list();
  }

  List<PhraseEntry> _delete(String origin, String id) {
    _items.removeWhere((e) => e.id == id);
    _broadcast(origin);
    return _list();
  }

  void _broadcast(String senderOrigin) {
    final snapshot = _list();
    for (final peer in _peers.entries) {
      if (peer.key == senderOrigin || peer.value.isClosed) continue;
      peer.value.add(snapshot);
    }
  }
}

class _PhraseHubTransport implements PhraseTransport {
  final SharedMemoryPhraseHub _hub;
  final String _origin;
  final StreamController<List<PhraseEntry>> _controller = StreamController.broadcast();

  _PhraseHubTransport(this._hub, this._origin) {
    _hub._register(_origin, _controller);
  }

  @override
  Future<List<PhraseEntry>> listPhrases() async => _hub._list();

  @override
  Future<List<PhraseEntry>> upsertPhrase({
    String? id,
    required String label,
    required String text,
  }) async =>
      _hub._upsert(_origin, id, label, text);

  @override
  Future<List<PhraseEntry>> deletePhrase(String id) async => _hub._delete(_origin, id);

  @override
  Stream<List<PhraseEntry>> get remoteUpdates => _controller.stream;

  @override
  void dispose() {
    _hub._disconnect(_origin);
    _controller.close();
  }
}

class BoximePhraseStore extends ChangeNotifier {
  final PhraseTransport _transport;
  StreamSubscription<List<PhraseEntry>>? _sub;
  List<PhraseEntry> _items = const [];
  bool _disposed = false;

  BoximePhraseStore({PhraseTransport? transport})
      : _transport = transport ?? PlatformPhraseTransport() {
    _sub = _transport.remoteUpdates.listen(_setItems);
  }

  List<PhraseEntry> get items => _items;

  Future<void> initialize() => refresh();

  Future<void> refresh() async => _setItems(await _transport.listPhrases());

  Future<void> upsert({String? id, required String label, required String text}) async =>
      _setItems(await _transport.upsertPhrase(id: id, label: label, text: text));

  Future<void> delete(String id) async => _setItems(await _transport.deletePhrase(id));

  void _setItems(List<PhraseEntry> next) {
    if (_disposed || listEquals(_items, next)) return;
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
