import 'dart:math' as math;

import 'curves.dart';
import 'tolerance.dart';
import 'vec.dart';

sealed class _Prim {
  const _Prim();
  bool contains(Vec2 p);
}

final class _PLine extends _Prim {
  final Vec2 a, b;
  final bool infinite;
  const _PLine(this.a, this.b, this.infinite);
  @override
  bool contains(Vec2 p) {
    if (infinite) return true;
    final d = b - a;
    final l2 = d.lengthSquared;
    if (l2 == 0) return p.equals(a, 1e-9);
    final t = (p - a).dot(d) / l2;
    final tol = 1e-9 / math.sqrt(l2) + 1e-12;
    return t >= -tol && t <= 1 + tol;
  }
}

final class _PCirc extends _Prim {
  final Vec2 c;
  final double r;
  final double? start, end;
  const _PCirc(this.c, this.r, [this.start, this.end]);
  @override
  bool contains(Vec2 p) =>
      start == null || angleInSweep((p - c).angle, start!, end!, 1e-9 / math.max(r, 1e-9));
}

List<_Prim> _decompose(Curve2 c, bool extend) {
  switch (c) {
    case Line2():
      return [_PLine(c.a, c.b, extend)];
    case Circle2():
      return [_PCirc(c.center, c.radius)];
    case Arc2():
      return [extend ? _PCirc(c.center, c.radius) : _PCirc(c.center, c.radius, c.startAngle, c.endAngle)];
    case Polyline2():
      final segs = c.segments;
      final out = <_Prim>[];
      for (var i = 0; i < segs.length; i++) {
        final s = segs[i];
        final ext = extend && !c.closed && (i == 0 || i == segs.length - 1);
        if (s.isArc) {
          final arc = s.toCurve() as Arc2;
          out.add(ext ? _PCirc(arc.center, arc.radius) : _PCirc(arc.center, arc.radius, arc.startAngle, arc.endAngle));
        } else {
          out.add(_PLine(s.start, s.end, ext));
        }
      }
      return out;
    case Ellipse2() || Spline2():
      final pts = c.tessellate(1e-4 * math.max(1.0, c.bbox.width + c.bbox.height));
      return [for (var i = 1; i < pts.length; i++) _PLine(pts[i - 1], pts[i], false)];
  }
}

List<Vec2> _lineLine(_PLine l1, _PLine l2) {
  final d1 = l1.b - l1.a, d2 = l2.b - l2.a;
  final den = d1.cross(d2);
  if (den.abs() <= 1e-15 * d1.length * d2.length) return const [];
  final t = (l2.a - l1.a).cross(d2) / den;
  return [l1.a + d1 * t];
}

List<Vec2> _lineCircle(_PLine l, _PCirc c) {
  final d = l.b - l.a;
  final f = l.a - c.c;
  final a = d.dot(d);
  if (a == 0) return const [];
  final b = 2 * f.dot(d);
  final cc = f.dot(f) - c.r * c.r;
  var disc = b * b - 4 * a * cc;
  final scale = math.max(1.0, b * b);
  if (disc < -1e-12 * scale) return const [];
  if (disc.abs() <= 1e-12 * scale) {
    // Tangent: project center onto the line.
    final t = -b / (2 * a);
    return [l.a + d * t];
  }
  disc = math.sqrt(disc);
  return [l.a + d * ((-b - disc) / (2 * a)), l.a + d * ((-b + disc) / (2 * a))];
}

List<Vec2> _circleCircle(_PCirc c1, _PCirc c2) {
  final dv = c2.c - c1.c;
  final d = dv.length;
  if (d < 1e-12) return const [];
  final tol = 1e-10 * math.max(1.0, c1.r + c2.r);
  if (d > c1.r + c2.r + tol || d < (c1.r - c2.r).abs() - tol) return const [];
  final a = (c1.r * c1.r - c2.r * c2.r + d * d) / (2 * d);
  final h2 = c1.r * c1.r - a * a;
  final base = c1.c + dv * (a / d);
  if (h2 <= tol * tol) return [base];
  final h = math.sqrt(h2);
  final off = dv.perp * (h / d);
  return [base + off, base - off];
}

List<Vec2> _primPrim(_Prim p, _Prim q) => switch ((p, q)) {
      (final _PLine a, final _PLine b) => _lineLine(a, b),
      (final _PLine a, final _PCirc b) => _lineCircle(a, b),
      (final _PCirc a, final _PLine b) => _lineCircle(b, a),
      (final _PCirc a, final _PCirc b) => _circleCircle(a, b),
    };

bool _approx(Curve2 c) => c is Ellipse2 || c is Spline2;

/// Newton refinement of an intersection between two curves.
Vec2 _refine(Curve2 a, Curve2 b, Vec2 guess, bool extendA, bool extendB) {
  var s = a.paramOf(guess), t = b.paramOf(guess);
  for (var i = 0; i < 30; i++) {
    final pa = a.pointAt(s), pb = b.pointAt(t);
    final f = pa - pb;
    if (f.length < 1e-13) break;
    final da = a.derivativeAt(s), db = b.derivativeAt(t);
    final det = da.x * -db.y - (-db.x) * da.y;
    if (det.abs() < 1e-18) break;
    final ds = (f.x * -db.y - (-db.x) * f.y) / det;
    final dt = (da.x * f.y - da.y * f.x) / det;
    s -= ds;
    t -= dt;
    if (!extendA || _approx(a)) s = a.isClosed ? s - s.floorToDouble() : s.clamp(0.0, 1.0);
    if (!extendB || _approx(b)) t = b.isClosed ? t - t.floorToDouble() : t.clamp(0.0, 1.0);
  }
  final r = a.pointAt(s);
  return r.distanceTo(guess) < 1e-3 * math.max(1.0, a.bbox.width + a.bbox.height) ? r : guess;
}

/// All intersection points between [a] and [b].
///
/// With [extendA]/[extendB], lines are treated as infinite and arcs as full
/// circles (used by EXTEND and FILLET).
List<Vec2> intersectCurves(Curve2 a, Curve2 b, {bool extendA = false, bool extendB = false}) {
  if (!a.bbox.inflate(1e-6).intersects(b.bbox.inflate(1e-6)) && !extendA && !extendB) {
    return const [];
  }
  final pa = _decompose(a, extendA), pb = _decompose(b, extendB);
  final out = <Vec2>[];
  final refine = _approx(a) || _approx(b);
  for (final p in pa) {
    for (final q in pb) {
      for (var x in _primPrim(p, q)) {
        if (!p.contains(x) || !q.contains(x)) continue;
        if (refine) x = _refine(a, b, x, extendA, extendB);
        if (!out.any((o) => o.distanceTo(x) < 1e-7)) out.add(x);
      }
    }
  }
  return out;
}

/// Self-intersections and pairwise intersections helper for a set of curves.
List<Vec2> intersectAll(List<Curve2> curves) {
  final out = <Vec2>[];
  for (var i = 0; i < curves.length; i++) {
    for (var j = i + 1; j < curves.length; j++) {
      out.addAll(intersectCurves(curves[i], curves[j]));
    }
  }
  return out;
}
