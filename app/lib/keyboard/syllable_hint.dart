import '../models/engine.dart';

extension SyllableHint on EngineSnapshot {
  /// The preedit follows the winning path. A locked slot has its own highlight
  /// and must keep the original list order and scroll position.
  String? get inferredT9Syllable {
    if (possibleSyllables.isEmpty || possibleSyllables.any((s) => s.selected)) return null;
    final current = possibleSyllables.first.rawStart;
    var start = 0;
    for (final part in preedit.split("'")) {
      if (start == current) return part;
      start += part.length;
      while (start < rawInput.length && rawInput[start] == "'") {
        start++;
      }
      if (start > current) break;
    }
    return null;
  }
}
