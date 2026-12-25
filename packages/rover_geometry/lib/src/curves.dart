import 'dart:math' as math;

import 'bbox.dart';
import 'matrix.dart';
import 'tolerance.dart';
import 'vec.dart';

/// A bounded 2D curve parameterized by a normalized parameter `t ∈ [0, 1]`.
///
/// For closed curves `t = 0` and `t = 1` coincide.
sealed class Curve2 {
  const Curve2();

  Vec2 pointAt(double t);
  Vec2 get start => pointAt(0);
  Vec2 get end => pointAt(1);
  bool get isClosed;
  BBox2 get bbox;
  double get length;
  Curve2 transform(Matrix3 m);

  /// Polyline approximation with maximum chord deviation [tol].
  List<Vec2> tessellate([double tol = 1e-3]);

  /// Portion of the curve between normalized params [t0] and [t1].
  ///
  /// For closed curves `t0 > t1` wraps around the seam.
  Curve2 subCurve(double t0, double t1);

  /// First derivative with respect to the normalized parameter.
  Vec2 derivativeAt(double t) {
    const h = 1e-6;
    final a = (t - h).clamp(0.0, 1.0), b = (t + h).clamp(0.0, 1.0);
    return (pointAt(b) - pointAt(a)) / (b - a);
  }

  Vec2 tangentAt(double t) => derivativeAt(t).normalized;

  /// Normalized parameter of the closest point on the curve to [p].
  double paramOf(Vec2 p) => _numericClosestParam(this, p);

  Vec2 closestPoint(Vec2 p) => pointAt(paramOf(p));

  double distanceTo(Vec2 p) => closestPoint(p).distanceTo(p);

  Curve2 reversed();
}

double _numericClosestParam(Curve2 c, Vec2 p, [int samples = 128]) {
  var bestT = 0.0, bestD = double.infinity;
  for (var i = 0; i <= samples; i++) {
    final t = i / samples;
    final d = c.pointAt(t).distanceSquaredTo(p);
    if (d < bestD) {
      bestD = d;
      bestT = t;
    }
  }
  // Golden-section refinement in the neighbouring interval.
  var lo = math.max(0.0, bestT - 1 / samples), hi = math.min(1.0, bestT + 1 / samples);
  const g = 0.6180339887498949;
  var x1 = hi - g * (hi - lo), x2 = lo + g * (hi - lo);
  var f1 = c.pointAt(x1).distanceSquaredTo(p), f2 = c.pointAt(x2).distanceSquaredTo(p);
  for (var i = 0; i < 80 && hi - lo > 1e-15; i++) {
    if (f1 < f2) {
      hi = x2;
      x2 = x1;
      f2 = f1;
      x1 = hi - g * (hi - lo);
      f1 = c.pointAt(x1).distanceSquaredTo(p);
    } else {
      lo = x1;
      x1 = x2;
      f1 = f2;
      x2 = lo + g * (hi - lo);
      f2 = c.pointAt(x2).distanceSquaredTo(p);
    }
  }
  return (lo + hi) / 2;
}

int _arcSegments(double radius, double sweep, double tol) {
  if (radius <= tol) return 1;
  final step = 2 * math.acos(math.max(-1.0, 1 - tol / radius));
  return math.max(2, math.min(4096, (sweep.abs() / step).ceil()));
}

/// Straight line segment from [a] to [b].
final class Line2 extends Curve2 {
  final Vec2 a;
  final Vec2 b;
  const Line2(this.a, this.b);

  Vec2 get direction => b - a;

  @override
  Vec2 pointAt(double t) => a.lerp(b, t);
  @override
  Vec2 get start => a;
  @override
  Vec2 get end => b;
  @override
  bool get isClosed => false;
  @override
  BBox2 get bbox => BBox2.fromCorners(a, b);
  @override
  double get length => a.distanceTo(b);
  @override
  Vec2 derivativeAt(double t) => b - a;
  @override
  Line2 transform(Matrix3 m) => Line2(m.transform(a), m.transform(b));
  @override
  List<Vec2> tessellate([double tol = 1e-3]) => [a, b];
  @override
  Line2 subCurve(double t0, double t1) => Line2(pointAt(t0), pointAt(t1));
  @override
  Line2 reversed() => Line2(b, a);

  /// Parameter of the projection of [p] onto the infinite line.
  double projectParam(Vec2 p) {
    final d = b - a;
    final l2 = d.lengthSquared;
    return l2 == 0 ? 0 : (p - a).dot(d) / l2;
  }

  @override
  double paramOf(Vec2 p) => projectParam(p).clamp(0.0, 1.0);

  /// Foot of the perpendicular from [p] onto the infinite line.
  Vec2 perpendicularFoot(Vec2 p) => pointAt(projectParam(p));

  /// Signed side of [p]: positive when left of the direction a→b.
  double side(Vec2 p) => (b - a).cross(p - a);

  @override
  String toString() => 'Line2($a, $b)';
}

/// Full circle.
final class Circle2 extends Curve2 {
  final Vec2 center;
  final double radius;
  const Circle2(this.center, this.radius);

  @override
  Vec2 pointAt(double t) => center + Vec2.polar(radius, kTwoPi * t);
  @override
  bool get isClosed => true;
  @override
  BBox2 get bbox => BBox2.around(center, radius);
  @override
  double get length => kTwoPi * radius;
  @override
  Vec2 derivativeAt(double t) {
    final a = kTwoPi * t;
    return Vec2(-math.sin(a), math.cos(a)) * (kTwoPi * radius);
  }

  @override
  Circle2 transform(Matrix3 m) => Circle2(m.transform(center), radius * m.uniformScale);
  @override
  List<Vec2> tessellate([double tol = 1e-3]) {
    final n = math.max(8, _arcSegments(radius, kTwoPi, tol));
    return [for (var i = 0; i <= n; i++) pointAt(i / n)];
  }

  @override
  double paramOf(Vec2 p) => normalizeAngle((p - center).angle) / kTwoPi;

  @override
  Curve2 subCurve(double t0, double t1) =>
      Arc2(center, radius, normalizeAngle(kTwoPi * t0), normalizeAngle(kTwoPi * t1));

  @override
  Curve2 reversed() => this;

  @override
  String toString() => 'Circle2($center, $radius)';
}

/// Circular arc, counter-clockwise from [startAngle] to [endAngle] (radians).
final class Arc2 extends Curve2 {
  final Vec2 center;
  final double radius;
  final double startAngle;
  final double endAngle;
  const Arc2(this.center, this.radius, this.startAngle, this.endAngle);

  double get sweep => ccwSweep(startAngle, endAngle);

  double angleAt(double t) => startAngle + sweep * t;

  @override
  Vec2 pointAt(double t) => center + Vec2.polar(radius, angleAt(t));
  @override
  bool get isClosed => false;
  @override
  double get length => radius * sweep;
  @override
  Vec2 derivativeAt(double t) {
    final a = angleAt(t);
    return Vec2(-math.sin(a), math.cos(a)) * (sweep * radius);
  }

  Vec2 get midpoint => pointAt(0.5);

  bool containsAngle(double a) => angleInSweep(a, startAngle, endAngle);

  @override
  BBox2 get bbox {
    var box = BBox2.fromCorners(start, end);
    for (var q = 0; q < 4; q++) {
      final a = q * math.pi / 2;
      if (containsAngle(a)) box = box.include(center + Vec2.polar(radius, a));
    }
    return box;
  }

  @override
  Arc2 transform(Matrix3 m) {
    final c = m.transform(center);
    final s = m.transform(start), e = m.transform(end);
    final r = radius * m.uniformScale;
    return m.isReflection
        ? Arc2(c, r, normalizeAngle((e - c).angle), normalizeAngle((s - c).angle))
        : Arc2(c, r, normalizeAngle((s - c).angle), normalizeAngle((e - c).angle));
  }

  @override
  List<Vec2> tessellate([double tol = 1e-3]) {
    final n = _arcSegments(radius, sweep, tol);
    return [for (var i = 0; i <= n; i++) pointAt(i / n)];
  }

  @override
  double paramOf(Vec2 p) {
    final a = (p - center).angle;
    if (containsAngle(a)) {
      final d = normalizeAngle(a - startAngle);
      return (d > sweep ? 0.0 : d / sweep).clamp(0.0, 1.0);
    }
    return p.distanceSquaredTo(start) <= p.distanceSquaredTo(end) ? 0 : 1;
  }

  @override
  Arc2 subCurve(double t0, double t1) =>
      Arc2(center, radius, normalizeAngle(angleAt(t0)), normalizeAngle(angleAt(t1)));

  /// Arc in the opposite direction is not representable as a CCW arc, so this
  /// returns the same arc; direction-sensitive callers use [Polyline2].
  @override
  Arc2 reversed() => this;

  /// Bulge factor for a polyline segment going from [start] to [end].
  double get bulge => math.tan(sweep / 4);

  @override
  String toString() => 'Arc2($center, $radius, $startAngle, $endAngle)';
}

/// Ellipse or elliptical arc (DXF convention).
///
/// Points are `center + major·cos(u) + minor·sin(u)` where `minor` is
/// `major.perp * ratio`, for `u` from [startParam] to [endParam] (CCW).
final class Ellipse2 extends Curve2 {
  final Vec2 center;
  final Vec2 majorAxis;
  final double ratio;
  final double startParam;
  final double endParam;
  const Ellipse2(this.center, this.majorAxis, this.ratio,
      [this.startParam = 0, this.endParam = kTwoPi]);

  Vec2 get minorAxis => majorAxis.perp * ratio;
  double get sweep => ccwSweep(startParam, endParam);
  bool get isFull => (sweep - kTwoPi).abs() < 1e-12;
  double paramAt(double t) => startParam + sweep * t;

  Vec2 pointAtParam(double u) =>
      center + majorAxis * math.cos(u) + minorAxis * math.sin(u);

  @override
  Vec2 pointAt(double t) => pointAtParam(paramAt(t));

  @override
  Vec2 derivativeAt(double t) {
    final u = paramAt(t);
    return (majorAxis * -math.sin(u) + minorAxis * math.cos(u)) * sweep;
  }

  @override
  bool get isClosed => isFull;

  @override
  BBox2 get bbox {
    final m = majorAxis, n = minorAxis;
    var box = BBox2.fromCorners(start, end);
    // Extremes where derivative x or y is zero.
    for (final u0 in [math.atan2(n.x, m.x), math.atan2(n.y, m.y)]) {
      for (final u in [u0, u0 + math.pi]) {
        if (angleInSweep(u, startParam, endParam)) box = box.include(pointAtParam(u));
      }
    }
    return box;
  }

  @override
  double get length {
    const n = 512;
    var l = 0.0;
    var prev = pointAt(0);
    for (var i = 1; i <= n; i++) {
      final p = pointAt(i / n);
      l += p.distanceTo(prev);
      prev = p;
    }
    return l;
  }

  @override
  Ellipse2 transform(Matrix3 m) {
    final c = m.transform(center);
    final maj = m.transformVector(majorAxis);
    final r = m.transformVector(minorAxis).length / maj.length;
    if (m.isReflection) {
      return Ellipse2(c, maj, r, normalizeAngle(-endParam), normalizeAngle(-startParam));
    }
    return Ellipse2(c, maj, r, startParam, endParam);
  }

  @override
  List<Vec2> tessellate([double tol = 1e-3]) {
    final n = _arcSegments(majorAxis.length, sweep, tol);
    return [for (var i = 0; i <= n; i++) pointAt(i / n)];
  }

  @override
  Ellipse2 subCurve(double t0, double t1) {
    return Ellipse2(center, majorAxis, ratio, normalizeAngle(paramAt(t0)),
        normalizeAngle(paramAt(t1)));
  }

  @override
  Ellipse2 reversed() => this;
}

/// A polyline vertex with the bulge of the segment that starts at it.
class PolyVertex {
  final Vec2 point;

  /// `tan(sweep / 4)`; positive is CCW, zero is a straight segment.
  final double bulge;
  const PolyVertex(this.point, [this.bulge = 0]);

  @override
  bool operator ==(Object other) =>
      other is PolyVertex && other.point == point && other.bulge == bulge;
  @override
  int get hashCode => Object.hash(point, bulge);
}

/// A polyline segment: a line or an arc with an explicit direction.
class PolySegment {
  final Vec2 start;
  final Vec2 end;
  final double bulge;
  const PolySegment(this.start, this.end, this.bulge);

  bool get isArc => bulge.abs() > 1e-12;

  /// Signed sweep (positive is CCW).
  double get sweep => 4 * math.atan(bulge);

  double get radius {
    final chord = start.distanceTo(end);
    return chord / (2 * math.sin(sweep.abs() / 2));
  }

  Vec2 get center {
    final chord = end - start;
    final mid = start.midpoint(end);
    final h = chord.length / 2 * (1 - bulge * bulge) / (2 * bulge);
    return mid + chord.normalized.perp * h;
  }

  Vec2 pointAt(double t) {
    if (!isArc) return start.lerp(end, t);
    final c = center;
    return start.rotate(sweep * t, c);
  }

  Vec2 derivativeAt(double t) {
    if (!isArc) return end - start;
    final c = center;
    return (pointAt(t) - c).perp * sweep;
  }

  double get length => isArc ? radius * sweep.abs() : start.distanceTo(end);

  /// Equivalent unidirectional curve (CCW for arcs).
  Curve2 toCurve() {
    if (!isArc) return Line2(start, end);
    final c = center, r = radius;
    final a0 = normalizeAngle((start - c).angle), a1 = normalizeAngle((end - c).angle);
    return bulge > 0 ? Arc2(c, r, a0, a1) : Arc2(c, r, a1, a0);
  }

  PolySegment sub(double t0, double t1) {
    final p0 = pointAt(t0), p1 = pointAt(t1);
    if (!isArc) return PolySegment(p0, p1, 0);
    return PolySegment(p0, p1, math.tan(sweep * (t1 - t0) / 4));
  }

  double paramOf(Vec2 p) {
    if (!isArc) return Line2(start, end).paramOf(p);
    final c = center;
    final a = (p - c).angle, a0 = (start - c).angle;
    final d = sweep > 0 ? normalizeAngle(a - a0) : normalizeAngle(a0 - a);
    final s = sweep.abs();
    if (d <= s) return d / s;
    return p.distanceSquaredTo(start) <= p.distanceSquaredTo(end) ? 0 : 1;
  }
}

/// Lightweight polyline with optional arc segments (bulges).
final class Polyline2 extends Curve2 {
  final List<PolyVertex> vertices;
  final bool closed;
  Polyline2(List<PolyVertex> vertices, {this.closed = false})
      : vertices = List.unmodifiable(vertices) {
    if (vertices.isEmpty) throw ArgumentError('Polyline needs at least one vertex');
  }

  factory Polyline2.fromPoints(Iterable<Vec2> pts, {bool closed = false}) =>
      Polyline2([for (final p in pts) PolyVertex(p)], closed: closed);

  int get segmentCount => closed ? vertices.length : vertices.length - 1;

  PolySegment segment(int i) {
    final v = vertices[i];
    final n = vertices[(i + 1) % vertices.length];
    return PolySegment(v.point, n.point, v.bulge);
  }

  List<PolySegment> get segments => [for (var i = 0; i < segmentCount; i++) segment(i)];

  (int, double) _locate(double t) {
    final n = segmentCount;
    if (n <= 0) return (0, 0);
    final x = (t.clamp(0.0, 1.0)) * n;
    final i = math.min(n - 1, x.floor());
    return (i, x - i);
  }

  @override
  Vec2 pointAt(double t) {
    if (segmentCount <= 0) return vertices.first.point;
    final (i, s) = _locate(t);
    return segment(i).pointAt(s);
  }

  @override
  Vec2 derivativeAt(double t) {
    if (segmentCount <= 0) return Vec2.zero;
    final (i, s) = _locate(t);
    return segment(i).derivativeAt(s) * segmentCount.toDouble();
  }

  @override
  bool get isClosed => closed;

  @override
  BBox2 get bbox => segments.fold(BBox2.fromPoints(vertices.map((v) => v.point)),
      (box, s) => s.isArc ? box.union(s.toCurve().bbox) : box);

  @override
  double get length => segments.fold(0.0, (l, s) => l + s.length);

  @override
  Polyline2 transform(Matrix3 m) {
    final flip = m.isReflection ? -1.0 : 1.0;
    return Polyline2(
        [for (final v in vertices) PolyVertex(m.transform(v.point), v.bulge * flip)],
        closed: closed);
  }

  @override
  List<Vec2> tessellate([double tol = 1e-3]) {
    if (segmentCount <= 0) return [vertices.first.point];
    final out = <Vec2>[vertices.first.point];
    for (final s in segments) {
      if (!s.isArc) {
        out.add(s.end);
      } else {
        final n = _arcSegments(s.radius, s.sweep, tol);
        for (var k = 1; k <= n; k++) {
          out.add(s.pointAt(k / n));
        }
      }
    }
    return out;
  }

  @override
  double paramOf(Vec2 p) {
    var best = 0.0, bestD = double.infinity;
    for (var i = 0; i < segmentCount; i++) {
      final s = segment(i);
      final u = s.paramOf(p);
      final d = s.pointAt(u).distanceSquaredTo(p);
      if (d < bestD) {
        bestD = d;
        best = (i + u) / segmentCount;
      }
    }
    return best;
  }

  @override
  Polyline2 subCurve(double t0, double t1) {
    final n = segmentCount;
    if (closed && t0 > t1) {
      final a = subCurve(t0, 1), b = subCurve(0, t1);
      return Polyline2([
        ...a.vertices.sublist(0, a.vertices.length - 1),
        ...b.vertices,
      ]);
    }
    final x0 = t0.clamp(0.0, 1.0) * n, x1 = t1.clamp(0.0, 1.0) * n;
    final i0 = math.min(n - 1, x0.floor()), i1 = math.min(n - 1, math.max(i0, (x1 - 1e-12).floor()));
    final out = <PolyVertex>[];
    for (var i = i0; i <= i1; i++) {
      final s0 = i == i0 ? x0 - i : 0.0;
      final s1 = i == i1 ? x1 - i : 1.0;
      final seg = segment(i).sub(s0, s1);
      out.add(PolyVertex(seg.start, seg.bulge));
      if (i == i1) out.add(PolyVertex(seg.end));
    }
    return Polyline2(out);
  }

  @override
  Polyline2 reversed() {
    final pts = vertices.reversed.toList();
    final n = vertices.length;
    final out = <PolyVertex>[];
    for (var k = 0; k < n; k++) {
      // Segment k of the reversed polyline is segment (n-2-k) reversed.
      final orig = closed ? (2 * n - 2 - k) % n : n - 2 - k;
      final bulge = (orig >= 0 && orig < segmentCount) ? -vertices[orig].bulge : 0.0;
      out.add(PolyVertex(pts[k].point, bulge));
    }
    return Polyline2(out, closed: closed);
  }

  /// Signed area (positive for counter-clockwise), including arc segments.
  double get signedArea {
    var a = 0.0;
    for (final s in segments) {
      a += s.start.cross(s.end) / 2;
      if (s.isArc) {
        final r = s.radius, th = s.sweep;
        a += r * r * (th - math.sin(th)) / 2;
      }
    }
    return a;
  }
}

/// Non-uniform rational B-spline (evaluation only).
final class Spline2 extends Curve2 {
  final int degree;
  final List<Vec2> controlPoints;
  final List<double> knots;
  final List<double> weights;
  final bool closed;

  Spline2({
    required this.degree,
    required List<Vec2> controlPoints,
    required List<double> knots,
    List<double>? weights,
    this.closed = false,
  })  : controlPoints = List.unmodifiable(controlPoints),
        knots = List.unmodifiable(knots),
        weights = List.unmodifiable(weights ?? List.filled(controlPoints.length, 1.0)) {
    if (knots.length != controlPoints.length + degree + 1) {
      throw ArgumentError('knot count must equal control points + degree + 1');
    }
  }

  /// Clamped uniform spline through [controlPoints].
  factory Spline2.clampedUniform(int degree, List<Vec2> controlPoints) {
    final n = controlPoints.length;
    final inner = n - degree - 1;
    final knots = <double>[
      ...List.filled(degree + 1, 0.0),
      for (var i = 1; i <= inner; i++) i / (inner + 1),
      ...List.filled(degree + 1, 1.0),
    ];
    return Spline2(degree: degree, controlPoints: controlPoints, knots: knots);
  }

  double get _u0 => knots[degree];
  double get _u1 => knots[knots.length - degree - 1];

  Vec2 evaluate(double u) {
    final n = controlPoints.length - 1;
    var k = degree;
    if (u >= knots[n + 1]) {
      k = n;
    } else {
      while (k < n && !(u >= knots[k] && u < knots[k + 1])) {
        k++;
      }
    }
    // de Boor in homogeneous coordinates.
    final dx = <double>[], dy = <double>[], dw = <double>[];
    for (var j = 0; j <= degree; j++) {
      final i = j + k - degree;
      final w = weights[i];
      dx.add(controlPoints[i].x * w);
      dy.add(controlPoints[i].y * w);
      dw.add(w);
    }
    for (var r = 1; r <= degree; r++) {
      for (var j = degree; j >= r; j--) {
        final i = j + k - degree;
        final denom = knots[i + degree - r + 1] - knots[i];
        final a = denom == 0 ? 0.0 : (u - knots[i]) / denom;
        dx[j] = (1 - a) * dx[j - 1] + a * dx[j];
        dy[j] = (1 - a) * dy[j - 1] + a * dy[j];
        dw[j] = (1 - a) * dw[j - 1] + a * dw[j];
      }
    }
    return Vec2(dx[degree] / dw[degree], dy[degree] / dw[degree]);
  }

  @override
  Vec2 pointAt(double t) => evaluate(_u0 + (_u1 - _u0) * t.clamp(0.0, 1.0));

  @override
  bool get isClosed => closed || controlPoints.first.equals(controlPoints.last);

  @override
  BBox2 get bbox => BBox2.fromPoints(tessellate(1e-4));

  @override
  double get length {
    final pts = tessellate(1e-6);
    var l = 0.0;
    for (var i = 1; i < pts.length; i++) {
      l += pts[i].distanceTo(pts[i - 1]);
    }
    return l;
  }

  @override
  Spline2 transform(Matrix3 m) => Spline2(
        degree: degree,
        controlPoints: [for (final p in controlPoints) m.transform(p)],
        knots: knots,
        weights: weights,
        closed: closed,
      );

  @override
  List<Vec2> tessellate([double tol = 1e-3]) {
    var poly = 0.0;
    for (var i = 1; i < controlPoints.length; i++) {
      poly += controlPoints[i].distanceTo(controlPoints[i - 1]);
    }
    final n = math.max(16, math.min(8192, (poly / math.max(tol, 1e-9)).sqrt().ceil() * 4));
    return [for (var i = 0; i <= n; i++) pointAt(i / n)];
  }

  @override
  Curve2 subCurve(double t0, double t1) {
    final pts = <Vec2>[];
    const n = 256;
    for (var i = 0; i <= n; i++) {
      pts.add(pointAt(t0 + (t1 - t0) * i / n));
    }
    return Polyline2.fromPoints(pts);
  }

  @override
  Spline2 reversed() => Spline2(
        degree: degree,
        controlPoints: controlPoints.reversed.toList(),
        knots: [for (final k in knots.reversed) _u0 + _u1 - k],
        weights: weights.reversed.toList(),
        closed: closed,
      );
}

extension on double {
  double sqrt() => math.sqrt(this);
}

/// Even-odd point-in-polygon test.
bool polygonContains(List<Vec2> pts, Vec2 p) {
  var inside = false;
  for (var i = 0, j = pts.length - 1; i < pts.length; j = i++) {
    final a = pts[i], b = pts[j];
    if ((a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) {
      inside = !inside;
    }
  }
  return inside;
}

/// Whether the closed curve [c] encloses [p] (false for open curves).
bool curveContains(Curve2 c, Vec2 p) {
  switch (c) {
    case Circle2():
      return p.distanceTo(c.center) < c.radius;
    case Line2() || Arc2():
      return false;
    default:
      if (!c.isClosed || !c.bbox.containsPoint(p)) return false;
      final diag = c.bbox.width + c.bbox.height;
      return polygonContains(c.tessellate(diag * 1e-4 + 1e-12), p);
  }
}
