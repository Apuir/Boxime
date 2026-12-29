import 'package:flutter/material.dart';

import '../../models/layout.dart';
import '../../settings/settings_store.dart';

/// Customizes 26-key alt/swipe symbols, T9 key letter groups, T9 sidebar symbols,
/// and number-pad sidebar symbols — all synced live to Rust layout generation.
class KeyMappingSettingsPage extends StatelessWidget {
  final BoximeSettingsStore store;

  const KeyMappingSettingsPage({super.key, required this.store});

  static const _defaultQwertyAlts = <String, String>{
    'q': '1', 'w': '2', 'e': '3', 'r': '4', 't': '5', 'y': '6', 'u': '7', 'i': '8', 'o': '9', 'p': '0',
    'a': '!', 's': '@', 'd': '#', 'f': r'$', 'g': '%', 'h': '&', 'j': '*', 'k': '(', 'l': ')',
    'z': "'", 'x': '/', 'c': '-', 'v': '_', 'b': ':', 'n': ';', 'm': '?',
  };

  static const _defaultT9Groups = <int, String>{
    2: 'abc', 3: 'def', 4: 'ghi', 5: 'jkl', 6: 'mno', 7: 'pqrs', 8: 'tuv', 9: 'wxyz',
  };

  static const _defaultT9Sidebar = ['，', '。', '！', '？', '：', '~', '...'];
  static const _defaultNumberSidebar = ['+', '-', '*', '/', '=', '~', '?', '!'];

  Future<String?> _promptText(BuildContext context, String title, String initial, {String? hint}) async {
    final ctrl = TextEditingController(text: initial);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(hintText: hint, border: const OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('确定')),
        ],
      ),
    );
    ctrl.dispose();
    return res;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final prefs = store.settings.layoutPreferences;
        final qwertyAlts = {..._defaultQwertyAlts, ...?prefs.qwertyAltSymbols};
        final t9Groups = {..._defaultT9Groups, ...?prefs.t9LetterGroups};
        final t9Sidebar = List<String>.from(prefs.t9SidebarSymbols ?? _defaultT9Sidebar);
        final numSidebar = List<String>.from(prefs.numberSidebarSymbols ?? _defaultNumberSidebar);

        void savePrefs({
          Map<String, String>? alts,
          bool clearAlts = false,
          Map<int, String>? groups,
          bool clearGroups = false,
          List<String>? t9Side,
          bool clearT9Side = false,
          List<String>? numSide,
          bool clearNumSide = false,
        }) {
          store.update(
            (cur) => cur.copyWith(
              layoutPreferences: LayoutPreferences(
                schemaSwitchOnRight: prefs.schemaSwitchOnRight,
                showDot: prefs.showDot,
                showComma: prefs.showComma,
                qwertyAltSymbols: clearAlts ? null : (alts ?? prefs.qwertyAltSymbols),
                t9LetterGroups: clearGroups ? null : (groups ?? prefs.t9LetterGroups),
                t9SidebarSymbols: clearT9Side ? null : (t9Side ?? prefs.t9SidebarSymbols),
                numberSidebarSymbols: clearNumSide ? null : (numSide ?? prefs.numberSidebarSymbols),
              ),
            ),
          );
        }

        return Scaffold(
          appBar: AppBar(title: const Text('键位映射与侧栏符号')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              _SectionHeader(
                '九键侧栏快捷符号（可增删排序）',
                onReset: () => savePrefs(clearT9Side: true),
              ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: _SymbolListEditor(
                    symbols: t9Sidebar,
                    onChanged: (next) => savePrefs(t9Side: next),
                    onAdd: () async {
                      final value = await _promptText(context, '添加九键侧栏符号', '', hint: '输入符号或短串');
                      if (value != null && value.trim().isNotEmpty) {
                        savePrefs(t9Side: [...t9Sidebar, value.trim()]);
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _SectionHeader(
                '数字键盘侧栏符号',
                onReset: () => savePrefs(clearNumSide: true),
              ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: _SymbolListEditor(
                    symbols: numSidebar,
                    onChanged: (next) => savePrefs(numSide: next),
                    onAdd: () async {
                      final value = await _promptText(context, '添加数字侧栏符号', '', hint: '如 %、#、¥');
                      if (value != null && value.trim().isNotEmpty) {
                        savePrefs(numSide: [...numSidebar, value.trim()]);
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _SectionHeader(
                '26 键字母上滑 / 长按符号（点击任意字母修改）',
                onReset: () => savePrefs(clearAlts: true),
              ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final entry in qwertyAlts.entries)
                        ActionChip(
                          label: Text('${entry.key.toUpperCase()} → ${entry.value}'),
                          onPressed: () async {
                            final next = await _promptText(
                              context,
                              '修改 ${entry.key.toUpperCase()} 键上滑符号',
                              entry.value,
                              hint: '支持单符号或成对括号如 ()',
                            );
                            if (next != null && next.trim().isNotEmpty) {
                              final updated = Map<String, String>.from(prefs.qwertyAltSymbols ?? {});
                              updated[entry.key] = next.trim();
                              savePrefs(alts: updated);
                            }
                          },
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _SectionHeader(
                '九键数字键（2–9）字母组映射',
                onReset: () => savePrefs(clearGroups: true),
              ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (var d = 2; d <= 9; d++)
                        ActionChip(
                          label: Text('$d 键: ${t9Groups[d]}'),
                          onPressed: () async {
                            final next = await _promptText(
                              context,
                              '修改九键 $d 键字母组',
                              t9Groups[d] ?? '',
                              hint: '例如 abc / def',
                            );
                            if (next != null && next.trim().isNotEmpty) {
                              final updated = Map<int, String>.from(prefs.t9LetterGroups ?? {});
                              updated[d] = next.trim();
                              savePrefs(groups: updated);
                            }
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SymbolListEditor extends StatelessWidget {
  final List<String> symbols;
  final ValueChanged<List<String>> onChanged;
  final VoidCallback onAdd;

  const _SymbolListEditor({
    required this.symbols,
    required this.onChanged,
    required this.onAdd,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (var i = 0; i < symbols.length; i++)
          InputChip(
            label: Text(symbols[i], style: const TextStyle(fontSize: 15)),
            onDeleted: symbols.length <= 1
                ? null
                : () {
                    final next = List<String>.from(symbols)..removeAt(i);
                    onChanged(next);
                  },
            onPressed: i == 0
                ? null
                : () {
                    // Tap a symbol to promote it one slot forward for quick ordering.
                    final next = List<String>.from(symbols);
                    final item = next.removeAt(i);
                    next.insert(i - 1, item);
                    onChanged(next);
                  },
          ),
        ActionChip(
          avatar: const Icon(Icons.add_rounded, size: 17),
          label: const Text('添加'),
          onPressed: onAdd,
        ),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final VoidCallback onReset;

  const _SectionHeader(this.title, {required this.onReset});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ),
        TextButton(onPressed: onReset, child: const Text('恢复默认')),
      ],
    );
  }
}
