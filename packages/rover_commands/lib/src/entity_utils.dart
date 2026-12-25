import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

/// Builds an entity of the matching type for [c].
Entity entityFromCurve(Curve2 c, EntityCommon common) => switch (c) {
      Line2() => LineEntity(c.a.toVec3(), c.b.toVec3(), common),
      Arc2() => ArcEntity.fromArc(c, common),
      Circle2() => CircleEntity(c.center.toVec3(), c.radius, common),
      Polyline2() => LwPolylineEntity.fromPolyline(c, common: common),
      Ellipse2() => EllipseEntity.fromEllipse(c, common),
      Spline2() => SplineEntity(
          degree: c.degree,
          knots: c.knots,
          controlPoints: [for (final p in c.controlPoints) p.toVec3()],
          weights: c.weights,
          common: common),
    };

/// A copy of [common] suitable for a newly added entity.
EntityCommon freshCommon(EntityCommon common) => common.copyWith(handle: Handle.none, owner: Handle.none);

/// The primary editable curve of [e] (null for points, blocks, unknown).
Curve2? primaryCurve(Entity e) {
  final cs = e.curves;
  return cs.length == 1 ? cs.first : null;
}

const _eps = 1e-9;

/// Quick-mode trim: removes the part of [c] around [pick] bounded by the
/// nearest intersections with [cutters].
///
/// Returns the remaining pieces (empty to delete the curve), or `null` if the
/// curve cannot be trimmed (e.g. a circle with fewer than two intersections).
List<Curve2>? trimCurve(Curve2 c, Vec2 pick, List<Curve2> cutters) {
  final ts = <double>[];
  for (final cut in cutters) {
    for (final p in intersectCurves(c, cut)) {
      final t = c.paramOf(p);
      if (!ts.any((x) => (x - t).abs() < 1e-9)) ts.add(t);
    }
  }
  ts.sort();
  final tp = c.paramOf(pick);
  if (!c.isClosed) {
    final lower = ts.where((t) => t < tp - _eps && t > _eps).toList();
    final upper = ts.where((t) => t > tp + _eps && t < 1 - _eps).toList();
    if (lower.isEmpty && upper.isEmpty) return const [];
    return [
      if (lower.isNotEmpty) c.subCurve(0, lower.last),
      if (upper.isNotEmpty) c.subCurve(upper.first, 1),
    ];
  }
  if (ts.length < 2) return null;
  final lo = ts.lastWhere((t) => t < tp, orElse: () => ts.last);
  final hi = ts.firstWhere((t) => t > tp, orElse: () => ts.first);
  return [c.subCurve(hi, lo)];
}

/// Quick-mode extend: lengthens the end of [c] nearest [pick] to the closest
/// boundary. Returns `null` if no boundary is hit.
Curve2? extendCurve(Curve2 c, Vec2 pick, List<Curve2> boundaries) {
  switch (c) {
    case Line2():
      final atEnd = c.paramOf(pick) >= 0.5;
      double? best;
      for (final b in boundaries) {
        for (final p in intersectCurves(c, b, extendA: true)) {
          final t = c.projectParam(p);
          if (atEnd && t > 1 + _eps && (best == null || t < best)) best = t;
          if (!atEnd && t < -_eps && (best == null || t > best)) best = t;
        }
      }
      if (best == null) return null;
      return atEnd ? Line2(c.a, c.pointAt(best)) : Line2(c.pointAt(best), c.b);
    case Arc2():
      final atEnd = c.paramOf(pick) >= 0.5;
      double? bestDelta;
      for (final b in boundaries) {
        for (final p in intersectCurves(c, b, extendA: true)) {
          final ang = (p - c.center).angle;
          final delta = atEnd ? normalizeAngle(ang - c.endAngle) : normalizeAngle(c.startAngle - ang);
          if (delta > 1e-12 && delta + c.sweep < kTwoPi - 1e-9 && (bestDelta == null || delta < bestDelta)) {
            bestDelta = delta;
          }
        }
      }
      if (bestDelta == null) return null;
      return atEnd
          ? Arc2(c.center, c.radius, c.startAngle, normalizeAngle(c.endAngle + bestDelta))
          : Arc2(c.center, c.radius, normalizeAngle(c.startAngle - bestDelta), c.endAngle);
    case Polyline2() when !c.closed && c.segmentCount > 0:
      final atEnd = c.paramOf(pick) >= 0.5;
      final segIndex = atEnd ? c.segmentCount - 1 : 0;
      final seg = c.segment(segIndex);
      final verts = List.of(c.vertices);
      if (!seg.isArc) {
        final ext = extendCurve(Line2(seg.start, seg.end), atEnd ? seg.end : seg.start, boundaries) as Line2?;
        if (ext == null) return null;
        if (atEnd) {
          verts[verts.length - 1] = PolyVertex(ext.b, verts.last.bulge);
        } else {
          verts[0] = PolyVertex(ext.a, verts[0].bulge);
        }
      } else {
        final arc = seg.toCurve() as Arc2;
        final ccw = seg.bulge > 0;
        // Extending the polyline end extends the arc's end if CCW, else its start.
        final arcAtEnd = atEnd == ccw;
        final ext = extendCurve(arc, arcAtEnd ? arc.end : arc.start, boundaries) as Arc2?;
        if (ext == null) return null;
        final newPt = arcAtEnd ? ext.end : ext.start;
        final newBulge = (ccw ? 1 : -1) * bulgeForArc(ext).abs();
        if (atEnd) {
          verts[segIndex] = PolyVertex(verts[segIndex].point, newBulge);
          verts[verts.length - 1] = PolyVertex(newPt, verts.last.bulge);
        } else {
          verts[0] = PolyVertex(newPt, newBulge);
        }
      }
      return Polyline2(verts);
    default:
      return null;
  }
}

/// Curves of other visible entities near [box], used as cutting edges.
List<Curve2> boundaryCurves(Drawing d, BBox2 box, {Handle? exclude, Handle? space}) => [
      for (final e in d.query(box, space: space))
        if (e.handle != exclude && d.isVisible(e)) ...d.curvesOf(e)
    ];
