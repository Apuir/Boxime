import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

@immutable
class QuickPaste {
  final String text;
  final int copiedAtMs;
  final bool isCode;
  final bool systemPaste;

  const QuickPaste(this.text, this.copiedAtMs, {this.isCode = false, this.systemPaste = false});

  static QuickPaste? fromMap(Object? raw) {
    if (raw is! Map || raw['text'] is! String || raw['copied_at_ms'] is! int) return null;
    return QuickPaste(raw['text'] as String, raw['copied_at_ms'] as int,
        isCode: raw['is_code'] == true, systemPaste: raw['system_paste'] == true);
  }
}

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

  ClipboardEntry copyWith({String? text, bool? pinned, int? createdAtMs}) => ClipboardEntry(
        id: id,
        text: text ?? this.text,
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
  Future<List<ClipboardEntry>> editItem(ClipboardEntry original, String text);
  Future<void> refreshQuickPaste();
  Stream<QuickPaste?> get quickPastes;
  Future<List<ClipboardEntry>> togglePin(String id);
  Future<List<ClipboardEntry>> deleteItem(String id);
  Future<List<ClipboardEntry>> clearItems({bool includePinned = false});
  Future<bool> copyText(String text);
  Stream<List<ClipboardEntry>> get remoteUpdates;
  void dispose();
}

class PlatformClipboardTransport implements ClipboardTransport {
  static const channelName = 'com.boxime.ime/clipboard';
  final MethodChannel _channel = const MethodChannel(channelName);
  final StreamController<List<ClipboardEntry>> _updates = StreamController.broadcast();
  final _quick = StreamController<QuickPaste?>.broadcast();
  bool _disposed = false;

  PlatformClipboardTransport() {
    if (Platform.isAndroid) {
      _channel.setMethodCallHandler(_handleIncoming);
    }
  }

  Future<void> _handleIncoming(MethodCall call) async {
    if (_disposed) return;
    if (call.method == 'onQuickPasteChanged') {
      _quick.add(QuickPaste.fromMap(call.arguments));
    } else if (call.method == 'onClipboardChanged') {
      _updates.add(_decodeList(call.arguments));
    }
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
  Stream<QuickPaste?> get quickPastes => _quick.stream;

  @override
  Future<void> refreshQuickPaste() async {
    if (Platform.isAndroid) await _channel.invokeMethod<void>('refreshQuickPaste');
  }

  @override
  Future<List<ClipboardEntry>> editItem(ClipboardEntry original, String text) async {
    return _decodeList(await _channel.invokeMethod<Object?>('editItem', {
      'id': original.id,
      'previous': original.text,
      'text': text,
    }));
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
  Future<bool> copyText(String text) async {
    try {
      return await _channel.invokeMethod<bool>('copyText', {'text': text}) == true;
    } on MissingPluginException {
      if (Platform.isAndroid) return false;
      await Clipboard.setData(ClipboardData(text: text));
      return true;
    }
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
    _quick.close();
  }
}

/// Shared in-memory hub for testing cross-isolate clipboard sync and desktop previews.
class SharedMemoryClipboardHub {
  final List<ClipboardEntry> _entries = [];
  final Map<String, StreamController<List<ClipboardEntry>>> _peers = {};
  final _quick = StreamController<QuickPaste?>.broadcast();
  QuickPaste? _primary;
  int _seq = 0;

  void _setPrimary(QuickPaste? value) {
    _primary = value;
    _quick.add(value);
  }

  ClipboardTransport connect(String origin) => _ClipboardHubTransport(this, origin);

  void _register(String origin, StreamController<List<ClipboardEntry>> controller) {
    _peers[origin] = controller;
  }

  void _disconnect(String origin) {
    _peers.remove(origin);
  }

  void addSample(String text, {bool pinned = false, String origin = 'system', int? copiedAtMs}) {
    if (text.trim().isEmpty) return;
    final existing = _entries.where((e) => e.text == text).firstOrNull;
    _entries.removeWhere((e) => e.text == text);
    final now = copiedAtMs ?? DateTime.now().millisecondsSinceEpoch + ++_seq;
    _setPrimary(QuickPaste(text, now));
    _entries.insert(
      0,
      ClipboardEntry(
        id: existing?.id ?? 'clip_${++_seq}',
        text: text,
        createdAtMs: now,
        pinned: pinned || (existing?.pinned ?? false),
      ),
    );
    _sort();
    _broadcast(origin);
  }

  List<ClipboardEntry> _list() => List.unmodifiable(_entries);

  List<ClipboardEntry> _edit(String origin, ClipboardEntry original, String text) {
    final current = _entries.where((e) => e.id == original.id && e.text == original.text).firstOrNull;
    if (current == null) throw StateError('记录已变更');
    if (current.text == text) return _list();
    final pinned = current.pinned || _entries.any((e) => e.text == text && e.pinned);
    _entries.removeWhere((e) => e.id == current.id || e.text == text);
    final now = DateTime.now().millisecondsSinceEpoch + ++_seq;
    _entries.add(current.copyWith(text: text, pinned: pinned, createdAtMs: now));
    if (_primary?.text == original.text) _setPrimary(QuickPaste(text, now));
    _sort();
    _broadcast(origin);
    return _list();
  }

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
    if (!_entries.any((e) => e.text == _primary?.text)) _setPrimary(null);
    _broadcast(origin);
    return _list();
  }

  List<ClipboardEntry> _clear(String origin, {bool includePinned = false}) {
    if (includePinned) {
      _entries.clear();
    } else {
      _entries.removeWhere((e) => !e.pinned);
    }
    if (!_entries.any((e) => e.text == _primary?.text)) _setPrimary(null);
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
  Future<List<ClipboardEntry>> listItems() async {
    await refreshQuickPaste();
    return _hub._list();
  }

  @override
  Stream<QuickPaste?> get quickPastes =>
      _origin == 'app' ? const Stream.empty() : _hub._quick.stream;

  @override
  Future<void> refreshQuickPaste() async {
    if (_origin != 'app') _hub._quick.add(_hub._primary);
  }

  @override
  Future<List<ClipboardEntry>> editItem(ClipboardEntry original, String text) async =>
      _hub._edit(_origin, original, text);

  @override
  Future<List<ClipboardEntry>> togglePin(String id) async => _hub._togglePin(_origin, id);

  @override
  Future<List<ClipboardEntry>> deleteItem(String id) async => _hub._delete(_origin, id);

  @override
  Future<List<ClipboardEntry>> clearItems({bool includePinned = false}) async =>
      _hub._clear(_origin, includePinned: includePinned);

  @override
  Future<bool> copyText(String text) async {
    _hub.addSample(text);
    return true;
  }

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
  late final StreamSubscription<QuickPaste?> _quickSub;
  QuickPaste? _quickPaste;
  Timer? _expiry;
  int? _dismissedAtMs;
  static const maxChars = 8192;
  static const quickPasteDuration = Duration(minutes: 2);
  List<ClipboardEntry> _items = const [];
  bool _disposed = false;

  BoximeClipboardStore({ClipboardTransport? transport})
      : _transport = transport ?? PlatformClipboardTransport() {
    _sub = _transport.remoteUpdates.listen(_setItems);
    _quickSub = _transport.quickPastes.listen(_setQuickPaste);
  }

  List<ClipboardEntry> get items => _items;

  QuickPaste? get quickPaste {
    final clip = _quickPaste;
    if (clip == null || _remainingMs(clip) <= 0) return null;
    return clip;
  }

  int _remainingMs(QuickPaste clip) =>
      clip.copiedAtMs + quickPasteDuration.inMilliseconds - DateTime.now().millisecondsSinceEpoch;

  void _setQuickPaste(QuickPaste? value) {
    if (_disposed) return;
    final remaining = value == null ? 0 : _remainingMs(value);
    if (value != null && (remaining <= 0 || value.copiedAtMs == _dismissedAtMs)) value = null;
    if (_quickPaste?.copiedAtMs == value?.copiedAtMs && _quickPaste?.text == value?.text &&
        _quickPaste?.isCode == value?.isCode && _quickPaste?.systemPaste == value?.systemPaste) return;
    _expiry?.cancel();
    _quickPaste = value;
    if (value != null) {
      _expiry = Timer(Duration(milliseconds: remaining), () => _setQuickPaste(null));
    }
    notifyListeners();
  }

  void dismissQuickPaste() {
    if (_quickPaste == null) return;
    _dismissedAtMs = _quickPaste!.copiedAtMs;
    _setQuickPaste(null);
  }

  Future<void> refreshQuickPaste() => _transport.refreshQuickPaste();

  Future<void> initialize() => refresh();

  Future<bool> editItem(ClipboardEntry original, String text) async {
    if (text.trim().isEmpty || text.length > maxChars) return false;
    try {
      _setItems(await _transport.editItem(original, text));
      return true;
    } on PlatformException {
      return false;
    } on StateError {
      return false;
    }
  }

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

  Future<bool> copyText(String text) async {
    if (_disposed || text.trim().isEmpty) return false;
    try {
      return await _transport.copyText(text).timeout(const Duration(seconds: 3));
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } on TimeoutException {
      return false;
    }
  }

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
    _quickSub.cancel();
    _expiry?.cancel();
    _transport.dispose();
    super.dispose();
  }
}
