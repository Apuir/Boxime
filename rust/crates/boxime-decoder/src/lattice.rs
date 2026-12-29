use crate::{DecodeResult, candidate_with_pinyin, log_freq};
use boxime_core::{
    Candidate, CandidateKind as Kind, CandidateSource as Source, EngineConfig, PinnedSyllable,
    PossibleSyllable,
};
use boxime_lexicon::{
    Lexicon, PhraseCursor, SyllableId, WordEntry,
    pinyin::{
        MAX_SYLLABLE_LEN, SYLLABLES, fuzzy_variants, qwerty_adjacent_penalty, syllable_id,
        t9_prefixes,
    },
};
use rustc_hash::FxHashSet;
use smallvec::SmallVec;
use std::sync::LazyLock;

const BEAM: usize = 24;
const MAX_WORD: usize = 8;
const SEGMENT_COST: f32 = 3.0;
const INITIAL_COST: f32 = -2.2;
const TYPO_COST: f32 = -1.6;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Typing {
    Full,
    Corrected,
    Initial,
}

impl Typing {
    // A correction spends the one-edit budget. Correcting arbitrary parts of
    // an initial code would make short codes match unrelated common words.
    fn combine(self, other: Self) -> Option<Self> {
        match (self, other) {
            (Self::Full, mode) | (mode, Self::Full) => Some(mode),
            (Self::Initial, Self::Initial) => Some(Self::Initial),
            _ => None,
        }
    }
}

#[derive(Clone, Copy)]
struct Edge {
    id: SyllableId,
    end: usize,
    cost: f32,
}
#[derive(Default)]
struct Node {
    edges: SmallVec<[Edge; 8]>,
    initial: Option<(u8, usize)>,
    pinned: bool,
}

impl Node {
    fn add(&mut self, id: SyllableId, end: usize, cost: f32) {
        if let Some(e) = self.edges.iter_mut().find(|e| e.id == id && e.end == end) {
            e.cost = e.cost.max(cost);
        } else {
            self.edges.push(Edge { id, end, cost });
        }
    }

    fn letters(&mut self, s: &str, end: usize, cfg: &EngineConfig, typo: bool) {
        if let Some(id) = syllable_id(s) {
            self.add(id, end, 0.0);
        }
        for (variant, cost) in fuzzy_variants(s, &cfg.fuzzy) {
            self.add(syllable_id(variant).unwrap(), end, cost);
        }
        if !typo {
            return;
        }
        static NEIGHBORS: LazyLock<[Vec<u8>; 26]> = LazyLock::new(|| {
            std::array::from_fn(|i| {
                (b'a'..=b'z')
                    .filter(|&b| {
                        qwerty_adjacent_penalty((b'a' + i as u8) as char, b as char).is_some()
                    })
                    .collect()
            })
        });
        let mut bytes = [0; MAX_SYLLABLE_LEN];
        let key = &mut bytes[..s.len()];
        key.copy_from_slice(s.as_bytes());
        let mut try_key = |key: &[u8]| {
            if let Some(id) = syllable_id(std::str::from_utf8(key).unwrap()) {
                self.add(id, end, TYPO_COST);
            }
        };
        for (i, c) in s.bytes().enumerate() {
            for &other in &NEIGHBORS[(c - b'a') as usize] {
                key[i] = other;
                try_key(key);
            }
            key[i] = c;
            if i + 1 < s.len() && key[i + 1] != c {
                key.swap(i, i + 1);
                try_key(key);
                key.swap(i, i + 1);
            }
        }
    }
}

struct Lattice {
    nodes: Vec<Node>,
    start: usize,
    t9: bool,
}

impl Lattice {
    fn build(raw: &str, pins: &[PinnedSyllable], cfg: &EngineConfig, t9: bool) -> Option<Self> {
        let s = raw.to_ascii_lowercase();
        let bytes = s.as_bytes();
        if !bytes.iter().all(|&b| {
            b == b'\''
                || if t9 {
                    (b'2'..=b'9').contains(&b)
                } else {
                    b.is_ascii_lowercase()
                }
        }) {
            return None;
        }
        let skip = |mut pos: usize| {
            while bytes.get(pos) == Some(&b'\'') {
                pos += 1;
            }
            pos
        };
        let start = skip(0);
        if start == s.len() {
            return None;
        }
        let mut nodes: Vec<Node> = (0..=s.len()).map(|_| Node::default()).collect();
        let mut locked = vec![false; s.len()];
        for pin in pins {
            let (a, b) = (pin.raw_start, pin.raw_end);
            if a >= b
                || b > s.len()
                || bytes[a] == b'\''
                || locked[a..b].contains(&true)
                || s[a..b].trim_end_matches('\'').contains('\'')
            {
                return None;
            }
            locked[a..b].fill(true);
            nodes[a].pinned = true;
            nodes[a].add(syllable_id(&pin.syllable)?, skip(b), 0.0);
        }
        // A delimiter is consumed by the preceding edge. Neither initial nor
        // correction edges may cross a delimiter or even enter a locked span.
        let mut boundary = s.len();
        for i in (start..s.len()).rev() {
            if bytes[i] == b'\'' || locked[i] {
                boundary = i;
                continue;
            }
            let node = &mut nodes[i];
            let segment = &s[i..boundary.min(i + MAX_SYLLABLE_LEN)];
            if cfg.enable_abbreviation {
                node.initial = Some((bytes[i], skip(i + 1)));
            }
            if t9 {
                for (len, ids) in t9_prefixes(segment) {
                    for &id in ids {
                        node.add(id, skip(i + len), 0.0);
                    }
                }
            } else {
                for len in 1..=segment.len() {
                    node.letters(
                        &segment[..len],
                        skip(i + len),
                        cfg,
                        cfg.enable_typo_correction && s.len() >= 2,
                    );
                }
            }
            // An explicitly terminated syllable is atomic. A longer segment
            // such as "nihao'" still needs ordinary segmentation.
            if (i == start || bytes[i - 1] == b'\'') && bytes.get(boundary) == Some(&b'\'') {
                let exact = |e: &Edge| e.cost == 0.0 && e.end == skip(boundary);
                if node.edges.iter().any(exact) {
                    node.edges.retain(|e| exact(e));
                    node.initial = None;
                }
            }
            node.edges
                .sort_by(|a, b| b.cost.total_cmp(&a.cost).then(b.end.cmp(&a.end)));
        }
        Some(Self { nodes, start, t9 })
    }

    fn end(&self) -> usize {
        self.nodes.len() - 1
    }

    fn has_full_parse(&self) -> bool {
        let mut reachable = vec![false; self.nodes.len()];
        reachable[self.start] = true;
        for (i, node) in self.nodes.iter().enumerate() {
            if reachable[i] {
                for edge in &node.edges {
                    if edge.cost == 0.0 {
                        reachable[edge.end] = true;
                    }
                }
            }
        }
        reachable[self.end()]
    }

    fn sidebar(&self, lex: &Lexicon, preferred_first: Option<&str>) -> Vec<PossibleSyllable> {
        let mut i = self.start;
        while self.nodes[i].pinned {
            i = self.nodes[i].edges[0].end;
        }
        let remaining = self.end().saturating_sub(i);
        let mut choices = Vec::new();
        for edge in &self.nodes[i].edges {
            if edge.cost != 0.0 {
                continue;
            }
            let syllable = SYLLABLES[edge.id as usize];
            let word = lex
                .lookup_single_chars(edge.id, 0, 1)
                .first()
                .or_else(|| lex.lookup_exact_syllables(&[edge.id], 1).first());
            let mut score = log_freq(word.map_or(0.0, |w| w.weight))
                + (edge.end - i) as f32 * 2.2
                + if edge.end == self.end() { 1.5 } else { 0.0 };
            // Marginal single-consonant readings (m/n) shouldn't crowd out full CV syllables
            // like "mo"/"no" when more than one digit has been entered.
            if remaining > 1 && matches!(syllable, "m" | "n" | "ng") {
                score -= 4.5;
            }
            if preferred_first == Some(syllable) {
                score += 3.5;
            }
            choices.push(PossibleSyllable {
                raw_start: i,
                raw_end: edge.end,
                syllable: syllable.into(),
                score,
            });
        }
        choices.sort_by(|a, b| b.score.total_cmp(&a.score));
        choices
    }
}

#[derive(Clone, Copy, Default)]
struct SyllableSeq {
    ids: [SyllableId; MAX_WORD],
    len: u8,
}

impl SyllableSeq {
    fn single(id: SyllableId) -> Self {
        let mut seq = Self::default();
        seq.ids[0] = id;
        seq.len = 1;
        seq
    }

    fn push(mut self, id: SyllableId) -> Self {
        if (self.len as usize) < MAX_WORD {
            self.ids[self.len as usize] = id;
            self.len += 1;
        }
        self
    }

    fn as_slice(&self) -> &[SyllableId] {
        &self.ids[..self.len as usize]
    }
}

fn format_syllables(ids: &[SyllableId]) -> Option<String> {
    if ids.is_empty() {
        return None;
    }
    let mut out = String::new();
    for (idx, &id) in ids.iter().enumerate() {
        if idx > 0 {
            out.push('\'');
        }
        out.push_str(SYLLABLES[id as usize]);
    }
    Some(out)
}

#[derive(Clone, Copy)]
struct Word<'a> {
    entries: &'a [WordEntry],
    end: usize,
    count: usize,
    cost: f32,
    typing: Typing,
    syllables: SyllableSeq,
}

#[derive(Clone, Copy)]
struct State<'a> {
    cursor: PhraseCursor<'a>,
    pos: usize,
    cost: f32,
    typing: Typing,
    syllables: SyllableSeq,
}

impl Lattice {
    fn words<'a>(
        &self,
        lex: &'a Lexicon,
        start: usize,
        initial_cost: Option<f32>,
    ) -> Vec<Word<'a>> {
        let mut words = Vec::new();
        if let Some(cost) = initial_cost {
            // The digit index collapses all letter combinations of a short code.
            let mut pos = start;
            let mut key = SmallVec::<[u8; MAX_WORD]>::new();
            while key.len() < MAX_WORD {
                let Some((b, end)) = self.nodes[pos].initial else {
                    break;
                };
                key.push(b);
                let entries = if self.t9 {
                    lex.lookup_t9_abbrev(&key, BEAM)
                } else {
                    lex.lookup_abbrev(&key, BEAM)
                };
                if !entries.is_empty() {
                    words.push(Word {
                        entries,
                        end,
                        count: key.len(),
                        cost: cost * key.len() as f32,
                        typing: Typing::Initial,
                        syllables: SyllableSeq::default(),
                    });
                }
                pos = end;
            }
        }
        let mut frontier = vec![State {
            cursor: lex.phrase_cursor(),
            pos: start,
            cost: 0.0,
            typing: Typing::Full,
            syllables: SyllableSeq::default(),
        }];
        let mut next = Vec::new();
        for count in 1..=MAX_WORD {
            for state in frontier.drain(..) {
                let node = &self.nodes[state.pos];
                let mut extend = |edge: Edge, initial: bool| {
                    let mode = if initial {
                        Typing::Initial
                    } else if edge.cost == TYPO_COST {
                        Typing::Corrected
                    } else {
                        Typing::Full
                    };
                    let Some(typing) = state.typing.combine(mode) else {
                        return;
                    };
                    let Some(cursor) = state.cursor.advance(edge.id) else {
                        return;
                    };
                    let cost = state.cost + edge.cost;
                    let syllables = state.syllables.push(edge.id);
                    let entries = cursor.entries(BEAM);
                    if !entries.is_empty() && (!initial || count != 1) {
                        words.push(Word {
                            entries,
                            end: edge.end,
                            count,
                            cost,
                            typing,
                            syllables,
                        });
                    }
                    if edge.end < self.end() && count < MAX_WORD && cursor.can_extend() {
                        next.push(State {
                            cursor,
                            pos: edge.end,
                            cost,
                            typing,
                            syllables,
                        });
                    }
                };
                for &edge in &node.edges {
                    extend(edge, false);
                }
                // Mixed shorthand such as "nhao" uses one wildcard syllable.
                // Pure shorthand is already resolved by the dedicated indexes.
                if state.typing == Typing::Full
                    && let (Some(cost), Some((letter, end))) = (initial_cost, node.initial)
                {
                    let (lo, hi) = if self.t9 {
                        let d = (letter - b'2') as usize;
                        (b"adgjmptw"[d], b"cfilosvz"[d])
                    } else {
                        (letter, letter)
                    };
                    let first = SYLLABLES.partition_point(|s| s.as_bytes()[0] < lo);
                    for (id, s) in SYLLABLES.iter().enumerate().skip(first) {
                        if s.as_bytes()[0] > hi {
                            break;
                        }
                        extend(
                            Edge {
                                id: id as u16,
                                end,
                                cost,
                            },
                            true,
                        );
                    }
                }
            }
            if next.is_empty() {
                break;
            }
            if next.len() > BEAM {
                next.sort_by(|a, b| b.cost.total_cmp(&a.cost).then(b.pos.cmp(&a.pos)));
                next.truncate(BEAM);
            }
            std::mem::swap(&mut frontier, &mut next);
        }
        words
    }
}

#[derive(Clone, Copy)]
struct Path<'a> {
    previous: Option<(usize, usize)>,
    last: &'a str,
    score: f32,
    count: usize,
    typing: Typing,
    syllables: SyllableSeq,
    raw_start: usize,
    raw_end: usize,
}

type Beams<'a> = Vec<Vec<Path<'a>>>;

fn insert<'a>(beam: &mut Vec<Path<'a>>, path: Path<'a>) {
    let i = beam.partition_point(|p| p.score >= path.score);
    if i >= BEAM {
        return;
    }
    if let Some(duplicate) = beam
        .iter()
        .position(|p| p.previous == path.previous && p.last == path.last)
    {
        if duplicate < i {
            return;
        }
        beam.remove(duplicate);
    }
    beam.insert(i, path);
    beam.truncate(BEAM);
}

fn search<'a>(
    graph: &Lattice,
    lex: &'a Lexicon,
    initial_cost: Option<f32>,
) -> (Beams<'a>, Vec<Candidate>) {
    let mut beams: Beams = vec![Vec::new(); graph.nodes.len()];
    beams[graph.start].push(Path {
        previous: None,
        last: "",
        score: 0.0,
        count: 0,
        typing: Typing::Full,
        syllables: SyllableSeq::default(),
        raw_start: graph.start,
        raw_end: graph.start,
    });
    let mut prefixes = Vec::new();
    for start in graph.start..graph.end() {
        if beams[start].is_empty() {
            continue;
        }
        let (past, future) = beams.split_at_mut(start + 1);
        for word in graph.words(lex, start, initial_cost) {
            let target = &mut future[word.end - start - 1];
            let word_pinyin = format_syllables(word.syllables.as_slice());
            for entry in word.entries {
                let score = log_freq(entry.weight) + word.cost;
                let text = lex.text(entry);
                if start == graph.start && word.end < graph.end() && text.chars().nth(1).is_some() {
                    prefixes.push(candidate_with_pinyin(
                        text.into(),
                        word_pinyin.clone(),
                        word.end,
                        word.count,
                        score,
                        Kind::Phrase,
                        Source::PhraseIndex,
                        word.typing == Typing::Initial,
                    ));
                }
                for (index, prev) in past[start].iter().enumerate() {
                    let total =
                        prev.score + score - if prev.count == 0 { 0.0 } else { SEGMENT_COST };
                    // Predecessors are finalized and sorted; no later one can
                    // improve the beam once this bound fails.
                    if target.len() == BEAM && total <= target[BEAM - 1].score {
                        break;
                    }
                    let Some(typing) = prev.typing.combine(word.typing) else {
                        continue;
                    };
                    insert(
                        target,
                        Path {
                            previous: (prev.count > 0).then_some((start, index)),
                            last: text,
                            score: total,
                            count: prev.count + word.count,
                            typing,
                            syllables: word.syllables,
                            raw_start: start,
                            raw_end: word.end,
                        },
                    );
                }
            }
        }
    }
    (beams, prefixes)
}

fn format_raw_abbrev(raw: &str, start: usize, end: usize) -> String {
    let slice = raw.get(start..end).unwrap_or("");
    let cleaned: Vec<char> = slice.chars().filter(|&c| c != '\'').collect();
    if cleaned.len() <= 1 {
        return cleaned.into_iter().collect();
    }
    let mut out = String::with_capacity(cleaned.len() * 2);
    for (i, ch) in cleaned.into_iter().enumerate() {
        if i > 0 {
            out.push('\'');
        }
        out.push(ch);
    }
    out
}

fn complete(beams: &Beams, end: usize, raw: &str) -> Vec<Candidate> {
    let mut output = Vec::new();
    for path in &beams[end] {
        let mut parts = SmallVec::<[&str; 8]>::new();
        let mut py_parts = SmallVec::<[String; 8]>::new();
        let mut step = path;
        loop {
            parts.push(step.last);
            if let Some(py) = format_syllables(step.syllables.as_slice()) {
                py_parts.push(py);
            } else {
                let fallback = format_raw_abbrev(raw, step.raw_start, step.raw_end);
                if !fallback.is_empty() {
                    py_parts.push(fallback);
                }
            }
            let Some((pos, i)) = step.previous else { break };
            step = &beams[pos][i];
        }
        let single = parts.len() == 1 && path.last.chars().nth(1).is_none();
        // One-syllable characters are paged by the posting-list merge.
        if single && path.count == 1 {
            continue;
        }
        let (kind, source) = if parts.len() > 1 {
            (Kind::Sentence, Source::LatticeDecoder)
        } else if single {
            (Kind::SingleChar, Source::SingleCharStream)
        } else {
            (Kind::Phrase, Source::PhraseIndex)
        };
        let text = parts.into_iter().rev().collect();
        py_parts.reverse();
        let pinyin = (!py_parts.is_empty()).then(|| py_parts.join("'"));
        output.push(candidate_with_pinyin(
            text,
            pinyin,
            end,
            path.count,
            path.score,
            kind,
            source,
            path.typing == Typing::Initial,
        ));
    }
    output
}

fn singles(
    graph: &Lattice,
    lex: &Lexicon,
    initial_cost: Option<f32>,
    limit: usize,
    results: &mut Vec<Candidate>,
) -> bool {
    // A k-way merge touches just one head per reading, even for large postings.
    let mut streams: Vec<_> = graph.nodes[graph.start]
        .edges
        .iter()
        .filter_map(|&edge| {
            let entries = lex.lookup_single_chars(edge.id, 0, usize::MAX);
            (!entries.is_empty()).then_some(Word {
                end: edge.end,
                cost: edge.cost,
                count: 1,
                entries,
                typing: Typing::Full,
                syllables: SyllableSeq::single(edge.id),
            })
        })
        .collect();
    if let (Some(cost), Some((key, end))) = (initial_cost, graph.nodes[graph.start].initial)
        && end == graph.end()
    {
        let words = if graph.t9 {
            lex.lookup_t9_abbrev(&[key], usize::MAX)
        } else {
            lex.lookup_abbrev(&[key], usize::MAX)
        };
        if !words.is_empty() {
            streams.push(Word {
                end,
                cost,
                count: 1,
                entries: words,
                typing: Typing::Initial,
                syllables: SyllableSeq::default(),
            });
        }
    }
    let mut seen = FxHashSet::default();
    while !streams.is_empty() {
        let rank = |stream: &Word| {
            let coverage = (stream.end - graph.start) as f32 * 0.45;
            log_freq(stream.entries[0].weight) + stream.cost + coverage
        };
        let i = (0..streams.len())
            .max_by(|&a, &b| {
                (streams[a].end == graph.end())
                    .cmp(&(streams[b].end == graph.end()))
                    .then_with(|| rank(&streams[a]).total_cmp(&rank(&streams[b])))
            })
            .unwrap();
        let Word {
            end,
            cost,
            entries,
            typing,
            syllables,
            ..
        } = streams[i];
        let abbrev = typing == Typing::Initial;
        let text = lex.text(&entries[0]);
        if entries.len() == 1 {
            streams.swap_remove(i);
        } else {
            streams[i].entries = &entries[1..];
        }
        if (abbrev && text.chars().nth(1).is_some()) || !seen.insert(text) {
            continue;
        }
        if seen.len() > limit {
            return true;
        }
        results.push(candidate_with_pinyin(
            text.into(),
            format_syllables(syllables.as_slice()),
            end,
            1,
            log_freq(entries[0].weight) + cost,
            Kind::SingleChar,
            Source::SingleCharStream,
            abbrev,
        ));
    }
    false
}

fn decode(
    lex: &Lexicon,
    raw: &str,
    pinned: &[PinnedSyllable],
    cfg: &EngineConfig,
    batch: usize,
    t9: bool,
) -> DecodeResult {
    let Some(graph) = Lattice::build(raw, pinned, cfg, t9) else {
        return DecodeResult {
            preedit: raw.to_owned(),
            ..DecodeResult::default()
        };
    };
    let short = raw.len() <= cfg.t9_abbrev_max_len;
    let mut initials = if !cfg.enable_abbreviation || (t9 && !short) {
        None
    } else if t9 && graph.has_full_parse() {
        Some(INITIAL_COST - 5.0)
    } else {
        Some(INITIAL_COST)
    };
    let (mut beams, mut prefixes) = search(&graph, lex, initials);
    if t9 && !short && cfg.enable_abbreviation && beams[graph.end()].is_empty() {
        initials = Some(INITIAL_COST);
        (beams, prefixes) = search(&graph, lex, initials);
    }
    let mut candidates = complete(&beams, graph.end(), raw);
    prefixes.sort_by(|a, b| {
        b.score
            .total_cmp(&a.score)
            .then(b.consumed_len.cmp(&a.consumed_len))
    });
    let mut seen = FxHashSet::default();
    prefixes.retain(|c| seen.insert(c.id));
    prefixes.truncate(cfg.primary_block_size);
    candidates.extend(prefixes);
    let limit = cfg
        .single_char_floor
        .max(1)
        .saturating_mul(batch.saturating_add(1));
    let has_more_singles = singles(&graph, lex, initials, limit, &mut candidates);
    candidates.sort_by(|a, b| {
        let tier = |c: &Candidate| {
            if c.consumed_len == raw.len() {
                0
            } else if c.kind == Kind::Phrase {
                1
            } else {
                2
            }
        };
        tier(a).cmp(&tier(b)).then_with(|| {
            if tier(a) == 2 {
                std::cmp::Ordering::Equal
            } else {
                b.score.total_cmp(&a.score)
            }
        })
    });
    let mut texts = FxHashSet::default();
    candidates.retain(|c| texts.insert(c.text.clone()));
    let top_pinyin = candidates
        .first()
        .and_then(|c| c.pinyin.as_deref())
        .unwrap_or("");
    let preferred_first = top_pinyin.split('\'').next().filter(|s| !s.is_empty());
    let possible_syllables = graph.sidebar(lex, preferred_first);
    let preedit = if let Some(head) = candidates.first()
        && let Some(py) = head.pinyin.as_deref()
        && !py.is_empty()
    {
        if head.consumed_len >= raw.len() {
            py.to_owned()
        } else {
            let tail = raw[head.consumed_len..].trim_start_matches('\'');
            if tail.is_empty() {
                py.to_owned()
            } else {
                format!("{py}'{tail}")
            }
        }
    } else if let Some(first) = possible_syllables.first() {
        first.syllable.clone()
    } else {
        raw.to_owned()
    };
    DecodeResult {
        candidates,
        has_more_singles,
        possible_syllables,
        preedit,
    }
}

/// Single-character pages are cumulative. Batch zero contains single_char_floor entries.
pub fn decode_qwerty(
    lex: &Lexicon,
    raw_input: &str,
    pinned: &[PinnedSyllable],
    cfg: &EngineConfig,
    single_batch: usize,
) -> DecodeResult {
    decode(lex, raw_input, pinned, cfg, single_batch, false)
}

/// Long digit strings use shorthand only if the full-syllable beam is empty.
pub fn decode_t9(
    lex: &Lexicon,
    digits: &str,
    pinned: &[PinnedSyllable],
    cfg: &EngineConfig,
    single_batch: usize,
) -> DecodeResult {
    decode(lex, digits, pinned, cfg, single_batch, true)
}

pub use crate::english::decode_english;
