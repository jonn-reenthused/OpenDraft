import 'dart:math' as math;

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_constraints/rover_constraints.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_dxf/rover_dxf.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

void main() {
  late Drawing d;
  late CommandSession s;
  setUp(() {
    d = Drawing.create();
    final reg = createDefaultRegistry();
    registerConstraintCommands(reg);
    s = CommandSession(d, registry: reg)..settings.osnap = false;
    s.pixelSize = 0.1;
    ConstraintEnforcer.of(d);
  });

  List<LineEntity> lines() => d.modelSpaceEntities.whereType<LineEntity>().toList();
  LwPolylineEntity pline() => d.modelSpaceEntities.whereType<LwPolylineEntity>().single;

  bool isRect(LwPolylineEntity p) {
    final v = [for (final x in p.vertices) x.point];
    for (var i = 0; i < 4; i++) {
      final a = v[i], b = v[(i + 1) % 4], c = v[(i + 2) % 4];
      if (((b - a).normalized.dot((c - b).normalized)).abs() > 1e-6) return false;
    }
    return true;
  }

  test('horizontal constraint moves both endpoints minimally', () async {
    await s.script(['LINE', '0,0', '10,2', '']);
    await s.script(['GCH', '5,1']);
    final l = lines().single;
    expect(l.start.y, closeTo(l.end.y, 1e-9));
    expect(l.start.y, closeTo(1, 1e-6), reason: 'minimal change splits the difference');
    expect(d.constraintSet.constraints.single.type, ConstraintType.horizontal);
  });

  test('coincident, perpendicular, equal on separate lines', () async {
    await s.script(['LINE', '0,0', '10,0', '']);
    await s.script(['LINE', '10.5,0.5', '11,9', '']);
    await s.script(['GCCO', '9.9,0', '10.5,0.6']);
    String mid(int i) {
      final m = lines()[i].line.pointAt(0.4);
      return '${m.x},${m.y}';
    }

    await s.script(['GCPE', mid(0), mid(1)]);
    await s.script(['GCE', mid(0), mid(1)]);
    final ls = lines();
    expect(ls[1].start.xy.equals(ls[0].end.xy, 1e-7), isTrue);
    final u0 = ls[0].line.direction, u1 = ls[1].line.direction;
    expect(u0.dot(u1).abs(), lessThan(1e-6));
    expect(ls[0].line.length, closeTo(ls[1].line.length, 1e-6));
  });

  test('tangent and concentric with circles', () async {
    await s.script(['LINE', '-20,6', '20,6', '']);
    await s.script(['CIRCLE', '0,0', '5']);
    await s.script(['GCT', '0,6', '5,0']);
    final c = d.modelSpaceEntities.whereType<CircleEntity>().single;
    final l = lines().single;
    expect(l.line.perpendicularFoot(c.center.xy).distanceTo(c.center.xy), closeTo(c.radius, 1e-6));
    await s.script(['CIRCLE', '1,1', '2']);
    final c1 = d.modelSpaceEntities.whereType<CircleEntity>().first;
    final top = c1.center.xy + Vec2(0, c1.radius);
    await s.script(['GCCN', '${top.x},${top.y}', '3,1']);
    final cs = d.modelSpaceEntities.whereType<CircleEntity>().toList();
    expect(cs[0].center.xy.equals(cs[1].center.xy, 1e-6), isTrue);
  });

  test('AUTOCONSTRAIN a rectangle, then a width dimension drives it', () async {
    await s.script(['REC', '0,0', '100,50']);
    await s.script(['AUTOCONSTRAIN', 'ALL', '']);
    expect(d.constraintSet.constraints.map((c) => c.type).toSet(), {ConstraintType.horizontal, ConstraintType.vertical});
    await s.script(['GCF', '0,0']);
    await s.script(['DCHORIZONTAL', '0,0', '100,0', '50,-10', '120']);
    var p = pline();
    expect(p.polyline.bbox.width, closeTo(120, 1e-6));
    expect(p.vertices.first.point.equals(Vec2.zero, 1e-6), isTrue, reason: 'fixed corner stays');
    expect(isRect(p), isTrue);
    // Expressions: a user parameter drives the width.
    await s.script(['PARAMETERS', 'New', 'w', '200']);
    await s.script(['PARAMETERS', 'Edit', 'd1', 'w / 2 + 30']);
    p = pline();
    expect(p.polyline.bbox.width, closeTo(130, 1e-6));
    await s.script(['PARAMETERS', 'Edit', 'w', '300']);
    expect(pline().polyline.bbox.width, closeTo(180, 1e-6));
    // Undo restores the previous width in one step.
    await s.script(['U']);
    expect(pline().polyline.bbox.width, closeTo(130, 1e-6));
  });

  test('grip editing a constrained rectangle keeps it rectangular', () async {
    await s.script(['REC', '0,0', '100,50']);
    await s.script(['AUTOCONSTRAIN', 'ALL', '']);
    final p0 = pline();
    s.select([p0.handle]);
    await s.click(const Vec2(100, 50));
    expect(s.activeCommand?.name, 'GRIPEDIT');
    await s.script(['140,80']);
    final p = pline();
    expect(isRect(p), isTrue);
    expect(p.vertices[2].point.equals(const Vec2(140, 80), 1e-3), isTrue, reason: 'dragged vertex is anchored');
  });

  test('conflicting constraints are rejected and rolled back', () async {
    await s.script(['LINE', '0,0', '10,0', '']);
    await s.script(['GCF', '2.5,0']);
    await s.script(['DCALIGNED', 'O', '2.5,0', '5,-5', '20']);
    expect(s.history.last, contains('cannot be satisfied'));
    expect(d.constraintSet.constraints, hasLength(1));
    expect(lines().single.line.length, closeTo(10, 1e-9));
  });

  test('dimensional radius and angle; erasing removes constraints', () async {
    await s.script(['CIRCLE', '0,0', '5']);
    await s.script(['DCRADIUS', '5,0', '8,8', '7.5']);
    expect(d.modelSpaceEntities.whereType<CircleEntity>().single.radius, closeTo(7.5, 1e-7));
    await s.script(['LINE', '20,0', '40,0', '']);
    await s.script(['LINE', '20,0', '30,10', '']);
    await s.script(['GCCO', '20.1,0', '20.1,0.1']);
    await s.script(['GCF', '30,0']);
    await s.script(['DCANGULAR', '30,0', '25,5', '30,5', '30']);
    final ls = lines();
    final ang = math.atan2(ls[0].line.direction.cross(ls[1].line.direction), ls[0].line.direction.dot(ls[1].line.direction));
    expect(ang.abs() * 180 / math.pi, closeTo(30, 1e-6));
    await s.script(['ERASE', '0,7.5', '']);
    expect(d.constraintSet.constraints.any((c) => c.type == ConstraintType.dimRadius), isFalse);
  });

  test('glyphs and DXF round trip', () async {
    await s.script(['REC', '0,0', '100,50']);
    await s.script(['AUTOCONSTRAIN', 'ALL', '']);
    await s.script(['DCHORIZONTAL', '0,0', '100,0', '50,-10', '100']);
    final glyphs = constraintGlyphs(d, d.modelSpace);
    expect(glyphs.map((g) => g.label), containsAll(['H', 'V', 'd1=100']));
    final r = readDxf(writeDxf(d));
    expect(r.constraintSet.encode(), d.constraintSet.encode());
    expect(r.constraintSet.parameters.evaluate()['d1'], 100);
  });
}
