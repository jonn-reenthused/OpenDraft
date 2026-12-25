import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

import 'dimensions.dart';
import 'entities.dart';
import 'entity.dart';
import 'hatch.dart';

/// Stretches [e]: points for which [inside] is true move by [delta]; whole
/// objects move if their reference point is inside. Returns `null` when
/// nothing changes.
Entity? stretchEntity(Entity e, bool Function(Vec2) inside, Vec2 delta) {
  Vec3 mv(Vec3 p) => inside(p.xy) ? (p.xy + delta).toVec3(p.z) : p;
  final move = Matrix3.translation(delta);
  switch (e) {
    case LineEntity(:final start, :final end):
      if (!inside(start.xy) && !inside(end.xy)) return null;
      return LineEntity(mv(start), mv(end), e.common);
    case LwPolylineEntity():
      if (!e.vertices.any((v) => inside(v.point))) return null;
      return e.copyWith(vertices: [for (final v in e.vertices) inside(v.point) ? v.copyWith(point: v.point + delta) : v]);
    case ArcEntity(:final arc):
      final s = inside(arc.start), t = inside(arc.end);
      if (s && t || inside(arc.center) && (s || t)) return e.transform(move);
      if (!s && !t) return null;
      // Keep the swept angle while the moved endpoint follows the delta.
      final p0 = s ? arc.start + delta : arc.start, p1 = t ? arc.end + delta : arc.end;
      final seg = PolySegment(p0, p1, math.tan(arc.sweep / 4)).toCurve();
      return seg is Arc2 ? ArcEntity.fromArc(seg, e.common, e.center.z) : null;
    case SplineEntity():
      if (!e.controlPoints.any((p) => inside(p.xy)) && !e.fitPoints.any((p) => inside(p.xy))) return null;
      return SplineEntity(
          degree: e.degree, flags: e.flags, knots: e.knots, weights: e.weights,
          controlPoints: [for (final p in e.controlPoints) mv(p)],
          fitPoints: [for (final p in e.fitPoints) mv(p)], common: e.common);
    case SolidEntity():
      if (!e.corners.any((p) => inside(p.xy))) return null;
      return SolidEntity([for (final p in e.corners) mv(p)], e.common);
    case DimensionEntity():
      final pts = [e.p13, e.p14, e.p15, e.p16, e.defPoint, e.textMid];
      if (!pts.any((p) => p != null && inside(p.xy))) return null;
      Vec3? m(Vec3? p) => p == null ? null : mv(p);
      return e.copyWith(p13: m(e.p13), p14: m(e.p14), p15: m(e.p15), p16: m(e.p16), defPoint: mv(e.defPoint), textMid: mv(e.textMid));
    case HatchEntity():
      if (!e.loops.any((l) => l.vertices.any((v) => inside(v.point)))) return null;
      return e.copyWith(loops: [
        for (final l in e.loops)
          Polyline2([for (final v in l.vertices) inside(v.point) ? PolyVertex(v.point + delta, v.bulge) : v], closed: l.closed)
      ]);
    default:
      final ref = e.gripPoints.isEmpty ? null : e.gripPoints.first;
      if (ref == null || !inside(ref)) return null;
      return e.transform(move);
  }
}
