//! Token-level Prefix KV-Cache scheduling and single-pass Tree-Mask candidate rescoring.
//!
//! Keeps the Rust engine's tokenization, window shifting, and multi-token candidate scoring
//! byte-for-byte aligned with `ml-ctx/ctx_lm/{tokenizer,kv_cache}.py`.
use boxime_core::{BoximeError, BoximeResult};
use std::{collections::HashMap, fs::File, path::Path};

pub const MASK_VALUE: f32 = -100.0;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KvGeometry {
    pub layers: usize,
    pub kv_heads: usize,
    pub head_dim: usize,
    pub kv_max_len: usize,
    pub prefix_max_len: usize,
    pub tree_max_nodes: usize,
    pub default_context_tokens: usize,
    pub has_cache_positions: bool,
}

impl KvGeometry {
    /// Legacy `BoximeLM-25M` (v1) static geometry.
    pub const fn legacy_v1() -> Self {
        Self {
            layers: 8,
            kv_heads: 2,
            head_dim: 64,
            kv_max_len: 128,
            prefix_max_len: 128,
            tree_max_nodes: 0,
            default_context_tokens: 32,
            has_cache_positions: false,
        }
    }

    pub const fn kv_tensor_len(&self) -> usize {
        self.kv_heads * self.kv_max_len * self.head_dim
    }

    pub const fn kv_tensor_count(&self) -> usize {
        self.layers * 2
    }
}

fn is_cjk(ch: char) -> bool {
    matches!(
        ch as u32,
        0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF
    )
}

/// Deterministic longest-match tokenizer supporting both v1 (`pad=0, unk=1`) and
/// v2 (`pad=0, unk=1, bos=2, eos=3`) vocabularies.
pub struct VocabTokenizer {
    pub(crate) vocab: Vec<String>,
    lookup: HashMap<String, i32>,
    pub(crate) predictable: Vec<bool>,
    max_word_chars: usize,
    pub pad_id: i32,
    pub unk_id: i32,
    first_regular_id: i32,
}

impl VocabTokenizer {
    pub fn load(path: &Path) -> BoximeResult<Self> {
        Self::load_with_specials(path, 0, 1, 2)
    }

    pub fn load_with_specials(
        path: &Path,
        pad_id: i32,
        unk_id: i32,
        first_regular_id: i32,
    ) -> BoximeResult<Self> {
        let vocab: Vec<String> = serde_json::from_reader(File::open(path)?)
            .map_err(|e| BoximeError::Ai(e.to_string()))?;
        Self::from_vocab(vocab, pad_id, unk_id, first_regular_id)
    }

    pub fn from_vocab(
        vocab: Vec<String>,
        pad_id: i32,
        unk_id: i32,
        first_regular_id: i32,
    ) -> BoximeResult<Self> {
        if vocab.len() < first_regular_id.max(2) as usize {
            return Err(BoximeError::Ai("empty or invalid vocab.json".into()));
        }
        let mut lookup = HashMap::with_capacity(vocab.len());
        let mut predictable = Vec::with_capacity(vocab.len());
        let mut max_word_chars = 1usize;
        for (i, token) in vocab.iter().enumerate() {
            let id = i as i32;
            lookup.insert(token.clone(), id);
            let char_len = token.chars().count();
            if id >= first_regular_id && char_len <= 8 {
                max_word_chars = max_word_chars.max(char_len);
            }
            let ok = id >= first_regular_id
                && !token.is_empty()
                && char_len <= 6
                && token.chars().all(is_cjk);
            predictable.push(ok);
        }
        Ok(Self {
            vocab,
            lookup,
            predictable,
            max_word_chars,
            pad_id,
            unk_id,
            first_regular_id,
        })
    }

    pub fn vocab_size(&self) -> usize {
        self.vocab.len()
    }

    pub fn first_regular_id(&self) -> i32 {
        self.first_regular_id
    }

    pub fn lookup_exact(&self, word: &str) -> Option<i32> {
        self.lookup
            .get(word)
            .copied()
            .filter(|&id| id >= self.first_regular_id)
    }

    pub fn tokenize(&self, text: &str) -> Vec<i32> {
        let mut ids = Vec::new();
        for piece in text.split_whitespace() {
            if let Some(id) = self.lookup_exact(piece) {
                ids.push(id);
                continue;
            }
            let chars: Vec<char> = piece.chars().collect();
            let mut i = 0;
            while i < chars.len() {
                let max_l = self.max_word_chars.min(chars.len() - i);
                let mut matched = None;
                for l in (1..=max_l).rev() {
                    let candidate: String = chars[i..i + l].iter().collect();
                    if let Some(id) = self.lookup_exact(&candidate) {
                        matched = Some((id, l));
                        break;
                    }
                }
                if let Some((id, l)) = matched {
                    ids.push(id);
                    i += l;
                } else {
                    ids.push(self.unk_id);
                    i += 1;
                }
            }
        }
        ids
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PrefixSyncPlan {
    Empty,
    CacheHit,
    Advance {
        keep_slots: usize,
        append_tokens: Vec<i32>,
    },
}

/// Plans incremental prefix KV-Cache updates with cold-jump focus budgeting and
/// half-window shifting so continuous typing never invalidates the entire cache per word.
pub fn plan_prefix_sync(
    cached_tokens: &[i32],
    has_last_logits: bool,
    incoming_tokens: &[i32],
    geom: KvGeometry,
) -> PrefixSyncPlan {
    if incoming_tokens.is_empty() {
        return PrefixSyncPlan::Empty;
    }

    let focus = geom.default_context_tokens.clamp(1, geom.prefix_max_len);
    let target: &[i32] = if incoming_tokens.len() > geom.prefix_max_len {
        // Half-window shift retains at least max(focus, prefix_max/2) recent tokens.
        let keep = focus.max(geom.prefix_max_len / 2).min(geom.prefix_max_len);
        &incoming_tokens[incoming_tokens.len() - keep..]
    } else if cached_tokens.is_empty() && incoming_tokens.len() > focus {
        // Cold start / cursor jump into a long paragraph: focus on recent 4..8+ tokens
        // so first prefill stays comfortably inside the latency budget.
        &incoming_tokens[incoming_tokens.len() - focus..]
    } else {
        incoming_tokens
    };

    let lcp = cached_tokens
        .iter()
        .zip(target.iter())
        .take_while(|(a, b)| a == b)
        .count();

    if lcp == target.len() && lcp == cached_tokens.len() && has_last_logits {
        return PrefixSyncPlan::CacheHit;
    }

    // If the cursor jumped to completely unrelated text longer than the focus window,
    // trim the new target down to the focus window instead of prefilling stale history.
    if lcp == 0 && target.len() > focus {
        let trimmed = &target[target.len() - focus..];
        return PrefixSyncPlan::Advance {
            keep_slots: 0,
            append_tokens: trimmed.to_vec(),
        };
    }

    PrefixSyncPlan::Advance {
        keep_slots: lcp,
        append_tokens: target[lcp..].to_vec(),
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TreeNode {
    pub token_id: i32,
    pub depth: usize,
    pub ancestors: Vec<usize>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CandidateTreePlan {
    pub nodes: Vec<TreeNode>,
    /// Per-candidate `(source_node_or_none, target_token_id, token_char_len)`.
    /// `None` reads from prefix `last_logits`; `Some(idx)` reads from `tree_logits[idx]`.
    pub candidate_steps: Vec<Vec<(Option<usize>, i32, usize)>>,
}

/// Packs multi-token candidate prefixes into a shared Prefix Trie capped at `tree_max_nodes`.
/// Single-token candidates consume 0 tree nodes and are scored directly from `last_logits`.
pub fn build_candidate_tree(
    tokenizer: &VocabTokenizer,
    candidates: &[String],
    tree_max_nodes: usize,
) -> CandidateTreePlan {
    let mut nodes: Vec<TreeNode> = Vec::new();
    let mut children: HashMap<(Option<usize>, i32), usize> = HashMap::new();
    let mut candidate_steps: Vec<Vec<(Option<usize>, i32, usize)>> =
        Vec::with_capacity(candidates.len());
    let first_reg = tokenizer.first_regular_id();
    let tok_chars = |id: i32| -> usize {
        tokenizer
            .vocab
            .get(id as usize)
            .map_or(1, |s| s.chars().count().max(1))
    };

    for cand in candidates {
        let toks = tokenizer.tokenize(cand);
        if toks.is_empty() || toks[0] < first_reg {
            candidate_steps.push(Vec::new());
            continue;
        }
        if toks.len() == 1 || tree_max_nodes == 0 {
            candidate_steps.push(vec![(None, toks[0], tok_chars(toks[0]))]);
            continue;
        }

        let mut steps = Vec::with_capacity(toks.len());
        steps.push((None, toks[0], tok_chars(toks[0])));
        let mut parent: Option<usize> = None;
        for pair in toks.windows(2) {
            let cur_tok = pair[0];
            let next_tok = pair[1];
            if cur_tok < first_reg || next_tok < first_reg {
                break;
            }
            let key = (parent, cur_tok);
            let node_idx = if let Some(&idx) = children.get(&key) {
                idx
            } else {
                if nodes.len() >= tree_max_nodes {
                    break;
                }
                let (depth, mut ancestors) = match parent {
                    None => (0, Vec::new()),
                    Some(p) => {
                        let mut a = nodes[p].ancestors.clone();
                        a.push(p);
                        (nodes[p].depth + 1, a)
                    }
                };
                ancestors.shrink_to_fit();
                let idx = nodes.len();
                nodes.push(TreeNode {
                    token_id: cur_tok,
                    depth,
                    ancestors,
                });
                children.insert(key, idx);
                idx
            };
            steps.push((Some(node_idx), next_tok, tok_chars(next_tok)));
            parent = Some(node_idx);
        }
        candidate_steps.push(steps);
    }

    CandidateTreePlan {
        nodes,
        candidate_steps,
    }
}

pub struct TreeTensors {
    pub input_ids: Vec<i32>,
    pub position_ids: Vec<i32>,
    pub cache_positions: Vec<i32>,
    pub attention_mask: Vec<f32>,
    pub seq_len: usize,
}

/// Builds static or exact-length Tree-Mask input tensors for a read-only rescoring forward pass.
pub fn build_tree_tensors(
    plan: &CandidateTreePlan,
    prefix_len: usize,
    seq_len: usize,
    kv_max_len: usize,
    pad_id: i32,
) -> BoximeResult<TreeTensors> {
    let n = plan.nodes.len();
    if n == 0 || seq_len < n || prefix_len + seq_len > kv_max_len {
        return Err(BoximeError::Ai(format!(
            "invalid tree tensor geometry: nodes={n}, seq={seq_len}, prefix={prefix_len}, kv_max={kv_max_len}"
        )));
    }
    let mut input_ids = vec![pad_id; seq_len];
    let mut position_ids = vec![prefix_len as i32; seq_len];
    let mut cache_positions = Vec::with_capacity(seq_len);
    for r in 0..seq_len {
        cache_positions.push((prefix_len + r) as i32);
    }
    let mut attention_mask = vec![MASK_VALUE; seq_len * kv_max_len];

    for (i, node) in plan.nodes.iter().enumerate() {
        input_ids[i] = node.token_id;
        position_ids[i] = (prefix_len + node.depth).min(kv_max_len - 1) as i32;
        let row = &mut attention_mask[i * kv_max_len..(i + 1) * kv_max_len];
        row[..prefix_len].fill(0.0);
        for &anc in &node.ancestors {
            row[prefix_len + anc] = 0.0;
        }
        row[prefix_len + i] = 0.0;
    }
    // Padded rows attend to slot 0 to avoid NaN in softmax.
    for i in n..seq_len {
        attention_mask[i * kv_max_len] = 0.0;
    }

    Ok(TreeTensors {
        input_ids,
        position_ids,
        cache_positions,
        attention_mask,
        seq_len,
    })
}

fn log_sum_exp(logits: &[f32]) -> f32 {
    let max_v = logits.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    if !max_v.is_finite() {
        return 0.0;
    }
    let sum_exp: f32 = logits.iter().map(|&x| (x - max_v).exp()).sum();
    max_v + sum_exp.ln()
}

/// Computes calibrated candidate rescoring boosts from prefix logits and optional tree logits.
///
/// Normalizes joint log-probability by scored Unicode character count (not token count) so
/// rare phrases split into multiple single-character tokens never gain an artificial bonus
/// over whole-word in-vocabulary candidates.
pub fn score_plan_from_logits(
    plan: &CandidateTreePlan,
    prefix_logits: &[f32],
    tree_logits: Option<(&[f32], usize)>,
) -> Vec<f32> {
    const CENTER_CHAR_LP: f32 = -5.0;
    const SCALE: f32 = 0.55;
    const CLAMP: f32 = 2.5;

    let prefix_lse = log_sum_exp(prefix_logits);
    let tree_lses: Vec<f32> = match tree_logits {
        Some((buf, vocab_size)) if vocab_size > 0 => (0..plan.nodes.len())
            .map(|i| {
                let start = i * vocab_size;
                let end = (start + vocab_size).min(buf.len());
                log_sum_exp(&buf[start..end])
            })
            .collect(),
        _ => Vec::new(),
    };

    let mut scores = Vec::with_capacity(plan.candidate_steps.len());
    for steps in &plan.candidate_steps {
        if steps.is_empty() {
            scores.push(0.0);
            continue;
        }
        let mut total_lp = 0.0f32;
        let mut scored_chars = 0usize;
        for &(src, target_id, char_len) in steps {
            let tid = target_id as usize;
            match src {
                None => {
                    if let Some(&logit) = prefix_logits.get(tid) {
                        total_lp += logit - prefix_lse;
                        scored_chars += char_len.max(1);
                    }
                }
                Some(node_idx) => {
                    if let Some((buf, vocab_size)) = tree_logits
                        && node_idx < tree_lses.len()
                        && let Some(&logit) = buf.get(node_idx * vocab_size + tid)
                    {
                        total_lp += logit - tree_lses[node_idx];
                        scored_chars += char_len.max(1);
                    }
                }
            }
        }
        if scored_chars == 0 {
            scores.push(0.0);
            continue;
        }
        let per_char_lp = total_lp / scored_chars as f32;
        let calibrated = ((per_char_lp - CENTER_CHAR_LP) * SCALE).clamp(-CLAMP, CLAMP);
        scores.push(if calibrated.is_finite() {
            calibrated
        } else {
            0.0
        });
    }
    scores
}

/// Picks top next-word predictions from cached prefix logits with anti-repetition and
/// a minimum probability floor so noisy low-confidence tokens are suppressed.
pub fn select_next_words(
    tokenizer: &VocabTokenizer,
    prefix_logits: &[f32],
    last_token: Option<i32>,
    limit: usize,
    min_prob: f32,
) -> Vec<String> {
    if limit == 0 || prefix_logits.is_empty() {
        return Vec::new();
    }
    let lse = log_sum_exp(prefix_logits);
    let min_lp = min_prob.max(1e-6).ln();
    let mut best: Vec<(usize, f32)> = Vec::with_capacity(limit + 1);
    for (id, &logit) in prefix_logits.iter().enumerate() {
        if !tokenizer.predictable.get(id).copied().unwrap_or(false) || !logit.is_finite() {
            continue;
        }
        if last_token == Some(id as i32) {
            continue;
        }
        let lp = logit - lse;
        if best.len() < limit || lp > best.last().unwrap().1 {
            let pos = best.partition_point(|&(_, s)| s >= lp);
            best.insert(pos, (id, lp));
            if best.len() > limit {
                best.pop();
            }
        }
    }
    let filtered: Vec<String> = best
        .iter()
        .filter(|&&(_, lp)| lp >= min_lp)
        .map(|&(id, _)| tokenizer.vocab[id].clone())
        .collect();
    if !filtered.is_empty() {
        return filtered;
    }
    best.into_iter()
        .take(limit.min(3))
        .map(|(id, _)| tokenizer.vocab[id].clone())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn golden_tokenizer() -> VocabTokenizer {
        let vocab: Vec<String> = [
            "<pad>", "<unk>", "<bos>", "<eos>", "今", "天", "气", "真", "好", "人", "工", "智",
            "能", "服", "务", "今天", "天气", "人工", "智能", "服务", "Python",
        ]
        .into_iter()
        .map(str::to_owned)
        .collect();
        VocabTokenizer::from_vocab(vocab, 0, 1, 4).unwrap()
    }

    #[test]
    fn tokenizer_matches_python_golden_vectors() {
        let tok = golden_tokenizer();
        assert_eq!(tok.tokenize("今天天气真好"), vec![15, 16, 7, 8]);
        assert_eq!(tok.tokenize("人工智能"), vec![17, 18]);
        assert_eq!(tok.tokenize("人工服务"), vec![17, 19]);
        assert_eq!(tok.tokenize("今天 Python 气"), vec![15, 20, 6]);
        assert_eq!(tok.tokenize("<pad>"), vec![1, 1, 1, 1, 1]);
    }

    #[test]
    fn prefix_sync_handles_hit_append_rollback_jump_and_half_shift() {
        let geom = KvGeometry {
            layers: 8,
            kv_heads: 2,
            head_dim: 64,
            kv_max_len: 48,
            prefix_max_len: 12,
            tree_max_nodes: 8,
            default_context_tokens: 6,
            has_cache_positions: true,
        };
        // Cold start into long text trims to focus budget (6).
        let long: Vec<i32> = (10..20).collect();
        assert_eq!(
            plan_prefix_sync(&[], false, &long, geom),
            PrefixSyncPlan::Advance {
                keep_slots: 0,
                append_tokens: vec![14, 15, 16, 17, 18, 19],
            }
        );
        // Exact cache hit during typing.
        assert_eq!(
            plan_prefix_sync(&[14, 15, 16], true, &[14, 15, 16], geom),
            PrefixSyncPlan::CacheHit
        );
        // Incremental +1 commit.
        assert_eq!(
            plan_prefix_sync(&[14, 15, 16], true, &[14, 15, 16, 17], geom),
            PrefixSyncPlan::Advance {
                keep_slots: 3,
                append_tokens: vec![17],
            }
        );
        // Backspace rollback keeps LCP.
        assert_eq!(
            plan_prefix_sync(&[14, 15, 16, 17], true, &[14, 15, 19], geom),
            PrefixSyncPlan::Advance {
                keep_slots: 2,
                append_tokens: vec![19],
            }
        );
        // Exceeding prefix_max_len (12) performs half-window shift (retains 6 recent tokens).
        let overflow: Vec<i32> = (10..25).collect();
        assert_eq!(
            plan_prefix_sync(&(10..22).collect::<Vec<_>>(), true, &overflow, geom),
            PrefixSyncPlan::Advance {
                keep_slots: 0,
                append_tokens: vec![19, 20, 21, 22, 23, 24],
            }
        );
    }

    #[test]
    fn tree_plan_shares_prefixes_isolates_siblings_and_scores_multitoken_phrases() {
        let tok = golden_tokenizer();
        let cands = vec![
            "天气".into(),
            "人工智能".into(),
            "人工服务".into(),
            "人工服务智能".into(),
        ];
        let plan = build_candidate_tree(&tok, &cands, 8);
        // Shared node 0 = "人工" (depth 0), node 1 = "服务" (depth 1, anc [0]).
        assert_eq!(plan.nodes.len(), 2);
        assert_eq!(plan.nodes[0].token_id, 17);
        assert_eq!(plan.nodes[0].depth, 0);
        assert_eq!(plan.nodes[1].token_id, 19);
        assert_eq!(plan.nodes[1].depth, 1);
        assert_eq!(plan.nodes[1].ancestors, vec![0]);

        // Verify attention mask isolates unrelated branches.
        let cands2 = vec!["人工智能".into(), "今天天气".into()];
        let plan2 = build_candidate_tree(&tok, &cands2, 8);
        assert_eq!(plan2.nodes.len(), 2); // sibling 0: 人工, sibling 1: 今天
        let tensors = build_tree_tensors(&plan2, 4, 4, 16, 0).unwrap();
        assert_eq!(tensors.position_ids[0], 4);
        assert_eq!(tensors.position_ids[1], 4);
        assert_eq!(tensors.cache_positions, vec![4, 5, 6, 7]);
        // Node 0 attends to prefix [0..4) + slot 4, NOT slot 5.
        let row0 = &tensors.attention_mask[..16];
        let row1 = &tensors.attention_mask[16..32];
        assert_eq!(row0[3], 0.0);
        assert_eq!(row0[4], 0.0);
        assert_eq!(row0[5], MASK_VALUE);
        // Node 1 attends to prefix [0..4) + slot 5, NOT slot 4.
        assert_eq!(row1[3], 0.0);
        assert_eq!(row1[4], MASK_VALUE);
        assert_eq!(row1[5], 0.0);

        // Score comparison: "人工智能" beats "人工服务" when node 0 favors "智能" (18) over "服务" (19).
        let vocab_n = tok.vocab_size();
        let mut prefix_logits = vec![0.0f32; vocab_n];
        prefix_logits[17] = 2.0; // 人工
        let mut tree_logits = vec![0.0f32; plan.nodes.len() * vocab_n];
        tree_logits[18] = 5.0; // P(智能 | ctx, 人工) high
        tree_logits[19] = 0.2; // P(服务 | ctx, 人工) low
        let scores = score_plan_from_logits(&plan, &prefix_logits, Some((&tree_logits, vocab_n)));
        assert!(scores[1] > scores[2], "scores={scores:?}");
    }

    #[test]
    fn next_word_prediction_avoids_immediate_echo() {
        let tok = golden_tokenizer();
        let mut logits = vec![-2.0f32; tok.vocab_size()];
        logits[15] = 5.0; // 今天 (echo of last token)
        logits[16] = 4.0; // 天气
        logits[8] = 3.0; // 好
        let preds = select_next_words(&tok, &logits, Some(15), 4, 0.01);
        assert_eq!(preds[0], "天气");
        assert!(!preds.contains(&"今天".to_string()));
    }
}
