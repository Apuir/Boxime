import 'clipboard_store.dart';
import 'phrase_store.dart';

// Only classify existing history entries. Never read the system clipboard,
// extract credentials or follow a URL to identify its content.
enum ClipboardGroup {
  pinned('置顶'),
  link('链接'),
  email('邮箱'),
  multiline('多行'),
  plain('文本');

  const ClipboardGroup(this.label);
  final String label;

  static final _mail = RegExp(
    r'^[a-zA-Z0-9._%+-]{1,64}@[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*\.[a-zA-Z]{2,63}$',
  );
  static final _space = RegExp(r'\s');

  static ClipboardGroup detect(String input) {
    final text = input.trim();
    if (text.contains('\n') || text.contains('\r')) return multiline;
    if (text.length <= 254 && _mail.hasMatch(text)) return email;
    if (text.length <= 4096 && text.contains('://') && !_space.hasMatch(text)) {
      final uri = Uri.tryParse(text);
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty) {
        return link;
      }
    }
    return plain;
  }
}

Map<String, List<ClipboardEntry>> groupClipboard(List<ClipboardEntry> entries) {
  final groups = <ClipboardGroup, List<ClipboardEntry>>{};
  for (final entry in entries) {
    if (entry.pinned) {
      (groups[ClipboardGroup.pinned] ??= []).add(entry);
    }
    (groups[ClipboardGroup.detect(entry.text)] ??= []).add(entry);
  }
  return {
    for (final group in ClipboardGroup.values)
      if (groups.containsKey(group)) group.label: groups[group]!,
  };
}

Map<String, List<PhraseEntry>> groupPhrases(List<PhraseEntry> entries) {
  final groups = <String, List<PhraseEntry>>{};
  for (final entry in entries) {
    (groups[entry.label.trim()] ??= []).add(entry);
  }
  return groups;
}

enum PhraseVariable {
  date('日期', '{{boxime.date}}'),
  time('时间', '{{boxime.time}}'),
  weekday('星期', '{{boxime.weekday}}');

  const PhraseVariable(this.label, this.token);
  final String label;
  final String token;

  String render(DateTime now) {
    String pad(int n) => n.toString().padLeft(2, '0');
    return switch (this) {
      date =>
        '${now.year.toString().padLeft(4, '0')}-${pad(now.month)}-${pad(now.day)}',
      time => '${pad(now.hour)}:${pad(now.minute)}',
      weekday => '星期${'一二三四五六日'[now.weekday - 1]}',
    };
  }

  // Reserved names keep snippets such as "{{date}}" literal. Prefix a reserved
  // token with a backslash when pasting its source rather than a date.
  static final _pattern = RegExp(r'\\?\{\{boxime\.(date|time|weekday)\}\}');

  static String expand(String source, DateTime now) {
    if (!source.contains('{{boxime.')) return source;
    return source.replaceAllMapped(_pattern, (match) {
      final token = match[0]!;
      if (token.startsWith('\\')) return token.substring(1);
      return values.byName(match[1]!).render(now);
    });
  }
}

extension PhraseRendering on PhraseEntry {
  PhraseEntry forPaste(DateTime now) {
    final rendered = PhraseVariable.expand(text, now);
    if (rendered == text) return this;
    return PhraseEntry(
      id: id,
      label: label,
      text: rendered,
      createdAtMs: createdAtMs,
    );
  }
}
