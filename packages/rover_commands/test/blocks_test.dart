import 'dart:math' as math;

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

void main() {
  late Drawing d;
  late CommandSession s;
  setUp(() {
    d = Drawing.create();
    s = CommandSession(d, registry: createDefaultRegistry())..settings.osnap = false;
  });

  Future<void> makeDoor() async {
    await s.script(['LINE', '0,0', '0,900', '']);
    await s.script(['ARC', 'C', '0,0', '900,0', '0,900']);
    await s.script(['ATTDEF', '', 'NUMBER', 'Door number', 'D?', '0,-100', '50', '0']);
    await s.script(['BLOCK', 'DOOR', '0,0', 'ALL', '', '']);
  }

  test('BLOCK converts selection into a block reference', () async {
    await makeDoor();
    final b = d.block('DOOR')!;
    expect(d.blockEntities(b).map((e) => e.dxfType).toSet(), {'LINE', 'ARC', 'ATTDEF'});
    final ins = d.modelSpaceEntities.single as InsertEntity;
    expect(ins.blockName, 'DOOR');
    expect(ins.attributes.single.props.value, 'D?');
    // One undo restores the original objects.
    await s.script(['U']);
    expect(d.modelSpaceEntities.map((e) => e.dxfType).toSet(), {'LINE', 'ARC', 'ATTDEF'});
  });

  test('INSERT with scale, rotation, and attribute values', () async {
    await makeDoor();
    await s.script(['INSERT', 'DOOR', '1000,0', '0.5', '90', 'D7']);
    final ins = d.modelSpaceEntities.whereType<InsertEntity>().last;
    expect(ins.scale.x, 0.5);
    expect(ins.rotation, closeTo(math.pi / 2, 1e-12));
    final a = ins.attributes.single;
    expect(a.props.value, 'D7');
    // Attribute definition at (0,-100) maps through the insert transform.
    expect(a.props.insertion.xy.equals(const Vec2(1050, 0), 1e-9), isTrue);
    final line = d.explodeInsert(ins).whereType<LineEntity>().single;
    expect(line.end.xy.equals(const Vec2(550, 0), 1e-9), isTrue);
  });

  test('ATTEDIT changes values; MOVE carries attributes', () async {
    await makeDoor();
    final ins = d.modelSpaceEntities.single as InsertEntity;
    s.pixelSize = 1;
    await s.script(['ATTEDIT', '0,450', 'D42']);
    expect((d[ins.handle] as InsertEntity).attributes.single.props.value, 'D42');
    await s.script(['MOVE', 'ALL', '', '0,0', '100,0']);
    final moved = d[ins.handle] as InsertEntity;
    expect(moved.attributes.single.props.insertion.x, closeTo(100, 1e-9));
    expect(moved.attributes.single.handle, ins.attributes.single.handle);
  });

  test('redefining a block updates existing references', () async {
    await makeDoor();
    await s.script(['CIRCLE', '5000,0', '10']);
    await s.script(['BLOCK', 'DOOR', 'Y', '5000,0', 'L', '', 'Retain']);
    expect(d.blockEntities(d.block('DOOR')!).single, isA<CircleEntity>());
    final ins = d.modelSpaceEntities.whereType<InsertEntity>().single;
    expect(d.curvesOf(ins).single.bbox.width, closeTo(20, 1e-9));
    expect(d.query(const BBox2(-5, -5, 5, 5)), contains(predicate<Entity>((e) => e.handle == ins.handle)));
  });
}
