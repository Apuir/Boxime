pub struct NeuralPrompt;

impl NeuralPrompt {
    /// Budget is measured in Unicode scalar values after filtering. Avoid
    /// scanning the entire editor buffer on every keystroke.
    pub fn prepare(left_context: &str, max_chars: usize) -> String {
        if max_chars == 0 {
            return String::new();
        }
        let boundary = |c| matches!(c, '。' | '！' | '？' | '.' | '!' | '?' | '\n' | '…');
        let mut chars = left_context.chars().rev().filter(|&c| {
            c == '\n'
                || !(c.is_control()
                    || matches!(c,
                '\u{200b}' | '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}' |
                '\u{2060}'..='\u{206f}' | '\u{feff}' | '\u{fffc}' | '\u{fffd}'))
        });
        let mut tail: Vec<_> = chars.by_ref().take(max_chars).collect();
        tail.reverse();
        let mut slice = &tail[..];
        if chars.next().is_some_and(|c| !boundary(c)) {
            // Drop only a cut-off first sentence. Keep the last sentence
            // when the only punctuation occurs at the very end.
            if let Some(i) = tail.iter().position(|&c| boundary(c)) {
                let after = &tail[i + 1..];
                if let Some(first) = after.iter().position(|c| !c.is_whitespace()) {
                    slice = &after[first..];
                }
            }
        }
        slice
            .iter()
            .map(|&c| if c == '\n' { ' ' } else { c })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::NeuralPrompt as P;
    #[test]
    fn budget_is_post_filter_unicode() {
        assert_eq!(P::prepare("前文🙂\0你好\u{200b}\u{fffd}", 3), "🙂你好");
        assert_eq!(P::prepare("你好", 0), "");
        assert_eq!(P::prepare("a\nb\tc", 4), "a bc");
    }
    #[test]
    fn align_truncated_sentence_only() {
        assert_eq!(P::prepare("早上好。今天", 4), "今天");
        assert_eq!(P::prepare("早上好。今天", 6), "早上好。今天");
        assert_eq!(P::prepare("昨晚。你好。今天", 5), "你好。今天");
        assert_eq!(P::prepare("今天天气好！", 3), "气好！");
        assert_eq!(P::prepare("无标点上下文", 3), "上下文");
    }
}
