//! Deterministic, opt-in conversions. The editor always gets an unmodified
//! fallback, including on syntax errors, overflow and unsupported units.
use boxime_layout::SymbolPair;

/// Local time comes from the host so conversion never opens a time-zone file.
pub fn convert_at(raw: &str, local: [i32; 6]) -> Vec<String> {
    let [year, month, day, hour, minute, second] = local;
    let mut out = convert(raw);
    if out.is_empty()
        || !(1..=9999).contains(&year)
        || !(1..=12).contains(&month)
        || !(1..=days_in_month(year, month)).contains(&day)
        || !(0..24).contains(&hour)
        || !(0..60).contains(&minute)
        || !(0..60).contains(&second)
    {
        return out;
    }
    let key = raw.trim().to_ascii_lowercase();
    let weekday = || {
        let y = year - 1;
        let past = y * 365 + y / 4 - y / 100
            + y / 400
            + (1..month).map(|m| days_in_month(year, m)).sum::<i32>()
            + day
            - 1;
        ["一", "二", "三", "四", "五", "六", "日"][(past % 7) as usize]
    };
    let date = format!("{year:04}-{month:02}-{day:02}");
    let chinese = format!("{year}年{month}月{day}日");
    match key.as_str() {
        "rq" | "riqi" | "date" | "today" | "jintian" | "今天" | "日期" => {
            out.insert(0, format!("{chinese} 星期{}", weekday()));
            out.insert(0, chinese);
            out.insert(0, date);
        }
        "xq" | "week" | "xingqi" | "星期" => {
            out.insert(0, format!("周{}", weekday()));
            out.insert(0, format!("星期{}", weekday()));
        }
        "sj" | "shijian" | "time" | "时间" | "now" => {
            out.insert(0, format!("{date} {hour:02}:{minute:02}"));
            out.insert(0, format!("{hour:02}:{minute:02}:{second:02}"));
            out.insert(0, format!("{hour:02}:{minute:02}"));
        }
        _ => {}
    }
    out
}

fn days_in_month(year: i32, month: i32) -> i32 {
    match month {
        2 if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    }
}

pub fn convert(raw: &str) -> Vec<String> {
    let mut out = Vec::new();
    if raw.is_empty() || raw.len() > 256 {
        return out;
    }
    let s = raw.trim();
    if let Some(close) = SymbolPair::close_for(s) {
        out.push(format!("{s}{close}"));
    }
    let symbols: &[&str] = match s {
        "->" => &["→", "⇒"],
        "<-" => &["←", "⇐"],
        "=>" => &["⇒", "➜"],
        "!=" => &["≠"],
        ">=" => &["≥"],
        "<=" => &["≤"],
        "+/-" => &["±"],
        "..." => &["…", "……"],
        "md" | "markdown" => &["**加粗**", "[链接](https://)", "```\n\n```", "- [ ] "],
        "code" => &[
            "()", "{}", "[]", "=>", "->", "::", "!=", "&&", "||", "/*  */",
        ],
        "url" => &["https://", "http://", "www.", ".com", ".cn"],
        "email" | "mail" => &["@", "@qq.com", "@163.com", "@gmail.com", "@outlook.com"],
        _ => &[],
    };
    out.extend(symbols.iter().map(|&v| v.to_owned()));
    if let Some(hex) = s.strip_prefix("U+").or_else(|| s.strip_prefix("u+"))
        && (2..=6).contains(&hex.len())
        && hex.bytes().all(|b| b.is_ascii_hexdigit())
        && let Some(c) = u32::from_str_radix(hex, 16).ok().and_then(char::from_u32)
        && !c.is_control()
        && !c.is_whitespace()
        && !matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{feff}')
    {
        out.push(c.to_string());
    }
    let normalized = s
        .replace(['×', 'x'], "*")
        .replace('÷', "/")
        .replace('−', "-");
    let expr = normalized.strip_suffix('=').unwrap_or(&normalized).trim();
    if let Some(number) = evaluate(expr).and_then(Number::display) {
        out.push(number);
    }
    let numeric = s.trim_start_matches(['¥', '￥']).trim_end_matches('元');
    if let Some((negative, whole, fract)) = decimal_parts(numeric) {
        if whole.len() <= 16 {
            if !negative && fract.len() <= 2 {
                out.push(rmb(whole, fract));
            }
            let mut chinese = if negative {
                "负".to_owned()
            } else {
                String::new()
            };
            chinese.push_str(&integer(whole, false));
            if !fract.is_empty() {
                chinese.push('点');
                chinese.extend(fract.bytes().map(|b| DIGITS[(b - b'0') as usize]));
            }
            out.push(chinese);
        }
    } else if let Some(n) = chinese_number(s) {
        out.push(n);
    } else {
        unit_conversions(s, &mut out);
    }
    out.retain(|item| item != raw);
    out.push(raw.to_owned());
    out
}

const DIGITS: [char; 10] = ['零', '一', '二', '三', '四', '五', '六', '七', '八', '九'];
const UPPER: [char; 10] = ['零', '壹', '贰', '叁', '肆', '伍', '陆', '柒', '捌', '玖'];

fn chinese_number(s: &str) -> Option<String> {
    fn decimal_digits(s: &str) -> Option<String> {
        if s.is_empty() {
            return None;
        }
        s.chars()
            .map(|c| {
                DIGITS
                    .iter()
                    .position(|&d| d == c || (d == '零' && c == '〇'))
                    .map(|i| (b'0' + i as u8) as char)
            })
            .collect()
    }
    let unsigned = s.strip_prefix('负').unwrap_or(s);
    let (whole, frac) = unsigned
        .split_once('点')
        .map_or((unsigned, None), |(a, b)| (a, Some(b)));
    let mut result = if let Some(value) = decimal_digits(whole) {
        value
    } else {
        if whole.is_empty() {
            return None;
        }
        let (mut total, mut group, mut digit) = (0u64, 0u64, 0u64);
        for ch in whole.chars() {
            let unit = match ch {
                '十' => 10,
                '百' => 100,
                '千' => 1000,
                '万' => 10000,
                '亿' => 100000000,
                _ => {
                    digit = DIGITS.iter().position(|&d| d == ch)? as u64;
                    continue;
                }
            };
            match unit {
                10000 => {
                    total += (group + digit) * unit;
                    group = 0;
                }
                100000000 => {
                    total = (total + group + digit).checked_mul(unit)?;
                    if total >= 10_000_000_000_000_000 {
                        return None;
                    }
                    group = 0;
                }
                _ => group += digit.max(1) * unit,
            }
            digit = 0;
        }
        let text = (total + group + digit).to_string();
        // Only accept the canonical, unambiguous spelling. "一百二" has
        // different interpretations in casual and formal writing.
        if text.len() > 16 || integer(&text, false) != whole {
            return None;
        }
        text
    };
    if let Some(frac) = frac {
        result.push('.');
        result.push_str(&decimal_digits(frac)?);
    }
    if s.starts_with('负') {
        result.insert(0, '-');
    }
    Some(result)
}

fn decimal_parts(s: &str) -> Option<(bool, &str, &str)> {
    let unsigned = s.strip_prefix(['-', '+']).unwrap_or(s);
    let (whole, fract) = match unsigned.split_once('.') {
        Some((_, "")) => return None,
        Some(parts) => parts,
        None => (unsigned, ""),
    };
    if whole.is_empty()
        || !whole
            .bytes()
            .chain(fract.bytes())
            .all(|b| b.is_ascii_digit())
    {
        return None;
    }
    Some((s.starts_with('-'), whole, fract))
}

fn integer(whole: &str, upper: bool) -> String {
    let digits = if upper { UPPER } else { DIGITS };
    let units = if upper {
        ["", "拾", "佰", "仟"]
    } else {
        ["", "十", "百", "千"]
    };
    let mut result = String::new();
    let (mut pending_zero, mut group_nonzero) = (false, false);
    for (i, digit) in whole.bytes().enumerate() {
        let power = whole.len() - 1 - i;
        let d = (digit - b'0') as usize;
        if d == 0 {
            pending_zero = !result.is_empty();
        } else {
            if pending_zero {
                result.push('零');
                pending_zero = false;
            }
            if upper || !(result.is_empty() && d == 1 && power % 4 == 1) {
                result.push(digits[d]);
            }
            result.push_str(units[power % 4]);
            group_nonzero = true;
        }
        if power % 4 == 0 && group_nonzero {
            result.push_str(["", "万", "亿", "万亿"][power / 4]);
            group_nonzero = false;
        }
    }
    if result.is_empty() {
        result.push('零');
    }
    result
}

fn rmb(whole: &str, fract: &str) -> String {
    // Never round financial text through binary floating point.
    let mut text = integer(whole, true);
    text.push('元');
    let mut cents = fract.bytes().map(|b| (b - b'0') as usize);
    match (cents.next().unwrap_or(0), cents.next().unwrap_or(0)) {
        (0, 0) => text.push('整'),
        (jiao, fen) => {
            if jiao > 0 {
                text.push(UPPER[jiao]);
                text.push('角');
            } else if !text.starts_with('零') {
                text.push('零');
            }
            if fen > 0 {
                text.push(UPPER[fen]);
                text.push('分');
            }
        }
    }
    text
}

#[derive(Clone, Copy)]
struct Number(i128, i128);

impl Number {
    fn parse(s: &str) -> Option<Self> {
        let (negative, whole, fract) = decimal_parts(s)?;
        let n = format!("{whole}{fract}").parse::<i128>().ok()?;
        Self::new(
            if negative { -n } else { n },
            10i128.checked_pow(fract.len() as u32)?,
        )
    }

    fn new(n: i128, d: i128) -> Option<Self> {
        if d == 0 {
            return None;
        }
        let (mut a, mut b) = (n.checked_abs()?, d.checked_abs()?);
        while b != 0 {
            (a, b) = (b, a % b);
        }
        let gcd = if d < 0 { -a } else { a };
        Some(Self(n / gcd, d / gcd))
    }

    fn apply(self, op: u8, right: Self) -> Option<Self> {
        let (Self(a, b), Self(c, d)) = (self, right);
        match op {
            b'+' => Self::new(
                a.checked_mul(d)?.checked_add(c.checked_mul(b)?)?,
                b.checked_mul(d)?,
            ),
            b'-' => Self::new(
                a.checked_mul(d)?.checked_sub(c.checked_mul(b)?)?,
                b.checked_mul(d)?,
            ),
            b'*' => Self::new(a.checked_mul(c)?, b.checked_mul(d)?),
            b'/' => Self::new(a.checked_mul(d)?, b.checked_mul(c)?),
            _ => None,
        }
    }

    fn display(self) -> Option<String> {
        let Self(n, d) = self;
        let mut text = format!("{}{}", if n < 0 { "-" } else { "" }, n.abs() / d);
        let mut remainder = n.abs() % d;
        if remainder > 0 {
            text.push('.');
            for _ in 0..12 {
                remainder = remainder.checked_mul(10)?;
                text.push((b'0' + (remainder / d) as u8) as char);
                remainder %= d;
                if remainder == 0 {
                    break;
                }
            }
            if remainder > 0 {
                text.insert(0, '≈');
            }
        }
        Some(text)
    }
}

fn evaluate(input: &str) -> Option<Number> {
    fn expression(s: &mut &str, min_precedence: u8, depth: u8) -> Option<Number> {
        if depth > 16 {
            return None;
        }
        *s = s.trim_start();
        let negative = s.starts_with('-');
        if negative || s.starts_with('+') {
            *s = s[1..].trim_start();
        }
        let mut left = if let Some(rest) = s.strip_prefix('(') {
            *s = rest;
            let value = expression(s, 0, depth + 1)?;
            *s = s.trim_start().strip_prefix(')')?;
            value
        } else {
            let n = s
                .bytes()
                .take_while(|&b| b.is_ascii_digit() || b == b'.')
                .count();
            let value = Number::parse(&s[..n])?;
            *s = &s[n..];
            value
        };
        if negative {
            left.0 = -left.0;
        }
        loop {
            *s = s.trim_start();
            let Some(&op) = s.as_bytes().first() else {
                break;
            };
            let precedence = match op {
                b'+' | b'-' => 1,
                b'*' | b'/' => 2,
                _ => break,
            };
            if precedence < min_precedence {
                break;
            }
            *s = &s[1..];
            left = left.apply(op, expression(s, precedence + 1, depth + 1)?)?;
        }
        Some(left)
    }
    if !input.bytes().skip(1).any(|b| b"+-*/".contains(&b)) {
        return None;
    }
    let mut rest = input;
    let result = expression(&mut rest, 0, 0)?;
    rest.is_empty().then_some(result)
}

fn unit_conversions(s: &str, out: &mut Vec<String>) {
    // Factors share one integral base per dimension. Keep SI case significant.
    const GROUPS: &[&[(&str, i128)]] = &[
        &[("mm", 1), ("cm", 10), ("m", 1000), ("km", 1000000)],
        &[("mg", 1), ("g", 1000), ("kg", 1000000), ("t", 1000000000)],
        &[("mL", 1), ("L", 1000)],
        &[("ms", 1), ("s", 1000), ("min", 60000), ("h", 3600000)],
        &[("mV", 1), ("V", 1000), ("kV", 1000000)],
        &[("mA", 1), ("A", 1000)],
        &[("mW", 1), ("W", 1000), ("kW", 1000000)],
        &[
            ("Hz", 1),
            ("kHz", 1000),
            ("MHz", 1000000),
            ("GHz", 1000000000),
        ],
        &[
            ("B", 1),
            ("KiB", 1024),
            ("MiB", 1048576),
            ("GiB", 1073741824),
        ],
    ];
    let Some(index) = s.find(|c: char| c.is_ascii_alphabetic()) else {
        return;
    };
    let (number, unit) = s.split_at(index);
    let Some(value) = Number::parse(number.trim_end()) else {
        return;
    };
    for group in GROUPS {
        if let Some((_, scale)) = group.iter().find(|(u, _)| *u == unit) {
            for &(target, divisor) in *group {
                if target != unit
                    && let Some(converted) = value
                        .apply(b'*', Number(*scale, divisor))
                        .and_then(Number::display)
                {
                    out.push(format!("{converted}{target}"));
                }
            }
            break;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn arithmetic_is_bounded_exact_and_obeys_precedence() {
        for (raw, expected) in [
            ("123*456", "56088"),
            ("0.1 + 0.2", "0.3"),
            ("(2+3)×-4", "-20"),
            ("1-2-3", "-4"),
            ("10 / 5 * 3=", "6"),
            ("4+4÷2", "6"),
            ("1/3", "≈0.333333333333"),
        ] {
            assert_eq!(convert(raw), [expected, raw]);
        }
        for raw in [
            "2/0",
            "1+",
            "4..1-1",
            "1()",
            "2^8",
            "1 2+3",
            "1+2foo",
            "9".repeat(100).as_str(),
        ] {
            assert_eq!(convert(raw), [raw]);
        }
        let nested = format!("{}1+2{}", "(".repeat(30), ")".repeat(30));
        assert_eq!(convert(&nested), [nested]);
    }

    #[test]
    fn amounts_and_chinese_digits_preserve_zeros() {
        for (raw, expected) in [
            ("1234.56", "壹仟贰佰叁拾肆元伍角陆分"),
            ("10001.05", "壹万零壹元零伍分"),
            ("10", "壹拾元整"),
            ("0", "零元整"),
            ("100000001", "壹亿零壹元整"),
            ("100100010", "壹亿零壹拾万零壹拾元整"),
        ] {
            assert_eq!(convert(raw)[0], expected);
        }
        assert_eq!(convert("-10.02"), ["负十点零二", "-10.02"]);
        assert_eq!(convert("1.005"), ["一点零零五", "1.005"]);
        assert_eq!(convert("负十二点八"), ["-12.8", "负十二点八"]);
        assert_eq!(convert("二百零三万零五十"), ["2030050", "二百零三万零五十"]);
        assert_eq!(convert("一百二"), ["一百二"]);
        assert_eq!(convert("二〇二七"), ["2027", "二〇二七"]);
    }

    #[test]
    fn dates_use_the_supplied_local_clock() {
        let clock = [2024, 2, 29, 9, 5, 8];
        assert_eq!(convert_at("xq", clock), ["星期四", "周四", "xq"]);
        assert_eq!(convert_at("date", clock)[0], "2024-02-29");
        assert_eq!(convert_at("time", clock)[1], "09:05:08");
        assert_eq!(convert_at("date", [1900, 2, 29, 12, 0, 0]), ["date"]);
        assert_eq!(convert_at("xq", [2000, 1, 1, 0, 0, 0])[0], "星期六");
    }

    #[test]
    fn unit_symbols_and_fallback_are_explicit() {
        for (raw, expected) in [
            ("100mm", "10cm"),
            ("1.25 kg", "1250g"),
            ("1GiB", "1024MiB"),
            ("1MHz", "1000kHz"),
            ("u+1f308", "🌈"),
            ("(", "()"),
            ("【", "【】"),
            ("->", "→"),
            ("email", "@"),
            ("url", "https://"),
        ] {
            let out = convert(raw);
            assert!(out.iter().any(|s| s == expected), "{raw}");
            assert_eq!(out.last().unwrap(), raw);
        }
        for raw in ["1kgx", "u+202e", "U+0000", "u+dfff", "U+110000", "你好"] {
            assert_eq!(convert(raw), [raw]);
        }
    }
}
