typedef Json = Map<String, dynamic>;

List<T> decodeList<T>(Object? items, T Function(Json) parse) =>
    (items as List).cast<Json>().map(parse).toList(growable: false);

class Candidate {
  final num id;
  final String text, kind, source;
  final String? comment, pinyin;
  final int consumedLen, syllableCount;
  final double score, userPreference;
  final bool isAbbreviation, isPinnedEmoji;

  bool get isPinned => source == 'user_pinned';

  const Candidate({
    required this.id, required this.text, this.comment, this.pinyin, this.kind='raw',
    this.source='lattice_decoder', this.consumedLen=0, this.syllableCount=0,
    this.score=0, this.userPreference=0, this.isAbbreviation=false, this.isPinnedEmoji=false,
  });

  factory Candidate.fromJson(Json j) => Candidate(
    id:j['id'] as num, text:j['text'] as String, comment:j['comment'] as String?,
    pinyin:j['pinyin'] as String?,
    kind:j['kind'] as String, source:j['source'] as String,
    consumedLen:j['consumed_len'] as int, syllableCount:j['syllable_count'] as int,
    score:(j['score'] as num).toDouble(), userPreference:(j['user_preference'] as num).toDouble(),
    isAbbreviation:j['is_abbreviation'] as bool, isPinnedEmoji:j['is_pinned_emoji'] as bool,
  );
}

class PossibleSyllable {
  final int rawStart, rawEnd;
  final String syllable;
  final double score;
  final bool selected;
  const PossibleSyllable(
    this.rawStart,
    this.rawEnd,
    this.syllable,
    this.score, {
    this.selected = false,
  });
  PossibleSyllable.fromJson(Json j)
      : this(
          j['raw_start'] as int,
          j['raw_end'] as int,
          j['syllable'] as String,
          (j['score'] as num).toDouble(),
          selected: j['selected'] as bool? ?? false,
        );
}

class EngineSnapshot {
  final int generation, latencyUs;
  final String stage, rawInput, preedit, backendTag;
  final Json mode;
  final List<Candidate> candidates;
  final List<PossibleSyllable> possibleSyllables;
  final String? committedText;
  final bool hasMoreSingles;

  const EngineSnapshot({this.generation=0,this.stage='fast_frame0',
    this.mode=const {'type':'pinyin_t9'},this.rawInput='',this.preedit='',
    this.candidates=const [],this.possibleSyllables=const [],this.committedText,
    this.hasMoreSingles=false,this.latencyUs=0,this.backendTag='idle'});
  factory EngineSnapshot.fromJson(Json j)=>EngineSnapshot(
    generation:j['generation'] as int, stage:j['stage'] as String,
    mode:j['mode'] as Json, rawInput:j['raw_input'] as String, preedit:j['preedit'] as String,
    candidates:decodeList(j['candidates'],Candidate.fromJson),
    possibleSyllables:decodeList(j['possible_syllables'],PossibleSyllable.fromJson),
    committedText:j['committed_text'] as String?,hasMoreSingles:j['has_more_singles'] as bool,
    latencyUs:j['latency_us'] as int, backendTag:j['backend_tag'] as String);

  /// Identifies the current T9 syllable slot and item list independent of
  /// selection state so sidebars reset scroll on slot/input changes while
  /// staying put when highlighting in place.
  String get t9SyllableSlotKey {
    if (possibleSyllables.isEmpty) return '';
    final buf = StringBuffer(rawInput);
    for (final s in possibleSyllables) {
      buf
        ..write('|')
        ..write(s.rawStart)
        ..write(':')
        ..write(s.rawEnd)
        ..write(':')
        ..write(s.syllable);
    }
    return buf.toString();
  }
}
