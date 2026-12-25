import 'package:flutter/material.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_constraints/rover_constraints.dart';
import 'package:rover_render/rover_render.dart';

/// Draws constraint glyphs and dimensional constraint labels (not plotted).
void paintConstraints(Canvas canvas, ViewTransform view, CommandSession session) {
  if (!session.settings.showConstraints) return;
  final glyphs = constraintGlyphs(session.drawing, session.space);
  if (glyphs.isEmpty) return;
  const geomColor = Color(0xFFB18CFF);
  const dimColor = Color(0xFF6FD3FF);
  final line = Paint()
    ..color = dimColor
    ..strokeWidth = 1;
  final placed = <Offset, int>{};
  for (final g in glyphs) {
    final at = view.worldToScreen(g.anchor);
    if (g.constraint.type.isDimensional) {
      for (final p in g.points) {
        canvas.drawLine(view.worldToScreen(p), at, line..color = dimColor.withValues(alpha: 0.5));
      }
      _label(canvas, g.label, at, dimColor, filled: true);
      continue;
    }
    // Stack glyphs that share an anchor.
    final key = Offset((at.dx / 4).roundToDouble(), (at.dy / 4).roundToDouble());
    final n = placed[key] = (placed[key] ?? -1) + 1;
    _label(canvas, g.label, at.translate(8 + n * 16.0, -18), geomColor);
  }
}

void _label(Canvas canvas, String text, Offset at, Color color, {bool filled = false}) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: TextStyle(color: filled ? Colors.black : color, fontSize: 11, fontWeight: FontWeight.w600)),
    textDirection: TextDirection.ltr,
  )..layout();
  final r = Rect.fromLTWH(at.dx - 2, at.dy - 1, tp.width + 4, tp.height + 2);
  canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(3)),
      Paint()..color = filled ? color : const Color(0xCC1E1F24));
  if (!filled) {
    canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(3)),
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke);
  }
  tp.paint(canvas, at.translate(0, 0));
}
