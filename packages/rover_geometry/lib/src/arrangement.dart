import 'dart:math' as math;

import 'bbox.dart';
import 'curves.dart';
import 'intersect.dart';
import 'vec.dart';

/// A directed edge of a planar arrangement.
class HalfEdge {
  final PolySegment seg;
  final int from, to;
  late final HalfEdge twin;

  /// Index of the face to the left (set by [Arrangement.build]).
  int face = -1;
  HalfEdge(this.seg, this.from, this.to);

  double get startAngle => seg.derivativeAt(0).angle;
  double get endBackAngle => (-seg.derivativeAt(1)).angle;
}

/// The planar subdivision formed by line and arc segments: segments are split
/// at intersections and overlaps, endpoints merged, duplicates removed, and
/// faces traced with each face on the left of its half-edges.
class Arrangement {
  final List<Vec2> nodes;
  final List<HalfEdge> halves;

  /// Half-edge cycles; positive area = bounded face, negative = an outer
  /// boundary of a connected component.
  final List<List<HalfEdge>> faces;
  final double tolerance;

  Arrangement._(this.nodes, this.halves, this.faces, this.tolerance);

  static List<PolySegment> segmentsOf(List<Curve2> curves) {
    final out = <PolySegment>[];
    for (final c in curves) {
      switch (c) {
        case Line2():
          out.add(PolySegment(c.a, c.b, 0));
        case Arc2():
          out.add(PolySegment(c.start, c.end, math.tan(c.sweep / 4)));
        case Circle2():
          final a = c.center + Vec2(c.radius, 0), b = c.center - Vec2(c.radius, 0);
          out
            ..add(PolySegment(a, b, 1))
            ..add(PolySegment(b, a, 1));
        case Polyline2():
          out.addAll(c.segments);
        case Ellipse2() || Spline2():
          final diag = c.bbox.width + c.bbox.height;
          final pts = c.tessellate(diag * 1e-3 + 1e-12);
          for (var i = 1; i < pts.length; i++) {
            out.add(PolySegment(pts[i - 1], pts[i], 0));
          }
      }
    }
    return [for (final s in out) if (s.length > 1e-12) s];
  }

  /// Builds the arrangement of [segs]. With [pruneDangling], edges that do
  /// not bound any face are removed first.
  static Arrangement build(List<PolySegment> segs, {bool pruneDangling = true}) {
    final box = segs.fold(BBox2.empty, (b, s) => b.union(BBox2.fromCorners(s.start, s.end)));
    final tol = math.max(box.width, box.height) * 1e-9 + 1e-12;
    final curves = [for (final s in segs) s.toCurve()];

    // Split at intersections and at endpoints of overlapping pieces.
    final params = List.generate(segs.length, (_) => <double>[0, 1]);
    final boxes = [for (final c in curves) c.bbox.inflate(tol)];
    for (var i = 0; i < segs.length; i++) {
      for (var j = i + 1; j < segs.length; j++) {
        if (!boxes[i].intersects(boxes[j])) continue;
        for (final x in intersectCurves(curves[i], curves[j])) {
          params[i].add(segs[i].paramOf(x));
          params[j].add(segs[j].paramOf(x));
        }
        for (final (a, b) in [(i, j), (j, i)]) {
          for (final p in [segs[b].start, segs[b].end]) {
            if (curves[a].distanceTo(p) <= tol * 100) {
              final t = segs[a].paramOf(p);
              if (t > 1e-9 && t < 1 - 1e-9) params[a].add(t);
            }
          }
        }
      }
    }
    final pieces = <PolySegment>[];
    for (var i = 0; i < segs.length; i++) {
      final ts = params[i]..sort();
      for (var k = 1; k < ts.length; k++) {
        if (ts[k] - ts[k - 1] > 1e-9) pieces.add(segs[i].sub(ts[k - 1], ts[k]));
      }
    }

    final nodes = <Vec2>[];
    final grid = <String, List<int>>{};
    final cell = tol * 1000;
    int node(Vec2 v) {
      final gx = (v.x / cell).floor(), gy = (v.y / cell).floor();
      for (var dx = -1; dx <= 1; dx++) {
        for (var dy = -1; dy <= 1; dy++) {
          for (final i in grid['${gx + dx},${gy + dy}'] ?? const <int>[]) {
            if (nodes[i].distanceTo(v) <= cell) return i;
          }
        }
      }
      nodes.add(v);
      grid.putIfAbsent('$gx,$gy', () => []).add(nodes.length - 1);
      return nodes.length - 1;
    }

    final halves = <HalfEdge>[];
    final out = <int, List<HalfEdge>>{};
    final seen = <String>{};
    for (final s in pieces) {
      final a = node(s.start), b = node(s.end);
      if (a == b && !s.isArc) continue;
      // Duplicate edges (shared by two input loops) are kept once.
      final mid = s.pointAt(0.5);
      final key = a < b
          ? '$a,$b,${(mid.x / cell).round()},${(mid.y / cell).round()}'
          : '$b,$a,${(mid.x / cell).round()},${(mid.y / cell).round()}';
      if (!seen.add(key)) continue;
      final h1 = HalfEdge(PolySegment(nodes[a], nodes[b], s.bulge), a, b);
      final h2 = HalfEdge(PolySegment(nodes[b], nodes[a], -s.bulge), b, a);
      h1.twin = h2;
      h2.twin = h1;
      halves.addAll([h1, h2]);
      out.putIfAbsent(a, () => []).add(h1);
      out.putIfAbsent(b, () => []).add(h2);
    }

    final removed = <HalfEdge>{};
    if (pruneDangling) {
      var changed = true;
      while (changed) {
        changed = false;
        for (final e in out.entries) {
          final live = e.value.where((h) => !removed.contains(h)).toList();
          if (live.length == 1) {
            removed
              ..add(live.single)
              ..add(live.single.twin);
            changed = true;
          }
        }
      }
    }
    for (final e in out.entries) {
      e.value.removeWhere(removed.contains);
      e.value.sort((x, y) => x.startAngle.compareTo(y.startAngle));
    }
    final live = [for (final h in halves) if (!removed.contains(h)) h];
    final faces = traceLoops(live, (h) => out[h.to] ?? const []);
    for (var f = 0; f < faces.length; f++) {
      for (final h in faces[f]) {
        h.face = f;
      }
    }
    return Arrangement._(nodes, live, faces, tol);
  }

  /// Traces cycles through [edges]: at each node, turn to the next outgoing
  /// edge clockwise from the reversed incoming direction (face on the left).
  static List<List<HalfEdge>> traceLoops(List<HalfEdge> edges, List<HalfEdge> Function(HalfEdge h) outgoing) {
    final used = <HalfEdge>{};
    final loops = <List<HalfEdge>>[];
    for (final start in edges) {
      if (used.contains(start)) continue;
      final loop = <HalfEdge>[];
      var h = start;
      var guard = 0;
      while (!used.contains(h) && guard++ < edges.length + 1) {
        used.add(h);
        loop.add(h);
        final candidates = outgoing(h);
        if (candidates.isEmpty) break;
        final back = h.endBackAngle;
        HalfEdge? next;
        var best = double.infinity;
        for (final c in candidates) {
          if (identical(c, h.twin) && candidates.length > 1) continue;
          var d = back - c.startAngle;
          while (d <= 1e-12) {
            d += 2 * math.pi;
          }
          if (d < best) {
            best = d;
            next = c;
          }
        }
        h = next!;
      }
      if (loop.isNotEmpty && identical(h, start)) loops.add(loop);
    }
    return loops;
  }

  static Polyline2 loop(List<HalfEdge> f) => Polyline2([for (final h in f) PolyVertex(h.seg.start, h.seg.bulge)], closed: true);

  /// A point strictly inside bounded face [f].
  Vec2? interiorPoint(int f) {
    final poly = loop(faces[f]);
    final size = poly.bbox.width + poly.bbox.height;
    for (final h in faces[f]) {
      final mid = h.seg.pointAt(0.5);
      final n = h.seg.derivativeAt(0.5).normalized.perp;
      for (final k in [1e-6, 1e-4, 1e-3]) {
        final p = mid + n * (size * k);
        if (curveContains(poly, p) && poly.distanceTo(p) > tolerance * 10) return p;
      }
    }
    return null;
  }
}

enum RegionOp { union, subtract, intersect }

bool _evenOdd(List<Polyline2> loops, Vec2 p) {
  var inside = false;
  for (final l in loops) {
    if (curveContains(l, p)) inside = !inside;
  }
  return inside;
}

/// Boolean of two regions given as closed loops (even-odd fill). Returns
/// loops with filled areas counter-clockwise and holes clockwise; empty if
/// the result is empty.
List<Polyline2> regionBoolean(List<Polyline2> a, List<Polyline2> b, RegionOp op) {
  final segs = Arrangement.segmentsOf([...a, ...b]);
  if (segs.isEmpty) return const [];
  final arr = Arrangement.build(segs);
  final polys = [for (final f in arr.faces) Arrangement.loop(f)];
  final areas = [for (final l in polys) l.signedArea];
  // A component nested inside a bounded face has a clockwise outer cycle;
  // it belongs to the smallest bounded face containing it.
  final owner = List<int>.generate(arr.faces.length, (i) => i);
  for (var f = 0; f < arr.faces.length; f++) {
    if (areas[f] >= -arr.tolerance) continue;
    final probe = polys[f].vertices.first.point;
    var best = -1;
    for (var g = 0; g < arr.faces.length; g++) {
      if (areas[g] <= arr.tolerance || areas[g] <= -areas[f] + arr.tolerance) continue;
      if (arr.faces[g].any((h) => arr.faces[f].any((k) => k.from == h.from))) continue;
      if (curveContains(polys[g], probe) && (best < 0 || areas[g] < areas[best])) best = g;
    }
    if (best >= 0) owner[f] = best;
  }
  final selected = <int>{};
  for (var f = 0; f < arr.faces.length; f++) {
    if (areas[f] <= arr.tolerance) continue;
    final p = arr.interiorPoint(f);
    if (p == null) continue;
    final inA = _evenOdd(a, p), inB = _evenOdd(b, p);
    final keep = switch (op) { RegionOp.union => inA || inB, RegionOp.subtract => inA && !inB, RegionOp.intersect => inA && inB };
    if (keep) selected.add(f);
  }
  // Boundary edges: selected face on the left, unselected on the right.
  bool sel(HalfEdge h) => h.face >= 0 && selected.contains(owner[h.face]);
  final boundary = [for (final h in arr.halves) if (sel(h) && !sel(h.twin)) h];
  final byNode = <int, List<HalfEdge>>{};
  for (final h in boundary) {
    byNode.putIfAbsent(h.from, () => []).add(h);
  }
  final loops = Arrangement.traceLoops(boundary, (h) => byNode[h.to] ?? const []);
  return [for (final l in loops) _simplify(Arrangement.loop(l))];
}

/// Merges consecutive collinear line segments.
Polyline2 _simplify(Polyline2 p) {
  final v = p.vertices;
  final n = v.length;
  if (n < 4) return p;
  final keep = <PolyVertex>[];
  for (var i = 0; i < n; i++) {
    final prev = v[(i - 1 + n) % n], cur = v[i], next = v[(i + 1) % n];
    final straight = prev.bulge.abs() < 1e-12 && cur.bulge.abs() < 1e-12;
    final d1 = cur.point - prev.point, d2 = next.point - cur.point;
    if (straight && d1.cross(d2).abs() <= 1e-12 * d1.length * d2.length && d1.dot(d2) > 0) continue;
    keep.add(cur);
  }
  return keep.length >= 3 ? Polyline2(keep, closed: true) : p;
}
