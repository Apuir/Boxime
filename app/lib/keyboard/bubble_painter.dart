import 'package:flutter/material.dart';

import '../models/layout.dart';

/// Gboard-inspired elevated capsule popup: clean floating pill with soft ambient
/// shadow, compact cells, and an optional inset accent highlight for multi-choice
/// long-press bubbles (disabled on single-key tap magnification previews).
class BubblePainter extends CustomPainter {
  final KeyBubbleGeometry geometry;
  final List<KeyBubbleItem> items;
  final int selected;
  final ThemePalette palette;
  final bool highlightSelected;

  const BubblePainter(
    this.geometry,
    this.items,
    this.selected,
    this.palette, {
    this.highlightSelected = true,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (items.isEmpty) return;
    // Clamp vertically inside the FlutterView bounds so floating-mode top-row
    // bubbles are never clipped off the top edge of the card.
    final rawBody = geometry.body;
    final clampedTop = rawBody.top < 2.0 ? 2.0 : rawBody.top;
    final body = Rect.fromLTWH(rawBody.left, clampedTop, rawBody.width, rawBody.height);
    final pad = geometry.padding;
    final outerRadius = Radius.circular((body.height * 0.32).clamp(11.0, 16.0));
    final rrect = RRect.fromRectAndRadius(body, outerRadius);

    // Soft layered elevation shadow (ambient + key drop).
    canvas.drawRRect(
      rrect.shift(const Offset(0, 4)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.18)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
    );
    canvas.drawRRect(
      rrect.shift(const Offset(0, 1.5)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.08)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );

    // Elevated capsule surface + subtle hairline edge.
    canvas.drawRRect(rrect, Paint()..color = palette.keyBg);
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = palette.keyShadow.withValues(alpha: 0.42)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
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
      final isSelected = highlightSelected && i == selected;
      if (isSelected) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(cell, cellRadius),
          Paint()..color = palette.accent,
        );
      }
      final label = items[i].label;
      final fontSize = highlightSelected
          ? (label.length > 1 ? 16.0 : 20.0)
          : (label.length > 1 ? 17.0 : 23.0);
      final text = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: isSelected ? palette.accentText : palette.keyText,
            fontSize: fontSize,
            fontWeight: isSelected || !highlightSelected ? FontWeight.w600 : FontWeight.w500,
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
      highlightSelected != old.highlightSelected ||
      items != old.items;
}
