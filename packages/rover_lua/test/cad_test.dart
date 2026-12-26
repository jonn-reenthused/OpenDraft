import 'dart:io';
import 'dart:math' as math;

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_lua/rover_lua.dart';
import 'package:rover_modeling/rover_modeling.dart';
import 'package:rover_occt/rover_occt.dart';
import 'package:test/test.dart';

void main() {
  late Drawing d;
  late CommandSession s;
  late LuaPluginHost host;

  final skip = OcctKernel.available ? null : 'OpenCascade not built';

  setUp(() {
    d = Drawing.create();
    s = CommandSession(d, registry: createDefaultRegistry())..settings.osnap = false;
    host = LuaPluginHost(registry: s.registry, sessionProvider: () => s)..attach(d);
  });
  tearDown(() => host.dispose());

  /// Runs [src] as a one-shot script; the returned future completes when the
  /// command finishes.
  Future<void> run(String src) => host.runInSession(s, src, name: 'test');

  List<Solid3dEntity> solids() => d.modelSpaceEntities.whereType<Solid3dEntity>().where((e) => !e.common.invisible).toList();
  double volume(Entity e) => shapeOf(e as Solid3dEntity).mass.volume;

  test('box/cylinder/sphere/torus produce solids with feature recipes', () async {
    await run('''
      local cad = rover.cad
      cad.box{ size = {10, 20, 5} }
      cad.cylinder{ r = 3, h = 10, at = {30, 0, 0} }
      cad.sphere{ r = 4, at = {50, 0, 0} }
      cad.torus{ r = 10, tube = 2, at = {70, 0, 0} }
      cad.wedge{ size = {8, 6, 4}, at = {90, 0, 0} }
    ''');
    final es = solids();
    expect(es, hasLength(5));
    final byOp = {for (final e in es) featureRecipe(e)!.op: e};
    expect(byOp.keys, {'box', 'cylinder', 'sphere', 'torus', 'wedge'});
    expect(volume(byOp['box']!), closeTo(1000, 1));
    expect(volume(byOp['cylinder']!), closeTo(math.pi * 9 * 10, 1));
    expect(volume(byOp['sphere']!), closeTo(4 / 3 * math.pi * 64, 1));
    // Box is a corner primitive; sphere is centered on `at`.
    expect(byOp['box']!.bbox3.min.z, closeTo(0, 1e-9));
    expect(byOp['sphere']!.bbox3.center.z, closeTo(0, 1e-3));
    expect(byOp['sphere']!.bbox3.center.x, closeTo(50, 1e-3));
  }, skip: skip);

  test('cone via r1/r2 and center=true placement', () async {
    await run('''
      rover.cad.cylinder{ r1 = 4, r2 = 1, h = 10, center = true }
    ''');
    final e = solids().single;
    expect(featureRecipe(e)!.op, 'cone');
    expect(featureRecipe(e)!.params, [4.0, 1.0, 10.0]);
    expect(e.bbox3.center.z, closeTo(0, 1e-9));
    expect(volume(e), closeTo(math.pi * 10 / 3 * (16 + 4 + 1), 1));
  }, skip: skip);

  test('difference consumes operands into a subtract feature', () async {
    await run('''
      local cad = rover.cad
      local plate = cad.box{ size = {20, 20, 5} }
      local hole = cad.cylinder{ r = 4, h = 10, at = {10, 10, -2.5} }
      cad.difference{ plate, hole }
    ''');
    expect(solids(), hasLength(1));
    final all = d.modelSpaceEntities.whereType<Solid3dEntity>().toList();
    expect(all, hasLength(3));
    final result = all.firstWhere((e) => !e.common.invisible);
    expect(isFeatureConsumed(all.firstWhere((e) => e.common.invisible && e != result)), isTrue);
    final r = featureRecipe(result)!;
    expect(r.op, 'subtract');
    expect(r.sources, hasLength(2));
    expect(r.params, [1.0]);
    expect(volume(result), closeTo(2000 - math.pi * 16 * 5, 1));
  }, skip: skip);

  test('union and intersect', () async {
    await run('''
      local cad = rover.cad
      local a = cad.box{ size = {10, 10, 10} }
      local b = cad.box{ size = {10, 10, 10} }
      cad.move(b, {5, 0, 0})
      local u = cad.union{ a, b }
      local c = cad.box{ size = {10, 10, 10} }
      cad.move(c, {5, 0, 0})
      local d = cad.box{ size = {10, 10, 10} }
      cad.intersection{ c, d }
    ''');
    final es = solids();
    expect(es, hasLength(2));
    expect(featureRecipe(es[0])!.op, 'union');
    expect(featureRecipe(es[1])!.op, 'intersect');
    expect(volume(es[0]), closeTo(1500, 1));
    expect(volume(es[1]), closeTo(500, 1));
  }, skip: skip);

  test('move/rotate/scale/copy transform solids', () async {
    await run('''
      local cad = rover.cad
      local a = cad.box{ size = {10, 10, 10} }
      cad.move(a, {0, 0, 100})
      cad.rotate(a, { angle = 90, axis = 'z', origin = {0, 0, 100} })
      local b = cad.copy(a)
      cad.scale(b, { factor = 2 })
    ''');
    final es = solids();
    expect(es, hasLength(2));
    expect(es[0].bbox3.min.z, closeTo(100, 1e-3));
    expect(volume(es[0]), closeTo(1000, 1));
    expect(volume(es[1]), closeTo(8000, 1));
  }, skip: skip);

  test('extrude from a point list and from an entity handle', () async {
    await run('''
      local cad = rover.cad
      cad.extrude({{0, 0}, {10, 0}, {10, 10}, {0, 10}}, { height = 5 })
      local pl = rover.doc.add_polyline({{20, 0}, {30, 0}, {30, 10}, {20, 10}}, true)
      cad.extrude(pl, { height = 3 })
    ''');
    final es = solids();
    expect(es, hasLength(2));
    expect(es.every((e) => featureRecipe(e)!.op == 'extrude'), isTrue);
    expect(es.map(volume).toList()..sort(), [closeTo(300, 1), closeTo(500, 1)]);
    // The auto-created profile is hidden (consumed); the user's pline is not.
    final plines = d.modelSpaceEntities.whereType<LwPolylineEntity>().toList();
    expect(plines, hasLength(2));
    expect(plines.where((p) => p.common.invisible), hasLength(1));
  }, skip: skip);

  test('revolve spins a profile about the axis', () async {
    await run('''
      local cad = rover.cad
      -- A rectangle 5..8 on the X axis revolved 360° about Y → a washer.
      cad.revolve({{5, 0}, {8, 0}, {8, 3}, {5, 3}}, { angle = 360 })
    ''');
    final e = solids().single;
    expect(featureRecipe(e)!.op, 'revolve');
    expect(volume(e), closeTo(math.pi * (64 - 25) * 3, 1));
  }, skip: skip);

  test('polyhedron builds a solid from points and faces', () async {
    await run('''
      -- A unit tetrahedron (faces counter-clockwise from outside).
      rover.cad.polyhedron{
        points = {{0,0,0}, {1,0,0}, {0,1,0}, {0,0,1}},
        faces = {{0,2,1}, {0,1,3}, {0,3,2}, {1,2,3}},
      }
    ''');
    final e = solids().single;
    expect(volume(e), closeTo(1 / 6, 1e-6));
  }, skip: skip);

  test('cad.mass reports volume and centroid', () async {
    await run('''
      local h = rover.cad.box{ size = {10, 10, 10} }
      local m = rover.cad.mass(h)
      rover.ui.message(('V=%.0f COM=%.1f'):format(m.volume, m.com.x))
    ''');
    expect(s.history.any((h) => h.contains('V=1000 COM=5.0')), isTrue);
  }, skip: skip);

  test('consumed solids cannot be reused as operands', () async {
    await run('''
      local cad = rover.cad
      local a = cad.box{ size = {1, 1, 1} }
      local b = cad.box{ size = {1, 1, 1} }
      cad.union{ a, b }
      cad.union{ a, b }
    ''');
    expect(s.history.any((h) => h.contains('consumed')), isTrue);
  }, skip: skip);

  test('empty difference result raises a lua error', () async {
    await run('''
      local cad = rover.cad
      local a = cad.box{ size = {1, 1, 1} }
      local b = cad.box{ size = {2, 2, 2} }
      cad.difference{ a, b }
    ''');
    expect(s.history.any((h) => h.contains('empty')), isTrue);
  }, skip: skip);

  test('script errors surface in the command history', () async {
    await run('rover.cad.bogus()');
    expect(s.history.any((h) => h.contains('bogus')), isTrue);
  });

  test('cad calls need document.write permission', () async {
    host.load(
        const PluginManifest(name: 'noperm', permissions: {'commands'}),
        'rover.command.register("NOBOX", function() rover.cad.box{size={1,1,1}} end)');
    await s.script(['NOBOX']);
    expect(s.history.any((h) => h.contains('document.write')), isTrue);
    expect(solids(), isEmpty);
  }, skip: skip);

  test('LUASCRIPT command runs a .lua file', () async {
    final f = await File('${Directory.systemTemp.path}/luatest_${DateTime.now().microsecondsSinceEpoch}.lua')
        .writeAsString('rover.cad.box{ size = {4, 4, 4} }');
    await s.script(['LUASCRIPT', f.path]);
    expect(solids(), hasLength(1));
    await f.delete();
  }, skip: skip);

  test('scripts can prompt and iterate', () async {
    await run('''
      local c = rover.prompt.point("Center")
      local n = rover.prompt.number("Count", { default = "3" })
      for i = 1, n do
        rover.cad.sphere{ r = 1, at = { c.x + i * 5, c.y, 0 } }
      end
    ''');
    // The script is still waiting on its first prompt — feed it now.
    await s.script(['10,20', '3']);
    expect(solids(), hasLength(3));
    expect(solids().first.bbox3.center.x, closeTo(15, 1e-3));
  }, skip: skip);
}
