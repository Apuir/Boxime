import 'package:flutter/material.dart';

import '../../models/layout.dart';
import '../../settings/settings_store.dart';

/// Visual interactive key-mapping editor with live 26-key, T9, and Number
/// keyboard previews. Tap any key cap directly to edit its mapping.
class KeyMappingSettingsPage extends StatefulWidget {
  final BoximeSettingsStore store;

  const KeyMappingSettingsPage({super.key, required this.store});

  @override
  State<KeyMappingSettingsPage> createState() => _KeyMappingSettingsPageState();
}

enum _MappingTab { qwerty, t9, number }

class _KeyMappingSettingsPageState extends State<KeyMappingSettingsPage> {
  _MappingTab _tab = _MappingTab.qwerty;

  static const _qwertyRows = <List<String>>[
    ['q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p'],
    ['a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l'],
    ['z', 'x', 'c', 'v', 'b', 'n', 'm'],
  ];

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

  static const _symbolPool = <String>[
    '1', '2', '3', '4', '5', '6', '7', '8', '9', '0',
    '!', '@', '#', r'$', '%', '^', '&', '*', '(', ')',
    '-', '_', '+', '=', '[', ']', '{', '}', '/', '\\',
    ':', ';', "'", '"', '<', '>', '?', '~', ',', '.',
    '，', '。', '、', '！', '？', '：', '；', '（', '）', '「', '」', '《', '》', '…', '—', '¥',
  ];

  void _savePrefs(
    LayoutPreferences prefs, {
    Map<String, String>? alts,
    bool clearAlts = false,
    Map<int, String>? groups,
    bool clearGroups = false,
    List<String>? t9Side,
    bool clearT9Side = false,
    List<String>? numSide,
    bool clearNumSide = false,
  }) {
    widget.store.update(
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

  Future<void> _editQwertyKey(
    LayoutPreferences prefs,
    String keyChar,
    String currentAlt,
  ) async {
    final ctrl = TextEditingController(text: currentAlt);
    final defVal = _defaultQwertyAlts[keyChar] ?? '';
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${keyChar.toUpperCase()} 键符号'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final sym in _symbolPool)
                      ActionChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(sym),
                        onPressed: () {
                          ctrl.text = sym;
                          ctrl.selection = TextSelection.collapsed(offset: sym.length);
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, defVal),
            child: const Text('默认'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null || result.trim().isEmpty) return;
    final trimmed = result.trim();
    final updated = Map<String, String>.from(prefs.qwertyAltSymbols ?? {});
    if (trimmed == defVal) {
      updated.remove(keyChar);
    } else {
      updated[keyChar] = trimmed;
    }
    _savePrefs(prefs, alts: updated.isEmpty ? null : updated, clearAlts: updated.isEmpty);
  }

  Future<void> _editT9Digit(
    LayoutPreferences prefs,
    int digit,
    String currentGroup,
  ) async {
    final ctrl = TextEditingController(text: currentGroup);
    final defVal = _defaultT9Groups[digit] ?? '';
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$digit 键字母'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, defVal),
            child: const Text('默认'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null || result.trim().isEmpty) return;
    final trimmed = result.trim().toLowerCase();
    final updated = Map<int, String>.from(prefs.t9LetterGroups ?? {});
    if (trimmed == defVal) {
      updated.remove(digit);
    } else {
      updated[digit] = trimmed;
    }
    _savePrefs(prefs, groups: updated.isEmpty ? null : updated, clearGroups: updated.isEmpty);
  }

  Future<void> _editSidebarSymbol({
    required String title,
    required List<String> list,
    int? index,
    required ValueChanged<List<String>> onCommit,
  }) async {
    final initial = index != null ? list[index] : '';
    final ctrl = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final sym in _symbolPool)
                      ActionChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(sym),
                        onPressed: () {
                          ctrl.text = sym;
                          ctrl.selection = TextSelection.collapsed(offset: sym.length);
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        actions: [
          if (index != null && list.length > 1)
            TextButton(
              onPressed: () => Navigator.pop(ctx, '__DELETE__'),
              child: Text('删除', style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
            ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('确定')),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null) return;
    final next = List<String>.from(list);
    if (result == '__DELETE__' && index != null && next.length > 1) {
      next.removeAt(index);
      onCommit(next);
      return;
    }
    final trimmed = result.trim();
    if (trimmed.isEmpty) return;
    if (index != null) {
      next[index] = trimmed;
    } else {
      next.add(trimmed);
    }
    onCommit(next);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final prefs = widget.store.settings.layoutPreferences;
        final qwertyAlts = {..._defaultQwertyAlts, ...?prefs.qwertyAltSymbols};
        final customAlts = prefs.qwertyAltSymbols ?? const <String, String>{};
        final t9Groups = {..._defaultT9Groups, ...?prefs.t9LetterGroups};
        final customGroups = prefs.t9LetterGroups ?? const <int, String>{};
        final t9Sidebar = List<String>.from(prefs.t9SidebarSymbols ?? _defaultT9Sidebar);
        final numSidebar = List<String>.from(prefs.numberSidebarSymbols ?? _defaultNumberSidebar);

        return Scaffold(
          appBar: AppBar(
            title: const Text('键位映射'),
            actions: [
              TextButton(
                onPressed: () {
                  switch (_tab) {
                    case _MappingTab.qwerty:
                      _savePrefs(prefs, clearAlts: true);
                    case _MappingTab.t9:
                      _savePrefs(prefs, clearGroups: true, clearT9Side: true);
                    case _MappingTab.number:
                      _savePrefs(prefs, clearNumSide: true);
                  }
                },
                child: const Text('恢复默认'),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
            children: [
              SegmentedButton<_MappingTab>(
                key: const Key('key_mapping_tab_selector'),
                segments: const [
                  ButtonSegment(value: _MappingTab.qwerty, label: Text('26 键')),
                  ButtonSegment(value: _MappingTab.t9, label: Text('九键')),
                  ButtonSegment(value: _MappingTab.number, label: Text('数字')),
                ],
                selected: {_tab},
                onSelectionChanged: (v) => setState(() => _tab = v.first),
              ),
              const SizedBox(height: 14),
              if (_tab == _MappingTab.qwerty)
                _buildQwertyPreview(cs, prefs, qwertyAlts, customAlts)
              else if (_tab == _MappingTab.t9) ...[
                _buildT9Preview(cs, prefs, t9Groups, customGroups, t9Sidebar),
                const SizedBox(height: 16),
                _SectionHeader(
                  '侧栏符号',
                  onReset: () => _savePrefs(prefs, clearT9Side: true),
                ),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: _SymbolListEditor(
                      symbols: t9Sidebar,
                      onChanged: (next) => _savePrefs(prefs, t9Side: next),
                      onAdd: () => _editSidebarSymbol(
                        title: '添加符号',
                        list: t9Sidebar,
                        onCommit: (next) => _savePrefs(prefs, t9Side: next),
                      ),
                    ),
                  ),
                ),
              ] else ...[
                _buildNumberPreview(cs, prefs, numSidebar),
                const SizedBox(height: 16),
                _SectionHeader(
                  '侧栏符号',
                  onReset: () => _savePrefs(prefs, clearNumSide: true),
                ),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: _SymbolListEditor(
                      symbols: numSidebar,
                      onChanged: (next) => _savePrefs(prefs, numSide: next),
                      onAdd: () => _editSidebarSymbol(
                        title: '添加符号',
                        list: numSidebar,
                        onCommit: (next) => _savePrefs(prefs, numSide: next),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildQwertyPreview(
    ColorScheme cs,
    LayoutPreferences prefs,
    Map<String, String> alts,
    Map<String, String> customAlts,
  ) {
    Widget buildRow(List<String> keys, {double sideSpacer = 0}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            if (sideSpacer > 0) Spacer(flex: (sideSpacer * 10).round()),
            for (final k in keys)
              Expanded(
                flex: 10,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Material(
                    key: ValueKey('mapping_qwerty_$k'),
                    color: customAlts.containsKey(k) ? cs.primaryContainer : cs.surface,
                    borderRadius: BorderRadius.circular(8),
                    elevation: 0.5,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _editQwertyKey(prefs, k, alts[k] ?? ''),
                      child: SizedBox(
                        height: 52,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              alts[k] ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: customAlts.containsKey(k)
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              k.toUpperCase(),
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (sideSpacer > 0) Spacer(flex: (sideSpacer * 10).round()),
          ],
        ),
      );
    }

    return Container(
      key: const Key('key_mapping_qwerty_preview'),
      padding: const EdgeInsets.fromLTRB(6, 10, 6, 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          buildRow(_qwertyRows[0]),
          buildRow(_qwertyRows[1], sideSpacer: 0.5),
          buildRow(_qwertyRows[2], sideSpacer: 1.5),
        ],
      ),
    );
  }

  Widget _buildT9Preview(
    ColorScheme cs,
    LayoutPreferences prefs,
    Map<int, String> groups,
    Map<int, String> customGroups,
    List<String> sidebar,
  ) {
    Widget digitKey(int d) {
      final editable = d >= 2;
      final modified = customGroups.containsKey(d);
      final letters = d == 1 ? '分词' : (groups[d] ?? '').toUpperCase();
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Material(
            key: ValueKey('mapping_t9_$d'),
            color: modified ? cs.primaryContainer : cs.surface,
            borderRadius: BorderRadius.circular(10),
            elevation: 0.5,
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: editable ? () => _editT9Digit(prefs, d, groups[d] ?? '') : null,
              child: SizedBox(
                height: 54,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '$d',
                      style: TextStyle(
                        fontSize: 11,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    Text(
                      letters,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: d == 1 ? 13 : 16,
                        fontWeight: FontWeight.w600,
                        color: modified ? cs.primary : cs.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      key: const Key('key_mapping_t9_preview'),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(16),
      ),
      child: SizedBox(
        height: 184,
        child: Row(
          children: [
            SizedBox(
              width: 54,
              child: Container(
                margin: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: cs.surfaceContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  itemCount: sidebar.length,
                  itemBuilder: (_, idx) => InkWell(
                    onTap: () => _editSidebarSymbol(
                      title: '编辑符号',
                      list: sidebar,
                      index: idx,
                      onCommit: (next) => _savePrefs(prefs, t9Side: next),
                    ),
                    child: SizedBox(
                      height: 36,
                      child: Center(
                        child: Text(
                          sidebar[idx],
                          style: TextStyle(fontSize: 15, color: cs.onSurface),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: Column(
                children: [
                  Row(children: [digitKey(1), digitKey(2), digitKey(3)]),
                  Row(children: [digitKey(4), digitKey(5), digitKey(6)]),
                  Row(children: [digitKey(7), digitKey(8), digitKey(9)]),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNumberPreview(
    ColorScheme cs,
    LayoutPreferences prefs,
    List<String> sidebar,
  ) {
    Widget numKey(String label) {
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Container(
            height: 54,
            decoration: BoxDecoration(
              color: cs.surface,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Center(
              child: Text(
                label,
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: cs.onSurface),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      key: const Key('key_mapping_number_preview'),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(16),
      ),
      child: SizedBox(
        height: 184,
        child: Row(
          children: [
            SizedBox(
              width: 54,
              child: Container(
                margin: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: cs.surfaceContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  itemCount: sidebar.length,
                  itemBuilder: (_, idx) => InkWell(
                    onTap: () => _editSidebarSymbol(
                      title: '编辑符号',
                      list: sidebar,
                      index: idx,
                      onCommit: (next) => _savePrefs(prefs, numSide: next),
                    ),
                    child: SizedBox(
                      height: 36,
                      child: Center(
                        child: Text(
                          sidebar[idx],
                          style: TextStyle(fontSize: 15, color: cs.onSurface),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: Column(
                children: [
                  Row(children: [numKey('1'), numKey('2'), numKey('3')]),
                  Row(children: [numKey('4'), numKey('5'), numKey('6')]),
                  Row(children: [numKey('7'), numKey('8'), numKey('9')]),
                ],
              ),
            ),
          ],
        ),
      ),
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
