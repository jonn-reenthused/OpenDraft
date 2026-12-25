import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

Polyline2 rect(double x0, double y0, double x1, double y1) =>
    Polyline2.fromPoints([Vec2(x0, y0), Vec2(x1, y0), Vec2(x1, y1), Vec2(x0, y1)], closed: true);

Polyline2 circle(Vec2 c, double r) => Polyline2([PolyVertex(c + Vec2(r, 0), 1), PolyVertex(c - Vec2(r, 0), 1)], closed: true);

double area(List<Polyline2> loops) => loops.fold(0.0, (a, l) => a + l.signedArea);

void main() {
  final a = [rect(0, 0, 10, 10)], b = [rect(5, 5, 15, 15)];

  test('overlapping rectangles', () {
    expect(area(regionBoolean(a, b, RegionOp.union)), closeTo(175, 1e-9));
    expect(area(regionBoolean(a, b, RegionOp.subtract)), closeTo(75, 1e-9));
    expect(area(regionBoolean(a, b, RegionOp.intersect)), closeTo(25, 1e-9));
    final u = regionBoolean(a, b, RegionOp.union).single;
    expect(u.vertices, hasLength(8), reason: 'collinear pieces merged');
  });

  test('shared edges, containment, disjoint', () {
    final side = [rect(10, 0, 20, 10)];
    final u = regionBoolean(a, side, RegionOp.union);
    expect(u.single.vertices, hasLength(4));
    expect(area(u), closeTo(200, 1e-9));
    final hole = regionBoolean(a, [rect(2, 2, 4, 4)], RegionOp.subtract);
    expect(hole, hasLength(2));
    expect(area(hole), closeTo(96, 1e-9));
    expect(hole.where((l) => l.signedArea < 0), hasLength(1), reason: 'hole is clockwise');
    expect(regionBoolean(a, [rect(20, 20, 30, 30)], RegionOp.intersect), isEmpty);
    expect(regionBoolean(a, [rect(20, 20, 30, 30)], RegionOp.union), hasLength(2));
    // Partially overlapping collinear edge.
    final partial = regionBoolean(a, [rect(3, 10, 7, 12)], RegionOp.union);
    expect(partial.single.vertices, hasLength(8));
    expect(area(partial), closeTo(108, 1e-9));
  });

  test('arcs stay exact', () {
    final c = [circle(const Vec2(10, 5), 3)];
    final u = regionBoolean(a, c, RegionOp.union);
    final half = math.pi * 9 / 2;
    expect(area(u), closeTo(100 + half, 1e-9));
    expect(area(regionBoolean(a, c, RegionOp.subtract)), closeTo(100 - half, 1e-9));
    expect(area(regionBoolean(a, c, RegionOp.intersect)), closeTo(half, 1e-9));
    expect(u.single.vertices.where((v) => v.bulge != 0), isNotEmpty);
    final ring = regionBoolean([circle(Vec2.zero, 5)], [circle(Vec2.zero, 2)], RegionOp.subtract);
    expect(area(ring), closeTo(math.pi * 21, 1e-9));
  });

  test('random rectangles: inclusion-exclusion holds', () {
    final rnd = math.Random(7);
    for (var i = 0; i < 40; i++) {
      double r() => (rnd.nextDouble() * 20).roundToDouble() / 2;
      final x = r(), y = r();
      final p = [rect(x, y, x + 1 + r(), y + 1 + r())];
      final q = [rect(r(), r(), 11 + r(), 11 + r())];
      final aa = area(p), bb = area(q);
      final u = area(regionBoolean(p, q, RegionOp.union));
      final n = area(regionBoolean(p, q, RegionOp.intersect));
      final s = area(regionBoolean(p, q, RegionOp.subtract));
      expect(u, closeTo(aa + bb - n, 1e-6), reason: 'case $i');
      expect(s, closeTo(aa - n, 1e-6), reason: 'case $i');
    }
  });
}
