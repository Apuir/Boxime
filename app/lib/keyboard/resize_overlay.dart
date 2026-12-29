import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/layout.dart';
import '../models/settings.dart';
import 'keyboard_controller.dart';

/// Visual in-keyboard size & one-handed alignment editor.
/// Renders the live scaled keyboard preview behind a non-interactive shield so
/// dragging height/width/offset handles never triggers accidental key presses.
class KeyboardResizeOverlay extends StatelessWidget {
  final KeyboardController controller;
  final Widget preview;
  final bool floatingMode;

  const KeyboardResizeOverlay({
    super.key,
    required this.controller,
    required this.preview,
    required this.floatingMode,
  });

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final g = controller.activeGeometry;
    final isLandscape = controller.isLandscape;

    return LayoutBuilder(
      builder: (_, box) {
        final stageW = box.maxWidth;
        final stageH = box.maxHeight;
        if (stageW <= 0 || stageH <= 0) return const SizedBox.shrink();

        if (floatingMode) {
          return _FloatingResizeStage(
            controller: controller,
            stageW: stageW,
            stageH: stageH,
            preview: preview,
          );
        }

        final minH = isLandscape
            ? OrientationGeometry.landscapeMinHeightDp
            : OrientationGeometry.portraitMinHeightDp;
        final maxH = math.min(
          isLandscape
              ? OrientationGeometry.landscapeMaxHeightDp
              : OrientationGeometry.portraitMaxHeightDp,
          stageH,
        );
        final cardH = g.heightDp.clamp(math.min(minH, maxH), maxH).toDouble();
        final maxBottomOffset = math.max(0.0, math.min(OrientationGeometry.maxBottomOffsetDp, stageH - cardH));
        final bottomOffset = g.bottomOffsetDp.clamp(0.0, maxBottomOffset).toDouble();
        final cardW = (stageW * g.widthFraction).clamp(stageW * OrientationGeometry.minWidthFraction, stageW).toDouble();
        final left = switch (g.horizontalAlign) {
          KeyboardHorizontalAlign.left => 0.0,
          KeyboardHorizontalAlign.center => (stageW - cardW) * 0.5,
          KeyboardHorizontalAlign.right => stageW - cardW,
        };
        final top = math.max(0.0, stageH - cardH - bottomOffset);

        return SizedBox(
          width: stageW,
          height: stageH,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Visual bottom-offset indicator guide when lifted above bottom edge.
              if (bottomOffset > 1)
                Positioned(
                  left: left,
                  width: cardW,
                  bottom: 0,
                  height: bottomOffset,
                  child: Container(
                    decoration: BoxDecoration(
                      color: p.accent.withValues(alpha: 0.14),
                      border: Border.symmetric(
                        vertical: BorderSide(color: p.accent.withValues(alpha: 0.4), width: 1),
                      ),
                    ),
                    child: Center(
                      child: Text(
                        '底留白 ${bottomOffset.round()} dp',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: p.accent),
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: left,
                top: top,
                width: cardW,
                height: cardH,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Live scaled keyboard preview shielded against accidental keypresses.
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Opacity(opacity: 0.42, child: preview),
                      ),
                    ),
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: p.keyboardBg.withValues(alpha: 0.28),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: p.accent, width: 2.2),
                        ),
                      ),
                    ),
                    // Top edge handle: drag vertically to adjust keyboard height.
                    Positioned(
                      left: 28,
                      right: 28,
                      top: -2,
                      height: 30,
                      child: _ResizeHandle(
                        key: const Key('resize_top_handle'),
                        tooltip: '拖动调节键盘高度',
                        cursor: SystemMouseCursors.resizeUpDown,
                        accent: p.accent,
                        accentText: p.accentText,
                        horizontal: true,
                        onDelta: (delta) {
                          controller.updateActiveGeometry(
                            (cur) => cur.copyWith(
                              heightDp: cur.heightDp - delta.dy,
                              isLandscape: isLandscape,
                            ),
                            persistImmediately: false,
                          );
                        },
                      ),
                    ),
                    // Left edge handle: drag horizontally to narrow/widen from left.
                    Positioned(
                      left: -2,
                      top: 32,
                      bottom: 32,
                      width: 28,
                      child: _ResizeHandle(
                        key: const Key('resize_left_handle'),
                        tooltip: '拖动调节左边界与宽度',
                        cursor: SystemMouseCursors.resizeLeftRight,
                        accent: p.accent,
                        accentText: p.accentText,
                        horizontal: false,
                        onDelta: (delta) {
                          final fracDelta = -delta.dx / math.max(stageW, 1.0);
                          controller.updateActiveGeometry(
                            (cur) {
                              final nextW = (cur.widthFraction + fracDelta)
                                  .clamp(OrientationGeometry.minWidthFraction, 1.0);
                              final align = nextW >= 0.99
                                  ? KeyboardHorizontalAlign.center
                                  : (cur.horizontalAlign == KeyboardHorizontalAlign.center
                                      ? KeyboardHorizontalAlign.right
                                      : cur.horizontalAlign);
                              return cur.copyWith(
                                widthFraction: nextW,
                                horizontalAlign: align,
                                isLandscape: isLandscape,
                              );
                            },
                            persistImmediately: false,
                          );
                        },
                      ),
                    ),
                    // Right edge handle: drag horizontally to narrow/widen from right.
                    Positioned(
                      right: -2,
                      top: 32,
                      bottom: 32,
                      width: 28,
                      child: _ResizeHandle(
                        key: const Key('resize_right_handle'),
                        tooltip: '拖动调节右边界与宽度',
                        cursor: SystemMouseCursors.resizeLeftRight,
                        accent: p.accent,
                        accentText: p.accentText,
                        horizontal: false,
                        onDelta: (delta) {
                          final fracDelta = delta.dx / math.max(stageW, 1.0);
                          controller.updateActiveGeometry(
                            (cur) {
                              final nextW = (cur.widthFraction + fracDelta)
                                  .clamp(OrientationGeometry.minWidthFraction, 1.0);
                              final align = nextW >= 0.99
                                  ? KeyboardHorizontalAlign.center
                                  : (cur.horizontalAlign == KeyboardHorizontalAlign.center
                                      ? KeyboardHorizontalAlign.left
                                      : cur.horizontalAlign);
                              return cur.copyWith(
                                widthFraction: nextW,
                                horizontalAlign: align,
                                isLandscape: isLandscape,
                              );
                            },
                            persistImmediately: false,
                          );
                        },
                      ),
                    ),
                    // Bottom edge handle: drag vertically to adjust bottom offset/padding.
                    Positioned(
                      left: 28,
                      right: 28,
                      bottom: -2,
                      height: 30,
                      child: _ResizeHandle(
                        key: const Key('resize_bottom_handle'),
                        tooltip: '拖动调节底部留白偏移',
                        cursor: SystemMouseCursors.resizeUpDown,
                        accent: p.accent,
                        accentText: p.accentText,
                        horizontal: true,
                        icon: Icons.height_rounded,
                        onDelta: (delta) {
                          controller.updateActiveGeometry(
                            (cur) => cur.copyWith(
                              bottomOffsetDp: cur.bottomOffsetDp - delta.dy,
                              isLandscape: isLandscape,
                            ),
                            persistImmediately: false,
                          );
                        },
                      ),
                    ),
                    // Central compact control card (never intercepts border handles).
                    Positioned.fill(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 30),
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: _DockedControlsCard(controller: controller),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DockedControlsCard extends StatelessWidget {
  final KeyboardController controller;

  const _DockedControlsCard({required this.controller});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final g = controller.activeGeometry;
    final orientLabel = controller.isLandscape ? '横屏' : '竖屏';

    return Container(
      constraints: const BoxConstraints(maxWidth: 310),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: p.keyBg.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.keyShadow.withValues(alpha: 0.45)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$orientLabel · 高 ${g.heightDp.round()} · 宽 ${(g.widthFraction * 100).round()}% · 底 ${g.bottomOffsetDp.round()}',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: p.keyText),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final align in KeyboardHorizontalAlign.values) ...[
                _AlignChip(
                  label: align.label,
                  selected: g.horizontalAlign == align,
                  palette: p,
                  onTap: () => controller.setHorizontalAlign(align),
                ),
                if (align != KeyboardHorizontalAlign.right) const SizedBox(width: 6),
              ],
              if (g.widthFraction < 0.995) ...[
                const SizedBox(width: 6),
                _AlignChip(
                  label: '全宽',
                  selected: false,
                  palette: p,
                  onTap: controller.restoreFullWidth,
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: p.keyText,
                  side: BorderSide(color: p.keyShadow),
                ),
                onPressed: controller.resetActiveGeometry,
                icon: const Icon(Icons.restart_alt_rounded, size: 16),
                label: const Text('恢复默认'),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  backgroundColor: p.accent,
                  foregroundColor: p.accentText,
                ),
                onPressed: controller.exitResizeMode,
                icon: const Icon(Icons.check_rounded, size: 16),
                label: const Text('完成'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _FloatingResizeStage extends StatelessWidget {
  final KeyboardController controller;
  final double stageW;
  final double stageH;
  final Widget preview;

  const _FloatingResizeStage({
    required this.controller,
    required this.stageW,
    required this.stageH,
    required this.preview,
  });

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final g = controller.activeGeometry;
    final isLandscape = controller.isLandscape;
    final rect = g.resolveFloatingRect(
      containerWidth: stageW,
      containerHeight: stageH,
      isLandscape: isLandscape,
      topInset: controller.hostMetrics.topInsetDp,
      bottomInset: controller.hostMetrics.bottomInsetDp,
    );

    return SizedBox(
      width: stageW,
      height: stageH,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fromRect(
            rect: rect,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: IgnorePointer(
                    child: Opacity(opacity: 0.42, child: preview),
                  ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: p.keyboardBg.withValues(alpha: 0.28),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: p.accent, width: 2.2),
                    ),
                  ),
                ),
                Positioned(
                  left: 24,
                  right: 24,
                  top: -2,
                  height: 28,
                  child: _ResizeHandle(
                    key: const Key('floating_resize_top_handle'),
                    tooltip: '拖动调节悬浮高度',
                    cursor: SystemMouseCursors.resizeUpDown,
                    accent: p.accent,
                    accentText: p.accentText,
                    horizontal: true,
                    onDelta: (delta) {
                      controller.updateActiveGeometry(
                        (cur) => cur.copyWith(
                          floatingHeightDp: cur.floatingHeightDp - delta.dy,
                          isLandscape: isLandscape,
                        ),
                        persistImmediately: false,
                      );
                    },
                  ),
                ),
                Positioned(
                  right: -2,
                  top: 28,
                  bottom: 28,
                  width: 28,
                  child: _ResizeHandle(
                    key: const Key('floating_resize_right_handle'),
                    tooltip: '拖动调节悬浮宽度',
                    cursor: SystemMouseCursors.resizeLeftRight,
                    accent: p.accent,
                    accentText: p.accentText,
                    horizontal: false,
                    onDelta: (delta) {
                      final baseW = g.resolvedFloatingWidthDp(stageW, isLandscape: isLandscape);
                      controller.updateActiveGeometry(
                        (cur) => cur.copyWith(
                          floatingWidthDp: baseW + delta.dx,
                          isLandscape: isLandscape,
                        ),
                        persistImmediately: false,
                      );
                    },
                  ),
                ),
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          decoration: BoxDecoration(
                            color: p.keyBg.withValues(alpha: 0.96),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: p.keyShadow.withValues(alpha: 0.45)),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '悬浮尺寸 · 宽 ${rect.width.round()} · 高 ${rect.height.round()}',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: p.keyText,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      foregroundColor: p.keyText,
                                      side: BorderSide(color: p.keyShadow),
                                    ),
                                    onPressed: controller.redockFloating,
                                    child: const Text('恢复停靠'),
                                  ),
                                  const SizedBox(width: 8),
                                  OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      foregroundColor: p.keyText,
                                      side: BorderSide(color: p.keyShadow),
                                    ),
                                    onPressed: controller.resetActiveGeometry,
                                    child: const Text('恢复默认'),
                                  ),
                                  const SizedBox(width: 8),
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      backgroundColor: p.accent,
                                      foregroundColor: p.accentText,
                                    ),
                                    onPressed: controller.exitResizeMode,
                                    child: const Text('完成'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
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

class _AlignChip extends StatelessWidget {
  final String label;
  final bool selected;
  final ThemePalette palette;
  final VoidCallback onTap;

  const _AlignChip({
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? palette.accent : palette.functionKeyBg,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? palette.accentText : palette.keyText,
            ),
          ),
        ),
      ),
    );
  }
}

class _ResizeHandle extends StatelessWidget {
  final String tooltip;
  final MouseCursor cursor;
  final Color accent;
  final Color accentText;
  final bool horizontal;
  final IconData? icon;
  final ValueChanged<Offset> onDelta;

  const _ResizeHandle({
    super.key,
    required this.tooltip,
    required this.cursor,
    required this.accent,
    required this.accentText,
    required this.horizontal,
    required this.onDelta,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: cursor,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (details) => onDelta(details.delta),
          child: Center(
            child: Container(
              width: horizontal ? 56 : 18,
              height: horizontal ? 18 : 56,
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(10),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.16),
                    blurRadius: 4,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
              child: Icon(
                icon ?? (horizontal ? Icons.drag_handle_rounded : Icons.drag_indicator_rounded),
                size: 14,
                color: accentText,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
