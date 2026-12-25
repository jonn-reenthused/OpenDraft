import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

void main() {
  test('four separate lines form a boundary', () {
    final b = findBoundary(const [
      Line2(Vec2(-1, 0), Vec2(11, 0)),
      Line2(Vec2(10, -1), Vec2(10, 11)),
      Line2(Vec2(11, 10), Vec2(-1, 10)),
      Line2(Vec2(0, 11), Vec2(0, -1)),
    ], const Vec2(5, 5))!;
    expect(b, hasLength(1));
    expect(b.first.signedArea, closeTo(100, 1e-9));
  });

  test('smallest region is chosen; island circle is returned', () {
    final b = findBoundary([
      Polyline2.fromPoints(const [Vec2(0, 0), Vec2(20, 0), Vec2(20, 10), Vec2(0, 10)], closed: true),
      const Line2(Vec2(10, 0), Vec2(10, 10)),
      const Circle2(Vec2(15, 5), 2),
    ], const Vec2(12, 2))!;
    expect(b.first.signedArea, closeTo(100, 1e-9));
    expect(b.first.bbox.minX, closeTo(10, 1e-9));
    expect(b, hasLength(2));
    expect(b[1].signedArea.abs(), closeTo(math.pi * 4, 1e-9));
  });

  test('region bounded by an arc and a line', () {
    final b = findBoundary(const [
      Arc2(Vec2.zero, 10, 0, math.pi),
      Line2(Vec2(-12, 0), Vec2(12, 0)),
    ], const Vec2(0, 5))!;
    expect(b.single.signedArea, closeTo(math.pi * 50, 1e-6));
  });

  test('open geometry returns null', () {
    expect(findBoundary(const [Line2(Vec2(0, 0), Vec2(10, 0)), Line2(Vec2(10, 0), Vec2(10, 10))], const Vec2(5, 5)), isNull);
  });

  test('point inside circle', () {
    final b = findBoundary(const [Circle2(Vec2.zero, 3)], const Vec2(1, 1))!;
    expect(b.single.signedArea, closeTo(math.pi * 9, 1e-9));
  });
}
