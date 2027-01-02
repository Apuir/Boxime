import 'dart:async';

import 'package:flutter/material.dart';

import '../../keyboard/clipboard_editor.dart';
import '../../keyboard/clipboard_filters.dart';
import '../../models/layout.dart';
import '../../settings/clipboard_tools.dart';
import '../../settings/clipboard_store.dart';
import '../../settings/phrase_store.dart';
import '../../settings/settings_store.dart';

class ClipboardSettingsPage extends StatefulWidget {
  final ThemePalette? palette;
  final BoximeSettingsStore settingsStore;
  final BoximeClipboardStore clipboardStore;
  final BoximePhraseStore phraseStore;

  const ClipboardSettingsPage({
    super.key,
    this.palette,
    required this.settingsStore,
    required this.clipboardStore,
    required this.phraseStore,
  });

  @override
  State<ClipboardSettingsPage> createState() => _ClipboardSettingsPageState();
}

class _ClipboardSettingsPageState extends State<ClipboardSettingsPage> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.clipboardStore.refresh());
    unawaited(widget.phraseStore.refresh());
  }

  Future<void> _editPhrase({PhraseEntry? existing}) async {
    final saved = await showDialog<({String label, String text})>(
      context: context,
      builder: (ctx) => _PhraseEditor(existing),
    );
    if (!mounted || saved == null) return;
    try {
      await widget.phraseStore.upsert(
        id: existing?.id,
        label: saved.label,
        text: saved.text,
      );
    } on Exception {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('未能保存常用语')));
      }
    }
  }

  Future<void> _clearHistory(bool includePinned) async {
    if (includePinned) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('清空全部剪贴板历史？'),
          content: const Text('置顶记录也会删除，清空后无法恢复。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认清空'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    await widget.clipboardStore.clearItems(includePinned: includePinned);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.settingsStore,
        widget.clipboardStore,
        widget.phraseStore,
      ]),
      builder: (context, _) {
        final clipCfg = widget.settingsStore.settings.clipboard;
        final items = widget.clipboardStore.items;
        final phrases = widget.phraseStore.items;
        final hasUnpinned = items.any((e) => !e.pinned);

        return DefaultTabController(
          length: 2,
          child: Scaffold(
            appBar: AppBar(
              title: const Text('剪贴板与常用语'),
              bottom: TabBar(
                tabs: [
                  Tab(text: '剪贴板历史 (${items.length})'),
                  Tab(text: '常用语 (${phrases.length})'),
                ],
              ),
              actions: [
                if (items.isNotEmpty)
                  PopupMenuButton<bool>(
                    tooltip: '清空剪贴板',
                    onSelected: _clearHistory,
                    itemBuilder: (_) => [
                      if (hasUnpinned)
                        const PopupMenuItem(
                          value: false,
                          child: Text('清空未置顶记录'),
                        ),
                      const PopupMenuItem(
                        value: true,
                        child: Text('全部清空（含置顶）'),
                      ),
                    ],
                    child: const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Text(
                        '清空',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
              ],
            ),
            floatingActionButton: FloatingActionButton.extended(
              onPressed: () => _editPhrase(),
              icon: const Icon(Icons.add_rounded),
              label: const Text('新增常用语'),
            ),
            body: TabBarView(
              children: [
                _ManageList<ClipboardEntry>(
                  items: items,
                  group: groupClipboard,
                  matches: (entry, query) =>
                      entry.text.toLowerCase().contains(query),
                  hint: '搜索剪贴板历史',
                  empty: '暂无剪贴板记录',
                  header: Card(
                    child: Column(
                      children: [
                        SwitchListTile.adaptive(
                          title: const Text('记录剪贴板历史'),
                          subtitle: const Text('复制或剪切后，在键盘上保留 2 分钟快捷粘贴。'),
                          value: clipCfg.enabled,
                          onChanged: (v) => widget.settingsStore.update(
                            (cur) => cur.copyWith(
                              clipboard: cur.clipboard.copyWith(enabled: v),
                            ),
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          title: const Text('记录条数上限'),
                          trailing: DropdownButton<int>(
                            value: _closest(clipCfg.maxItems, const [
                              30,
                              50,
                              100,
                              200,
                            ]),
                            underline: const SizedBox.shrink(),
                            items: const [
                              DropdownMenuItem(value: 30, child: Text('30 条')),
                              DropdownMenuItem(value: 50, child: Text('50 条')),
                              DropdownMenuItem(
                                value: 100,
                                child: Text('100 条'),
                              ),
                              DropdownMenuItem(
                                value: 200,
                                child: Text('200 条'),
                              ),
                            ],
                            onChanged: (v) {
                              if (v == null) return;
                              widget.settingsStore.update(
                                (cur) => cur.copyWith(
                                  clipboard: cur.clipboard.copyWith(
                                    maxItems: v,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          title: const Text('过期自动清理'),
                          trailing: DropdownButton<int>(
                            value: _closest(clipCfg.retentionDays, const [
                              1,
                              7,
                              30,
                              90,
                            ]),
                            underline: const SizedBox.shrink(),
                            items: const [
                              DropdownMenuItem(value: 1, child: Text('1 天')),
                              DropdownMenuItem(value: 7, child: Text('7 天')),
                              DropdownMenuItem(value: 30, child: Text('30 天')),
                              DropdownMenuItem(value: 90, child: Text('90 天')),
                            ],
                            onChanged: (v) {
                              if (v == null) return;
                              widget.settingsStore.update(
                                (cur) => cur.copyWith(
                                  clipboard: cur.clipboard.copyWith(
                                    retentionDays: v,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                  card: (entry) => Dismissible(
                    key: ValueKey('settings_clip_${entry.id}'),
                    direction: DismissDirection.endToStart,
                    onDismissed: (_) =>
                        widget.clipboardStore.deleteItem(entry.id),
                    background: Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      alignment: Alignment.centerRight,
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.errorContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        Icons.delete_outline_rounded,
                        color: Theme.of(context).colorScheme.onErrorContainer,
                      ),
                    ),
                    child: Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          InkWell(
                            onTap: () => showClipboardEditor(
                              context,
                              widget.clipboardStore,
                              entry,
                              palette: widget.palette,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                              child: Text(
                                entry.text,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              IconButton(
                                key: ValueKey('settings_clip_edit_${entry.id}'),
                                tooltip: '编辑',
                                onPressed: () => showClipboardEditor(
                                  context,
                                  widget.clipboardStore,
                                  entry,
                                  palette: widget.palette,
                                ),
                                icon: const Icon(Icons.edit_outlined),
                              ),
                              IconButton(
                                tooltip: entry.pinned ? '取消置顶' : '置顶',
                                onPressed: () =>
                                    widget.clipboardStore.togglePin(entry.id),
                                icon: Icon(
                                  entry.pinned
                                      ? Icons.push_pin_rounded
                                      : Icons.push_pin_outlined,
                                ),
                              ),
                              IconButton(
                                tooltip: '复制',
                                onPressed: () async {
                                  final ok = await widget.clipboardStore
                                      .copyText(entry.text);
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context)
                                    ..hideCurrentSnackBar()
                                    ..showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          ok ? '已复制到系统剪贴板' : '未能确认复制，请重试',
                                        ),
                                        duration: const Duration(seconds: 2),
                                      ),
                                    );
                                },
                                icon: const Icon(Icons.copy_rounded),
                              ),
                              IconButton(
                                tooltip: '删除',
                                onPressed: () =>
                                    widget.clipboardStore.deleteItem(entry.id),
                                icon: const Icon(Icons.delete_outline_rounded),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                _ManageList<PhraseEntry>(
                  items: phrases,
                  group: groupPhrases,
                  matches: (entry, query) =>
                      entry.text.toLowerCase().contains(query) ||
                      entry.label.toLowerCase().contains(query),
                  hint: '搜索常用语或标签',
                  empty: '还没有常用语，点右下角添加',
                  card: (phrase) => Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      title: Text(
                        PhraseVariable.expand(phrase.text, DateTime.now()),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: phrase.label.isEmpty
                          ? null
                          : Text(
                              phrase.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '编辑',
                            onPressed: () => _editPhrase(existing: phrase),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                          IconButton(
                            tooltip: '删除',
                            onPressed: () =>
                                widget.phraseStore.delete(phrase.id),
                            icon: const Icon(Icons.delete_outline_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static int _closest(int value, List<int> options) {
    var best = options.first;
    var diff = (value - best).abs();
    for (final opt in options.skip(1)) {
      final d = (value - opt).abs();
      if (d < diff) {
        diff = d;
        best = opt;
      }
    }
    return best;
  }
}

class _ManageList<T> extends StatefulWidget {
  const _ManageList({
    required this.items,
    required this.group,
    required this.hint,
    required this.empty,
    required this.matches,
    required this.card,
    this.header,
  });

  final List<T> items;
  final Map<String, List<T>> Function(List<T>) group;
  final bool Function(T, String) matches;
  final String hint;
  final String empty;
  final Widget? header;
  final Widget Function(T) card;

  @override
  State<_ManageList<T>> createState() => _ManageListState<T>();
}

class _ManageListState<T> extends State<_ManageList<T>>
    with AutomaticKeepAliveClientMixin {
  final search = TextEditingController();
  late Map<String, List<T>> groups = widget.group(widget.items);
  String? selected;

  @override
  bool get wantKeepAlive => true;

  @override
  void didUpdateWidget(_ManageList<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.items, widget.items)) {
      groups = widget.group(widget.items);
      if (!groups.containsKey(selected) || groups.length < 2) selected = null;
    }
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final all = groups[selected] ?? widget.items;
    final query = search.text.trim().toLowerCase();
    final results = query.isEmpty
        ? all
        : all.where((e) => widget.matches(e, query)).toList();
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 92),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: results.isEmpty ? 2 : results.length + 1,
      itemBuilder: (_, i) {
        if (i == 0) {
          return Column(
            children: [
              if (widget.header != null) ...[
                widget.header!,
                const SizedBox(height: 12),
              ],
              if (widget.items.isNotEmpty || search.text.isNotEmpty) ...[
                TextField(
                  controller: search,
                  enableIMEPersonalizedLearning: false,
                  enableSuggestions: false,
                  autocorrect: false,
                  textInputAction: TextInputAction.search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: widget.hint,
                    border: const OutlineInputBorder(),
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除搜索',
                            onPressed: () => setState(search.clear),
                            icon: const Icon(Icons.clear),
                          ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              if (groups.length > 1) ...[
                ClipboardFilters(
                  groups: groups.keys.toList(),
                  selected: selected,
                  onSelect: (value) => setState(() => selected = value),
                ),
                const SizedBox(height: 10),
              ],
            ],
          );
        }
        if (results.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(20),
            child: Center(
              child: Text(widget.items.isEmpty ? widget.empty : '没有匹配的内容'),
            ),
          );
        }
        return widget.card(results[i - 1]);
      },
    );
  }
}

class _PhraseEditor extends StatefulWidget {
  const _PhraseEditor(this.existing);

  final PhraseEntry? existing;

  @override
  State<_PhraseEditor> createState() => _PhraseEditorState();
}

class _PhraseEditorState extends State<_PhraseEditor> {
  final form = GlobalKey<FormState>();
  late final label = TextEditingController(text: widget.existing?.label ?? '');
  late final body = TextEditingController(text: widget.existing?.text ?? '');

  @override
  void dispose() {
    label.dispose();
    body.dispose();
    super.dispose();
  }

  void insert(PhraseVariable variable) {
    final sel = body.selection;
    final start = sel.isValid ? sel.start : body.text.length;
    final end = sel.isValid ? sel.end : start;
    body.value = TextEditingValue(
      text: body.text.replaceRange(start, end, variable.token),
      selection: TextSelection.collapsed(offset: start + variable.token.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(widget.existing == null ? '新增常用语' : '编辑常用语'),
      content: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              controller: label,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              enableSuggestions: false,
              validator: (v) => (v?.length ?? 0) > 1024 ? '请缩短标签' : null,
              decoration: const InputDecoration(
                labelText: '分组标签（可选）',
                hintText: '如 工作、地址',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const Key('phrase_body'),
              controller: body,
              autofocus: true,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              enableSuggestions: false,
              minLines: 2,
              maxLines: 4,
              validator: (v) {
                if (v == null || v.trim().isEmpty) return '正文不能为空';
                return v.length > 65536 ? '请缩短正文' : null;
              },
              decoration: const InputDecoration(
                labelText: '常用语正文',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            const Text('粘贴时填入当前日期和时间'),
            Wrap(
              spacing: 6,
              children: [
                for (final value in PhraseVariable.values)
                  ActionChip(
                    label: Text(value.label),
                    onPressed: () => insert(value),
                  ),
              ],
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: body,
              builder: (_, value, _) {
                final preview = PhraseVariable.expand(
                  value.text,
                  DateTime.now(),
                );
                return preview == value.text
                    ? const SizedBox.shrink()
                    : Text(
                        '预览  $preview',
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      );
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (form.currentState!.validate()) {
              Navigator.pop(context, (
                label: label.text.trim(),
                text: body.text.trim(),
              ));
            }
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
