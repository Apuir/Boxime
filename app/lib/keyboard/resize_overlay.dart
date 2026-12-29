import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/layout.dart';
import '../models/settings.dart';
import 'candidate_bar.dart';
import 'keyboard_controller.dart';

/// Visual in-keyboard size & position editor.
///
/// The highlight frame wraps ONLY the visible keyboard body (excluding the top
/// transparent preedit strip and any bottom lift gap). All resize and position
/// handles stay inside the reachable visible keyboard bounds so the bottom
/// gesture-navigation strip never intercepts drags.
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
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final topInset = math.max(controller.hostMetrics.topInsetDp, viewPadding.top);
    final bottomInset = math.max(controller.hostMetrics.bottomInsetDp, viewPadding.bottom);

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
            topInset: topInset,
            bottomInset: bottomInset,
            preview: preview,
          );
        }

        const preeditH = PreeditStrip.height;
        final maxTotalH = math.max(
          math.min(OrientationGeometry.minHeightDp, stageH),
          stageH - topInset - OrientationGeometry.topSafeClearanceDp,
        );
        final fullH = g.heightDp.clamp(math.min(OrientationGeometry.minHeightDp, maxTotalH), maxTotalH).toDouble();
        final maxBottomOffset = math.max(0.0, stageH - topInset - fullH);
        final bottomOffset = g.bottomOffsetDp.clamp(0.0, maxBottomOffset).toDouble();
        final cardW = (stageW * g.widthFraction)
            .clamp(stageW * OrientationGeometry.minWidthFraction, stageW)
            .toDouble();
        final left = switch (g.horizontalAlign) {
          KeyboardHorizontalAlign.left => 0.0,
          KeyboardHorizontalAlign.center => (stageW - cardW) * 0.5,
          KeyboardHorizontalAlign.right => stageW - cardW,
        };
        final fullTop = math.max(0.0, stageH - fullH - bottomOffset);
        final visibleTop = fullTop + preeditH;
        final visibleH = math.max(80.0, fullH - preeditH);
        // Keep the bottom position handle well above Android's bottom gesture hot zone.
        final bottomHandleInset = bottomOffset < 36.0 ? math.max(38.0, bottomInset + 16.0) : 10.0;

        return SizedBox(
          width: stageW,
          height: stageH,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Subtle dim outside keyboard so the user sees live position over the host app.
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: controller.exitResizeMode,
                  child: ColoredBox(color: Colors.black.withValues(alpha: 0.14)),
                ),
              ),
              // Live preview of the opaque docked bottom chin & side backdrop that fills
              // everything below the visible keyboard top down to the bottom of the screen.
              Positioned(
                left: 0,
                right: 0,
                top: visibleTop,
                bottom: 0,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const Key('resize_docked_chin_preview'),
                    decoration: BoxDecoration(
                      color: p.keyboardBg,
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
                    ),
                  ),
                ),
              ),
              // Live scaled keyboard preview rendered at the exact target coordinates.
              Positioned(
                left: left,
                top: fullTop,
                width: cardW,
                height: fullH,
                child: IgnorePointer(
                  child: Opacity(opacity: 0.88, child: preview),
                ),
              ),
              // Resize frame wraps ONLY the visible keyboard surface (candidate bar to footer).
              Positioned(
                left: left,
                top: visibleTop,
                width: cardW,
                height: visibleH,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Drag anywhere on the visible keyboard surface to lift/lower its vertical position.
                    Positioned.fill(
                      child: GestureDetector(
                        key: const Key('resize_body_move_area'),
                        behavior: HitTestBehavior.opaque,
                        onPanUpdate: (details) {
                          controller.updateActiveGeometry(
                            (cur) {
                              final nextOffset = (cur.bottomOffsetDp - details.delta.dy)
                                  .clamp(0.0, maxBottomOffset)
                                  .toDouble();
                              return cur.copyWith(
                                bottomOffsetDp: nextOffset,
                                isLandscape: isLandscape,
                              );
                            },
                            persistImmediately: false,
                          );
                        },
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: p.keyboardBg.withValues(alpha: 0.22),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: p.accent, width: 2.5),
                          ),
                        ),
                      ),
                    ),
                    // Top edge handle inside visible keyboard top: drag up/down to resize height freely.
                    Positioned(
                      left: 36,
                      right: 36,
                      top: 0,
                      height: 36,
                      child: _ResizeHandle(
                        key: const Key('resize_top_handle'),
                        tooltip: '上下拖动调整键盘高度',
                        cursor: SystemMouseCursors.resizeUpDown,
                        accent: p.accent,
                        accentText: p.accentText,
                        horizontal: true,
                        label: '调高',
                        icon: Icons.unfold_more_rounded,
                        onDelta: (delta) {
                          controller.updateActiveGeometry(
                            (cur) {
                              final nextH = (cur.heightDp - delta.dy)
                                  .clamp(OrientationGeometry.minHeightDp, maxTotalH)
                                  .toDouble();
                              return cur.copyWith(
                                heightDp: nextH,
                                isLandscape: isLandscape,
                              );
                            },
                            persistImmediately: false,
                          );
                        },
                      ),
                    ),
                    // Left edge handle inside visible keyboard bounds.
                    Positioned(
                      left: 0,
                      top: 38,
                      bottom: 38,
                      width: 34,
                      child: _ResizeHandle(
                        key: const Key('resize_left_handle'),
                        tooltip: '左右拖动调整宽度',
                        cursor: SystemMouseCursors.resizeLeftRight,
                        accent: p.accent,
                        accentText: p.accentText,
                        horizontal: false,
                        onDelta: (delta) {
                          final fracDelta = -delta.dx / math.max(stageW, 1.0);
                          controller.updateActiveGeometry(
                            (cur) {
                              final nextW = (cur.widthFraction + fracDelta)
                                  .clamp(OrientationGeometry.minWidthFraction, 1.0)
                                  .toDouble();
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
                    // Right edge handle inside visible keyboard bounds.
                    Positioned(
                      right: 0,
                      top: 38,
                      bottom: 38,
                      width: 34,
                      child: _ResizeHandle(
                        key: const Key('resize_right_handle'),
                        tooltip: '左右拖动调整宽度',
                        cursor: SystemMouseCursors.resizeLeftRight,
                        accent: p.accent,
                        accentText: p.accentText,
                        horizontal: false,
                        onDelta: (delta) {
                          final fracDelta = delta.dx / math.max(stageW, 1.0);
                          controller.updateActiveGeometry(
                            (cur) {
                              final nextW = (cur.widthFraction + fracDelta)
                                  .clamp(OrientationGeometry.minWidthFraction, 1.0)
                                  .toDouble();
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
                    // Reachable lower handle inside the keyboard area (clear of system nav gestures).
                    if (visibleH >= 150)
                      Positioned(
                        left: 42,
                        right: 42,
                        bottom: math.min(bottomHandleInset, math.max(4.0, visibleH - 130.0)),
                        height: 34,
                        child: _ResizeHandle(
                          key: const Key('resize_bottom_handle'),
                          tooltip: '上下拖动调整键盘底部高度',
                          cursor: SystemMouseCursors.grab,
                          accent: p.accent,
                          accentText: p.accentText,
                          horizontal: true,
                          label: '上下移动',
                          icon: Icons.open_with_rounded,
                          onDelta: (delta) {
                            controller.updateActiveGeometry(
                              (cur) {
                                final nextOffset = (cur.bottomOffsetDp - delta.dy)
                                    .clamp(0.0, maxBottomOffset)
                                    .toDouble();
                                return cur.copyWith(
                                  bottomOffsetDp: nextOffset,
                                  isLandscape: isLandscape,
                                );
                              },
                              persistImmediately: false,
                            );
                          },
                        ),
                      ),
                    // Central compact control card.
                    Positioned.fill(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          34,
                          36,
                          34,
                          visibleH >= 150 ? math.min(bottomHandleInset + 36, visibleH * 0.42) : 8,
                        ),
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: _DockedControlsCard(
                              controller: controller,
                              visibleHeight: visibleH,
                              bottomOffset: bottomOffset,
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
      },
    );
  }
}

class _DockedControlsCard extends StatelessWidget {
  final KeyboardController controller;
  final double visibleHeight;
  final double bottomOffset;

  const _DockedControlsCard({
    required this.controller,
    required this.visibleHeight,
    required this.bottomOffset,
  });

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final g = controller.activeGeometry;
    final orientLabel = controller.isLandscape ? '横屏' : '竖屏';

    return Container(
      constraints: const BoxConstraints(maxWidth: 360),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: p.keyBg.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.keyShadow.withValues(alpha: 0.45)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.16),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$orientLabel · 高 ${visibleHeight.round()} · 宽 ${(g.widthFraction * 100).round()}% · 底 ${bottomOffset.round()}',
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
              OutlinedButton(
                key: const Key('resize_cancel_btn'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  foregroundColor: p.keyText,
                  side: BorderSide(color: p.keyShadow),
                ),
                onPressed: controller.cancelResizeMode,
                child: const Text('取消'),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  foregroundColor: p.keyText,
                  side: BorderSide(color: p.keyShadow),
                ),
                onPressed: controller.resetActiveGeometry,
                icon: const Icon(Icons.restart_alt_rounded, size: 15),
                label: const Text('恢复默认'),
              ),
              const SizedBox(width: 6),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  backgroundColor: p.accent,
                  foregroundColor: p.accentText,
                ),
                onPressed: controller.exitResizeMode,
                icon: const Icon(Icons.check_rounded, size: 15),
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
  final double topInset;
  final double bottomInset;
  final Widget preview;

  const _FloatingResizeStage({
    required this.controller,
    required this.stageW,
    required this.stageH,
    required this.topInset,
    required this.bottomInset,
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
      topInset: topInset,
      bottomInset: bottomInset,
    );
    final availW = math.max(1.0, stageW - OrientationGeometry.floatingEdgeMarginDp * 2);
    final availH = math.max(
      1.0,
      stageH - topInset - bottomInset - OrientationGeometry.floatingEdgeMarginDp * 2,
    );
    // Floating cards render edge-to-edge without an idle top preedit strip.
    final visibleRect = rect;

    return SizedBox(
      width: stageW,
      height: stageH,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: controller.exitResizeMode,
              child: ColoredBox(color: Colors.black.withValues(alpha: 0.14)),
            ),
          ),
          Positioned.fromRect(
            rect: rect,
            child: IgnorePointer(
              child: Opacity(opacity: 0.84, child: preview),
            ),
          ),
          Positioned.fromRect(
            rect: visibleRect,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                // Drag anywhere on the floating body to move it freely across the screen.
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanUpdate: (details) {
                      final next = g.clampDraggedFloating(
                        current: rect,
                        dx: details.delta.dx,
                        dy: details.delta.dy,
                        containerWidth: stageW,
                        containerHeight: stageH,
                        topInset: topInset,
                        bottomInset: bottomInset,
                      );
                      controller.updateActiveGeometry(
                        (cur) => cur.copyWith(
                          floatingXFraction: next.xFraction,
                          floatingYFraction: next.yFraction,
                          isLandscape: isLandscape,
                        ),
                        persistImmediately: false,
                      );
                    },
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: p.keyboardBg.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: p.accent, width: 2.5),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 34,
                  right: 34,
                  top: 0,
                  height: 34,
                  child: _ResizeHandle(
                    key: const Key('floating_resize_top_handle'),
                    tooltip: '拖动调节悬浮高度',
                    cursor: SystemMouseCursors.resizeUpDown,
                    accent: p.accent,
                    accentText: p.accentText,
                    horizontal: true,
                    label: '调高',
                    icon: Icons.unfold_more_rounded,
                    onDelta: (delta) {
                      controller.updateActiveGeometry(
                        (cur) => cur.copyWith(
                          floatingHeightDp: (cur.floatingHeightDp - delta.dy)
                              .clamp(OrientationGeometry.floatingMinHeightDp, availH)
                              .toDouble(),
                          isLandscape: isLandscape,
                        ),
                        persistImmediately: false,
                      );
                    },
                  ),
                ),
                Positioned(
                  left: 0,
                  top: 34,
                  bottom: 34,
                  width: 32,
                  child: _ResizeHandle(
                    key: const Key('floating_resize_left_handle'),
                    tooltip: '拖动调节悬浮宽度',
                    cursor: SystemMouseCursors.resizeLeftRight,
                    accent: p.accent,
                    accentText: p.accentText,
                    horizontal: false,
                    onDelta: (delta) {
                      final baseW = g.resolvedFloatingWidthDp(stageW, isLandscape: isLandscape);
                      controller.updateActiveGeometry(
                        (cur) => cur.copyWith(
                          floatingWidthDp: (baseW - delta.dx)
                              .clamp(OrientationGeometry.floatingMinWidthDp, availW)
                              .toDouble(),
                          isLandscape: isLandscape,
                        ),
                        persistImmediately: false,
                      );
                    },
                  ),
                ),
                Positioned(
                  right: 0,
                  top: 34,
                  bottom: 34,
                  width: 32,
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
                          floatingWidthDp: (baseW + delta.dx)
                              .clamp(OrientationGeometry.floatingMinWidthDp, availW)
                              .toDouble(),
                          isLandscape: isLandscape,
                        ),
                        persistImmediately: false,
                      );
                    },
                  ),
                ),
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(32, 34, 32, 12),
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
                                '悬浮尺寸 · 宽 ${rect.width.round()} · 高 ${visibleRect.height.round()}',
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
                                    key: const Key('floating_resize_cancel_btn'),
                                    style: OutlinedButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      foregroundColor: p.keyText,
                                      side: BorderSide(color: p.keyShadow),
                                    ),
                                    onPressed: controller.cancelResizeMode,
                                    child: const Text('取消'),
                                  ),
                                  const SizedBox(width: 6),
                                  OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      foregroundColor: p.keyText,
                                      side: BorderSide(color: p.keyShadow),
                                    ),
                                    onPressed: controller.redockFloating,
                                    child: const Text('恢复停靠'),
                                  ),
                                  const SizedBox(width: 6),
                                  OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      foregroundColor: p.keyText,
                                      side: BorderSide(color: p.keyShadow),
                                    ),
                                    onPressed: controller.resetActiveGeometry,
                                    child: const Text('默认'),
                                  ),
                                  const SizedBox(width: 6),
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
  final String? label;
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
    this.label,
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
              padding: horizontal
                  ? const EdgeInsets.symmetric(horizontal: 12, vertical: 3)
                  : const EdgeInsets.symmetric(horizontal: 3, vertical: 10),
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 5,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
              child: horizontal
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          icon ?? Icons.drag_handle_rounded,
                          size: 15,
                          color: accentText,
                        ),
                        if (label != null) ...[
                          const SizedBox(width: 4),
                          Text(
                            label!,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: accentText,
                            ),
                          ),
                        ],
                      ],
                    )
                  : Icon(
                      icon ?? Icons.drag_indicator_rounded,
                      size: 15,
                      color: accentText,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
