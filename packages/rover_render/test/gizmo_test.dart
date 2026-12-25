
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_render/rover_render.dart';
import 'package:rover_render/src/gizmo.dart';

CommandSession sessionWith(Drawing d) => CommandSession(d, registry: createDefaultRegistry());

void main() {
  const view = ViewTransform(center: Vec2(50, 0), scale: 2, size: Size(400, 300));

  (Drawing, CommandSession, Handle) lineSetup() {
    final d = Drawing.create();
    late Handle h;
    d.transaction((tx) => h = tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(100, 0, 0))).handle);
    final s = sessionWith(d)..select([h]);
    return (d, s, h);
  }

  test('move gizmo drags the selection along an axis arrow', () {
    final (d, s, h) = lineSetup();
    s.gizmoMode = GizmoMode.move;
    final g = TransformGizmo()..update(s, view);
    // X arrow runs from anchor (50,0) → screen (200,150), tip at +80px.
    final grab = view.worldToScreen3(const Vec3(70, 0, 0)); // on the arrow line
    final handle = g.hitAt(grab, s, view);
    expect(handle?.axis, 0, reason: 'X arrow');

    g.begin(handle!, grab, s, view);
    g.dragTo(view.worldToScreen3(const Vec3(90, 0, 0)), s, view);
    expect(g.feedback, contains('20'));
    // The transform is applied to the live entity during the drag.
    expect((d[h]! as LineEntity).start, const Vec3(20, 0, 0));
    g.end(s);

    final line = d[h]! as LineEntity;
    expect(line.start, const Vec3(20, 0, 0));
    expect(line.end, const Vec3(120, 0, 0));
  });

  test('cancel restores the pre-drag entities', () {
    final (d, s, h) = lineSetup();
    s.gizmoMode = GizmoMode.move;
    final g = TransformGizmo()..update(s, view);
    final grab = view.worldToScreen3(const Vec3(70, 0, 0));
    g.begin(g.hitAt(grab, s, view)!, grab, s, view);
    g.dragTo(view.worldToScreen3(const Vec3(90, 0, 0)), s, view);
    expect((d[h]! as LineEntity).start.x, 20);
    g.cancel(s);
    expect((d[h]! as LineEntity).start, const Vec3(0, 0, 0));
  });

  test('move gizmo exposes only X and Y in a 2D view', () {
    final (d, s, _) = lineSetup();
    s.gizmoMode = GizmoMode.move;
    final g = TransformGizmo()..update(s, view);
    // Probe everywhere the Z arrow would be: no axis-2 handle exists.
    for (var dy = -100; dy <= 100; dy += 5) {
      final h = g.hitAt(Offset(200, 150 + dy.toDouble()), s, view);
      expect(h?.axis, isNot(2));
    }
    d.dispose();
  });

  test('rotate gizmo inner ring rotates freely, outer snaps to 15°', () {
    final (d, s, h) = lineSetup();
    s.gizmoMode = GizmoMode.rotate;
    final g = TransformGizmo()..update(s, view);
    // Inner ring radius = 52px * 0.5px-units = 26 world; Z ring (2D → axis 2).
    final grab = view.worldToScreen3(const Vec3(76, 0, 0));
    final handle = g.hitAt(grab, s, view);
    expect(handle?.axis, 2, reason: '2D ring is the Z axis');
    expect(handle?.snap, isFalse, reason: 'inner ring');

    g.begin(handle!, grab, s, view);
    // Rotate ~23° → free rotation keeps it exact.
    final a = 23 * math.pi / 180;
    g.dragTo(view.worldToScreen3(Vec3(50 + 26 * math.cos(a), 26 * math.sin(a), 0)), s, view);
    g.end(s);
    final line = d[h]! as LineEntity;
    expect(line.start.y, closeTo(-50 * math.sin(a), 1e-9));
    expect(line.start.x, closeTo(50 - 50 * math.cos(a), 1e-9));

    // Outer ring: 33 world radius; a ~20° drag snaps to 15°.
    final d2 = Drawing.create();
    late Handle h2;
    d2.transaction((tx) => h2 = tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(100, 0, 0))).handle);
    final s2 = sessionWith(d2)
      ..select([h2])
      ..gizmoMode = GizmoMode.rotate;
    final g2 = TransformGizmo()..update(s2, view);
    final grab2 = view.worldToScreen3(const Vec3(83, 0, 0));
    final hnd = g2.hitAt(grab2, s2, view);
    expect(hnd?.snap, isTrue, reason: 'outer ring');
    g2.begin(hnd!, grab2, s2, view);
    final a2 = 20 * math.pi / 180;
    g2.dragTo(view.worldToScreen3(Vec3(50 + 33 * math.cos(a2), 33 * math.sin(a2), 0)), s2, view);
    expect(g2.feedback, contains('15'));
    g2.end(s2);
    final snap = 15 * math.pi / 180;
    final line2 = d2[h2]! as LineEntity;
    expect(line2.start.x, closeTo(50 - 50 * math.cos(snap), 1e-9));
  });

  testWidgets('viewport routes a gizmo drag to the selection', (tester) async {
    final d = Drawing.create();
    late Handle h;
    d.transaction((tx) => h = tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(100, 0, 0))).handle);
    final s = sessionWith(d)..select([h]);
    s.gizmoMode = GizmoMode.move;
    final c = ViewController(d);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(width: 400, height: 300, child: CadViewport(session: s, controller: c)))));
    await tester.pump();

    final origin = tester.getTopLeft(find.byType(CadViewport));
    // Anchor is the bbox centre; grab a point on the X arrow.
    final anchor = c.view.worldToScreen3(const Vec3(50, 0, 0));
    final grab = origin + anchor + const Offset(60, 0);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: grab);
    await gesture.moveTo(grab);
    await tester.pump();
    await gesture.down(grab);
    await tester.pump();
    await gesture.moveTo(grab + const Offset(40, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    final dx = 40 / c.view.scale;
    final line = d[h]! as LineEntity;
    expect(line.start.x, closeTo(dx, 1e-9));
    expect(line.end.x, closeTo(100 + dx, 1e-9));
    expect(line.start.y, 0);
  });
}
