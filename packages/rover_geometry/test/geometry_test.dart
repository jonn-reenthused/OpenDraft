import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

Matcher closeVec(Vec2 v, [double tol = 1e-9]) => predicate<Vec2>(
    (p) => (p.x - v.x).abs() <= tol && (p.y - v.y).abs() <= tol, 'close to $v');

void main() {
  group('Vec2 / Matrix3', () {
    test('rotation about point', () {
      expect(const Vec2(2, 1).rotate(math.pi / 2, const Vec2(1, 1)), closeVec(const Vec2(1, 2)));
    });
    test('compose and invert', () {
      final m = Matrix3.translation(const Vec2(5, -3)) * Matrix3.rotation(0.7) * Matrix3.scaling(2);
      const p = Vec2(1.25, -4.5);
      expect(m.inverted().transform(m.transform(p)), closeVec(p));
    });
    test('mirror across diagonal', () {
      final m = Matrix3.mirror(Vec2.zero, const Vec2(1, 1));
      expect(m.transform(const Vec2(3, 0)), closeVec(const Vec2(0, 3)));
      expect(m.isReflection, isTrue);
    });
  });

  group('angles', () {
    test('sweep and containment', () {
      expect(ccwSweep(degToRad(350), degToRad(10)), closeTo(degToRad(20), 1e-12));
      expect(angleInSweep(0, degToRad(350), degToRad(10)), isTrue);
      expect(angleInSweep(math.pi, degToRad(350), degToRad(10)), isFalse);
    });
  });

  group('curves', () {
    test('arc bbox includes quadrant', () {
      const arc = Arc2(Vec2.zero, 2, 0, math.pi);
      final b = arc.bbox;
      expect(b.maxY, closeTo(2, 1e-12));
      expect(b.minY, closeTo(0, 1e-12));
    });
    test('arc transform with mirror keeps endpoints', () {
      const arc = Arc2(Vec2(1, 1), 1, 0, math.pi / 2);
      final m = Matrix3.mirror(Vec2.zero, const Vec2(0, 1));
      final t = arc.transform(m);
      final ends = {t.start, t.end};
      expect(ends.any((p) => p.equals(m.transform(arc.start))), isTrue);
      expect(ends.any((p) => p.equals(m.transform(arc.end))), isTrue);
      expect(t.midpoint, closeVec(m.transform(arc.midpoint)));
    });
    test('polyline bulge semicircle', () {
      final pl = Polyline2([const PolyVertex(Vec2(0, 0), 1), const PolyVertex(Vec2(2, 0))]);
      expect(pl.length, closeTo(math.pi, 1e-12));
      expect(pl.pointAt(0.5), closeVec(const Vec2(1, -1)));
      expect(pl.bbox.minY, closeTo(-1, 1e-12));
    });
    test('polyline area of square with arc side', () {
      final sq = Polyline2.fromPoints(
          const [Vec2(0, 0), Vec2(1, 0), Vec2(1, 1), Vec2(0, 1)], closed: true);
      expect(sq.signedArea, closeTo(1, 1e-12));
      expect(sq.reversed().signedArea, closeTo(-1, 1e-12));
    });
    test('polyline reversed preserves geometry', () {
      final pl = Polyline2([
        const PolyVertex(Vec2(0, 0), 0.5),
        const PolyVertex(Vec2(3, 0)),
        const PolyVertex(Vec2(3, 3)),
      ]);
      final r = pl.reversed();
      for (final t in [0.1, 0.3, 0.6, 0.9]) {
        expect(r.pointAt(1 - t), closeVec(pl.pointAt(t), 1e-9));
      }
    });
    test('polyline subCurve keeps arc', () {
      final pl = Polyline2([const PolyVertex(Vec2(0, 0), 1), const PolyVertex(Vec2(2, 0))]);
      final sub = pl.subCurve(0, 0.5);
      expect(sub.end, closeVec(const Vec2(1, -1)));
      expect(sub.length, closeTo(math.pi / 2, 1e-9));
    });
    test('ellipse point and closest param', () {
      const e = Ellipse2(Vec2(1, 1), Vec2(3, 0), 0.5);
      expect(e.pointAt(0.25), closeVec(const Vec2(1, 2.5)));
      expect(e.closestPoint(const Vec2(1, 5)), closeVec(const Vec2(1, 2.5), 1e-7));
    });
    test('spline endpoints interpolated when clamped', () {
      final s = Spline2.clampedUniform(3, const [Vec2(0, 0), Vec2(1, 2), Vec2(3, 2), Vec2(4, 0)]);
      expect(s.start, closeVec(Vec2.zero));
      expect(s.end, closeVec(const Vec2(4, 0)));
      expect(s.pointAt(0.5), closeVec(const Vec2(2, 1.5)));
    });
  });

  group('intersections', () {
    test('line-line', () {
      final x = intersectCurves(const Line2(Vec2(0, 0), Vec2(2, 2)), const Line2(Vec2(0, 2), Vec2(2, 0)));
      expect(x, [closeVec(const Vec2(1, 1))]);
    });
    test('segments not touching unless extended', () {
      const a = Line2(Vec2(0, 0), Vec2(1, 0)), b = Line2(Vec2(3, -1), Vec2(3, 1));
      expect(intersectCurves(a, b), isEmpty);
      expect(intersectCurves(a, b, extendA: true), [closeVec(const Vec2(3, 0))]);
    });
    test('line-circle', () {
      final x = intersectCurves(const Line2(Vec2(-5, 0), Vec2(5, 0)), const Circle2(Vec2.zero, 2));
      expect(x.length, 2);
      expect(x, containsAll([closeVec(const Vec2(-2, 0)), closeVec(const Vec2(2, 0))]));
    });
    test('line-arc filters by sweep', () {
      final x = intersectCurves(const Line2(Vec2(-5, 0), Vec2(5, 0)), const Arc2(Vec2.zero, 2, -0.5, 0.5));
      expect(x, [closeVec(const Vec2(2, 0))]);
    });
    test('circle-circle', () {
      final x = intersectCurves(const Circle2(Vec2.zero, 5), const Circle2(Vec2(8, 0), 5));
      expect(x, containsAll([closeVec(const Vec2(4, 3)), closeVec(const Vec2(4, -3))]));
    });
    test('line-ellipse refined to 1e-9', () {
      const e = Ellipse2(Vec2.zero, Vec2(4, 0), 0.5);
      final x = intersectCurves(const Line2(Vec2(0, -5), Vec2(0, 5)), e);
      expect(x, containsAll([closeVec(const Vec2(0, 2)), closeVec(const Vec2(0, -2))]));
    });
    test('polyline with arc vs line', () {
      final pl = Polyline2([const PolyVertex(Vec2(0, 0), 1), const PolyVertex(Vec2(2, 0))]);
      final x = intersectCurves(pl, const Line2(Vec2(1, -5), Vec2(1, 5)));
      expect(x, [closeVec(const Vec2(1, -1))]);
    });
  });

  group('offset', () {
    test('line offset toward side point', () {
      final o = offsetCurve(const Line2(Vec2(0, 0), Vec2(10, 0)), 2, const Vec2(5, -1)) as Line2;
      expect(o.a, closeVec(const Vec2(0, -2)));
    });
    test('circle offset inward', () {
      final o = offsetCurve(const Circle2(Vec2.zero, 5), 2, const Vec2(1, 0)) as Circle2;
      expect(o.radius, closeTo(3, 1e-12));
    });
    test('closed square offset outward', () {
      final sq = Polyline2.fromPoints(
          const [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(0, 10)], closed: true);
      final o = offsetCurve(sq, 1, const Vec2(-5, 5)) as Polyline2;
      expect(o.signedArea.abs(), closeTo(144, 1e-9));
      expect(o.vertices.first.point, closeVec(const Vec2(-1, -1)));
    });
    test('polyline with arc offset', () {
      final pl = Polyline2([
        const PolyVertex(Vec2(0, 0)),
        const PolyVertex(Vec2(10, 0), 1),
        const PolyVertex(Vec2(10, 10)),
        const PolyVertex(Vec2(0, 10)),
      ]);
      final o = offsetPolyline(pl, 1)!;
      expect(o.vertices[1].point, closeVec(const Vec2(10, 1)));
      expect(o.vertices[2].point, closeVec(const Vec2(10, 9)));
    });
  });

  group('construct', () {
    test('circle from 3 points', () {
      final c = circleFrom3Points(const Vec2(1, 0), const Vec2(0, 1), const Vec2(-1, 0))!;
      expect(c.center, closeVec(Vec2.zero));
      expect(c.radius, closeTo(1, 1e-12));
    });
    test('arc from 3 points direction', () {
      final a = arcFrom3Points(const Vec2(1, 0), const Vec2(0, -1), const Vec2(-1, 0))!;
      expect(a.containsAngle(-math.pi / 2), isTrue);
      expect(a.containsAngle(math.pi / 2), isFalse);
    });
    test('tangent points', () {
      final t = tangentPoints(const Circle2(Vec2.zero, 1), const Vec2(2, 0));
      for (final p in t) {
        expect((p - const Vec2(2, 0)).dot(p), closeTo(0, 1e-12));
      }
    });
    test('TTR between two lines', () {
      final c = circleTangentTangentRadius(const Line2(Vec2(0, 0), Vec2(10, 0)), const Vec2(3, 0),
          const Line2(Vec2(0, 0), Vec2(0, 10)), const Vec2(0, 3), 2)!;
      expect(c.center, closeVec(const Vec2(2, 2)));
    });
    test('fillet perpendicular lines', () {
      final f = filletLines(const Line2(Vec2(0, 0), Vec2(10, 0)), const Vec2(8, 0),
          const Line2(Vec2(5, -5), Vec2(5, 10)), const Vec2(5, 8), 1)!;
      expect(f.arc!.center, closeVec(const Vec2(6, 1)));
      expect(f.line1.b, closeVec(const Vec2(6, 0)));
      expect(f.line2.b, closeVec(const Vec2(5, 1)));
      expect(f.arc!.sweep, closeTo(math.pi / 2, 1e-12));
    });
  });

  group('rtree', () {
    test('insert, search, remove many', () {
      final t = RTree<int>();
      final rnd = math.Random(1);
      final boxes = <int, BBox2>{};
      for (var i = 0; i < 2000; i++) {
        final x = rnd.nextDouble() * 1000, y = rnd.nextDouble() * 1000;
        boxes[i] = BBox2(x, y, x + rnd.nextDouble() * 10, y + rnd.nextDouble() * 10);
        t.insert(i, boxes[i]!);
      }
      for (var i = 0; i < 2000; i += 3) {
        expect(t.remove(i), isTrue);
        boxes.remove(i);
      }
      const q = BBox2(200, 200, 400, 400);
      final expected = boxes.entries.where((e) => e.value.intersects(q)).map((e) => e.key).toSet();
      expect(t.search(q).toSet(), expected);
      expect(t.length, boxes.length);
    });
  });
}
