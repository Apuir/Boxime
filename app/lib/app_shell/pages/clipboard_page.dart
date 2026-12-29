import 'dart:async';

import 'package:flutter/material.dart';

import '../../settings/clipboard_store.dart';
import '../../settings/settings_store.dart';

class ClipboardSettingsPage extends StatefulWidget {
  final BoximeSettingsStore settingsStore;
  final BoximeClipboardStore clipboardStore;

  const ClipboardSettingsPage({
    super.key,
    required this.settingsStore,
    required this.clipboardStore,
  });

  @override
  State<ClipboardSettingsPage> createState() => _ClipboardSettingsPageState();
}

class _ClipboardSettingsPageState extends State<ClipboardSettingsPage> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.clipboardStore.refresh());
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.settingsStore, widget.clipboardStore]),
      builder: (context, _) {
        final clipCfg = widget.settingsStore.settings.clipboard;
        final items = widget.clipboardStore.items;
        final hasUnpinned = items.any((e) => !e.pinned);

        return Scaffold(
          appBar: AppBar(
            title: const Text('剪贴板历史'),
            actions: [
              if (hasUnpinned)
                TextButton(
                  onPressed: () => widget.clipboardStore.clearItems(includePinned: false),
                  child: const Text('清空未置顶'),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              Card(
                child: Column(
                  children: [
                    SwitchListTile.adaptive(
                      title: const Text('记录剪贴板历史'),
                      subtitle: const Text('自动过滤带系统密码/敏感标记的内容，不写入历史'),
                      value: clipCfg.enabled,
                      onChanged: (v) => widget.settingsStore.update(
                        (cur) => cur.copyWith(clipboard: cur.clipboard.copyWith(enabled: v)),
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      title: const Text('普通记录条数上限'),
                      subtitle: const Text('置顶收藏不占上限额度'),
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
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                child: Text(
                  '历史记录 (${items.length})',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
              if (items.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('暂无剪贴板记录')),
                  ),
                )
              else
                for (final entry in items)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: Icon(
                        entry.pinned ? Icons.push_pin_rounded : Icons.notes_rounded,
                        color: entry.pinned ? Theme.of(context).colorScheme.primary : null,
                      ),
                      title: Text(
                        entry.text,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: entry.pinned ? '取消置顶' : '置顶',
                            onPressed: () => widget.clipboardStore.togglePin(entry.id),
                            icon: Icon(
                              entry.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                            ),
                          ),
                          IconButton(
                            tooltip: '复制',
                            onPressed: () {
                              widget.clipboardStore.copyText(entry.text);
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('已复制到系统剪贴板'),
                                  duration: Duration(seconds: 1),
                                ),
                              );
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
                    ),
                  ),
            ],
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
