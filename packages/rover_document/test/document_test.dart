import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

void main() {
  late Drawing d;
  setUp(() => d = Drawing.create());

  test('standard content', () {
    expect(d.layer('0'), isNotNull);
    expect(d.linetype('Continuous'), isNotNull);
    expect(d.block('*Model_Space'), isNotNull);
    expect(d.modelSpaceRecord.layout.isNone, isFalse);
    expect(d.objects.where((o) => o.type == 'LAYOUT').length, 2);
  });

  test('add assigns handle and owner, indexes entity', () {
    final e = d.transaction((tx) => tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(10, 10, 0))));
    expect(e.handle.isNone, isFalse);
    expect(e.owner, d.modelSpace);
    expect(d.query(const BBox2(4, 4, 6, 6)).single.handle, e.handle);
    expect(d.modelSpaceEntities.length, 1);
  });

  test('undo / redo restores entities, order, and index', () {
    late LineEntity a, b;
    d.transaction((tx) {
      a = tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(1, 0, 0)));
      b = tx.add(const LineEntity(Vec3(0, 1, 0), Vec3(1, 1, 0)));
    }, name: 'LINE');
    d.transaction((tx) => tx.erase(a.handle), name: 'ERASE');
    expect(d.modelSpaceEntities.map((e) => e.handle), [b.handle]);
    expect(d.undo(), isTrue);
    expect(d.modelSpaceEntities.map((e) => e.handle), [a.handle, b.handle]);
    expect(d.query(const BBox2(0.4, -0.1, 0.6, 0.1)).length, 1);
    d.undo();
    expect(d.entityCount, 0);
    expect(d.query(const BBox2(-10, -10, 10, 10)), isEmpty);
    d.redo();
    d.redo();
    expect(d.modelSpaceEntities.map((e) => e.handle), [b.handle]);
    expect(d.canRedo, isFalse);
  });

  test('exception rolls back transaction', () {
    expect(
        () => d.transaction((tx) {
              tx.add(const PointEntity(Vec3(1, 1, 0)));
              throw StateError('boom');
            }),
        throwsStateError);
    expect(d.entityCount, 0);
    expect(d.canUndo, isFalse);
  });

  test('change events', () {
    final events = <DrawingChange>[];
    d.changes.listen(events.add);
    final e = d.transaction((tx) => tx.add(const CircleEntity(Vec3(0, 0, 0), 5)));
    d.transaction((tx) => tx.replace(CircleEntity(e.center, 6, e.common)));
    d.undo();
    expect(events[0].added, {e.handle});
    expect(events[1].modified, {e.handle});
    expect(events[2].modified, {e.handle});
    expect((d[e.handle]! as CircleEntity).radius, 5);
  });

  test('layer edits are undoable and affect visibility', () {
    d.transaction((tx) => tx.putRecord(const LayerRecord(name: 'Walls', color: AcColor.red)));
    final e = d.transaction((tx) => tx.add(const LineEntity(Vec3.zero, Vec3(1, 0, 0), EntityCommon(layer: 'Walls'))));
    expect(d.effectiveColor(e), AcColor.red);
    d.transaction((tx) => tx.putRecord(d.layer('walls')!.copyWith(on: false)));
    expect(d.isVisible(e), isFalse);
    d.undo();
    expect(d.isVisible(e), isTrue);
    d.transaction((tx) => tx.putRecord(d.layer('Walls')!.copyWith(locked: true, frozen: true)));
    expect(d.isLayerLocked('Walls'), isTrue);
    expect(d.layer('Walls')!.frozen, isTrue);
  });

  test('rename layer moves entities', () {
    d.transaction((tx) => tx.putRecord(const LayerRecord(name: 'A')));
    final e = d.transaction((tx) => tx.add(const PointEntity(Vec3.zero, EntityCommon(layer: 'A'))));
    d.transaction((tx) => tx.renameLayer('A', 'B'));
    expect(d[e.handle]!.layer, 'B');
    expect(d.layer('A'), isNull);
    d.undo();
    expect(d[e.handle]!.layer, 'A');
    expect(d.layer('B'), isNull);
  });

  test('insert explode and bbox', () {
    final rec = d.transaction((tx) => tx.putRecord(const BlockRecord(name: 'BOLT')));
    d.transaction((tx) {
      tx.putBlock(BlockDef(name: 'BOLT', recordHandle: rec.handle, beginHandle: d.handles.next(),
          endHandle: d.handles.next(), basePoint: const Vec3(1, 0, 0)));
      tx.add(const LineEntity(Vec3(1, 0, 0), Vec3(2, 0, 0)), owner: rec.handle);
    });
    final ins = d.transaction((tx) =>
        tx.add(InsertEntity('BOLT', const Vec3(10, 10, 0), rotation: math.pi / 2, scale: const Vec3(2, 2, 1))));
    final parts = d.explodeInsert(ins);
    final l = parts.single as LineEntity;
    expect(l.start.xy.equals(const Vec2(10, 10)), isTrue);
    expect(l.end.xy.equals(const Vec2(10, 12)), isTrue);
    expect(d.bboxOf(ins).maxY, closeTo(12, 1e-9));
    expect(d.query(const BBox2(9.9, 11, 10.1, 11.5)).single.handle, ins.handle);
  });

  test('insert mirror transform matches exploded geometry', () {
    final rec = d.transaction((tx) => tx.putRecord(const BlockRecord(name: 'B')));
    d.transaction((tx) {
      tx.putBlock(BlockDef(name: 'B', recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next()));
      tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(3, 1, 0)), owner: rec.handle);
    });
    final ins = d.transaction((tx) => tx.add(InsertEntity('B', const Vec3(5, 5, 0), rotation: 0.3)));
    final m = Matrix3.mirror(const Vec2(0, 0), const Vec2(1, 2));
    final expected = (d.explodeInsert(ins).single as LineEntity).transform(m);
    final mirrored = ins.transform(m);
    final got = d.explodeInsert(mirrored).single as LineEntity;
    expect(got.start.xy.equals(expected.start.xy, 1e-9), isTrue);
    expect(got.end.xy.equals(expected.end.xy, 1e-9), isTrue);
  });

  test('undo groups merge transactions', () {
    d.beginUndoGroup('LINE');
    d.transaction((tx) => tx.add(const PointEntity(Vec3(0, 0, 0))));
    d.transaction((tx) => tx.add(const PointEntity(Vec3(1, 0, 0))));
    d.endUndoGroup();
    d.transaction((tx) => tx.add(const PointEntity(Vec3(2, 0, 0))));
    expect(d.entityCount, 3);
    d.undo();
    expect(d.entityCount, 2);
    expect(d.undoName, 'LINE');
    d.undo();
    expect(d.entityCount, 0);
    d.redo();
    expect(d.entityCount, 2);
  });

  test('app data is undoable and transaction hooks join the undo step', () {
    final seen = <Set<Handle>>[];
    d.transactionHooks.add((tx) {
      seen.add(tx.touched);
      if (tx.touched.isNotEmpty) tx.setAppData('count', '${d.entityCount}');
    });
    d.transaction((tx) => tx.add(const PointEntity(Vec3(0, 0, 0))));
    expect(d.appData['count'], '1');
    expect(seen.single, hasLength(1));
    d.undo();
    expect(d.appData['count'], isNull);
    expect(d.entityCount, 0);
  });

  test('rover xdata round trip keeps other apps', () {
    const c = EntityCommon(xdata: [RawTag(1001, 'OTHER'), RawTag(1000, 'keep')]);
    final long = 'x' * 600;
    final c2 = withRoverXdata(c, {'dyn': long, 'v': '1'});
    expect(roverXdata(c2), {'dyn': long, 'v': '1'});
    expect(appXdata(c2.xdata, 'OTHER'), [const RawTag(1000, 'keep')]);
    expect(roverXdata(withRoverXdata(c2, {})), isEmpty);
    expect(appXdata(withRoverXdata(c2, {}).xdata, 'OTHER'), isNotNull);
  });

  test('aci colors', () {
    expect(aciToRgb(1), 0xFF0000);
    expect(aciToRgb(10), 0xFF0000);
    expect(aciToRgb(250), 0x333333);
  });
}
