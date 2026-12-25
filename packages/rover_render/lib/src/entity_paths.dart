import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

/// Builds a [Path] for a curve in world units relative to [o].
///
/// Paths use the world's Y-up convention; the renderer flips Y with the
/// canvas transform so arc angles keep their CCW meaning.
void addCurveToPath(Path path, Curve2 c, Vec2 o) {
  Offset off(Vec2 p) => Offset(p.x - o.x, p.y - o.y);
  switch (c) {
    case Line2():
      path
        ..moveTo(c.a.x - o.x, c.a.y - o.y)
        ..lineTo(c.b.x - o.x, c.b.y - o.y);
    case Circle2():
      path.addOval(Rect.fromCircle(center: off(c.center), radius: c.radius));
    case Arc2():
      path.addArc(Rect.fromCircle(center: off(c.center), radius: c.radius), c.startAngle, c.sweep);
    case Polyline2():
      final first = c.vertices.first.point;
      path.moveTo(first.x - o.x, first.y - o.y);
      for (final s in c.segments) {
        if (!s.isArc) {
          path.lineTo(s.end.x - o.x, s.end.y - o.y);
        } else {
          final center = s.center;
          final start = (s.start - center).angle;
          path.arcTo(Rect.fromCircle(center: off(center), radius: s.radius), start, s.sweep, false);
        }
      }
      if (c.closed) path.close();
    case Ellipse2():
      final m = c.majorAxis, n = c.minorAxis;
      final unit = Path();
      if (c.isFull) {
        unit.addOval(const Rect.fromLTRB(-1, -1, 1, 1));
      } else {
        unit.addArc(const Rect.fromLTRB(-1, -1, 1, 1), c.startParam, c.sweep);
      }
      final mat = Float64List.fromList([
        m.x, m.y, 0, 0, //
        n.x, n.y, 0, 0, //
        0, 0, 1, 0, //
        c.center.x - o.x, c.center.y - o.y, 0, 1,
      ]);
      path.addPath(unit.transform(mat), Offset.zero);
    case Spline2():
      final diag = math.max(1e-9, c.bbox.width + c.bbox.height);
      final pts = c.tessellate(diag * 1e-4);
      path.moveTo(pts.first.x - o.x, pts.first.y - o.y);
      for (final p in pts.skip(1)) {
        path.lineTo(p.x - o.x, p.y - o.y);
      }
  }
}

/// Applies a dash pattern (world units) to [source].
Path dashPath(Path source, List<double> pattern, double scale) {
  final dashes = [for (final d in pattern) d.abs() * scale];
  final total = dashes.fold(0.0, (a, b) => a + b);
  if (total <= 0) return source;
  final out = Path();
  for (final metric in source.computeMetrics()) {
    var dist = 0.0;
    var i = 0;
    // Cap the number of dashes to keep huge entities cheap.
    if (metric.length / total > 20000) {
      out.addPath(metric.extractPath(0, metric.length), Offset.zero);
      continue;
    }
    while (dist < metric.length) {
      final len = dashes[i % dashes.length];
      final isDash = pattern[i % pattern.length] >= 0;
      if (isDash) {
        final end = math.min(metric.length, dist + math.max(len, total * 1e-3));
        out.addPath(metric.extractPath(dist, end), Offset.zero);
      }
      dist += len;
      i++;
    }
  }
  return out;
}

/// A drawable piece of an entity with a resolved color.
sealed class RenderPiece {
  final int rgb;
  const RenderPiece(this.rgb);
}

/// Stroked (or filled) geometry in world units relative to the origin.
class PathPiece extends RenderPiece {
  final Path path;
  final int lineweight;
  final bool dashed;
  final bool filled;
  const PathPiece(this.path, super.rgb, this.lineweight, {this.dashed = false, this.filled = false});
}

/// A hatch: boundary (even-odd) plus pattern lines clipped to it.
class HatchPiece extends RenderPiece {
  final Path boundary;

  /// `null` for a solid fill.
  final Path? lines;

  /// Pattern too dense to draw: fill translucently instead.
  final bool dense;
  const HatchPiece(this.boundary, this.lines, super.rgb, {this.dense = false});
}

/// Text laid out in world units.
class TextPiece extends RenderPiece {
  final TextLayout layout;
  final String fontFamily;
  const TextPiece(this.layout, super.rgb, this.fontFamily);
}

/// Builds the drawable pieces of [e], expanding block references.
List<RenderPiece> buildPieces(Drawing d, Entity e, Vec2 origin,
    {Entity? parent, String? parentLayer, int depth = 0}) {
  if (depth > 8) return const [];
  if (e is InsertEntity) {
    final layer = e.layer == '0' && parentLayer != null ? parentLayer : e.layer;
    return [
      for (final s in d.renderParts(e))
        if (!s.common.invisible && (s.layer == '0' || d.isLayerVisible(s.layer)))
          ...buildPieces(d, s, origin, parent: e, parentLayer: layer, depth: depth + 1)
    ];
  }
  if (e is DimensionEntity) {
    final layer = e.layer == '0' && parentLayer != null ? parentLayer : e.layer;
    return [
      for (final s in d.dimensionParts(e))
        if (s is! PointEntity) ...buildPieces(d, s, origin, parent: e, parentLayer: layer, depth: depth + 1)
    ];
  }
  final color = d.effectiveColor(e, parent: parent, parentLayer: parentLayer);
  if (e is HatchEntity) {
    final boundary = Path()..fillType = PathFillType.evenOdd;
    for (final l in e.loops) {
      addCurveToPath(boundary, l, origin);
    }
    if (e.solid) return [HatchPiece(boundary, null, color.resolvedRgb)];
    final segs = e.patternSegments();
    if (segs == null) return [HatchPiece(boundary, null, color.resolvedRgb, dense: true)];
    final lines = Path();
    for (final s in segs) {
      lines
        ..moveTo(s.a.x - origin.x, s.a.y - origin.y)
        ..lineTo(s.b.x - origin.x, s.b.y - origin.y);
    }
    return [HatchPiece(boundary, lines, color.resolvedRgb)];
  }
  if (e is SolidEntity) {
    final path = Path()..addPolygon([for (final p in e.polygon) Offset(p.x - origin.x, p.y - origin.y)], true);
    return [PathPiece(path, color.resolvedRgb, Lineweight.byDefault, filled: true)];
  }
  final TextLayout? text = switch (e) {
    TextLikeEntity() => e.layout,
    MTextEntity() => e.layout,
    _ => null,
  };
  if (text != null) {
    if (text.lines.isEmpty || text.height <= 0) return const [];
    return [TextPiece(text, color.resolvedRgb, d.textStyle(text.style).fontFamily)];
  }
  final curves = e.curves;
  if (curves.isEmpty) return const [];
  final path = Path();
  for (final c in curves) {
    addCurveToPath(path, c, origin);
  }
  final ltName = e.common.linetype.toUpperCase() == 'BYBLOCK' && parent != null
      ? d.effectiveLinetype(parent)
      : d.effectiveLinetype(e);
  final lt = d.linetype(ltName);
  final scale = d.header.ltscale * e.common.linetypeScale;
  var lw = d.effectiveLineweight(e);
  if (lw == Lineweight.byBlock && parent != null) lw = d.effectiveLineweight(parent);
  if (lt != null && lt.pattern.length >= 2 && lt.patternLength > 0) {
    return [PathPiece(dashPath(path, lt.pattern, scale), color.resolvedRgb, lw, dashed: true)];
  }
  return [PathPiece(path, color.resolvedRgb, lw)];
}
