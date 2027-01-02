use crate::correction::{self, Edit};
use crate::{DecodeResult, candidate_with_readings, log_freq};
use boxime_core::{
    Candidate, CandidateKind as Kind, CandidateSource as Source, EngineConfig, PinnedSyllable,
    PossibleSyllable,
};
use boxime_lexicon::{
    Lexicon, PhraseCursor, SyllableId, WordEntry,
    pinyin::{MAX_SYLLABLE_LEN, SYLLABLES, fuzzy_variants, syllable_id, t9_prefixes},
};
use rustc_hash::FxHashSet;
use smallvec::SmallVec;

const BEAM: usize = 24;
const MAX_WORD: usize = 8;
const SEGMENT_COST: f32 = 3.0;
const INITIAL_COST: f32 = -2.2;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Typing {
    Full,
    Corrected,
    Double,
    Initial,
}

impl Typing {
    // Mixing edits with initials makes short codes match unrelated common words.
    fn combine(self, other: Self) -> Option<Self> {
        match (self, other) {
            (Self::Full, mode) | (mode, Self::Full) => Some(mode),
            (Self::Corrected, Self::Corrected) => Some(Self::Double),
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
    edit: Option<Edit>,
}
#[derive(Default)]
struct Node {
    edges: SmallVec<[Edge; 8]>,
    initial: Option<(u8, usize)>,
    /// Original T9 keypad digit and post-delimiter next index, preserved even when
    /// abbreviations are disabled or a delimiter restricts full edges.
    t9_digit: Option<(u8, usize)>,
    pinned: bool,
    /// When pinned to a single-letter initial (e.g. T9 sidebar 'h' on "45"
    /// or 'z' on "96"), stores `(lowercase_letter, end_pos)`.
    pinned_initial: Option<(u8, usize)>,
}

fn t9_digit_initials(digit: u8) -> &'static [u8] {
    match digit {
        b'2' => b"abc",
        b'3' => b"def",
        b'4' => b"gh",
        b'5' => b"jkl",
        b'6' => b"mno",
        b'7' => b"pqrs",
        b'8' => b"t",
        b'9' => b"wxyz",
        _ => b"",
    }
}

/// Complete letter set shown on each T9 keycap for the left sidebar.
fn t9_digit_letters(digit: u8) -> &'static [&'static str] {
    match digit {
        b'2' => &["a", "b", "c"],
        b'3' => &["d", "e", "f"],
        b'4' => &["g", "h", "i"],
        b'5' => &["j", "k", "l"],
        b'6' => &["m", "n", "o"],
        b'7' => &["p", "q", "r", "s"],
        b'8' => &["t", "u", "v"],
        b'9' => &["w", "x", "y", "z"],
        _ => &[],
    }
}

impl Node {
    fn add(&mut self, id: SyllableId, end: usize, cost: f32) {
        if let Some(e) = self.edges.iter_mut().find(|e| e.id == id && e.end == end) {
            e.cost = e.cost.max(cost);
        } else {
            self.edges.push(Edge {
                id,
                end,
                cost,
                edit: None,
            });
        }
    }

    fn letters(&mut self, s: &str, end: usize, cfg: &EngineConfig, allow_bare_nasal: bool) {
        if let Some(id) = syllable_id(s)
            && (allow_bare_nasal || !matches!(s, "m" | "n"))
        {
            self.add(id, end, 0.0);
        }
        for (variant, cost) in fuzzy_variants(s, &cfg.fuzzy) {
            if !allow_bare_nasal && matches!(variant, "m" | "n") {
                continue;
            }
            self.add(syllable_id(variant).unwrap(), end, cost);
        }
    }
    fn add_edit(&mut self, id: SyllableId, end: usize, edit: Edit) {
        let cost = edit.cost();
        let paired = |edit| match edit {
            Some(Edit::Across(second)) => Some(second),
            _ => None,
        };
        if let Some(edge) = self
            .edges
            .iter_mut()
            .find(|e| e.id == id && e.end == end && paired(e.edit) == paired(Some(edit)))
        {
            if cost > edge.cost {
                edge.cost = cost;
                edge.edit = Some(edit);
            }
        } else {
            self.edges.push(Edge {
                id,
                end,
                cost,
                edit: Some(edit),
            });
        }
    }
}

// Compute the cheapest prefix and suffix before probing the phrase trie.
// Length changes use both slots in the two-edit search so they cannot
// consume the beam with speculative partial syllables.
fn prune_edits(nodes: &mut [Node], start: usize) {
    let end = nodes.len() - 1;
    let mut prefix = vec![3_u8; nodes.len()];
    let mut suffix = vec![3_u8; nodes.len()];
    let cost = |e: &Edge| match e.edit {
        None => 0,
        Some(Edit::Missing | Edit::Extra | Edit::Double) => 2,
        _ => 1,
    };
    prefix[start] = 0;
    for (i, node) in nodes.iter().enumerate() {
        for e in &node.edges {
            prefix[e.end] = prefix[e.end].min(prefix[i] + cost(e));
        }
    }
    suffix[end] = 0;
    let exact = prefix[end] == 0;
    let budget = if exact || end - start < 6 { 1 } else { 2 };
    for i in (start..end).rev() {
        for e in &nodes[i].edges {
            suffix[i] = suffix[i].min(suffix[e.end] + cost(e));
        }
        nodes[i].edges.retain(|e| {
            let Some(edit) = e.edit else {
                return true;
            };
            if budget == 1 && edit == Edit::Double {
                return false;
            }
            if !exact && edit == Edit::Neighbor {
                e.cost += 0.15;
            }
            prefix[i] + cost(e).min(budget) + suffix[e.end] <= budget
        });
    }
}

struct Lattice {
    nodes: Vec<Node>,
    start: usize,
    t9: bool,
    allow_trailing_initial: bool,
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
                    b.is_ascii_lowercase() || crate::mixed::is_symbol(b)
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
            let end = skip(b);
            let syl = pin.syllable.to_ascii_lowercase();
            let span_len = s[a..b].bytes().filter(|&c| c != b'\'').count();
            let is_single_letter_pin =
                syl.len() == 1 && span_len == 1 && syl.as_bytes()[0].is_ascii_lowercase();
            let full_id = syllable_id(&syl);
            if full_id.is_none() && !is_single_letter_pin {
                return None;
            }
            locked[a..b].fill(true);
            nodes[a].pinned = true;
            if let Some(id) = full_id {
                nodes[a].add(id, end, 0.0);
            }
            if is_single_letter_pin {
                let ch = syl.as_bytes()[0];
                nodes[a].pinned_initial = Some((ch, end));
                nodes[a].initial = Some((ch, end));
            }
        }
        // Do not run adjacent-key typo substitutions when the entire input is already
        // a valid exact Mandarin syllable (e.g. "bo", "pi", "ga", "nu", "yo", "ping"),
        // otherwise high-frequency neighbor syllables hijack the user's exact input.
        let trimmed_whole = s.trim_matches('\'');
        let allow_typo = cfg.enable_typo_correction
            && trimmed_whole.len() >= 2
            && if t9 {
                boxime_lexicon::t9_syllables(trimmed_whole).is_empty()
            } else {
                syllable_id(trimmed_whole).is_none()
            };

        // A delimiter is consumed by the preceding edge. Neither initial nor
        // correction edges may cross a delimiter or even enter a locked span.
        let mut boundary = s.len();
        for i in (start..s.len()).rev() {
            if bytes[i] == b'\'' || locked[i] || (!t9 && crate::mixed::is_symbol(bytes[i])) {
                boundary = i;
                continue;
            }
            let node = &mut nodes[i];
            let segment = &s[i..boundary.min(i + MAX_SYLLABLE_LEN)];
            let standalone_single = (i == start || bytes[i - 1] == b'\'')
                && (i + 1 == s.len() || bytes[i + 1] == b'\'');
            if t9 && (b'2'..=b'9').contains(&bytes[i]) {
                node.t9_digit = Some((bytes[i], skip(i + 1)));
            }
            if cfg.enable_abbreviation {
                node.initial = Some((bytes[i], skip(i + 1)));
            }
            if t9 {
                for (len, ids) in t9_prefixes(segment) {
                    for &id in ids {
                        if len == 1
                            && !standalone_single
                            && matches!(SYLLABLES[id as usize], "m" | "n")
                        {
                            continue;
                        }
                        node.add(id, skip(i + len), 0.0);
                    }
                }
            } else {
                for len in 1..=segment.len() {
                    node.letters(
                        &segment[..len],
                        skip(i + len),
                        cfg,
                        len > 1 || standalone_single,
                    );
                }
            }
            if allow_typo && !t9 {
                correction::visit(
                    &bytes[i..boundary],
                    trimmed_whole.len() >= 3,
                    trimmed_whole.len() >= 6,
                    |len, id, edit| {
                        // "n'hao" already has a wildcard reading in the abbreviation index.
                        if cfg.enable_abbreviation
                            && len == 1
                            && edit == Edit::Missing
                            && SYLLABLES[id as usize].as_bytes()[0] == bytes[i]
                        {
                            return;
                        }
                        node.add_edit(id, skip(i + len), edit);
                    },
                );
            } else if allow_typo && t9 && trimmed_whole.len() >= 5 {
                correction::visit_t9(&s[i..boundary], |len, id, edit| {
                    node.add_edit(id, skip(i + len), edit);
                });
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
        if allow_typo {
            prune_edits(&mut nodes, start);
        }
        Some(Self {
            nodes,
            start,
            t9,
            allow_trailing_initial: t9 && cfg.enable_abbreviation,
        })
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
                        // On multi-digit T9, an unpinned 1-digit vowel ('a'/'e'/'o') appended
                        // to another syllable (e.g. "766" = "po"+"o", "966" = "wo"+"o") is not
                        // a real full-pinyin word and must not suppress 3-key abbreviations
                        // such as "什么呢" ("766") or "怎么呢" ("966").
                        if self.t9
                            && self.end() - self.start > 1
                            && !node.pinned
                            && edge.end - i == 1
                        {
                            continue;
                        }
                        reachable[edge.end] = true;
                    }
                }
            }
        }
        reachable[self.end()]
    }

    fn next_unpinned_start(&self) -> usize {
        let mut i = self.start;
        while i < self.end() && self.nodes[i].pinned {
            if let Some(edge) = self.nodes[i].edges.first() {
                i = edge.end;
            } else if let Some((_, end)) = self.nodes[i].pinned_initial {
                i = end;
            } else {
                break;
            }
        }
        i
    }

    fn sidebar(&self, lex: &Lexicon, preferred_first: Option<&str>) -> Vec<PossibleSyllable> {
        let i = self.next_unpinned_start();
        let mut choices = Vec::new();
        for edge in &self.nodes[i].edges {
            if edge.cost != 0.0 {
                continue;
            }
            let syllable = SYLLABLES[edge.id as usize];
            let score = if self.t9 {
                syllable.len() as f32
            } else {
                let word = lex
                    .lookup_single_chars(edge.id, 0, 1)
                    .first()
                    .or_else(|| lex.lookup_exact_syllables(&[edge.id], 1).first());
                let mut score = log_freq(word.map_or(0.0, |w| w.weight))
                    + (edge.end - i) as f32 * 2.2
                    + if edge.end == self.end() { 1.5 } else { 0.0 };
                if self.end() - i > 1 && matches!(syllable, "m" | "n" | "ng") {
                    score -= 4.5;
                }
                if preferred_first == Some(syllable) {
                    score += 3.5;
                }
                score
            };
            choices.push(PossibleSyllable {
                raw_start: i,
                raw_end: edge.end,
                syllable: syllable.into(),
                score,
                selected: false,
            });
        }
        if self.t9
            && i < self.end()
            && let Some((digit, end)) = self.nodes[i].t9_digit
        {
            // Expose every letter printed on the current T9 key alongside multi-letter
            // syllables (e.g. "4" -> g, h, i; "8" -> t, u, v; "96" -> wo, yo, w, x, y, z).
            for &sym in t9_digit_letters(digit) {
                if choices.iter().any(|c| c.syllable == sym) {
                    continue;
                }
                choices.push(PossibleSyllable {
                    raw_start: i,
                    raw_end: end,
                    syllable: sym.into(),
                    score: 1.0,
                    selected: false,
                });
            }
        }
        // T9 uses spelling length (excluding delimiters) and pinyin dictionary order.
        // Candidate weights must never move a tap target between or within prefix groups.
        if self.t9 {
            choices.sort_unstable_by(|a, b| {
                b.syllable
                    .len()
                    .cmp(&a.syllable.len())
                    .then_with(|| a.syllable.cmp(&b.syllable))
            });
        } else {
            choices.sort_by(|a, b| b.score.total_cmp(&a.score));
        }
        choices
    }
}

#[derive(Clone, Copy, Default)]
struct SyllableSeq {
    ids: [SyllableId; MAX_WORD],
    ends: [u16; MAX_WORD],
    initial_mask: u8,
    len: u8,
}

impl SyllableSeq {
    fn single(id: SyllableId, end: usize) -> Self {
        let mut seq = Self::default();
        seq.ids[0] = id;
        seq.ends[0] = end.min(u16::MAX as usize) as u16;
        seq.len = 1;
        seq
    }

    fn push(mut self, id: SyllableId, end: usize, is_initial: bool) -> Self {
        if (self.len as usize) < MAX_WORD {
            let idx = self.len as usize;
            self.ids[idx] = id;
            self.ends[idx] = end.min(u16::MAX as usize) as u16;
            if is_initial {
                self.initial_mask |= 1 << idx;
            }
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

/// Formats `(honest_preedit, dictionary_comment)` for a decoded word span.
///
/// - On 26-key Qwerty, `honest_preedit` always echoes the user's actual typed letters
///   segmented along exact span boundaries (e.g. `zong'guo`, `j'tian`, `po'm`, `ni'hso`),
///   never mutating or inventing letters. `dictionary_comment` carries the lexicon's full
///   pinyin when it differs (for optional candidate annotations).
/// - On T9, 1-digit wildcard initials render strictly as a single initial letter (e.g. `j'tian`),
///   never expanding into full syllables, and explicit user pins are preserved verbatim.
#[allow(clippy::too_many_arguments)]
fn format_word_readings(
    lex: &Lexicon,
    graph: &Lattice,
    pins: &[PinnedSyllable],
    text: &str,
    raw: &str,
    start: usize,
    end: usize,
    seq: &SyllableSeq,
) -> (Option<String>, Option<String>) {
    if seq.len == 0 {
        if !graph.t9 && text.bytes().any(|c| c.is_ascii_alphanumeric()) {
            return (
                Some(raw[start..end].trim_end_matches('\'').to_owned()),
                None,
            );
        }
        let abbrev = format_raw_abbrev(lex, graph, text, raw, start, end);
        return ((!abbrev.is_empty()).then_some(abbrev), None);
    }
    let dict_py = format_syllables(seq.as_slice());
    let raw_bytes = raw.as_bytes();
    let mut honest = SmallVec::<[String; MAX_WORD]>::new();
    for k in 0..(seq.len as usize) {
        let seg_start = if k == 0 {
            start
        } else {
            seq.ends[k - 1] as usize
        };
        let seg_end = (seq.ends[k] as usize).min(raw.len());
        let mut a = seg_start.min(seg_end);
        while a < seg_end && raw_bytes[a] == b'\'' {
            a += 1;
        }
        let mut b = seg_end;
        while b > a && raw_bytes[b - 1] == b'\'' {
            b -= 1;
        }
        if let Some(pin) = pins.iter().find(|p| p.raw_start == a) {
            honest.push(pin.syllable.to_ascii_lowercase());
        } else if !graph.t9 {
            if a < b {
                honest.push(raw[a..b].to_ascii_lowercase());
            }
        } else if (seq.initial_mask & (1 << k)) != 0 {
            let syl = SYLLABLES[seq.ids[k] as usize];
            if let Some(first) = syl.chars().next() {
                honest.push(first.to_string());
            }
        } else {
            honest.push(SYLLABLES[seq.ids[k] as usize].to_owned());
        }
    }
    let honest_py = (!honest.is_empty()).then(|| honest.join("'"));
    let comment = if dict_py != honest_py { dict_py } else { None };
    (honest_py, comment)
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
            // When any slot is pinned to a concrete letter on T9 (e.g. 'h' on "45"),
            // expand remaining digits to valid Mandarin initials and query exact abbrevs.
            let mut pos = start;
            let mut slots = SmallVec::<[(u8, bool); MAX_WORD]>::new();
            let mut has_pinned_letter = false;
            while slots.len() < MAX_WORD {
                let Some((b, end)) = self.nodes[pos].initial else {
                    break;
                };
                let is_letter = !self.t9 || self.nodes[pos].pinned_initial.is_some();
                if self.t9 && self.nodes[pos].pinned_initial.is_some() {
                    has_pinned_letter = true;
                }
                slots.push((b, is_letter));
                // Do not emit unpinned 1-digit T9 single-char abbrev words inside multi-word
                // sentence chaining (prevents artificial "破你"/"我你" beating 3-key phrases
                // like "什么呢"/"怎么呢"; 1-digit T9 inputs are served by `singles()`).
                if slots.len() == 1 && self.t9 && !self.nodes[start].pinned {
                    pos = end;
                    continue;
                }
                if !self.t9 || !has_pinned_letter {
                    let key: SmallVec<[u8; MAX_WORD]> = slots.iter().map(|&(b, _)| b).collect();
                    let entries = if self.t9 {
                        lex.lookup_t9_abbrev(&key, BEAM)
                    } else {
                        lex.lookup_abbrev(&key, BEAM)
                    };
                    if !entries.is_empty() {
                        words.push(Word {
                            entries,
                            end,
                            count: slots.len(),
                            cost: cost * slots.len() as f32,
                            typing: Typing::Initial,
                            syllables: SyllableSeq::default(),
                        });
                    }
                } else {
                    let mut combos: SmallVec<[SmallVec<[u8; MAX_WORD]>; 16]> = SmallVec::new();
                    combos.push(SmallVec::new());
                    let mut feasible = true;
                    for &(b, is_letter) in &slots {
                        let choices: &[u8] = if is_letter {
                            std::slice::from_ref(&b)
                        } else {
                            t9_digit_initials(b)
                        };
                        if choices.is_empty() || combos.len().saturating_mul(choices.len()) > 64 {
                            feasible = false;
                            break;
                        }
                        let mut next_combos = SmallVec::new();
                        for prefix in &combos {
                            for &ch in choices {
                                let mut c = prefix.clone();
                                c.push(ch);
                                next_combos.push(c);
                            }
                        }
                        combos = next_combos;
                    }
                    if feasible {
                        for key in &combos {
                            let entries = lex.lookup_abbrev(key, BEAM);
                            if !entries.is_empty() {
                                words.push(Word {
                                    entries,
                                    end,
                                    count: slots.len(),
                                    cost: cost * slots.len() as f32,
                                    typing: Typing::Initial,
                                    syllables: SyllableSeq::default(),
                                });
                            }
                        }
                    }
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
        for _ in 1..=MAX_WORD {
            for state in frontier.drain(..) {
                let node = &self.nodes[state.pos];
                let mut extend = |edge: Edge, initial: bool| {
                    let mode = if initial {
                        Typing::Initial
                    } else if edge.edit == Some(Edit::Double) {
                        Typing::Double
                    } else if edge.edit.is_some() {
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
                    let (cursor, syllables) = if let Some(Edit::Across(second)) = edge.edit {
                        if state.syllables.len as usize + 2 > MAX_WORD {
                            return;
                        }
                        let split = state.pos + SYLLABLES[edge.id as usize].len();
                        let Some(next) = cursor.advance(second) else {
                            return;
                        };
                        (
                            next,
                            state
                                .syllables
                                .push(edge.id, split, false)
                                .push(second, edge.end, false),
                        )
                    } else {
                        (cursor, state.syllables.push(edge.id, edge.end, initial))
                    };
                    let count = syllables.len as usize;
                    let limit = if matches!(typing, Typing::Corrected | Typing::Double) {
                        6
                    } else {
                        BEAM
                    };
                    if (!initial || count != 1)
                        && let entries = cursor.entries(limit)
                        && !entries.is_empty()
                    {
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
                    // Never pair a wildcard initial (e.g. 'y' on "yo" or pinned 'y' on "96")
                    // with a 1-char marginal syllable ('o'/'a'/'e'/'m'/'n') into an artificial
                    // mixed form like "you'o" that crowds out real readings and abbreviations.
                    if state.typing == Typing::Initial && edge.end - state.pos <= 1 {
                        continue;
                    }
                    extend(edge, false);
                }
                // Mixed shorthand such as "nhao" or trailing-initial completion such as
                // "zhe'y" ("这样") / "na'me'zhe'y" ("那么这样") uses one wildcard syllable.
                // Pure shorthand is already resolved by the dedicated indexes.
                let trailing_initial = self.allow_trailing_initial
                    && state.syllables.len > 0
                    && state.typing == Typing::Full
                    && node.initial.is_some_and(|(_, end)| end == self.end());
                let wildcard_cost =
                    initial_cost.or_else(|| trailing_initial.then_some(INITIAL_COST));
                if state.typing == Typing::Full
                    && let (Some(cost), Some((letter, end))) = (wildcard_cost, node.initial)
                {
                    // Leading T9 wildcards (state.syllables.len == 0) must be followed by a
                    // real multi-digit full syllable so they never pair with 1-digit vowels
                    // ("you'o"). Trailing T9 wildcards (state.syllables.len > 0) extend an
                    // already-matched full syllable into a partial phrase ("zhe" + '9' -> "这样").
                    let allow_wildcard = !self.t9
                        || state.syllables.len > 0
                        || (end < self.end()
                            && self.nodes[end].edges.iter().any(|e| e.end - end >= 2));
                    if allow_wildcard {
                        let (lo, hi) = if self.t9 && node.pinned_initial.is_none() {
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
                                    edit: None,
                                },
                                true,
                            );
                        }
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
    // The predecessor always ends at raw_start, in an already finalized beam.
    previous: usize,
    last: &'a str,
    score: f32,
    count: usize,
    typing: Typing,
    syllables: SyllableSeq,
    raw_start: usize,
}

type Beams<'a> = Vec<Vec<Path<'a>>>;

fn insert<'a>(beam: &mut Vec<Path<'a>>, path: Path<'a>) {
    let i = beam.partition_point(|p| p.score >= path.score);
    if i >= BEAM {
        return;
    }
    if let Some(duplicate) = beam.iter().position(|p| {
        p.raw_start == path.raw_start && p.previous == path.previous && p.last == path.last
    }) {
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
    raw: &'a str,
    pins: &[PinnedSyllable],
    initial_cost: Option<f32>,
) -> (Beams<'a>, Vec<Candidate>) {
    let mut beams: Beams = vec![Vec::new(); graph.nodes.len()];
    beams[graph.start].push(Path {
        previous: 0,
        last: "",
        score: 0.0,
        count: 0,
        typing: Typing::Full,
        syllables: SyllableSeq::default(),
        raw_start: graph.start,
    });
    let mut prefixes = Vec::new();
    for start in graph.start..graph.end() {
        if beams[start].is_empty() {
            continue;
        }
        let (past, future) = beams.split_at_mut(start + 1);
        let first = start == graph.start;
        let penalty = if first { 0.0 } else { SEGMENT_COST };
        if !graph.t9 {
            crate::mixed::visit(lex, raw, pins, start, |end, text, score| {
                let target = &mut future[end - start - 1];
                for (index, prev) in past[start].iter().enumerate() {
                    if prev.typing != Typing::Full {
                        continue;
                    }
                    let total = prev.score + score - penalty;
                    if target.len() == BEAM && total <= target[BEAM - 1].score {
                        break;
                    }
                    insert(
                        target,
                        Path {
                            previous: index,
                            last: text,
                            score: total,
                            count: prev.count + 1,
                            typing: Typing::Full,
                            syllables: SyllableSeq::default(),
                            raw_start: start,
                        },
                    );
                }
            });
        }
        for word in graph.words(lex, start, initial_cost) {
            // An unpinned T9 vowel cannot extend a sentence as a word on its
            // own. Multi-syllable words ending in that vowel remain eligible.
            if graph.t9
                && !first
                && word.end - start == 1
                && word.typing == Typing::Full
                && !graph.nodes[start].pinned
            {
                continue;
            }
            let target = &mut future[word.end - start - 1];
            let prefix = first
                && word.end < graph.end()
                && !matches!(word.typing, Typing::Corrected | Typing::Double);
            for entry in word.entries {
                let score = log_freq(entry.weight) + word.cost;
                if !prefix
                    && target.len() == BEAM
                    && past[start][0].score + score - penalty <= target[BEAM - 1].score
                {
                    continue;
                }
                let text = lex.text(entry);
                if prefix && text.chars().nth(1).is_some() {
                    let (prefix_py, prefix_comment) = format_word_readings(
                        lex,
                        graph,
                        pins,
                        text,
                        raw,
                        start,
                        word.end,
                        &word.syllables,
                    );
                    prefixes.push(candidate_with_readings(
                        text.into(),
                        prefix_py,
                        prefix_comment,
                        word.end,
                        word.count,
                        score,
                        Kind::Phrase,
                        Source::PhraseIndex,
                        word.typing == Typing::Initial,
                    ));
                }
                for (index, prev) in past[start].iter().enumerate() {
                    let total = prev.score + score - penalty;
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
                            previous: index,
                            last: text,
                            score: total,
                            count: prev.count + word.count,
                            typing,
                            syllables: word.syllables,
                            raw_start: start,
                        },
                    );
                }
            }
        }
    }
    (beams, prefixes)
}

fn t9_fallback_letter(digit: u8) -> char {
    match digit {
        b'2' => 'a',
        b'3' => 'd',
        b'4' => 'g',
        b'5' => 'j',
        b'6' => 'm',
        b'7' => 'p',
        b'8' => 't',
        b'9' => 'w',
        other => other as char,
    }
}

/// Converts any unparsed T9 digit string into readable pinyin letters so Chinese
/// preedit never displays raw keypad digits (`2..=9`).
pub fn t9_digits_to_pinyin(raw: &str) -> String {
    let bytes = raw.as_bytes();
    let mut i = 0;
    let mut parts: SmallVec<[String; 8]> = SmallVec::new();
    while i < bytes.len() {
        if bytes[i] == b'\'' {
            i += 1;
            continue;
        }
        if !(b'2'..=b'9').contains(&bytes[i]) {
            let start = i;
            while i < bytes.len() && bytes[i] != b'\'' && !(b'2'..=b'9').contains(&bytes[i]) {
                i += 1;
            }
            if let Some(seg) = raw.get(start..i)
                && !seg.is_empty()
            {
                parts.push(seg.to_owned());
            }
            continue;
        }
        // Greedy longest valid Mandarin syllable prefix when available.
        let mut matched: Option<(&'static str, usize)> = None;
        let max_len = MAX_SYLLABLE_LEN.min(bytes.len() - i);
        for len in (2..=max_len).rev() {
            if !bytes[i..i + len].iter().all(|b| (b'2'..=b'9').contains(b)) {
                continue;
            }
            if let Some(&id) = boxime_lexicon::pinyin::t9_syllables(&raw[i..i + len]).first() {
                matched = Some((SYLLABLES[id as usize], len));
                break;
            }
        }
        if let Some((syl, len)) = matched {
            parts.push(syl.to_owned());
            i += len;
        } else {
            parts.push(t9_fallback_letter(bytes[i]).to_string());
            i += 1;
        }
    }
    parts.join("'")
}

fn format_raw_abbrev(
    lex: &Lexicon,
    graph: &Lattice,
    text: &str,
    raw: &str,
    start: usize,
    end: usize,
) -> String {
    let bytes = raw.as_bytes();
    let end = end.min(bytes.len());
    let mut positions = SmallVec::<[(usize, u8); 8]>::new();
    for (offset, &b) in bytes[start..end].iter().enumerate() {
        if b != b'\'' {
            positions.push((start + offset, b));
        }
    }
    if positions.is_empty() {
        return String::new();
    }
    let mut out = String::with_capacity(positions.len() * 2);
    let chars: SmallVec<[char; 8]> = text.chars().collect();
    for (i, &(pos, b)) in positions.iter().enumerate() {
        if i > 0 {
            out.push('\'');
        }
        if let Some((pinned_ch, _)) = graph.nodes.get(pos).and_then(|n| n.pinned_initial) {
            out.push(pinned_ch as char);
        } else if graph.t9 && (b'2'..=b'9').contains(&b) {
            let ch = chars
                .get(i)
                .and_then(|&c| lex.char_initial_for_t9(c, b))
                .unwrap_or_else(|| t9_fallback_letter(b));
            out.push(ch);
        } else {
            out.push(b as char);
        }
    }
    out
}

// Reuse postings across the final beam. Overlapping spans recover evidence
// discarded by a single best segmentation, without another trie search per path.
#[derive(Default)]
struct Evidence<'a> {
    entries: rustc_hash::FxHashMap<[SyllableId; 4], &'a [WordEntry]>,
}

impl<'a> Evidence<'a> {
    fn score(&mut self, lex: &'a Lexicon, text: &str, ids: &[SyllableId], words: usize) -> f32 {
        if text.chars().count() != ids.len() {
            return 0.;
        }
        let mut offsets: SmallVec<[usize; 16]> = text.char_indices().map(|(i, _)| i).collect();
        offsets.push(text.len());
        // Partially offset the segment penalty in long clauses. The opening
        // phrase already has its full lexical score and no preceding context.
        let mut score = 0.4 * words.saturating_sub(1).min(6) as f32;
        for i in ids.len().saturating_sub(12)..ids.len() - 1 {
            let max_span = if i == 0 { 2 } else { 4.min(ids.len() - i) };
            for n in 2..=max_span {
                let mut key = [SyllableId::MAX; 4];
                key[..n].copy_from_slice(&ids[i..i + n]);
                let postings = self
                    .entries
                    .entry(key)
                    .or_insert_with(|| lex.lookup_exact_syllables(&ids[i..i + n], 12));
                let span = &text[offsets[i]..offsets[i + n]];
                for e in postings.iter() {
                    if e.weight < 500. {
                        break;
                    }
                    if lex.text(e) == span {
                        let (coef, cap) = match n {
                            2 => (0.04, 0.16),
                            3 => (1.5, 2.2),
                            _ => (0.2, 0.6),
                        };
                        score += (coef * (e.weight / 500.).ln()).min(cap);
                        break;
                    }
                }
            }
        }
        if text.ends_with([
            '是', '把', '被', '比', '将', '让', '跟', '与', '和', '但', '或',
        ]) {
            score -= 2.0;
        }
        if text.starts_with(['的', '了', '着', '吗', '吧', '呢'])
            || (text.starts_with(['里', '外', '上', '下']) && text.chars().nth(1) == Some('的'))
        {
            score -= 0.8;
        }
        score
    }
}

fn complete(
    beams: &Beams,
    end: usize,
    raw: &str,
    pins: &[PinnedSyllable],
    lex: &Lexicon,
    graph: &Lattice,
) -> Vec<Candidate> {
    let mut output = Vec::new();
    let mut evidence = Evidence::default();
    for path in &beams[end] {
        let mut parts = SmallVec::<[&str; 8]>::new();
        let mut py_parts = SmallVec::<[String; 8]>::new();
        let mut dict_parts = SmallVec::<[String; 8]>::new();
        let mut step = path;
        let mut step_end = end;
        let mut ids = SmallVec::<[SyllableId; 16]>::new();
        let use_context = path.count >= 5 && path.typing != Typing::Initial;
        loop {
            if use_context {
                ids.extend(step.syllables.as_slice().iter().rev().copied());
            }
            parts.push(step.last);
            let (honest, dict) = format_word_readings(
                lex,
                graph,
                pins,
                step.last,
                raw,
                step.raw_start,
                step_end,
                &step.syllables,
            );
            if let Some(h) = honest {
                dict_parts.push(dict.unwrap_or_else(|| h.clone()));
                py_parts.push(h);
            }
            if step.raw_start == graph.start {
                break;
            }
            step_end = step.raw_start;
            step = &beams[step_end][step.previous];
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
        let text: String = parts.into_iter().rev().collect();
        ids.reverse();
        let context = if use_context && ids.len() == path.count {
            evidence.score(lex, &text, &ids, py_parts.len())
        } else {
            0.
        };
        py_parts.reverse();
        dict_parts.reverse();
        let pinyin = (!py_parts.is_empty()).then(|| py_parts.join("'"));
        let comment =
            (!dict_parts.is_empty() && dict_parts != py_parts).then(|| dict_parts.join("'"));
        output.push(candidate_with_readings(
            text,
            pinyin,
            comment,
            end,
            path.count,
            path.score + context,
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
    raw: &str,
    pins: &[PinnedSyllable],
    initial_cost: Option<f32>,
    limit: usize,
    results: &mut Vec<Candidate>,
) -> bool {
    // A k-way merge touches just one head per reading, even for large postings.
    let mut streams: Vec<_> = graph.nodes[graph.start]
        .edges
        .iter()
        .filter_map(|&edge| {
            if edge.edit.is_some_and(|edit| {
                !matches!(
                    edit,
                    Edit::Swap | Edit::Neighbor | Edit::Slant | Edit::Repeat
                )
            }) {
                return None;
            }
            let entries = lex.lookup_single_chars(edge.id, 0, usize::MAX);
            (!entries.is_empty()).then_some(Word {
                end: edge.end,
                cost: edge.cost,
                count: 1,
                entries,
                typing: Typing::Full,
                syllables: SyllableSeq::single(edge.id, edge.end),
            })
        })
        .collect();
    if let (Some(cost), Some((key, end))) = (initial_cost, graph.nodes[graph.start].initial)
        && (end == graph.end() || graph.nodes[graph.start].pinned_initial.is_some())
    {
        let words = if graph.t9 && graph.nodes[graph.start].pinned_initial.is_none() {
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
        let (py, comment) =
            format_word_readings(lex, graph, pins, text, raw, graph.start, end, &syllables);
        results.push(candidate_with_readings(
            text.into(),
            py,
            comment,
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

fn decode_candidates(
    graph: &Lattice,
    lex: &Lexicon,
    raw: &str,
    pinned: &[PinnedSyllable],
    cfg: &EngineConfig,
    batch: usize,
    t9: bool,
) -> (Vec<Candidate>, bool) {
    let short = raw.len() <= cfg.t9_abbrev_max_len;
    let has_pinned_initial = graph.nodes.iter().any(|n| n.pinned_initial.is_some());
    let mut initials = if !cfg.enable_abbreviation || (t9 && !short && !has_pinned_initial) {
        None
    } else if t9 && graph.has_full_parse() && !has_pinned_initial {
        Some(INITIAL_COST - 5.0)
    } else {
        Some(INITIAL_COST)
    };
    let (mut beams, mut prefixes) = search(graph, lex, raw, pinned, initials);
    if t9 && !short && cfg.enable_abbreviation && beams[graph.end()].is_empty() {
        initials = Some(INITIAL_COST);
        (beams, prefixes) = search(graph, lex, raw, pinned, initials);
    }
    let mut candidates = complete(&beams, graph.end(), raw, pinned, lex, graph);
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
    let has_more_singles = singles(graph, lex, raw, pinned, initials, limit, &mut candidates);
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
    (candidates, has_more_singles)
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
            preedit: if t9 {
                t9_digits_to_pinyin(raw)
            } else {
                raw.to_owned()
            },
            ..DecodeResult::default()
        };
    };
    let (candidates, has_more_singles) =
        decode_candidates(&graph, lex, raw, pinned, cfg, batch, t9);
    let possible_syllables =
        if t9 && !pinned.is_empty() && graph.next_unpinned_start() == graph.end() {
            // Keep the last pinned slot's pre-pin sidebar order intact so selecting a
            // syllable only highlights it in place instead of moving it to the top.
            pinned
                .iter()
                .max_by_key(|p| p.raw_start)
                .and_then(|last_pin| {
                    let prev_pins: Vec<PinnedSyllable> = pinned
                        .iter()
                        .filter(|p| p.raw_start != last_pin.raw_start)
                        .cloned()
                        .collect();
                    let prev_graph = Lattice::build(raw, &prev_pins, cfg, true)?;
                    let mut choices = prev_graph.sidebar(lex, None);
                    let active = last_pin.syllable.to_ascii_lowercase();
                    for choice in &mut choices {
                        choice.selected = choice.syllable == active;
                    }
                    Some(choices)
                })
                .unwrap_or_default()
        } else if t9 {
            graph.sidebar(lex, None)
        } else {
            let top_pinyin = candidates
                .first()
                .and_then(|c| c.pinyin.as_deref())
                .unwrap_or("");
            let preferred_first = top_pinyin
                .split('\'')
                .nth(pinned.len())
                .filter(|s| !s.is_empty());
            graph.sidebar(lex, preferred_first)
        };
    let mut preedit = if let Some(head) = candidates.first()
        && let Some(py) = head.pinyin.as_deref()
        && !py.is_empty()
    {
        if head.consumed_len >= raw.len() {
            py.to_owned()
        } else {
            let tail = raw[head.consumed_len..].trim_start_matches('\'');
            let tail_py = if t9 {
                t9_digits_to_pinyin(tail)
            } else {
                tail.to_owned()
            };
            if tail_py.is_empty() {
                py.to_owned()
            } else {
                format!("{py}'{tail_py}")
            }
        }
    } else if t9 {
        t9_digits_to_pinyin(raw)
    } else if let Some(first) = possible_syllables.first() {
        first.syllable.clone()
    } else {
        raw.to_owned()
    };
    // Preserve every explicit user pin verbatim in preedit so choosing 'y' never gets
    // rewritten into a full syllable like "you".
    if !pinned.is_empty() {
        let mut segs: Vec<String> = preedit.split('\'').map(String::from).collect();
        for (idx, pin) in pinned.iter().enumerate() {
            if idx < segs.len() {
                segs[idx] = pin.syllable.to_ascii_lowercase();
            }
        }
        preedit = segs.join("'");
    }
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
