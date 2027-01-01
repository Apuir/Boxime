import 'dart:async';

import 'package:flutter/material.dart';

import '../../keyboard/clipboard_editor.dart';
import '../../settings/clipboard_store.dart';
import '../../settings/phrase_store.dart';
import '../../settings/settings_store.dart';

class ClipboardSettingsPage extends StatefulWidget {
  final BoximeSettingsStore settingsStore;
  final BoximeClipboardStore clipboardStore;
  final BoximePhraseStore phraseStore;

  const ClipboardSettingsPage({
    super.key,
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
    final labelCtrl = TextEditingController(text: existing?.label ?? '');
    final textCtrl = TextEditingController(text: existing?.text ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? '新增常用语' : '编辑常用语'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: labelCtrl,
              decoration: const InputDecoration(
                labelText: '短标签（可选，如「地址」「邮箱」）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: textCtrl,
              autofocus: true,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: '常用语正文',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
        ],
      ),
    );
    if (saved == true && textCtrl.text.trim().isNotEmpty) {
      await widget.phraseStore.upsert(
        id: existing?.id,
        label: labelCtrl.text,
        text: textCtrl.text,
      );
    }
    labelCtrl.dispose();
    textCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.settingsStore, widget.clipboardStore, widget.phraseStore]),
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
                    onSelected: (includePinned) =>
                        widget.clipboardStore.clearItems(includePinned: includePinned),
                    itemBuilder: (_) => [
                      if (hasUnpinned)
                        const PopupMenuItem(value: false, child: Text('清空未置顶记录')),
                      const PopupMenuItem(value: true, child: Text('全部清空（含置顶）')),
                    ],
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: Text('清空', style: TextStyle(fontWeight: FontWeight.w600)),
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
                ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 84),
                  children: [
                    Card(
                      child: Column(
                        children: [
                          SwitchListTile.adaptive(
                            title: const Text('记录剪贴板历史'),
                            subtitle: const Text('复制或剪切后，在键盘上保留 2 分钟快捷粘贴。'),
                            value: clipCfg.enabled,
                            onChanged: (v) => widget.settingsStore.update(
                              (cur) => cur.copyWith(clipboard: cur.clipboard.copyWith(enabled: v)),
                            ),
                          ),
                          const Divider(height: 1),
                          ListTile(
                            title: const Text('记录条数上限'),
                            trailing: DropdownButton<int>(
                              value: _closest(clipCfg.maxItems, const [30, 50, 100, 200]),
                              underline: const SizedBox.shrink(),
                              items: const [
                                DropdownMenuItem(value: 30, child: Text('30 条')),
                                DropdownMenuItem(value: 50, child: Text('50 条')),
                                DropdownMenuItem(value: 100, child: Text('100 条')),
                                DropdownMenuItem(value: 200, child: Text('200 条')),
                              ],
                              onChanged: (v) {
                                if (v == null) return;
                                widget.settingsStore.update(
                                  (cur) => cur.copyWith(clipboard: cur.clipboard.copyWith(maxItems: v)),
                                );
                              },
                            ),
                          ),
                          const Divider(height: 1),
                          ListTile(
                            title: const Text('过期自动清理'),
                            trailing: DropdownButton<int>(
                              value: _closest(clipCfg.retentionDays, const [1, 7, 30, 90]),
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
                                    clipboard: cur.clipboard.copyWith(retentionDays: v),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (items.isEmpty)
                      const Card(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: Text('暂无剪贴板记录')),
                        ),
                      )
                    else
                      for (final entry in items)
                        Dismissible(
                          key: ValueKey('settings_clip_${entry.id}'),
                          direction: DismissDirection.endToStart,
                          onDismissed: (_) => widget.clipboardStore.deleteItem(entry.id),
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
                                  onTap: () => showClipboardEditor(context, widget.clipboardStore, entry),
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                                    child: Text(entry.text, maxLines: 3, overflow: TextOverflow.ellipsis),
                                  ),
                                ),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    IconButton(
                                      key: ValueKey('settings_clip_edit_${entry.id}'),
                                      tooltip: '编辑',
                                      onPressed: () =>
                                          showClipboardEditor(context, widget.clipboardStore, entry),
                                      icon: const Icon(Icons.edit_outlined),
                                    ),
                                    IconButton(
                                      tooltip: entry.pinned ? '取消置顶' : '置顶',
                                      onPressed: () => widget.clipboardStore.togglePin(entry.id),
                                      icon: Icon(
                                        entry.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '复制',
                                      onPressed: () async {
                                        final ok = await widget.clipboardStore.copyText(entry.text);
                                        if (!context.mounted) return;
                                        ScaffoldMessenger.of(context)
                                          ..hideCurrentSnackBar()
                                          ..showSnackBar(SnackBar(
                                            content: Text(ok ? '已复制到系统剪贴板' : '未能确认复制，请重试'),
                                            duration: const Duration(seconds: 2),
                                          ));
                                      },
                                      icon: const Icon(Icons.copy_rounded),
                                    ),
                                    IconButton(
                                      tooltip: '删除',
                                      onPressed: () => widget.clipboardStore.deleteItem(entry.id),
                                      icon: const Icon(Icons.delete_outline_rounded),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                  ],
                ),
                ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 84),
                  children: [
                    if (phrases.isEmpty)
                      const Card(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: Text('还没有常用语，点右下角添加')),
                        ),
                      )
                    else
                      for (final phrase in phrases)
                        Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            title: Text(phrase.text, maxLines: 3, overflow: TextOverflow.ellipsis),
                            subtitle: phrase.label.isEmpty ? null : Text('标签：${phrase.label}'),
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
                                  onPressed: () => widget.phraseStore.delete(phrase.id),
                                  icon: const Icon(Icons.delete_outline_rounded),
                                ),
                              ],
                            ),
                          ),
                        ),
                  ],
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
