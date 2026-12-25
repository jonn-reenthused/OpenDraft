import 'dart:math' as math;

import 'curves.dart';
import 'intersect.dart';
import 'offset.dart';
import 'tolerance.dart';
import 'vec.dart';

/// Circle through three points, or `null` when they are collinear.
Circle2? circleFrom3Points(Vec2 a, Vec2 b, Vec2 c) {
  final d = 2 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y));
  if (d.abs() < 1e-14 * math.max(1.0, a.distanceSquaredTo(c))) return null;
  final a2 = a.lengthSquared, b2 = b.lengthSquared, c2 = c.lengthSquared;
  final ux = (a2 * (b.y - c.y) + b2 * (c.y - a.y) + c2 * (a.y - b.y)) / d;
  final uy = (a2 * (c.x - b.x) + b2 * (a.x - c.x) + c2 * (b.x - a.x)) / d;
  final center = Vec2(ux, uy);
  return Circle2(center, center.distanceTo(a));
}

/// Circle with [a] and [b] as diameter endpoints.
Circle2 circleFrom2Points(Vec2 a, Vec2 b) => Circle2(a.midpoint(b), a.distanceTo(b) / 2);

/// Arc starting at [a], passing through [b], ending at [c].
Arc2? arcFrom3Points(Vec2 a, Vec2 b, Vec2 c) {
  final circ = circleFrom3Points(a, b, c);
  if (circ == null) return null;
  final o = circ.center;
  final sa = normalizeAngle((a - o).angle), sb = (b - o).angle, sc = normalizeAngle((c - o).angle);
  // Arc direction: CCW if b lies on the CCW path from a to c.
  return angleInSweep(sb, sa, sc)
      ? Arc2(o, circ.radius, sa, sc)
      : Arc2(o, circ.radius, sc, sa);
}

/// Arc from start point, center and a point defining the end angle (CCW).
Arc2 arcFromStartCenterEnd(Vec2 start, Vec2 center, Vec2 end) => Arc2(
    center, center.distanceTo(start), normalizeAngle((start - center).angle),
    normalizeAngle((end - center).angle));

/// Tangent points on [c] for lines through the external point [p].
List<Vec2> tangentPoints(Circle2 c, Vec2 p) {
  final d = p.distanceTo(c.center);
  if (d < c.radius - kEpsilon) return const [];
  if ((d - c.radius).abs() <= kEpsilon) return [p];
  final base = (p - c.center).angle;
  final alpha = math.acos(c.radius / d);
  return [
    c.center + Vec2.polar(c.radius, base + alpha),
    c.center + Vec2.polar(c.radius, base - alpha),
  ];
}

/// Perpendicular foot from [p] onto [curve] (infinite line / full circle).
List<Vec2> perpendicularPoints(Curve2 curve, Vec2 p) {
  switch (curve) {
    case Line2():
      return [curve.perpendicularFoot(p)];
    case Circle2(:final center, :final radius) || Arc2(:final center, :final radius):
      final dir = (p - center).normalized;
      if (dir == Vec2.zero) return const [];
      return [center + dir * radius, center - dir * radius];
    default:
      return [curve.closestPoint(p)];
  }
}

/// Circle of [radius] tangent to two lines or circles, closest to the pick
/// points [pick1] / [pick2] (the TTR option of CIRCLE).
Circle2? circleTangentTangentRadius(
    Curve2 c1, Vec2 pick1, Curve2 c2, Vec2 pick2, double radius) {
  List<Curve2> offsets(Curve2 c) => switch (c) {
        Line2() => [
            offsetCurve(c, radius, c.a + c.direction.perp)!,
            offsetCurve(c, radius, c.a - c.direction.perp)!,
          ],
        Circle2(:final center, radius: final r) || Arc2(:final center, radius: final r) => [
            Circle2(center, r + radius),
            if (r - radius > kEpsilon) Circle2(center, r - radius),
            if (radius - r > kEpsilon) Circle2(center, radius - r),
          ],
        _ => const [],
      };
  Circle2? best;
  var bestScore = double.infinity;
  for (final o1 in offsets(c1)) {
    for (final o2 in offsets(c2)) {
      for (final center in intersectCurves(o1, o2, extendA: true, extendB: true)) {
        final score = center.distanceTo(pick1) + center.distanceTo(pick2);
        if (score < bestScore) {
          bestScore = score;
          best = Circle2(center, radius);
        }
      }
    }
  }
  return best;
}

/// Result of filleting two lines.
class LineFillet {
  final Line2 line1;
  final Line2 line2;

  /// `null` for a zero radius (sharp corner).
  final Arc2? arc;
  const LineFillet(this.line1, this.line2, this.arc);
}

/// Fillets two lines with [radius], keeping the portions near [pick1] / [pick2].
LineFillet? filletLines(Line2 l1, Vec2 pick1, Line2 l2, Vec2 pick2, double radius) {
  final xs = intersectCurves(l1, l2, extendA: true, extendB: true);
  if (xs.isEmpty) return null;
  final x = xs.first;
  // Kept far endpoint of each line, on the pick side of the corner.
  Vec2 farEnd(Line2 l, Vec2 pick) {
    final side = (l.perpendicularFoot(pick) - x);
    final da = (l.a - x).dot(side), db = (l.b - x).dot(side);
    return da >= db ? l.a : l.b;
  }

  final f1 = farEnd(l1, pick1), f2 = farEnd(l2, pick2);
  if (radius <= kEpsilon) return LineFillet(Line2(f1, x), Line2(f2, x), null);
  final u1 = (f1 - x).normalized, u2 = (f2 - x).normalized;
  final angle = math.acos(u1.dot(u2).clamp(-1.0, 1.0));
  if (angle < 1e-9 || (math.pi - angle) < 1e-9) return null;
  final half = angle / 2;
  final t = radius / math.tan(half);
  final t1 = x + u1 * t, t2 = x + u2 * t;
  final center = x + (u1 + u2).normalized * (radius / math.sin(half));
  final a1 = normalizeAngle((t1 - center).angle), a2 = normalizeAngle((t2 - center).angle);
  final arc = ccwSweep(a1, a2) <= math.pi ? Arc2(center, radius, a1, a2) : Arc2(center, radius, a2, a1);
  return LineFillet(Line2(f1, t1), Line2(f2, t2), arc);
}

/// Converts an arc into polyline bulge form from its start to end.
double bulgeForArc(Arc2 arc) => math.tan(arc.sweep / 4);
