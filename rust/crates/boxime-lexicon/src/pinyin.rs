use boxime_core::FuzzyPinyinConfig;
use smallvec::SmallVec;
use std::sync::LazyLock;
use unicode_normalization::UnicodeNormalization;

/// The position in this sorted table is the v1 on-disk ID.
pub type SyllableId = u16;
pub const MAX_SYLLABLE_LEN: usize = 6;
pub static SYLLABLES: &[&str] = &[
    "a", "ai", "an", "ang", "ao", "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi",
    "bian", "biang", "biao", "bie", "bin", "bing", "bo", "bu", "ca", "cai", "can", "cang", "cao",
    "ce", "cei", "cen", "ceng", "cha", "chai", "chan", "chang", "chao", "che", "chen", "cheng",
    "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo",
    "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo", "da", "dai", "dan", "dang", "dao",
    "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die", "ding", "diu", "dong", "dou",
    "du", "duan", "dui", "dun", "duo", "e", "ei", "en", "eng", "er", "fa", "fan", "fang", "fei",
    "fen", "feng", "fiao", "fo", "fou", "fu", "ga", "gai", "gan", "gang", "gao", "ge", "gei",
    "gen", "geng", "gong", "gou", "gu", "gua", "guai", "guan", "guang", "gui", "gun", "guo", "ha",
    "hai", "han", "hang", "hao", "he", "hei", "hen", "heng", "hm", "hng", "hong", "hou", "hu",
    "hua", "huai", "huan", "huang", "hui", "hun", "huo", "ji", "jia", "jian", "jiang", "jiao",
    "jie", "jin", "jing", "jiong", "jiu", "ju", "juan", "jue", "jun", "ka", "kai", "kan", "kang",
    "kao", "ke", "kei", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui",
    "kun", "kuo", "la", "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian",
    "liang", "liao", "lie", "lin", "ling", "liu", "lo", "long", "lou", "lu", "luan", "lun", "luo",
    "lv", "lve", "m", "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian",
    "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu", "n", "na", "nai", "nan", "nang", "nao",
    "ne", "nei", "nen", "neng", "ng", "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu",
    "nong", "nou", "nu", "nuan", "nun", "nuo", "nv", "nve", "o", "ou", "pa", "pai", "pan", "pang",
    "pao", "pei", "pen", "peng", "pi", "pian", "piao", "pie", "pin", "ping", "po", "pou", "pu",
    "qi", "qia", "qian", "qiang", "qiao", "qie", "qin", "qing", "qiong", "qiu", "qu", "quan",
    "que", "qun", "ran", "rang", "rao", "re", "ren", "reng", "ri", "rong", "rou", "ru", "rua",
    "ruan", "rui", "run", "ruo", "sa", "sai", "san", "sang", "sao", "se", "sen", "seng", "sha",
    "shai", "shan", "shang", "shao", "she", "shei", "shen", "sheng", "shi", "shou", "shu", "shua",
    "shuai", "shuan", "shuang", "shui", "shun", "shuo", "si", "song", "sou", "su", "suan", "sui",
    "sun", "suo", "ta", "tai", "tan", "tang", "tao", "te", "tei", "teng", "ti", "tian", "tiao",
    "tie", "ting", "tong", "tou", "tu", "tuan", "tui", "tun", "tuo", "wa", "wai", "wan", "wang",
    "wei", "wen", "weng", "wo", "wu", "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing",
    "xiong", "xiu", "xu", "xuan", "xue", "xun", "ya", "yan", "yang", "yao", "ye", "yi", "yin",
    "ying", "yo", "yong", "you", "yu", "yuan", "yue", "yun", "za", "zai", "zan", "zang", "zao",
    "ze", "zei", "zen", "zeng", "zha", "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen",
    "zheng", "zhi", "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun",
    "zhuo", "zi", "zong", "zou", "zu", "zuan", "zui", "zun", "zuo",
];

pub fn syllable_id(raw: &str) -> Option<SyllableId> {
    if raw.bytes().all(|b| b.is_ascii_lowercase()) {
        return SYLLABLES.binary_search(&raw).ok().map(|i| i as u16);
    }
    let raw = raw.trim().trim_end_matches(['0', '1', '2', '3', '4', '5']);
    let mut s = String::with_capacity(raw.len());
    for c in raw.nfd() {
        match c {
            '\u{304}' | '\u{301}' | '\u{30c}' | '\u{300}' => (),
            '\u{308}' | ':' if s.ends_with('u') => {
                s.pop();
                s.push('v');
            }
            '\u{302}' if s.ends_with('e') => (),
            c if c.is_ascii_alphabetic() => s.push(c.to_ascii_lowercase()),
            _ => return None,
        }
    }
    SYLLABLES.binary_search(&s.as_str()).ok().map(|i| i as u16)
}

/// Returns the empty string for an invalid syllable. ASCII v represents ü in keys.
pub fn normalize_pinyin_syllable(raw: &str) -> String {
    syllable_id(raw)
        .map(|i| SYLLABLES[i as usize])
        .unwrap_or_default()
        .into()
}

pub fn syllable_to_t9(syllable: &str) -> String {
    let normalized;
    let s = if syllable.is_ascii() {
        syllable
    } else {
        normalized = normalize_pinyin_syllable(syllable);
        &normalized
    };
    s.bytes()
        .filter_map(|b| match b.to_ascii_lowercase() {
            c @ b'a'..=b'z' => Some(b"22233344455566677778889999"[(c - b'a') as usize] as char),
            _ => None,
        })
        .collect()
}

#[derive(Default)]
struct Node {
    next: [usize; 8],
    ids: Vec<SyllableId>,
}

static DIGITS: LazyLock<Vec<Node>> = LazyLock::new(|| {
    let mut trie = vec![Node::default()];
    for (i, s) in SYLLABLES.iter().enumerate() {
        let mut node = 0;
        for d in syllable_to_t9(s).bytes() {
            let d = (d - b'2') as usize;
            if trie[node].next[d] == 0 {
                trie[node].next[d] = trie.len();
                trie.push(Node::default());
            }
            node = trie[node].next[d];
        }
        trie[node].ids.push(i as u16);
    }
    trie
});

pub fn t9_prefixes(digits: &str) -> impl Iterator<Item = (usize, &'static [SyllableId])> + '_ {
    digits
        .bytes()
        .enumerate()
        .scan(0, |node, (i, d)| {
            *node = *DIGITS[*node].next.get(d.wrapping_sub(b'2') as usize)?;
            (*node != 0).then(|| (i + 1, DIGITS[*node].ids.as_slice()))
        })
        .filter(|(_, ids)| !ids.is_empty())
}

pub fn t9_syllables(digits: &str) -> &'static [SyllableId] {
    t9_prefixes(digits)
        .find(|(len, _)| *len == digits.len())
        .map_or(&[], |(_, ids)| ids)
}

type Variants = SmallVec<[(&'static str, f32); 8]>;

pub fn fuzzy_variants(syllable: &str, cfg: &FuzzyPinyinConfig) -> Variants {
    let mut out = Variants::new();
    fn add(out: &mut Variants, s: String, cost: f32) {
        if let Ok(i) = SYLLABLES.binary_search(&s.as_str()) {
            out.push((SYLLABLES[i], cost));
        }
    }
    for (enabled, a, b) in [
        (cfg.zh_z, "zh", "z"),
        (cfg.ch_c, "ch", "c"),
        (cfg.sh_s, "sh", "s"),
        (cfg.n_l, "n", "l"),
        (cfg.h_f, "h", "f"),
        (cfg.r_l, "r", "l"),
        (cfg.k_g, "k", "g"),
        (cfg.r_y, "r", "y"),
    ] {
        if enabled {
            if let Some(rest) = syllable.strip_prefix(a) {
                add(&mut out, format!("{b}{rest}"), -0.35);
            } else if let Some(rest) = syllable.strip_prefix(b) {
                add(&mut out, format!("{a}{rest}"), -0.35);
            }
        }
    }
    let bases = out.clone();
    for (enabled, a, b) in [
        (cfg.an_ang, "ang", "an"),
        (cfg.en_eng, "eng", "en"),
        (cfg.in_ing, "ing", "in"),
    ] {
        if !enabled {
            continue;
        }
        for (base, cost) in bases.iter().copied().chain([(syllable, 0.0)]) {
            if let Some(rest) = base.strip_suffix(a) {
                add(&mut out, format!("{rest}{b}"), cost - 0.35);
            } else if let Some(rest) = base.strip_suffix(b) {
                add(&mut out, format!("{rest}{a}"), cost - 0.35);
            }
        }
    }
    out
}

pub fn qwerty_adjacent_penalty(a: char, b: char) -> Option<f32> {
    fn pos(c: char) -> Option<(f32, f32)> {
        let c = c.to_ascii_lowercase();
        for (row, (letters, x)) in [("qwertyuiop", 0.0), ("asdfghjkl", 0.25), ("zxcvbnm", 0.75)]
            .into_iter()
            .enumerate()
        {
            if let Some(i) = letters.find(c) {
                return Some((i as f32 + x, row as f32));
            }
        }
        None
    }
    let (x, y) = pos(a)?;
    let (u, v) = pos(b)?;
    let d = (x - u).powi(2) + (y - v).powi(2);
    (d > 0.0 && d <= 1.5625).then_some(-1.6)
}
