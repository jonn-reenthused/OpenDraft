import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart';

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'entity_paths.dart';
import 'rasters.dart';
import 'view_transform.dart';

/// Renders drawing content. Implementations may use Canvas (M1) or a GPU
/// backend later.
abstract interface class ViewportRenderer {
  /// Paints the entities of [space] (default model space). With
  /// [invertWhite], white is drawn black (for paper backgrounds).
  void paintDrawing(Canvas canvas, ViewTransform view,
      {Set<Handle> highlighted, bool showLineweights, Handle? space, bool invertWhite});
  void dispose();
}

class _Cached {
  final Entity entity;
  final List<RenderPiece> pieces;
  _Cached(this.entity, this.pieces);
}

const fontFallback = ['Helvetica', 'Arial', 'Liberation Sans', 'DejaVu Sans', 'Roboto'];

/// Paints laid-out CAD text with [TextPainter], scaled so each line's width
/// matches [TextMetrics] (keeping screen, selection, and plot consistent).
class TextPainterCache {
  final Map<String, TextPainter> _cache = {};

  TextPainter painter(String text, String family, [Color color = const Color(0xFFFFFFFF)]) {
    final key = '$family\u0000${color.toARGB32()}\u0000$text';
    final hit = _cache.remove(key);
    if (hit != null) return _cache[key] = hit;
    final tp = TextPainter(
      text: TextSpan(
          text: text,
          style: TextStyle(fontFamily: family, fontFamilyFallback: fontFallback, fontSize: 100, color: color)),
      textDirection: TextDirection.ltr,
    )..layout();
    _cache[key] = tp;
    if (_cache.length > 3000) {
      final old = _cache.keys.first;
      _cache.remove(old)?.dispose();
    }
    return tp;
  }

  /// Paints [layout] onto a canvas whose current transform maps world units
  /// (Y up) relative to [origin].
  void paint(Canvas canvas, TextLayout layout, Vec2 origin, Color color, String family) {
    final em = TextMetrics.fontSize(layout.height);
    for (final line in layout.lines) {
      if (line.text.trim().isEmpty) continue;
      final tp = painter(line.text, family, color);
      if (tp.width <= 0) continue;
      final k = em / 100;
      final sx = line.width / tp.width;
      canvas.save();
      canvas.translate(layout.anchor.x - origin.x, layout.anchor.y - origin.y);
      canvas.rotate(layout.rotation);
      canvas.translate(line.origin.x, line.origin.y);
      if (layout.oblique != 0) {
        canvas.transform(Float64List.fromList([1, 0, 0, 0, math.tan(layout.oblique), 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]));
      }
      canvas.scale(sx, -k);
      final baseline = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
      tp.paint(canvas, Offset(0, -baseline));
      canvas.restore();
    }
  }

  void clear() {
    for (final tp in _cache.values) {
      tp.dispose();
    }
    _cache.clear();
  }
}

/// Canvas renderer with per-entity cached paths, culled with the R-tree.
class CanvasRenderer implements ViewportRenderer {
  final Drawing drawing;
  final Map<Handle, _Cached> _cache = {};
  late final StreamSubscription<DrawingChange> _sub;

  /// Paths are stored relative to this origin to limit float32 precision loss.
  Vec2 _origin;

  CanvasRenderer(this.drawing) : _origin = drawing.extents.isEmpty ? Vec2.zero : drawing.extents.center {
    _sub = drawing.changes.listen((c) {
      if (c.tablesChanged || c.headerChanged || c.blockContentChanged) {
        _cache.clear();
      } else {
        for (final h in [...c.modified, ...c.erased]) {
          _cache.remove(h);
        }
      }
    });
  }

  int get cachedCount => _cache.length;

  /// Decoded images and PDF pages (set by the host).
  RasterSource? rasters;

  /// Opacity of xref content (AutoCAD XDWGFADECTL).
  double xrefOpacity = 0.7;

  Path _polygon(List<Vec2> pts) => Path()..addPolygon([for (final p in pts) Offset(p.x - _origin.x, p.y - _origin.y)], true);

  /// Maps image pixel space (y down) onto the canvas (world relative to the
  /// origin): x' = a*x + c*y + tx, y' = b*x + d*y + ty.
  void _transform(Canvas canvas, double a, double b, double c, double d, double tx, double ty) =>
      canvas.transform(Float64List.fromList([a, b, 0, 0, c, d, 0, 0, 0, 0, 1, 0, tx, ty, 0, 1]));

  static ColorFilter? _adjust(int brightness, int contrast) {
    if (brightness == 50 && contrast == 50) return null;
    final c = contrast / 50.0;
    final bOff = (brightness - 50) / 50.0 * 255;
    final t = (1 - c) * 128 + bOff;
    return ColorFilter.matrix([c, 0, 0, 0, t, 0, c, 0, 0, t, 0, 0, c, 0, t, 0, 0, 0, 1, 0]);
  }

  static const _invert = ColorFilter.matrix([-1, 0, 0, 0, 255, 0, -1, 0, 0, 255, 0, 0, -1, 0, 255, 0, 0, 0, 1, 0]);

  void _frame(Canvas canvas, List<Vec2> corners, Color color, double px) {
    final p = _polygon(corners);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..color = color
      ..strokeWidth = px;
    canvas.drawPath(p, paint);
    canvas.drawLine(Offset(corners[0].x - _origin.x, corners[0].y - _origin.y), Offset(corners[2].x - _origin.x, corners[2].y - _origin.y), paint);
    canvas.drawLine(Offset(corners[1].x - _origin.x, corners[1].y - _origin.y), Offset(corners[3].x - _origin.x, corners[3].y - _origin.y), paint);
  }

  void _paintImage(Canvas canvas, ImageEntity e, bool hl, double px) {
    final img = rasters?.image(e.definition);
    final clip = e.worldClip;
    canvas.save();
    if (clip != null) canvas.clipPath(_polygon(clip));
    if (img == null) {
      _frame(canvas, e.corners, const Color(0xFF8A8F98), px);
    } else {
      final h = e.heightPx;
      _transform(canvas, e.u.x * e.widthPx / img.width, e.u.y * e.widthPx / img.width, -e.v.x * h / img.height, -e.v.y * h / img.height,
          e.insertion.x + e.v.x * h - _origin.x, e.insertion.y + e.v.y * h - _origin.y);
      final paint = Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(0, 0, 0, 1 - e.fade / 100)
        ..colorFilter = _adjust(e.brightness, e.contrast);
      canvas.drawImage(img, Offset.zero, paint);
    }
    canvas.restore();
    if (hl) _frame(canvas, e.corners, const Color(0xFF4FA3FF), px * 2);
  }

  void _paintUnderlay(Canvas canvas, PdfUnderlayEntity e, ViewTransform view, bool hl, bool paperBackground, double px) {
    final size = drawing.underlaySize?.call(e.definition);
    if (size == null || !e.isOn) return;
    final corners = e.cornersFor(size);
    final screenW = (corners[1] - corners[0]).length * view.scale;
    final img = rasters?.pdfPage(e.definition, screenW.round());
    final clip = e.worldClip();
    canvas.save();
    if (clip != null) canvas.clipPath(_polygon(clip));
    if (img == null) {
      _frame(canvas, corners, const Color(0xFF8A8F98), px);
    } else {
      final m = e.matrix;
      final ux = m.transformVector(Vec2(size.x / img.width, 0)), vy = m.transformVector(Vec2(0, -size.y / img.height));
      final o = m.transform(Vec2(0, size.y));
      _transform(canvas, ux.x, ux.y, vy.x, vy.y, o.x - _origin.x, o.y - _origin.y);
      final adjust = e.flags & 8 != 0 && !paperBackground;
      final paint = Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(0, 0, 0, (1 - e.fade / 100) * (adjust ? 0.9 : 1))
        ..colorFilter = adjust ? _invert : null;
      if (adjust) paint.blendMode = BlendMode.screen;
      canvas.drawImage(img, Offset.zero, paint);
    }
    canvas.restore();
    if (hl) _frame(canvas, clip ?? corners, const Color(0xFF4FA3FF), px * 2);
  }

  final TextPainterCache text = TextPainterCache();

  List<RenderPiece> _pieces(Entity e) {
    final c = _cache[e.handle];
    if (c != null && identical(c.entity, e)) return c.pieces;
    final pieces = buildPieces(drawing, e, _origin);
    _cache[e.handle] = _Cached(e, pieces);
    return pieces;
  }

  static double lineweightPixels(int lw) => lw <= 0 ? 1 : math.max(1, lw / 25.0);

  @override
  void paintDrawing(Canvas canvas, ViewTransform view,
      {Set<Handle> highlighted = const {}, bool showLineweights = false, Handle? space, bool invertWhite = false}) {
    // Rebase the origin if the view is far away from it (precision).
    final far = (view.center - _origin).length * view.scale > 1e7;
    if (far) {
      _origin = view.center;
      _cache.clear();
    }
    final visible = drawing.query(view.visibleWorld.inflate(view.pixelSize * 4), space: space);
    final o = view.worldToScreen(_origin);
    canvas.save();
    canvas.translate(o.dx, o.dy);
    canvas.scale(view.scale, -view.scale);
    final px = 1 / view.scale;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final points = <Offset>[];
    // In the block editor, objects hidden in the current visibility state
    // are drawn faded.
    var faded = const <String>{};
    final editing = space == null ? null : drawing.blocks.where((b) => b.recordHandle == space && !b.isLayout).firstOrNull;
    if (editing != null) {
      final def = drawing.dynamicDef(editing);
      final vis = def?.visibility;
      if (vis != null) faded = vis.hidden[def!.editingState ?? vis.states.first] ?? const {};
    }
    for (final e in visible) {
      if (!drawing.isVisible(e) || (e is ViewportEntity && e.isSheet)) continue;
      if (e is PointEntity) {
        points.add(view.worldToScreen(e.location.xy));
        continue;
      }
      final hl = highlighted.contains(e.handle);
      if (e is ImageEntity) {
        _paintImage(canvas, e, hl, px);
        continue;
      }
      if (e is PdfUnderlayEntity) {
        _paintUnderlay(canvas, e, view, hl, invertWhite, px);
        continue;
      }
      var clipped = false;
      var alpha = 1.0;
      if (e is InsertEntity) {
        final clip = drawing.worldClip(e);
        if (clip != null) {
          canvas.save();
          canvas.clipPath(_polygon(clip));
          clipped = true;
        }
        if (drawing.block(e.blockName)?.isXref ?? false) alpha = xrefOpacity;
      }
      for (final piece in _pieces(e)) {
        final rgb = invertWhite && piece.rgb == 0xFFFFFF ? 0 : piece.rgb;
        var color = hl ? const Color(0xFF4FA3FF) : Color(0xFF000000 | rgb);
        if (faded.contains(e.handle.hex)) color = color.withValues(alpha: 0.25);
        if (alpha < 1 && !hl) color = color.withValues(alpha: alpha);
        switch (piece) {
          case PathPiece():
            paint
              ..color = color
              ..style = piece.filled ? PaintingStyle.fill : PaintingStyle.stroke
              ..strokeWidth = (showLineweights ? lineweightPixels(piece.lineweight) : 1) * px * (hl ? 2 : 1);
            canvas.drawPath(piece.path, paint);
          case HatchPiece():
            if (piece.lines == null) {
              paint
                ..style = PaintingStyle.fill
                ..color = piece.dense ? color.withValues(alpha: 0.3) : color;
              canvas.drawPath(piece.boundary, paint);
            } else {
              canvas.save();
              canvas.clipPath(piece.boundary);
              paint
                ..style = PaintingStyle.stroke
                ..color = color
                ..strokeWidth = px * (hl ? 2 : 1);
              canvas.drawPath(piece.lines!, paint);
              canvas.restore();
            }
          case TextPiece():
            // Skip text smaller than about a pixel; draw its box as a hint.
            if (piece.layout.height * view.scale < 1.2) {
              continue;
            }
            text.paint(canvas, piece.layout, _origin, color, piece.fontFamily);
        }
      }
      if (clipped) canvas.restore();
    }
    canvas.restore();
    if (points.isNotEmpty) {
      final pp = Paint()
        ..color = invertWhite ? const Color(0xFF000000) : const Color(0xFFFFFFFF)
        ..strokeWidth = 1;
      for (final p in points) {
        canvas.drawLine(p.translate(-3, 0), p.translate(3, 0), pp);
        canvas.drawLine(p.translate(0, -3), p.translate(0, 3), pp);
      }
    }
  }

  @override
  void dispose() {
    _sub.cancel();
    _cache.clear();
    text.clear();
  }
}
