import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../models/layout.dart';

/// Bottom navigation-bar shortcut strip for gesture-nav fullscreen phones.
///
/// The center track intentionally stays completely blank (no fake pill over the
/// system gesture indicator) while capturing horizontal drags to scrub cursor.
class NavShortcutBar extends StatefulWidget {
  static const height = 40.0;
  final Widget left;
  final Widget right;
  final ValueChanged<int> onMove;
  final ThemePalette palette;

  const NavShortcutBar({
    super.key,
    required this.palette,
    required this.left,
    required this.right,
    required this.onMove,
  });

  @override
  State<NavShortcutBar> createState() => _NavShortcutBarState();
}

class _NavShortcutBarState extends State<NavShortcutBar> {
  double _origin = 0;
  int _steps = 0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, bounds) {
        final width = math.min(56.0, bounds.maxWidth / 2);
        return IconTheme(
          data: IconThemeData(color: widget.palette.hintText, size: 20),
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
                    final next = ((e.globalPosition.dx - _origin) / 12).truncate();
                    if (next != _steps) widget.onMove(next - _steps);
                    _steps = next;
                  },
                  child: const SizedBox.expand(),
                ),
              ),
              SizedBox(width: width, child: widget.right),
            ],
          ),
        );
      });
}
