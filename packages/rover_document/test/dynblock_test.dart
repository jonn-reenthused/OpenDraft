import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

/// A 900-wide door: leaf line, swing arc, frame; with width, flip,
/// visibility, and lookup parameters.
(Drawing, BlockDef, Map<String, Handle>) door() {
  final d = Drawing.create();
  final rec = d.transaction((tx) => tx.putRecord(const BlockRecord(name: 'DOOR')));
  final h = <String, Handle>{};
  d.transaction((tx) {
    tx.putBlock(BlockDef(name: 'DOOR', recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next()));
    h['frame'] = tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(900, 0, 0)), owner: rec.handle).handle;
    h['leaf'] = tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(0, 900, 0)), owner: rec.handle).handle;
    h['swing'] = tx.add(const ArcEntity(Vec3(0, 0, 0), 900, 0, math.pi / 2), owner: rec.handle).handle;
    h['tag'] = tx.add(const AttDefEntity(TextProps(insertion: Vec3(450, -100, 0), value: 'D?'), tag: 'NUM'), owner: rec.handle).handle;
    h['label'] = tx.add(const TextEntity(TextProps(insertion: Vec3(0, -200, 0), value: 'FIRE')), owner: rec.handle).handle;
  });
  final b = d.block('DOOR')!;
  String hx(String k) => h[k]!.hex;
  final def = DynamicBlockDef(params: [
    const LinearParam('Width', Vec2(0, 0), Vec2(900, 0), values: ValueSet(increment: 100, min: 600, max: 1200)),
    const FlipParam('Hinge', Vec2(450, -1), Vec2(450, 1)),
    VisibilityParam('Rating', const Vec2(0, -300), states: const ['Standard', 'Fire'], hidden: {
      'Standard': {hx('label')},
    }),
    const LookupParam('Size', Vec2(0, -400), rows: [
      LookupRow('Narrow', {'Width': 700.0}),
      LookupRow('Wide', {'Width': 1100.0, 'Rating': 'Fire'}),
    ]),
  ], actions: [
    DynAction(DynActionType.stretch, 'Width', {hx('frame'), hx('tag')}, frame: const BBox2(800, -150, 1000, 50)),
    DynAction(DynActionType.scale, 'Width', {hx('leaf'), hx('swing')}),
    DynAction(DynActionType.flip, 'Hinge', {hx('frame'), hx('leaf'), hx('swing')}),
  ]);
  d.transaction((tx) => tx.setDynamicDef(b, def));
  return (d, b, h);
}

void main() {
  test('definition encodes and decodes', () {
    final (d, b, _) = door();
    final def = d.dynamicDef(b)!;
    final again = DynamicBlockDef.decode(def.encode());
    expect(again.encode(), def.encode());
    expect(again.params.map((p) => p.name), ['Width', 'Hinge', 'Rating', 'Size']);
    expect(def.defaults, {'Width': 900.0, 'Hinge': false, 'Rating': 'Standard', 'Size': ''});
  });

  test('value sets snap and clamp; lookup rows set parameters', () {
    final (d, b, _) = door();
    final def = d.dynamicDef(b)!;
    expect(def.resolve({'Width': 1234.0, 'Size': ''})['Width'], 1200.0);
    expect(def.resolve({'Width': 849.0, 'Size': ''})['Width'], 800.0);
    final wide = def.resolve({'Size': 'Wide'});
    expect(wide['Width'], 1100.0);
    expect(wide['Rating'], 'Fire');
  });

  test('evaluation: stretch, scale, flip, visibility', () {
    final (d, b, h) = door();
    final def = d.dynamicDef(b)!;
    final ents = d.blockEntities(b).toList();
    Entity get(DynEvaluation ev, String k) => ev.entities.firstWhere((e) => e.handle == h[k]);
    final ev = def.evaluate(ents, {'Width': 1000.0, 'Size': ''});
    expect((get(ev, 'frame') as LineEntity).end.x, 1000);
    expect((get(ev, 'tag') as AttDefEntity).props.insertion.x, 450, reason: 'tag outside stretch frame');
    expect((get(ev, 'leaf') as LineEntity).end.y, closeTo(1000, 1e-9));
    expect((get(ev, 'swing') as ArcEntity).radius, closeTo(1000, 1e-9));
    expect(ev.entities.any((e) => e.handle == h['label']), isFalse, reason: 'hidden in Standard');
    expect(ev.grips.firstWhere((g) => g.param.name == 'Width').position, const Vec2(1000, 0));
    final flipped = def.evaluate(ents, {'Hinge': true, 'Rating': 'Fire', 'Size': ''});
    expect((get(flipped, 'leaf') as LineEntity).start.x, closeTo(900, 1e-9));
    expect(flipped.entities.any((e) => e.handle == h['label']), isTrue);
  });

  test('updating an instance makes a *U block, keeps attributes, and is undoable', () {
    final (d, b, _) = door();
    final ins = d.transaction((tx) => tx.add(InsertEntity('DOOR', const Vec3(5000, 0, 0), attributes: const [
          AttribEntity(TextProps(insertion: Vec3(5450, -100, 0), value: 'D1'), tag: 'NUM'),
        ])));
    expect(d.isDynamic(ins), isTrue);
    expect(d.dynamicValues(ins)['Width'], 900.0);
    final up = d.transaction((tx) => tx.updateDynamic(ins, {'Width': 1200.0}));
    expect(up.blockName, startsWith('*U'));
    expect(d.dynamicBase(up)!.name, 'DOOR');
    expect(d.dynamicValues(up)['Width'], 1200.0);
    expect(up.attributes.single.props.value, 'D1');
    final frame = d.curvesOf(up).whereType<Line2>().firstWhere((l) => l.a.y == 0 && l.b.y == 0);
    expect(frame.length, closeTo(1200, 1e-9));
    // Back to defaults references the base block again.
    final back = d.transaction((tx) => tx.updateDynamic(up, {'Width': 900.0}));
    expect(back.blockName, 'DOOR');
    d.undo();
    expect((d[ins.handle]! as InsertEntity).blockName, up.blockName);
    d.undo();
    expect((d[ins.handle]! as InsertEntity).blockName, 'DOOR');
  });
}
