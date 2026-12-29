import 'package:flutter/material.dart';

import '../models/layout.dart';

/// Gboard-inspired elevated capsule popup: clean floating pill with soft ambient
/// shadow, compact square-ish cells, and an inset rounded accent pill on the
/// active choice (no disconnected pointer triangle).
class BubblePainter extends CustomPainter {
  final KeyBubbleGeometry geometry;
  final List<KeyBubbleItem> items;
  final int selected;
  final ThemePalette palette;

  const BubblePainter(this.geometry, this.items, this.selected, this.palette);

  @override
  void paint(Canvas canvas, Size size) {
    if (items.isEmpty) return;
    final body = geometry.body;
    final pad = geometry.padding;
    final outerRadius = Radius.circular((body.height * 0.34).clamp(12.0, 18.0));
    final rrect = RRect.fromRectAndRadius(body, outerRadius);

    // Soft layered elevation shadow (ambient + key drop) like Material 3 / Gboard.
    canvas.drawRRect(
      rrect.shift(const Offset(0, 4)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.16)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
    );
    canvas.drawRRect(
      rrect.shift(const Offset(0, 1.5)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.08)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );

    // Elevated capsule surface + hairline edge for clean separation from keys below.
    canvas.drawRRect(rrect, Paint()..color = palette.keyBg);
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = palette.keyShadow.withValues(alpha: 0.38)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    final innerWidth = (body.width - pad * 2).clamp(1.0, body.width);
    final innerHeight = (body.height - pad * 2).clamp(1.0, body.height);
    final cellWidth = innerWidth / items.length;
    final cellRadius = Radius.circular((innerHeight * 0.28).clamp(8.0, 13.0));

    for (var i = 0; i < items.length; i++) {
      final cell = Rect.fromLTWH(
        body.left + pad + i * cellWidth,
        body.top + pad,
        cellWidth,
        innerHeight,
      );
      final isSelected = i == selected;
      if (isSelected) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(cell, cellRadius),
          Paint()..color = palette.accent,
        );
      }
      final label = items[i].label;
      final fontSize = label.length > 1 ? 16.0 : 20.0;
      final text = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: isSelected ? palette.accentText : palette.keyText,
            fontSize: fontSize,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
        maxLines: 1,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: cellWidth);
      text.paint(canvas, cell.center - text.size.center(Offset.zero));
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(BubblePainter old) =>
      geometry != old.geometry ||
      selected != old.selected ||
      palette != old.palette ||
      items != old.items;
}
