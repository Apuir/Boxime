import 'package:flutter/material.dart';

import '../ffi/boxime_ffi.dart';
import '../models/custom_theme.dart';
import '../models/layout.dart';
import '../models/settings.dart';
import 'keyboard_controller.dart';
import 'tool_metadata.dart';

/// Expanded tool drawer modeled on a clean 4-column card grid: exposes every
/// keyboard tool and live toggle directly so users never need to pin an item
/// first just to toggle it once.
class ToolDrawerView extends StatelessWidget {
  final KeyboardController controller;

  const ToolDrawerView(this.controller, {super.key});

  static const _drawerTools = <BoximeToolId>[
    BoximeToolId.emoji,
    BoximeToolId.handwriting,
    BoximeToolId.resize,
    BoximeToolId.floating,
    BoximeToolId.oneHanded,
    BoximeToolId.theme,
    BoximeToolId.emojiCandidates,
    BoximeToolId.prediction,
    BoximeToolId.candidateComment,
    BoximeToolId.halfWidthPunct,
    BoximeToolId.abbreviation,
    BoximeToolId.clipboard,
    BoximeToolId.phrases,
    BoximeToolId.textEdit,
    BoximeToolId.voice,
    BoximeToolId.undo,
    BoximeToolId.redo,
    BoximeToolId.reloadEngine,
    BoximeToolId.settings,
  ];

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    return LayoutBuilder(
      builder: (_, box) {
        final compact = box.maxHeight < 210;
        final columns = box.maxWidth >= 440 ? 5 : 4;
        final gap = compact ? 8.0 : 10.0;
        final hPad = compact ? 10.0 : 14.0;
        final cardRadius = p.cornerRadiusDp.clamp(10.0, 16.0);
        final itemHeight = compact ? 54.0 : 66.0;
        return ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: SingleChildScrollView(
            physics: const ClampingScrollPhysics(),
            padding: EdgeInsets.fromLTRB(hPad, compact ? 4 : 8, hPad, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _LayoutSlotStrip(controller: controller, compact: compact, radius: cardRadius),
                SizedBox(height: gap),
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _drawerTools.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisExtent: itemHeight,
                    mainAxisSpacing: gap,
                    crossAxisSpacing: gap,
                  ),
                  itemBuilder: (_, index) {
                    final tool = _drawerTools[index];
                    final spec = describeTool(tool, controller);
                    final active = spec.active;
                    final cardBg = active ? p.accent : p.keyBg;
                    final contentColor = active ? p.accentText : p.keyText;
                    return DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(cardRadius),
                        boxShadow: active && p.elevationDp > 0
                            ? [BoxShadow(color: p.keyShadow, offset: Offset(0, p.elevationDp))]
                            : null,
                      ),
                      child: Material(
                        key: ValueKey('drawer_tool_${tool.wire}'),
                        color: cardBg,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(cardRadius),
                          side: active
                              ? BorderSide.none
                              : BorderSide(
                                  color: p.keyShadow.withValues(alpha: 0.22),
                                  width: 0.6,
                                ),
                        ),
                        child: InkWell(
                          onTap: () => controller.executeTool(tool),
                          borderRadius: BorderRadius.circular(cardRadius),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  spec.icon,
                                  size: compact ? 20 : 23,
                                  color: contentColor,
                                ),
                                const SizedBox(height: 5),
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    spec.label,
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontSize: compact ? 11 : 12,
                                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                                      color: contentColor,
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
          ),
        );
      },
    );
  }
}

class _LayoutSlotStrip extends StatelessWidget {
  final KeyboardController controller;
  final bool compact;
  final double radius;

  const _LayoutSlotStrip({
    required this.controller,
    required this.compact,
    required this.radius,
  });

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final t9Active = !controller.english && controller.chineseSlot == KeyboardKind.t9;
    final qwertyActive = !controller.english && controller.chineseSlot == KeyboardKind.qwerty;
    final hwActive = !controller.english && controller.chineseSlot == KeyboardKind.handwriting;
    final enActive = controller.english;

    Widget slotButton({
      required Key key,
      required IconData icon,
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) {
      final bg = selected ? p.accent : p.functionKeyBg;
      final fg = selected ? p.accentText : p.keyText;
      final pillRadius = radius.clamp(8.0, 12.0);
      return Expanded(
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(pillRadius),
            boxShadow: selected && p.elevationDp > 0
                ? [BoxShadow(color: p.keyShadow, offset: Offset(0, p.elevationDp))]
                : null,
          ),
          child: Material(
            key: key,
            color: bg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(pillRadius),
              side: selected
                  ? BorderSide.none
                  : BorderSide(
                      color: p.keyShadow.withValues(alpha: 0.2),
                      width: 0.6,
                    ),
            ),
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(pillRadius),
              child: SizedBox(
                height: compact ? 34 : 38,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, size: 16, color: fg),
                        const SizedBox(width: 5),
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            color: fg,
                          ),
                        ),
                      ],
                    ),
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
          key: const Key('drawer_slot_t9'),
          icon: Icons.dialpad_rounded,
          label: '九键',
          selected: t9Active,
          onTap: () => controller.selectChineseSlot(KeyboardKind.t9),
        ),
        const SizedBox(width: 8),
        slotButton(
          key: const Key('drawer_slot_qwerty'),
          icon: Icons.keyboard_outlined,
          label: '26键',
          selected: qwertyActive,
          onTap: () => controller.selectChineseSlot(KeyboardKind.qwerty),
        ),
        const SizedBox(width: 8),
        slotButton(
          key: const Key('drawer_slot_handwriting'),
          icon: Icons.draw_outlined,
          label: '手写',
          selected: hwActive,
          onTap: () => controller.selectChineseSlot(KeyboardKind.handwriting),
        ),
        const SizedBox(width: 8),
        slotButton(
          key: const Key('drawer_slot_english'),
          icon: Icons.abc_rounded,
          label: '英文',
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
    BoximeToolId.undo,
    BoximeToolId.redo,
    BoximeToolId.textEdit,
    BoximeToolId.clipboard,
    BoximeToolId.phrases,
    BoximeToolId.emoji,
    BoximeToolId.emojiCandidates,
    BoximeToolId.prediction,
    BoximeToolId.candidateComment,
    BoximeToolId.halfWidthPunct,
    BoximeToolId.abbreviation,
    BoximeToolId.handwriting,
    BoximeToolId.voice,
    BoximeToolId.layoutSwitch,
    BoximeToolId.resize,
    BoximeToolId.floating,
    BoximeToolId.oneHanded,
    BoximeToolId.theme,
    BoximeToolId.reloadEngine,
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
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 6,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '已固定 (${pinned.length}/${ToolbarSettings.maxPinnedCount})',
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
                  '可添加',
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

/// Visual in-keyboard theme selector allowing direct preview and selection of
/// all built-in and custom themes plus Light/Dark/System mode.
class ThemePickerView extends StatelessWidget {
  final KeyboardController controller;

  const ThemePickerView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final s = controller.settings;
    final allIds = [
      ...BuiltinThemePresets.allIds,
      for (final custom in s.customThemes) custom.id,
    ];

    return Padding(
      key: const Key('theme_picker_panel'),
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              for (final mode in BoximeThemeMode.values) ...[
                Expanded(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: s.darkMode == mode && p.elevationDp > 0
                          ? [BoxShadow(color: p.keyShadow, offset: Offset(0, p.elevationDp))]
                          : null,
                    ),
                    child: Material(
                      key: ValueKey('theme_mode_${mode.wire}'),
                      color: s.darkMode == mode ? p.accent : p.functionKeyBg,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: s.darkMode == mode
                            ? BorderSide.none
                            : BorderSide(
                                color: p.keyShadow.withValues(alpha: 0.2),
                                width: 0.6,
                              ),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          controller.editor.performHaptic();
                          controller.setThemeMode(mode);
                        },
                        child: SizedBox(
                          height: 34,
                          child: Center(
                            child: Text(
                              mode.label,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight:
                                    s.darkMode == mode ? FontWeight.w700 : FontWeight.w500,
                                color: s.darkMode == mode ? p.accentText : p.keyText,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (mode != BoximeThemeMode.dark) const SizedBox(width: 8),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: LayoutBuilder(
              builder: (_, box) {
                final columns = box.maxWidth >= 420 ? 4 : 3;
                return GridView.builder(
                  padding: EdgeInsets.zero,
                  physics: const ClampingScrollPhysics(),
                  itemCount: allIds.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisExtent: 64,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                  ),
                  itemBuilder: (_, idx) {
                    final id = allIds[idx];
                    final selected = controller.selectedThemeId == id;
                    final label = BuiltinThemePresets.labelFor(id, s.customThemes);
                    final preview = BuiltinThemePresets.resolve(
                      themeId: id,
                      dark: controller.dark,
                      seedArgb: controller.hostMetrics.dynamicSeedArgb,
                      customThemes: s.customThemes,
                      nativePalette: (st, d, {int seed = dynamicSeed}) =>
                          controller.bridge.palette(st, d, seed: seed),
                    );
                    return Material(
                      key: ValueKey('theme_pick_$id'),
                      color: preview.keyboardBg,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          controller.editor.performHaptic();
                          controller.selectThemeById(id);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: selected
                                  ? p.accent
                                  : p.hintText.withValues(alpha: 0.28),
                              width: selected ? 2.0 : 0.9,
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: preview.keyText,
                                      ),
                                    ),
                                  ),
                                  if (selected)
                                    Icon(Icons.check_circle_rounded, size: 15, color: p.accent),
                                ],
                              ),
                              Row(
                                children: [
                                  Expanded(
                                    flex: 3,
                                    child: Container(
                                      height: 14,
                                      decoration: BoxDecoration(
                                        color: preview.keyBg,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    flex: 2,
                                    child: Container(
                                      height: 14,
                                      decoration: BoxDecoration(
                                        color: preview.functionKeyBg,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    flex: 2,
                                    child: Container(
                                      height: 14,
                                      decoration: BoxDecoration(
                                        color: preview.accent,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
