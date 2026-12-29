import 'package:flutter/material.dart';

import '../settings/clipboard_store.dart';
import 'keyboard_controller.dart';

/// In-keyboard clipboard history panel with one-tap commit, pin/favorite,
/// single-entry deletion, and clear-unpinned controls.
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
                '可在「设置 → 剪贴板历史」中重新开启',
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
      child: InkWell(
        onTap: () => controller.pasteClipboardEntry(entry),
        borderRadius: BorderRadius.circular(p.cornerRadiusDp),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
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
              IconButton(
                tooltip: entry.pinned ? '取消置顶' : '置顶收藏',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                onPressed: () => controller.toggleClipboardPin(entry.id),
                icon: Icon(
                  entry.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                  size: 17,
                  color: entry.pinned ? p.accent : p.hintText,
                ),
              ),
              IconButton(
                tooltip: '删除此条',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                onPressed: () => controller.deleteClipboardEntry(entry.id),
                icon: Icon(Icons.delete_outline_rounded, size: 18, color: p.hintText),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
