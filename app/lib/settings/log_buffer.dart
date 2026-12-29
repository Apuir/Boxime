import 'package:flutter/foundation.dart';

class BoximeLogEntry {
  final DateTime timestamp;
  final String tag;
  final String message;

  const BoximeLogEntry(this.timestamp, this.tag, this.message);

  String formatLine() {
    final h = timestamp.hour.toString().padLeft(2, '0');
    final m = timestamp.minute.toString().padLeft(2, '0');
    final s = timestamp.second.toString().padLeft(2, '0');
    return '[$h:$m:$s][$tag] $message';
  }
}

/// Bounded in-memory diagnostic ring buffer for settings diagnostics.
class BoximeLogBuffer extends ChangeNotifier {
  static final BoximeLogBuffer instance = BoximeLogBuffer._();
  static const int maxEntries = 200;

  BoximeLogBuffer._();

  final List<BoximeLogEntry> _entries = [];

  List<BoximeLogEntry> get entries => List.unmodifiable(_entries);

  void log(String tag, String message) {
    _entries.add(BoximeLogEntry(DateTime.now(), tag, message));
    if (_entries.length > maxEntries) {
      _entries.removeRange(0, _entries.length - maxEntries);
    }
    notifyListeners();
  }

  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    notifyListeners();
  }

  String exportText() => _entries.map((e) => e.formatLine()).join('\n');
}
