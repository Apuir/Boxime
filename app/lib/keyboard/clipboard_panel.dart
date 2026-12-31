import 'package:flutter/material.dart';

import '../ime/ime_host_channel.dart';
import '../settings/clipboard_store.dart';
import 'clipboard_editor.dart';
import '../settings/phrase_store.dart';
import 'keyboard_controller.dart';

/// In-keyboard clipboard history panel with one-tap commit, pin/favorite,
/// single-entry deletion, and quick switching to user phrases.
class ClipboardPanelView extends StatelessWidget {
  final KeyboardController controller;

  const ClipboardPanelView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final clipEnabled = controller.settings.clipboard.enabled;
    final items = controller.clipboardItems;

    if (!clipEnabled) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.content_paste_off_rounded, size: 28, color: p.hintText),
              const SizedBox(height: 8),
              Text(
                '剪贴板历史记录已关闭',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.keyText),
              ),
              const SizedBox(height: 4),
              Text(
                '在设置中开启剪贴板历史',
                style: TextStyle(fontSize: 12, color: p.hintText),
              ),
            ],
          ),
        ),
      );
    }

    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.content_paste_rounded, size: 28, color: p.hintText),
              const SizedBox(height: 8),
              Text(
                '暂无剪贴板记录',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.keyText),
              ),
              const SizedBox(height: 4),
              Text(
                '复制普通文本后自动出现在这里（密码与敏感内容会自动过滤）',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: p.hintText),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
      physics: const ClampingScrollPhysics(),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (_, index) => _ClipboardCard(
        entry: items[index],
        controller: controller,
      ),
    );
  }
}

class PhrasePanelView extends StatelessWidget {
  final KeyboardController controller;

  const PhrasePanelView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final items = controller.phraseItems;
    if (items.isEmpty) {
      return Center(
        child: Text(
          '暂无常用语，可在设置中添加',
          style: TextStyle(fontSize: 13.5, color: p.hintText),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
      physics: const ClampingScrollPhysics(),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (_, index) => _PhraseCard(entry: items[index], controller: controller),
    );
  }
}

class _PhraseCard extends StatelessWidget {
  final PhraseEntry entry;
  final KeyboardController controller;

  const _PhraseCard({required this.entry, required this.controller});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    return Material(
      color: p.keyBg,
      borderRadius: BorderRadius.circular(p.cornerRadiusDp),
      child: InkWell(
        onTap: () => controller.pastePhraseEntry(entry),
        borderRadius: BorderRadius.circular(p.cornerRadiusDp),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              if (entry.label.isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: p.functionKeyBg,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    entry.label,
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: p.accent),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  entry.text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14.5, color: p.keyText),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ClipboardCard extends StatelessWidget {
  final ClipboardEntry entry;
  final KeyboardController controller;

  const _ClipboardCard({
    required this.entry,
    required this.controller,
  });

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    return Material(
      color: p.keyBg,
      borderRadius: BorderRadius.circular(p.cornerRadiusDp),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          // Keep text paste tap zone strictly separate from pin/delete buttons
          // so thumb taps near the delete icon never accidentally paste and close.
          Expanded(
            child: InkWell(
              onTap: () => controller.pasteClipboardEntry(entry),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                child: Row(
                  children: [
                    if (entry.pinned) ...[
                      Icon(Icons.push_pin_rounded, size: 15, color: p.accent),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Text(
                        entry.text.replaceAll('\n', ' ⏎ '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14.5, color: p.keyText, height: 1.3),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            key: ValueKey('clipboard_edit_${entry.id}'),
            tooltip: '编辑此条',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 38, height: 38),
            onPressed: () {
              if (controller.editor case final ImeHostChannel host) {
                host.editClipboardItem(entry.id);
              } else {
                showClipboardEditor(context, controller.clipboardStore, entry);
              }
            },
            icon: Icon(Icons.edit_outlined, size: 18, color: p.hintText),
          ),
          IconButton(
            tooltip: entry.pinned ? '取消置顶' : '置顶收藏',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 38, height: 38),
            onPressed: () => controller.toggleClipboardPin(entry.id),
            icon: Icon(
              entry.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
              size: 18,
              color: entry.pinned ? p.accent : p.hintText,
            ),
          ),
          IconButton(
            key: ValueKey('clipboard_delete_${entry.id}'),
            tooltip: '删除此条',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 38, height: 38),
            onPressed: () => controller.deleteClipboardEntry(entry.id),
            icon: Icon(Icons.delete_outline_rounded, size: 19, color: p.hintText),
          ),
          const SizedBox(width: 2),
        ],
      ),
    );
  }
}
