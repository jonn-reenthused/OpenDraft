import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

GeometryProp prop(Entity e, String label) =>
    geometryProps(e).firstWhere((p) => p.label == label, orElse: () => throw StateError('no prop $label'));

void main() {
  group('geometryProps', () {
    test('circle: radius, diameter, circumference, area stay consistent', () {
      final c = const CircleEntity(Vec3(1, 2, 0), 5);
      expect(prop(c, 'Radius').value, 5);
      expect(prop(c, 'Diameter').value, 10);
      expect(prop(c, 'Area').value, closeTo(math.pi * 25, 1e-9));

      final byDiam = prop(c, 'Diameter').set!(20) as CircleEntity;
      expect(byDiam.radius, 10);
      final byArea = prop(c, 'Area').set!(math.pi * 16) as CircleEntity;
      expect(byArea.radius, closeTo(4, 1e-9));
      final byCirc = prop(c, 'Circumference').set!(math.pi * 20) as CircleEntity;
      expect(byCirc.radius, 10);
      // Rejects non-positive values.
      expect(prop(c, 'Radius').set!(0), isNull);
      expect(prop(c, 'Radius').set!(-3), isNull);
      final moved = prop(c, 'Center X').set!(9) as CircleEntity;
      expect(moved.center, const Vec3(9, 2, 0));
    });

    test('line: length and angle edits preserve the start point', () {
      final l = const LineEntity(Vec3(0, 0, 0), Vec3(3, 4, 0));
      expect(prop(l, 'Length').value, 5);
      final shrunk = prop(l, 'Length').set!(10) as LineEntity;
      expect(shrunk.start, Vec3.zero);
      expect(shrunk.end.xy, closeVec(const Vec2(6, 8)));
      final turned = prop(l, 'Angle').set!(90) as LineEntity;
      expect(turned.end.xy, closeVec(const Vec2(0, 5)));
      final e = prop(l, 'End Y').set!(7) as LineEntity;
      expect(e.end, const Vec3(3, 7, 0));
    });

    test('arc: angle and length edits', () {
      final a = const ArcEntity(Vec3.zero, 2, 0, math.pi / 2);
      final closed = prop(a, 'Total angle').set!(180) as ArcEntity;
      expect(closed.endAngle, closeTo(math.pi, 1e-12));
      final longer = prop(a, 'Arc length').set!(2 * math.pi) as ArcEntity;
      expect(longer.endAngle, closeTo(math.pi, 1e-12));
      expect(prop(a, 'Radius').set!(0), isNull);
    });

    test('ellipse: major/minor radius edits', () {
      final e = const EllipseEntity(Vec3.zero, Vec3(4, 0, 0), 0.5);
      final wider = prop(e, 'Major radius').set!(8) as EllipseEntity;
      expect(wider.majorAxis.length, 8);
      expect(wider.ratio, 0.5);
      final taller = prop(e, 'Minor radius').set!(4) as EllipseEntity;
      expect(taller.ratio, 1);
      // Full ellipses have no angle props.
      expect(geometryProps(e).where((p) => p.label == 'Start angle'), isEmpty);
      final arc = const EllipseEntity(Vec3.zero, Vec3(4, 0, 0), 0.5, 0, math.pi);
      expect(prop(arc, 'Start angle').value, 0);
    });

    test('lwpolyline: elevation and global width', () {
      final pl = LwPolylineEntity.fromPolyline(
          Polyline2.fromPoints([Vec2.zero, const Vec2(10, 0), const Vec2(10, 10)], closed: true));
      final raised = prop(pl, 'Elevation').set!(3) as LwPolylineEntity;
      expect(raised.elevation, 3);
      final thick = prop(pl, 'Global width').set!(0.5) as LwPolylineEntity;
      expect(thick.constantWidth, 0.5);
      expect(prop(pl, 'Area').text, '50');
      expect(prop(pl, 'Closed').text, 'Yes');
    });

    test('insert: scale and rotation', () {
      final ins = InsertEntity('B', const Vec3(1, 1, 0));
      final scaled = prop(ins, 'Scale X').set!(2) as InsertEntity;
      expect(scaled.scale.x, 2);
      final rot = prop(ins, 'Rotation').set!(45) as InsertEntity;
      expect(rot.rotation, closeTo(math.pi / 4, 1e-12));
      expect(prop(ins, 'Block').text, 'B');
    });

    test('text and mtext: height and rotation', () {
      final t = const TextEntity(TextProps(insertion: Vec3.zero, height: 2.5, value: 'hi'));
      final taller = prop(t, 'Height').set!(5) as TextEntity;
      expect(taller.props.height, 5);
      expect(prop(t, 'Height').set!(0), isNull);
      final m = const MTextEntity(insertion: Vec3.zero, text: 'a\\Pb', height: 3, width: 40);
      expect(prop(m, 'Width').value, 40);
      final narrower = prop(m, 'Width').set!(20) as MTextEntity;
      expect(narrower.width, 20);
    });

    test('hatch: angle and scale transforms keep pattern lines in sync', () {
      final h = HatchEntity.withPattern(
          [Polyline2.fromPoints([Vec2.zero, const Vec2(10, 0), const Vec2(10, 10), const Vec2(0, 10)], closed: true)],
          'ANSI31');
      final rotated = prop(h, 'Pattern angle').set!(45) as HatchEntity;
      expect(rotated.patternAngle, closeTo(math.pi / 4, 1e-12));
      expect(rotated.patternLines.single.angle, closeTo(normalizeAngle(math.pi / 4 + degToRad(45)), 1e-9));
      final scaled = prop(h, 'Pattern scale').set!(2) as HatchEntity;
      expect(scaled.patternLines.single.offset.length, closeTo(h.patternLines.single.offset.length * 2, 1e-9));
      expect(prop(h, 'Pattern scale').set!(0), isNull);
    });

    test('viewport and region expose sizes', () {
      final vp = const ViewportEntity(center: Vec3.zero, width: 100, height: 50, viewHeight: 100);
      final wider = prop(vp, 'Width').set!(200) as ViewportEntity;
      expect(wider.width, 200);
      final r = RegionEntity(
          [Polyline2.fromPoints([Vec2.zero, const Vec2(2, 0), const Vec2(2, 2), const Vec2(0, 2)], closed: true)]);
      expect(prop(r, 'Area').text, '4');
    });

    test('unsupported types have no geometry props', () {
      expect(geometryProps(SplineEntity(degree: 3, knots: const [], controlPoints: const [])), isEmpty);
    });
  });
}

Matcher closeVec(Vec2 v, [double tol = 1e-9]) => predicate<Vec2>(
    (p) => (p.x - v.x).abs() <= tol && (p.y - v.y).abs() <= tol, 'close to $v');
