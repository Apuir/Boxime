import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../models/layout.dart';

/// Bottom navigation-bar shortcut strip for gesture-nav fullscreen phones.
///
/// The center track stays completely blank while capturing horizontal drags to
/// scrub cursor at the user's configured sensitivity.
class NavShortcutBar extends StatefulWidget {
  static const height = 40.0;
  final Widget left;
  final Widget right;
  final ValueChanged<int> onMove;
  final ThemePalette palette;
  final double cursorStepDp;
  final double sideMarginDp;
  final double bottomGapDp;

  const NavShortcutBar({
    super.key,
    required this.palette,
    required this.left,
    required this.right,
    required this.onMove,
    this.cursorStepDp = 12.0,
    this.sideMarginDp = 0.0,
    this.bottomGapDp = 0.0,
  });

  @override
  State<NavShortcutBar> createState() => _NavShortcutBarState();
}

class _NavShortcutBarState extends State<NavShortcutBar> {
  double _origin = 0;
  int _steps = 0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, bounds) {
        final sidePad = widget.sideMarginDp.clamp(0.0, bounds.maxWidth * 0.25);
        final innerWidth = math.max(0.0, bounds.maxWidth - sidePad * 2);
        final width = math.min(56.0, innerWidth / 2);
        final step = widget.cursorStepDp.clamp(6.0, 24.0);
        return Padding(
          padding: EdgeInsets.fromLTRB(sidePad, 0, sidePad, widget.bottomGapDp.clamp(0.0, 48.0)),
          child: IconTheme(
            data: IconThemeData(color: widget.palette.hintText.withValues(alpha: 0.85), size: 19),
            child: Row(
              children: [
                SizedBox(width: width, child: widget.left),
                Expanded(
                  child: GestureDetector(
                    key: const Key('nav_cursor_track'),
                    behavior: HitTestBehavior.opaque,
                    dragStartBehavior: DragStartBehavior.down,
                    onHorizontalDragStart: (e) {
                      _origin = e.globalPosition.dx;
                      _steps = 0;
                    },
                    onHorizontalDragUpdate: (e) {
                      final next = ((e.globalPosition.dx - _origin) / step).truncate();
                      if (next != _steps) widget.onMove(next - _steps);
                      _steps = next;
                    },
                    child: const SizedBox.expand(),
                  ),
                ),
                SizedBox(width: width, child: widget.right),
              ],
            ),
          ),
        );
      });
}
