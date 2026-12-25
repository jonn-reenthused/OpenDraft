import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_render/rover_render.dart';

void main() {
  const view = ViewTransform(center: Vec2(50, 0), scale: 2, size: Size(400, 300));

  // Face normal +X: the face plane is the YZ screen plane in the 2D view,
  // so the drill axis (−X) runs along the screen and every drag resolves.
  DrillTool tool() => DrillTool(
        pos: const Vec3(0, 50, 0),
        normal: const Vec3(1, 0, 0),
        bbox: const BBox3(Vec3(-10, 40, -5), Vec3(0, 60, 5)),
      );

  group('DrillTool', () {
    test('moveTo projects onto the face plane', () {
      final t = tool()..moveTo(const Vec3(4, 55, 3));
      expect(t.pos, const Vec3(0, 55, 3));
    });

    test('tiltTo leans the axis toward the drag point', () {
      final t = tool();
      t.tiltTo(Vec3(0, 50 + t.arm, 0));
      expect(t.tilt, closeTo(math.pi / 4, 1e-9));
      expect(t.axis.y, greaterThan(0));
      // Back at the entry point the drill squares up again.
      t.tiltTo(t.pos);
      expect(t.axis, const Vec3(-1, 0, 0));
    });

    test('radiusTo sets the bit diameter', () {
      final t = tool()..radiusTo(const Vec3(0, 58, 0));
      expect(t.dia, closeTo(16, 1e-9));
    });

    test('exitLen is where the axis ray leaves the bounding box', () {
      expect(tool().exitLen, closeTo(10, 1e-9));
    });

    test('depthTo clamps and snaps past the far side to through', () {
      final t = tool();
      t.depthTo(4);
      expect(t.depth, 4);
      t.depthTo(10.5);
      expect(t.depth, 0); // through
    });

    test('ghost is two rings plus four generators', () {
      final g = tool().ghost();
      expect(g, hasLength(6));
      expect(g[0], hasLength(17));
    });
  });

  group('DrillToolGizmo', () {
    test('hitAt finds the center handle at the entry point', () {
      final g = DrillToolGizmo(tool());
      expect(g.hitAt(view.worldToScreen3(const Vec3(0, 50, 0)), view), DrillHandle.center);
      expect(g.hitAt(view.worldToScreen3(const Vec3(0, 80, 0)), view), isNull);
    });

    test('dragging the center handle slides the hole on the face plane', () {
      final t = tool();
      final g = DrillToolGizmo(t);
      final grab = view.worldToScreen3(t.pos);
      g.begin(g.hitAt(grab, view)!, grab, view);
      g.dragTo(view.worldToScreen3(const Vec3(0, 55, 2)), view);
      // A 2D view only addresses XY; the point lands on the face plane.
      expect(t.pos, const Vec3(0, 55, 0));
      g.end();
    });

    test('dragging the tilt stub leans the drill axis', () {
      final t = tool();
      final g = DrillToolGizmo(t);
      final tip = view.worldToScreen3(t.tiltHandle);
      expect(g.hitAt(tip, view), DrillHandle.tilt);
      g.begin(DrillHandle.tilt, tip, view);
      g.dragTo(view.worldToScreen3(Vec3(0, 50 + t.arm, 0)), view);
      expect(t.tilt, closeTo(math.pi / 4, 1e-9));
      expect(g.feedback, contains('45'));
      g.end();
    });

    test('dragging the bottom cap sets the depth', () {
      final t = tool();
      final g = DrillToolGizmo(t);
      g.begin(DrillHandle.depth, view.worldToScreen3(t.depthHandle), view);
      g.dragTo(view.worldToScreen3(t.pos + t.axis * 4), view);
      expect(t.depth, closeTo(4, 1e-9));
      g.end();
    });

    test('dragging the rim sets the bit diameter', () {
      final t = tool();
      final g = DrillToolGizmo(t);
      g.begin(DrillHandle.rim, view.worldToScreen3(t.rimHandle), view);
      g.dragTo(view.worldToScreen3(const Vec3(0, 60, 0)), view);
      expect(t.dia, closeTo(20, 1e-9));
      g.end();
    });

    test('a click off the handles lands the hole under the cursor', () {
      final t = tool();
      final g = DrillToolGizmo(t);
      final s = CommandSession(Drawing.create(), registry: createDefaultRegistry());
      g.tap(view.worldToScreen3(const Vec3(0, 58, 0)), s, view);
      expect(t.pos, const Vec3(0, 58, 0));
    });
  });
  group('MitreTool', () {
    // Top face (normal +Z): the face plane is the view plane, so drags in
    // XY reach every blade direction. Edge datum = +X.
    MitreTool tool() => MitreTool(
          pos: const Vec3(50, 30, 10),
          normal: const Vec3(0, 0, 1),
          edge: const Vec3(1, 0, 0),
          bbox: const BBox3(Vec3(0, 0, 0), Vec3(100, 100, 10)),
          centroid: const Vec3(50, 50, 5),
          angle: 0,
        );

    test('blade at 0° is vertical and the section is a rectangle', () {
      final t = tool();
      expect(t.blade, const Vec3(0, -1, 0));
      expect(t.section(), hasLength(4));
    });

    test('angleTo swings the blade to the drag direction', () {
      final t = tool()..angleTo(const Vec3(55, 35, 10));
      expect(radToDeg(t.angle), closeTo(45, 1e-9));
      expect(t.section(), hasLength(4));
    });

    test('side flips the kept half', () {
      final t = tool();
      expect(t.side, -1, reason: 'centroid is on the -blade side');
      t.flipSide = true;
      expect(t.side, 1);
    });
  });

  group('MitreToolGizmo', () {
    MitreTool tool() => MitreTool(
          pos: const Vec3(50, 30, 10),
          normal: const Vec3(0, 0, 1),
          edge: const Vec3(1, 0, 0),
          bbox: const BBox3(Vec3(0, 0, 0), Vec3(100, 100, 10)),
          centroid: const Vec3(50, 50, 5),
        );

    test('dragging the trace handle sets the angle', () {
      final t = tool();
      final g = MitreToolGizmo(t);
      final tip = view.worldToScreen3(t.angleHandle);
      expect(g.hitAt(tip, view), MitreHandle.angle);
      g.begin(MitreHandle.angle, tip, view);
      g.dragTo(view.worldToScreen3(const Vec3(55, 35, 0)), view);
      expect(radToDeg(t.angle), closeTo(45, 1e-9));
      expect(g.feedback, contains('45'));
      g.end();
    });

    test('dragging the center handle moves the pivot on the face plane', () {
      final t = tool();
      final g = MitreToolGizmo(t);
      final grab = view.worldToScreen3(t.pos);
      g.begin(g.hitAt(grab, view)!, grab, view);
      g.dragTo(view.worldToScreen3(const Vec3(50, 55, 0)), view);
      expect(t.pos, const Vec3(50, 55, 10));
      g.end();
    });
  });

  group('RouterTool', () {
    // Top face: channel along +X on the z=10 plane.
    RouterTool tool() => RouterTool(
          a: const Vec3(40, 30, 10),
          b: const Vec3(60, 30, 10),
          normal: const Vec3(0, 0, 1),
          bbox: const BBox3(Vec3(0, 0, 0), Vec3(100, 100, 10)),
        );

    test('setting pos translates the whole channel', () {
      final t = tool()..pos = const Vec3(45, 35, 10);
      expect(t.a, const Vec3(45, 35, 10));
      expect(t.b, const Vec3(65, 35, 10));
    });

    test('moveTo projects the translation onto the face plane', () {
      final t = tool()..moveTo(const Vec3(45, 35, 0));
      expect(t.a, const Vec3(45, 35, 10));
      expect(t.b, const Vec3(65, 35, 10));
    });

    test('radiusTo sets the bit diameter', () {
      final t = tool()..radiusTo(const Vec3(40, 38, 10));
      expect(t.dia, closeTo(16, 1e-9));
    });

    test('ghost is two rects, four walls, and the centerline', () {
      expect(tool().ghost(), hasLength(7));
    });
  });

  group('RouterToolGizmo', () {
    RouterTool tool() => RouterTool(
          a: const Vec3(40, 30, 10),
          b: const Vec3(60, 30, 10),
          normal: const Vec3(0, 0, 1),
          bbox: const BBox3(Vec3(0, 0, 0), Vec3(100, 100, 10)),
        );

    test('dragging an endpoint moves it independently', () {
      final t = tool();
      final g = RouterToolGizmo(t);
      final grab = view.worldToScreen3(t.b);
      expect(g.hitAt(grab, view), RouterHandle.end);
      g.begin(RouterHandle.end, grab, view);
      g.dragTo(view.worldToScreen3(const Vec3(70, 45, 0)), view);
      expect(t.b, const Vec3(70, 45, 10));
      expect(t.a, const Vec3(40, 30, 10));
      g.end();
    });

    test('dragging the rim sets the bit diameter', () {
      final t = tool();
      final g = RouterToolGizmo(t);
      g.begin(RouterHandle.rim, view.worldToScreen3(t.rimHandle), view);
      g.dragTo(view.worldToScreen3(const Vec3(40, 38, 0)), view);
      expect(t.dia, closeTo(16, 1e-9));
      g.end();
    });
  });


  group('PlaneTool', () {
    PlaneTool tool() => PlaneTool(
          pos: const Vec3(50, 50, 0),
          normal: const Vec3(0, 0, 1),
          bbox: const BBox3(Vec3(0, 0, -10), Vec3(100, 100, 10)),
          centroid: const Vec3(50, 50, 0),
        );

    test('section is the plane footprint through the union box', () {
      final s = tool().section();
      expect(s, hasLength(4));
      // XY plane at z=0 through a box of z -10..10: a 100x100 quad.
      expect(s.every((p) => p.z.abs() < 1e-9), isTrue);
    });

    test('moveTo slides the origin within the plane', () {
      final t = tool()..moveTo(const Vec3(30, 40, 7));
      expect(t.pos, const Vec3(30, 40, 0));
    });

    test('tiltToward leans the normal off its drag-start base', () {
      final t = tool();
      const base = Vec3(0, 0, 1);
      t.tiltToward(Vec3(50 + t.arm, 50, 0), base);
      expect(t.normal.z, closeTo(math.sqrt1_2, 1e-9), reason: 'leaned 45°');
      t.tiltToward(t.pos, base);
      expect(t.normal, base);
    });

    test('slideBy pushes the plane along its normal', () {
      final t = tool()..slideBy(3);
      expect(t.pos, const Vec3(50, 50, 3));
    });

    test('adoptFace sets position, normal, and clears flip', () {
      final t = tool()
        ..flipSide = true
        ..adoptFace(const Vec3(10, 10, 5), const Vec3(1, 0, 0));
      expect(t.pos, const Vec3(10, 10, 5));
      expect(t.normal, const Vec3(1, 0, 0));
      expect(t.flipSide, isFalse);
    });
  });

  group('PlaneToolGizmo', () {
    PlaneTool tool() => PlaneTool(
          pos: const Vec3(50, 50, 0),
          normal: const Vec3(0, 0, 1),
          bbox: const BBox3(Vec3(0, 0, -10), Vec3(100, 100, 10)),
          centroid: const Vec3(50, 50, 0),
        );

    test('center handle slides the pivot within the plane', () {
      final t = tool();
      final g = PlaneToolGizmo(t);
      final grab = view.worldToScreen3(t.centerHandle);
      expect(g.hitAt(grab, view), PlaneHandle.center);
      g.begin(PlaneHandle.center, grab, view);
      g.dragTo(view.worldToScreen3(const Vec3(20, 30, 8)), view);
      expect(t.pos, const Vec3(20, 30, 0));
      g.end();
    });

    test('shaft drag slides the plane along its normal', () {
      final t = tool();
      final g = PlaneToolGizmo(t);
      // Normal +Z is off-plane in the 2D view... use a Y normal instead.
      t.normal = const Vec3(0, 1, 0);
      final mid = view.worldToScreen3(t.pos + t.normal * (t.arm / 2));
      expect(g.hitAt(mid, view), PlaneHandle.slide);
      g.begin(PlaneHandle.slide, mid, view);
      g.dragTo(view.worldToScreen3(t.pos + t.normal * (t.arm / 2 + 6)), view);
      expect(t.pos.y, closeTo(56, 1e-9));
      expect(t.pos.x, closeTo(50, 1e-9));
      expect(t.pos.z, closeTo(0, 1e-9));
      g.end();
    });

    test('tilt tip leans the normal', () {
      final t = tool();
      final g = PlaneToolGizmo(t);
      g.begin(PlaneHandle.tilt, view.worldToScreen3(t.tiltHandle), view);
      g.dragTo(view.worldToScreen3(Vec3(50 + t.arm, 50, 0)), view);
      expect(t.normal.x, greaterThan(0.5));
      g.end();
    });
  });

}
