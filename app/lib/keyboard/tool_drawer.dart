import 'package:flutter/material.dart';

import '../models/layout.dart';
import '../models/settings.dart';
import 'keyboard_controller.dart';
import 'tool_metadata.dart';

/// Smooth vertically scrollable expanded tool panel occupying the key grid area.
/// Preserves the active language and keyboard slot when opened and dismissed.
class ToolDrawerView extends StatelessWidget {
  final KeyboardController controller;

  const ToolDrawerView(this.controller, {super.key});

  static const _drawerTools = <BoximeToolId>[
    BoximeToolId.resize,
    BoximeToolId.floating,
    BoximeToolId.oneHanded,
    BoximeToolId.symbol,
    BoximeToolId.number,
    BoximeToolId.theme,
    BoximeToolId.clipboard,
    BoximeToolId.phrases,
    BoximeToolId.textEdit,
    BoximeToolId.voice,
    BoximeToolId.handwriting,
    BoximeToolId.settings,
    BoximeToolId.dismiss,
  ];

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    return LayoutBuilder(
      builder: (_, box) {
        final compact = box.maxHeight < 200;
        final columns = box.maxWidth >= 420 ? 5 : 4;
        final itemHeight = compact ? 54.0 : 64.0;
        return SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(10, compact ? 4 : 8, 10, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _LayoutSlotStrip(controller: controller, compact: compact),
              SizedBox(height: compact ? 8 : 10),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _drawerTools.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisExtent: itemHeight,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                ),
                itemBuilder: (_, index) {
                  final tool = _drawerTools[index];
                  final spec = describeTool(tool, controller);
                  final bg = spec.active ? p.accent : p.keyBg;
                  final fg = spec.active ? p.accentText : p.keyText;
                  final muted = !tool.implemented && !spec.active;
                  return Tooltip(
                    message: spec.tooltip,
                    child: Material(
                      color: bg,
                      borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                      child: InkWell(
                        onTap: () => controller.executeTool(tool),
                        borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                spec.icon,
                                size: compact ? 19 : 22,
                                color: muted ? p.hintText.withValues(alpha: 0.72) : fg,
                              ),
                              const SizedBox(height: 3),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  spec.label,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: compact ? 11 : 12,
                                    fontWeight: spec.active ? FontWeight.w700 : FontWeight.w500,
                                    color: muted ? p.hintText.withValues(alpha: 0.72) : fg,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

class _LayoutSlotStrip extends StatelessWidget {
  final KeyboardController controller;
  final bool compact;

  const _LayoutSlotStrip({required this.controller, required this.compact});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final t9Active = !controller.english && controller.chineseSlot == KeyboardKind.t9;
    final qwertyActive = !controller.english && controller.chineseSlot == KeyboardKind.qwerty;
    final enActive = controller.english;

    Widget slotButton({
      required IconData icon,
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return Expanded(
        child: Material(
          color: selected ? p.accent : p.functionKeyBg,
          borderRadius: BorderRadius.circular(p.cornerRadiusDp),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(p.cornerRadiusDp),
            child: SizedBox(
              height: compact ? 34 : 38,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 16, color: selected ? p.accentText : p.keyText),
                      const SizedBox(width: 5),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected ? p.accentText : p.keyText,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        slotButton(
          icon: Icons.dialpad_rounded,
          label: '中文九键',
          selected: t9Active,
          onTap: () => controller.selectChineseSlot(KeyboardKind.t9),
        ),
        const SizedBox(width: 8),
        slotButton(
          icon: Icons.keyboard_outlined,
          label: '中文26键',
          selected: qwertyActive,
          onTap: () => controller.selectChineseSlot(KeyboardKind.qwerty),
        ),
        const SizedBox(width: 8),
        slotButton(
          icon: Icons.abc_rounded,
          label: '英文键盘',
          selected: enActive,
          onTap: controller.selectEnglishSlot,
        ),
      ],
    );
  }
}

/// Interactive editor for adding, removing, and drag-reordering pinned idle toolbar tools.
class ToolbarCustomizeView extends StatelessWidget {
  final KeyboardController controller;

  const ToolbarCustomizeView(this.controller, {super.key});

  static const _customizablePool = <BoximeToolId>[
    BoximeToolId.layoutSwitch,
    BoximeToolId.clipboard,
    BoximeToolId.phrases,
    BoximeToolId.textEdit,
    BoximeToolId.resize,
    BoximeToolId.floating,
    BoximeToolId.oneHanded,
    BoximeToolId.symbol,
    BoximeToolId.number,
    BoximeToolId.theme,
    BoximeToolId.voice,
    BoximeToolId.handwriting,
    BoximeToolId.settings,
  ];

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final pinned = controller.settings.toolbar.pinnedTools;
    final available = [
      for (final tool in _customizablePool)
        if (!pinned.contains(tool)) tool,
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 6,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '已置顶（长按或拖动排序 · ${pinned.length}/${ToolbarSettings.maxPinnedCount}）',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.hintText),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: ReorderableListView.builder(
                    buildDefaultDragHandles: false,
                    padding: EdgeInsets.zero,
                    itemCount: pinned.length,
                    onReorderItem: controller.reorderPinnedTool,
                    itemBuilder: (_, index) {
                      final tool = pinned[index];
                      final spec = describeTool(tool, controller);
                      return Container(
                        key: ValueKey(tool),
                        margin: const EdgeInsets.only(bottom: 5),
                        decoration: BoxDecoration(
                          color: p.keyBg,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            ReorderableDragStartListener(
                              index: index,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                child: Icon(Icons.drag_handle_rounded, size: 18, color: p.hintText),
                              ),
                            ),
                            Icon(spec.icon, size: 17, color: p.keyText),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                tool.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 13, color: p.keyText),
                              ),
                            ),
                            if (index > 0)
                              IconButton(
                                tooltip: '上移${tool.label}',
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                                onPressed: () => controller.reorderPinnedTool(index, index - 1),
                                icon: Icon(Icons.arrow_upward_rounded, size: 15, color: p.hintText),
                              ),
                            IconButton(
                              tooltip: '移除${tool.label}',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(width: 30, height: 30),
                              onPressed: () => controller.removePinnedTool(tool),
                              icon: Icon(Icons.remove_circle_outline_rounded, size: 17, color: p.hintText),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '可添加工具',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.hintText),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: available.isEmpty
                      ? Center(
                          child: Text(
                            '已全部添加',
                            style: TextStyle(fontSize: 12, color: p.hintText),
                          ),
                        )
                      : SingleChildScrollView(
                          physics: const ClampingScrollPhysics(),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final tool in available)
                                _AddToolChip(
                                  tool: tool,
                                  controller: controller,
                                  canAdd: pinned.length < ToolbarSettings.maxPinnedCount,
                                ),
                            ],
                          ),
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AddToolChip extends StatelessWidget {
  final BoximeToolId tool;
  final KeyboardController controller;
  final bool canAdd;

  const _AddToolChip({
    required this.tool,
    required this.controller,
    required this.canAdd,
  });

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final spec = describeTool(tool, controller);
    return Tooltip(
      message: '添加${tool.label}',
      child: Material(
        color: p.functionKeyBg,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: canAdd ? () => controller.addPinnedTool(tool) : null,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add_rounded, size: 14, color: canAdd ? p.accent : p.hintText),
                const SizedBox(width: 3),
                Icon(spec.icon, size: 15, color: p.keyText),
                const SizedBox(width: 4),
                Text(
                  tool.shortLabel,
                  style: TextStyle(fontSize: 12, color: p.keyText, fontWeight: FontWeight.w500),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
