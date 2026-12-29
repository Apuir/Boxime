use crate::{StaticLm, UserLmStore};
use boxime_core::{Candidate, CandidateKind, EngineConfig};
use rustc_hash::FxHashSet;

pub const HEAD_SWAP_MARGIN: f32 = 0.4;

#[derive(Default)]
pub struct RankContext<'a> {
    pub context_words: &'a [&'a str],
    pub static_lm: Option<&'a StaticLm>,
    pub user_lm: Option<&'a UserLmStore>,
    pub now_ms: u64,
    /// Both arrays follow decoder order. Missing segmentations use the candidate as one token.
    pub segments: &'a [&'a [&'a str]],
    pub ai_scores: &'a [f32],
    pub has_full_parse: bool,
    pub is_short_t9: bool,
}

pub struct CandidateRanker {
    pub w_static_lm: f32,
    pub w_user: f32,
    pub w_ai: f32,
}

impl Default for CandidateRanker {
    fn default() -> Self {
        Self {
            w_static_lm: 1.,
            w_user: 1.,
            w_ai: 1.,
        }
    }
}

impl CandidateRanker {
    /// Supply fresh decoder scores for each frame. A missing user LM preserves
    /// any preferences already attached by the caller.
    pub fn rank(&self, candidates: &mut [Candidate], ctx: &RankContext<'_>) {
        if candidates.is_empty() {
            return;
        }
        let mut head_context = 0.;
        let mut best_context = 0.;
        let mut best_score = f32::NEG_INFINITY;
        for (i, c) in candidates.iter_mut().enumerate() {
            if let Some(store) = ctx.user_lm {
                c.user_preference =
                    store.net_preference(ctx.context_words.last().copied(), &c.text, ctx.now_ms);
            }
            c.is_pinned_emoji = c.kind == CandidateKind::Emoji && c.user_preference > 0.;
            let lm = ctx.static_lm.map_or(0., |model| match ctx.segments.get(i) {
                Some(tokens) if !tokens.is_empty() => {
                    model.score_sequence_normalized(ctx.context_words, tokens)
                }
                _ => model.score_next(ctx.context_words, &c.text),
            });
            let ai = ctx.ai_scores.get(i).copied().unwrap_or_default();
            let signal = self.w_static_lm * lm + self.w_ai * ai;
            c.score += signal + self.w_user * c.user_preference;
            if i == 0 {
                head_context = signal;
            } else if c.score.total_cmp(&best_score).is_gt() {
                best_score = c.score;
                best_context = signal;
            }
        }

        let (head, tail) = candidates.split_first_mut().unwrap();
        tail.sort_by(|a, b| b.score.total_cmp(&a.score));
        if head.kind == CandidateKind::Raw || tail.is_empty() {
            return;
        }
        if head.user_preference < 0. {
            if let Some(i) = tail.iter().position(|c| c.user_preference >= 0.) {
                candidates[..=i + 1].rotate_right(1);
            }
            return;
        }
        let top = &tail[0];
        let restrained = ctx.has_full_parse && ctx.is_short_t9 && top.is_abbreviation;
        if restrained && top.score <= head.score {
            return;
        }
        let personalized = top.user_preference > 0.
            && (top.user_preference > head.user_preference || top.score > head.score);
        if personalized
            || (top.user_preference >= 0. && best_context - head_context >= HEAD_SWAP_MARGIN)
        {
            candidates.swap(0, 1);
        }
    }

    pub fn apply_batching(
        &self,
        ranked: &[Candidate],
        config: &EngineConfig,
        batch: usize,
    ) -> (Vec<Candidate>, bool) {
        apply_batching(ranked, config, batch)
    }
}

/// One-based batches extend a fixed prefix until the single-char stream is exhausted.
/// A recovered head's runner-up stays adjacent even when an emoji is pinned.
pub fn apply_batching(
    ranked: &[Candidate],
    config: &EngineConfig,
    batch: usize,
) -> (Vec<Candidate>, bool) {
    let Some((head, tail)) = ranked.split_first() else {
        return (vec![], false);
    };
    let mut shown = vec![head];
    let mut rest = tail;
    if head.kind != CandidateKind::Raw
        && head.user_preference >= 0.
        && tail.first().is_some_and(|c| c.user_preference < 0.)
    {
        shown.push(&tail[0]);
        rest = &tail[1..];
    }
    let pinned = |c: &Candidate| c.kind == CandidateKind::Emoji && c.user_preference > 0.;
    shown.extend(rest.iter().filter(|c| pinned(c)));
    let mut normal = rest.iter().filter(|c| !pinned(c));
    shown.extend(normal.by_ref().take(config.primary_block_size));
    // Decoder and single-char stream IDs can differ for the same output.
    let mut seen: FxHashSet<_> = shown.iter().map(|c| c.text.as_str()).collect();
    let mut singles =
        normal.filter(|c| c.kind == CandidateKind::SingleChar && seen.insert(c.text.as_str()));
    let limit = config.single_char_floor.max(1).saturating_mul(batch);
    shown.extend(singles.by_ref().take(limit));
    (
        shown.into_iter().cloned().collect(),
        singles.next().is_some(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use CandidateKind::*;
    use boxime_core::CandidateSource;

    fn candidate(id: u64, kind: CandidateKind, score: f32, pref: f32) -> Candidate {
        Candidate {
            id,
            text: id.to_string(),
            kind,
            source: CandidateSource::LatticeDecoder,
            comment: None,
            pinyin: None,
            consumed_len: 1,
            syllable_count: 1,
            score,
            user_preference: pref,
            is_abbreviation: false,
            is_pinned_emoji: false,
        }
    }
    fn ids(c: &[Candidate]) -> Vec<u64> {
        c.iter().map(|c| c.id).collect()
    }

    #[test]
    fn raw_survives_all_signals_and_batching() {
        let mut c = [
            candidate(0, Raw, 0., -4.),
            candidate(1, English, 5., 2.),
            candidate(2, Emoji, 6., 3.),
        ];
        CandidateRanker::default().rank(
            &mut c,
            &RankContext {
                ai_scores: &[0., 100., 1.],
                ..Default::default()
            },
        );
        assert_eq!(ids(&c), [0, 1, 2]);
        assert!(c[2].is_pinned_emoji);
        assert_eq!(
            ids(&apply_batching(&c, &EngineConfig::default(), 1).0),
            [0, 2, 1]
        );
    }

    #[test]
    fn undo_promotes_first_nonnegative_and_keeps_old_head_second() {
        let mut c = [
            candidate(0, SingleChar, 10., -1.),
            candidate(1, Phrase, 8., -1.),
            candidate(2, SingleChar, 6., 0.),
            candidate(3, Emoji, 0., 1.),
        ];
        CandidateRanker::default().rank(&mut c, &RankContext::default());
        assert_eq!(ids(&c), [2, 0, 1, 3]);
        assert_eq!(
            ids(&apply_batching(&c, &EngineConfig::default(), 1).0),
            [2, 0, 3, 1]
        );
    }

    #[test]
    fn fusion_uses_decoder_order_and_average_lm_score() {
        let dir = crate::TestDir::new();
        let path = dir.0.join("rank.bxlm");
        let mut builder = crate::StaticLmBuilder::new();
        builder.insert(&["我", "喜"], -1., 0.).unwrap();
        builder.insert(&["我", "喜", "欢"], -3., 0.).unwrap();
        builder.save(&path).unwrap();
        let model = StaticLm::open(path).unwrap();
        let store = UserLmStore::open(":memory:").unwrap();
        store.record_commit("我", "喜欢", 0).unwrap();
        let mut c = [candidate(0, Raw, 0., 0.), candidate(1, Phrase, 5., 0.)];
        c[1].text = "喜欢".into();
        let ctx = RankContext {
            context_words: &["我"],
            static_lm: Some(&model),
            user_lm: Some(&store),
            segments: &[&[], &["喜", "欢"]],
            ai_scores: &[0., 0.5],
            ..Default::default()
        };
        CandidateRanker {
            w_static_lm: 0.5,
            w_user: 2.,
            w_ai: 3.,
        }
        .rank(&mut c, &ctx);
        let expected = 5. - 1. + 4. * 2f32.ln() + 1.5;
        assert!((c[1].score - expected).abs() < 1e-6);
    }

    #[test]
    fn short_t9_requires_weighted_win() {
        for (pref, winner) in [(1., 0), (3., 1)] {
            let mut c = [
                candidate(0, SingleChar, 2., 0.),
                candidate(1, Phrase, 0., pref),
            ];
            c[1].is_abbreviation = true;
            CandidateRanker::default().rank(
                &mut c,
                &RankContext {
                    has_full_parse: true,
                    is_short_t9: true,
                    ai_scores: &[0., 0.5],
                    ..Default::default()
                },
            );
            assert_eq!(c[0].id, winner);
        }
    }

    #[test]
    fn contextual_margin_uses_weighted_signal() {
        for (ai, winner) in [(0.19, 0), (0.2, 2)] {
            let mut c = [
                candidate(0, Phrase, 5., 0.),
                candidate(1, Phrase, 1., 0.),
                candidate(2, Phrase, 1., 0.),
            ];
            CandidateRanker {
                w_ai: 2.,
                ..Default::default()
            }
            .rank(
                &mut c,
                &RankContext {
                    ai_scores: &[0., 0., ai],
                    ..Default::default()
                },
            );
            assert_eq!(c[0].id, winner);
        }
    }

    #[test]
    fn repeated_stream_entries_do_not_use_up_the_floor() {
        let mut c = [
            candidate(0, SingleChar, 1., 0.),
            candidate(1, SingleChar, 0., 0.),
            candidate(2, SingleChar, 0., 0.),
            candidate(3, SingleChar, 0., 0.),
        ];
        c[1].text = c[0].text.clone();
        c[3].text = c[2].text.clone();
        let config = EngineConfig {
            primary_block_size: 0,
            single_char_floor: 1,
            ..Default::default()
        };
        let (shown, more) = apply_batching(&c, &config, 1);
        assert_eq!(ids(&shown), [0, 2]);
        assert!(!more);
    }

    #[test]
    fn batches_are_strict_prefixes_until_exhaustion() {
        let mut c = vec![
            candidate(0, Phrase, 9., 0.),
            candidate(1, SingleChar, 8., 0.),
            candidate(2, Emoji, 7., 0.),
        ];
        c.extend((3..100).map(|i| candidate(i, SingleChar, 0., 0.)));
        c.push(candidate(100, Emoji, -1., 1.));
        let mut prev = vec![];
        for batch in 1..=3 {
            let (shown, more) = apply_batching(&c, &EngineConfig::default(), batch);
            assert_eq!(ids(&shown[..4]), [0, 100, 1, 2]);
            assert!(shown.starts_with(&prev) && shown.len() > prev.len());
            assert_eq!(more, batch < 3);
            assert_eq!(shown.len(), (12 + 30 * batch).min(101));
            prev = shown;
        }
    }
}
