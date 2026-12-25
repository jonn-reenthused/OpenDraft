import 'dart:math' as math;

import 'curves.dart';
import 'intersect.dart';
import 'tolerance.dart';
import 'vec.dart';

/// Offsets [curve] by [distance] toward the side containing [sidePoint].
///
/// Returns `null` when the offset degenerates (e.g. a circle shrinking past
/// its center).
Curve2? offsetCurve(Curve2 curve, double distance, Vec2 sidePoint) {
  final d = distance.abs();
  switch (curve) {
    case Line2():
      final sign = curve.side(sidePoint) >= 0 ? 1.0 : -1.0;
      final n = curve.direction.normalized.perp * (d * sign);
      return Line2(curve.a + n, curve.b + n);
    case Circle2():
      final r = sidePoint.distanceTo(curve.center) < curve.radius ? curve.radius - d : curve.radius + d;
      return r > kEpsilon ? Circle2(curve.center, r) : null;
    case Arc2():
      final r = sidePoint.distanceTo(curve.center) < curve.radius ? curve.radius - d : curve.radius + d;
      return r > kEpsilon ? Arc2(curve.center, r, curve.startAngle, curve.endAngle) : null;
    case Ellipse2() || Spline2():
      final pl = Polyline2.fromPoints(curve.tessellate(d * 1e-3 + 1e-6), closed: curve.isClosed);
      return offsetCurve(pl, d, sidePoint);
    case Polyline2():
      final left = offsetPolyline(curve, d), right = offsetPolyline(curve, -d);
      if (left == null) return right;
      if (right == null) return left;
      return left.distanceTo(sidePoint) <= right.distanceTo(sidePoint) ? left : right;
  }
}

/// Offsets a polyline by signed [distance] (positive is left of direction).
Polyline2? offsetPolyline(Polyline2 pl, double distance) {
  final segs = pl.segments.where((s) => s.length > kEpsilon).toList();
  if (segs.isEmpty) return null;
  // Offset each segment independently.
  final off = <PolySegment>[];
  for (final s in segs) {
    if (!s.isArc) {
      final n = (s.end - s.start).normalized.perp * distance;
      off.add(PolySegment(s.start + n, s.end + n, 0));
    } else {
      final c = s.center;
      // For a CCW arc the left side is toward the center.
      final r = s.radius + (s.bulge > 0 ? -distance : distance);
      if (r <= kEpsilon) continue;
      final p0 = c + (s.start - c).normalized * r;
      final p1 = c + (s.end - c).normalized * r;
      off.add(PolySegment(p0, p1, s.bulge));
    }
  }
  if (off.isEmpty) return null;
  final n = off.length;
  final starts = [for (final s in off) s.start];
  final ends = [for (final s in off) s.end];
  final joins = pl.closed ? n : n - 1;
  for (var i = 0; i < joins; i++) {
    final j = (i + 1) % n;
    final a = off[i], b = off[j];
    if (ends[i].equals(starts[j], 1e-9)) continue;
    final pts = intersectCurves(a.toCurve(), b.toCurve(), extendA: true, extendB: true);
    if (pts.isEmpty) {
      // Parallel or tangent: join at the midpoint of the gap.
      final m = ends[i].midpoint(starts[j]);
      ends[i] = m;
      starts[j] = m;
    } else {
      final ref = ends[i].midpoint(starts[j]);
      pts.sort((p, q) => p.distanceTo(ref).compareTo(q.distanceTo(ref)));
      ends[i] = pts.first;
      starts[j] = pts.first;
    }
  }
  final verts = <PolyVertex>[];
  for (var i = 0; i < n; i++) {
    final s = off[i];
    var bulge = 0.0;
    if (s.isArc) {
      final c = s.center;
      final a0 = (starts[i] - c).angle, a1 = (ends[i] - c).angle;
      final sweep = s.bulge > 0 ? ccwSweep(a0, a1) : -ccwSweep(a1, a0);
      bulge = math.tan(sweep / 4);
    }
    verts.add(PolyVertex(starts[i], bulge));
  }
  if (!pl.closed) verts.add(PolyVertex(ends[n - 1]));
  return Polyline2(verts, closed: pl.closed);
}
