import 'package:flutter/material.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'entity_paths.dart';
import 'gizmo.dart';
import 'tool_gizmo.dart';
import 'view3d.dart';
import 'view_transform.dart';

/// Paints extra screen-space overlay content.
typedef OverlayCallback = void Function(Canvas canvas, ViewTransform view, CommandSession session);

const _snapColor = Color(0xFFFFD000);
const _previewColor = Color(0xFFB8C7D9);
const _gripColor = Color(0xFF2F7DF6);

/// Paints screen-space overlays: grid, UCS icon, previews, selection window,
/// grips, osnap markers, and the crosshair.
class OverlayPainter extends CustomPainter {
  final CommandSession session;
  final ViewTransform view;
  final Offset? mouse;

  /// Drawing on a paper layout (no grid, dark crosshair).
  final bool paper;

  /// Additional overlays provided by the host (e.g. constraint glyphs).
  final List<OverlayCallback> extra;

  /// The move/rotate gadget drawn on the current selection.
  final TransformGizmo? gizmo;

  /// A command-installed virtual-tool gadget (e.g. the drill press),
  /// painted over the model while its prompt runs.
  final ToolGizmo? tool;

  OverlayPainter(
      {required this.session,
      required this.view,
      required this.mouse,
      this.paper = false,
      this.extra = const [],
      this.gizmo,
      this.tool,
      super.repaint});

  @override
  void paint(Canvas canvas, Size size) {
    final s = session.settings;
    if (s.grid && !paper) _paintGrid(canvas, size, s.gridSpacing);
    _paintUcs(canvas, size);
    for (final f in extra) {
      f(canvas, view, session);
    }
    _paintBlockEditor(canvas, size);
    _paintGrips(canvas);
    gizmo
      ?..update(session, view)
      ..paint(canvas, view, session, mouse);
    tool?.paint(canvas, view, mouse);
    _paintPreview(canvas);
    _paintWindow(canvas);
    _paintSnap(canvas);
    _paintCrosshair(canvas, size);
  }

  void _paintGrid(Canvas canvas, Size size, double spacing) {
    if (spacing <= 0) return;
    var step = spacing;
    while (step * view.scale < 10) {
      step *= 5;
    }
    final box = view.visibleWorld;
    final minor = Paint()
      ..color = const Color(0x16FFFFFF)
      ..strokeWidth = 1;
    final major = Paint()
      ..color = const Color(0x2CFFFFFF)
      ..strokeWidth = 1;
    final x0 = (box.minX / step).floor(), x1 = (box.maxX / step).ceil();
    final y0 = (box.minY / step).floor(), y1 = (box.maxY / step).ceil();
    if ((x1 - x0) + (y1 - y0) > 1200) return;
    if (view is ProjectedViewTransform) {
      // Ground-plane grid in perspective/axonometric views.
      for (var i = x0; i <= x1; i++) {
        canvas.drawLine(view.worldToScreen(Vec2(i * step, y0 * step)), view.worldToScreen(Vec2(i * step, y1 * step)), i % 5 == 0 ? major : minor);
      }
      for (var j = y0; j <= y1; j++) {
        canvas.drawLine(view.worldToScreen(Vec2(x0 * step, j * step)), view.worldToScreen(Vec2(x1 * step, j * step)), j % 5 == 0 ? major : minor);
      }
      return;
    }
    for (var i = x0; i <= x1; i++) {
      final x = view.worldToScreen(Vec2(i * step, 0)).dx;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), i % 5 == 0 ? major : minor);
    }
    for (var j = y0; j <= y1; j++) {
      final y = view.worldToScreen(Vec2(0, j * step)).dy;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), j % 5 == 0 ? major : minor);
    }
  }

  void _paintUcs(Canvas canvas, Size size) {
    final o = Offset(28, size.height - 28);
    final v = view;
    final ucs = session.ucs;
    // Screen direction of a UCS axis.
    Offset dir(Vec3 a) {
      if (v is ProjectedViewTransform) {
        final (r, u) = v.camera.screenAxes;
        return Offset(a.dot(r), -a.dot(u));
      }
      final d = v.worldToScreen3(ucs.origin + a) - v.worldToScreen3(ucs.origin);
      return d.distance < 1e-9 ? Offset.zero : d / d.distance;
    }

    for (final (axis, color, label) in [
      (ucs.xAxis, const Color(0xFFE05050), 'X'),
      (ucs.yAxis, const Color(0xFF50C050), 'Y'),
      if (v is ProjectedViewTransform) (ucs.zAxis, const Color(0xFF5080F0), 'Z'),
    ]) {
      final d = dir(axis);
      if (d.distance < 1e-6) {
        _text(canvas, label, o.translate(-4, -6), color);
        continue;
      }
      final end = o + d / d.distance * 36;
      canvas.drawLine(o, end, Paint()
        ..color = color
        ..strokeWidth = 2);
      _text(canvas, label, end.translate(2, -7), color);
    }
    // A 'W' on the axis plane marker means the world UCS, like AutoCAD's icon.
    if (ucs.isWorld) _text(canvas, 'W', o.translate(-5, 12), const Color(0xFF9AA5B1));
    if (!ucs.isWorld) _text(canvas, 'UCS', o.translate(-12, 12), const Color(0xFF9AA5B1));
  }

  void _paintGrips(Canvas canvas) {
    final fill = Paint()..color = _gripColor;
    final border = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke;
    final dyn = Paint()..color = const Color(0xFF19D3E8);
    for (final h in session.selection) {
      final e = session.drawing[h];
      if (e is InsertEntity) {
        for (final g in dynamicGrips(session.drawing, e)) {
          final c = view.worldToScreen(g.world);
          final path = switch (g.param) {
            LinearParam() || RotationParam() => Path()
              ..moveTo(c.dx + 7, c.dy)
              ..lineTo(c.dx, c.dy - 5)
              ..lineTo(c.dx, c.dy + 5)
              ..close(),
            FlipParam() => Path()
              ..moveTo(c.dx - 7, c.dy)
              ..lineTo(c.dx, c.dy - 6)
              ..lineTo(c.dx + 7, c.dy)
              ..lineTo(c.dx, c.dy + 6)
              ..close(),
            _ => Path()
              ..moveTo(c.dx - 6, c.dy - 3)
              ..lineTo(c.dx + 6, c.dy - 3)
              ..lineTo(c.dx, c.dy + 5)
              ..close(),
          };
          canvas.drawPath(path, dyn);
          canvas.drawPath(path, border);
        }
      }
      if (e == null) continue;
      for (final g in e.gripPoints3) {
        final r = Rect.fromCenter(center: view.worldToScreen3(g), width: 8, height: 8);
        canvas.drawRect(r, fill);
        canvas.drawRect(r, border);
      }
    }
  }

  /// Parameters and action frames of the block being edited.
  void _paintBlockEditor(Canvas canvas, Size size) {
    final b = session.editingBlock;
    if (b == null) return;
    final def = session.drawing.dynamicDef(b);
    final origin = view.worldToScreen(b.basePoint.xy);
    final axis = Paint()
      ..color = const Color(0xFFFF9F43)
      ..strokeWidth = 1.5;
    canvas.drawLine(origin.translate(-10, 0), origin.translate(10, 0), axis);
    canvas.drawLine(origin.translate(0, -10), origin.translate(0, 10), axis);
    _tooltip(canvas, 'Block editor: ${b.name}', const Offset(10, 10));
    if (def == null) return;
    const color = Color(0xFF19D3E8);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    Offset sc(Vec2 p) => view.worldToScreen(p);
    for (final p in def.params) {
      switch (p) {
        case LinearParam():
          canvas.drawLine(sc(p.p1), sc(p.p2), line);
          canvas.drawCircle(sc(p.p1), 3, line);
          canvas.drawCircle(sc(p.p2), 3, line);
          _text(canvas, p.name, sc(p.p1.midpoint(p.p2)).translate(4, -16), color);
        case RotationParam():
          canvas.drawCircle(sc(p.base), p.radius * view.scale, line);
          canvas.drawLine(sc(p.base), sc(p.base + Vec2.polar(p.radius, p.angle)), line);
          _text(canvas, p.name, sc(p.base).translate(4, 4), color);
        case FlipParam():
          canvas.drawPath(dashPath(Path()..moveTo(sc(p.p1).dx, sc(p.p1).dy)..lineTo(sc(p.p2).dx, sc(p.p2).dy), const [6, -3], 1), line);
          _text(canvas, p.name, sc(p.p2).translate(4, -6), color);
        case VisibilityParam(:final at):
          _text(canvas, '${p.name}: ${def.editingState ?? p.states.first}', sc(at), color);
        case LookupParam(:final at):
          _text(canvas, '${p.name} (${p.rows.length} rows)', sc(at), color);
      }
    }
    for (final a in def.actions) {
      final f = a.frame;
      if (f == null) continue;
      final r = Rect.fromPoints(sc(f.min), sc(f.max));
      canvas.drawPath(dashPath(Path()..addRect(r), const [4, -4], 1), line..color = const Color(0xFFFF9F43));
      line.color = color;
    }
  }

  void _paintPreview(Canvas canvas) {
    final curves = session.preview;
    if (curves.isNotEmpty) {
      canvas.save();
      final o = view.worldToScreen(Vec2.zero);
      canvas.translate(o.dx, o.dy);
      canvas.scale(view.scale, -view.scale);
      final path = Path();
      for (final c in curves) {
        addCurveToPath(path, c, Vec2.zero);
      }
      canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = _previewColor
            ..strokeWidth = 1 / view.scale);
      canvas.restore();
    }
    // World-space preview polylines (3D ghosts — e.g. a dragged solid).
    final polylines = session.preview3;
    if (polylines.isNotEmpty) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..color = _previewColor
        ..strokeWidth = 1;
      for (final pl in polylines) {
        if (pl.length < 2) continue;
        final path = Path()..moveTo(view.worldToScreen3(pl.first).dx, view.worldToScreen3(pl.first).dy);
        for (var i = 1; i < pl.length; i++) {
          final s = view.worldToScreen3(pl[i]);
          path.lineTo(s.dx, s.dy);
        }
        canvas.drawPath(path, paint);
      }
    }
  }

  void _paintWindow(Canvas canvas) {
    final w = session.pendingWindow;
    if (w == null) return;
    final (from, crossing) = w;
    final rect = Rect.fromPoints(view.worldToScreen(from), view.worldToScreen3(session.cursor!));
    final color = crossing ? const Color(0xFF3CB371) : const Color(0xFF2F7DF6);
    canvas.drawRect(rect, Paint()..color = color.withValues(alpha: 0.18));
    final border = Paint()
      ..style = PaintingStyle.stroke
      ..color = color
      ..strokeWidth = 1;
    if (crossing) {
      canvas.drawPath(dashPath(Path()..addRect(rect), const [6, -4], 1), border);
    } else {
      canvas.drawRect(rect, border);
    }
  }

  void _paintSnap(Canvas canvas) {
    final snap = session.snap;
    if (snap == null || session.prompt == null) return;
    final p = view.worldToScreen3(snap.point);
    final paint = Paint()
      ..color = _snapColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    const r = 6.0;
    switch (snap.mode) {
      case OsnapMode.endpoint:
        canvas.drawRect(Rect.fromCenter(center: p, width: 2 * r, height: 2 * r), paint);
      case OsnapMode.midpoint:
        canvas.drawPath(
            Path()
              ..moveTo(p.dx, p.dy - r)
              ..lineTo(p.dx + r, p.dy + r * 0.8)
              ..lineTo(p.dx - r, p.dy + r * 0.8)
              ..close(),
            paint);
      case OsnapMode.center:
        canvas.drawCircle(p, r, paint);
      case OsnapMode.quadrant:
        canvas.drawPath(
            Path()
              ..moveTo(p.dx, p.dy - r)
              ..lineTo(p.dx + r, p.dy)
              ..lineTo(p.dx, p.dy + r)
              ..lineTo(p.dx - r, p.dy)
              ..close(),
            paint);
      case OsnapMode.intersection:
        canvas.drawLine(p.translate(-r, -r), p.translate(r, r), paint);
        canvas.drawLine(p.translate(-r, r), p.translate(r, -r), paint);
      case OsnapMode.perpendicular:
        canvas.drawLine(p.translate(-r, r), p.translate(r, r), paint);
        canvas.drawLine(p.translate(0, r), p.translate(0, -r), paint);
      case OsnapMode.tangent:
        canvas.drawCircle(p, r * 0.8, paint);
        canvas.drawLine(p.translate(-r, -r), p.translate(r, -r), paint);
      case OsnapMode.node:
        canvas.drawCircle(p, r, paint);
        canvas.drawLine(p.translate(-r * 0.7, -r * 0.7), p.translate(r * 0.7, r * 0.7), paint);
        canvas.drawLine(p.translate(-r * 0.7, r * 0.7), p.translate(r * 0.7, -r * 0.7), paint);
      case OsnapMode.insertion:
        canvas.drawRect(Rect.fromCenter(center: p, width: r * 1.4, height: r * 1.4), paint);
      case OsnapMode.nearest:
        canvas.drawPath(
            Path()
              ..moveTo(p.dx - r, p.dy - r)
              ..lineTo(p.dx + r, p.dy + r)
              ..lineTo(p.dx - r, p.dy + r)
              ..lineTo(p.dx + r, p.dy - r)
              ..close(),
            paint);
      case null:
        if (snap.aid == 'POLAR' && session.prompt?.base != null) {
          final b = view.worldToScreen3(session.prompt!.base!);
          final dir = (p - b);
          if (dir.distance > 0) {
            final far = b + dir / dir.distance * 4000;
            canvas.drawPath(
                dashPath(Path()..moveTo(b.dx, b.dy)..lineTo(far.dx, far.dy), const [4, -4], 1),
                Paint()
                  ..style = PaintingStyle.stroke
                  ..color = const Color(0xFF7FD17F));
          }
        }
    }
    final label = snap.label;
    if (label != null) _tooltip(canvas, label, p.translate(14, 14));
  }

  void _paintCrosshair(Canvas canvas, Size size) {
    final m = mouse;
    if (m == null) return;
    final paint = Paint()
      ..color = paper ? const Color(0xCC000000) : const Color(0xCCFFFFFF)
      ..strokeWidth = 1;
    final selecting = session.prompt == null ||
        session.prompt!.kind == PromptKind.selection ||
        session.prompt!.kind == PromptKind.entity;
    final pick = session.settings.pickboxPixels;
    if (session.prompt == null || session.prompt!.kind != PromptKind.selection && session.prompt!.kind != PromptKind.entity) {
      const arm = 4000.0;
      canvas.drawLine(Offset(m.dx - arm, m.dy), Offset(m.dx - pick, m.dy), paint);
      canvas.drawLine(Offset(m.dx + pick, m.dy), Offset(m.dx + arm, m.dy), paint);
      canvas.drawLine(Offset(m.dx, m.dy - arm), Offset(m.dx, m.dy - pick), paint);
      canvas.drawLine(Offset(m.dx, m.dy + pick), Offset(m.dx, m.dy + arm), paint);
    }
    if (selecting) {
      canvas.drawRect(
          Rect.fromCenter(center: m, width: pick * 2, height: pick * 2), paint..style = PaintingStyle.stroke);
    }
  }

  void _text(Canvas canvas, String text, Offset at, Color color) {
    final tp = TextPainter(
        text: TextSpan(text: text, style: TextStyle(color: color, fontSize: 11)),
        textDirection: TextDirection.ltr)
      ..layout();
    tp.paint(canvas, at);
  }

  void _tooltip(Canvas canvas, String text, Offset at) {
    final tp = TextPainter(
        text: TextSpan(text: text, style: const TextStyle(color: Colors.black, fontSize: 11)),
        textDirection: TextDirection.ltr)
      ..layout();
    final r = Rect.fromLTWH(at.dx, at.dy, tp.width + 8, tp.height + 4);
    canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(3)), Paint()..color = const Color(0xFFFFF4C2));
    tp.paint(canvas, at.translate(4, 2));
  }

  @override
  bool shouldRepaint(covariant OverlayPainter old) => true;
}
