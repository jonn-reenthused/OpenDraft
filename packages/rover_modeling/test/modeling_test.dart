import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_dxf/rover_dxf.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_modeling/rover_modeling.dart';
import 'package:rover_occt/rover_occt.dart';
import 'package:test/test.dart';

void main() {
  final skip = OcctKernel.available ? null : 'OpenCascade not built';
  late Drawing d;
  late CommandSession s;
  setUp(() {
    d = Drawing.create();
    final reg = createDefaultRegistry();
    registerModelingCommands(reg);
    s = CommandSession(d, registry: reg)..settings.osnap = false;
    s.pixelSize = 0.05;
  });
  List<Solid3dEntity> solids() =>
      d.modelSpaceEntities.whereType<Solid3dEntity>().where((e) => !e.common.invisible).toList();
  double vol(Solid3dEntity e) => shapeOf(e).mass.volume;
  Matcher closeVec3(Vec3 v, [double tol = 1e-6]) => predicate<Vec3>(
      (p) => (p.x - v.x).abs() <= tol && (p.y - v.y).abs() <= tol && (p.z - v.z).abs() <= tol,
      'close to $v');

  test('regions and 2D booleans (no kernel needed)', () async {
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['CIRCLE', '10,5', '3']);
    await s.script(['REGION', 'ALL', '']);
    final regions = d.modelSpaceEntities.whereType<RegionEntity>().toList();
    expect(regions, hasLength(2));
    expect(d.modelSpaceEntities.whereType<LwPolylineEntity>(), isEmpty, reason: 'originals deleted');
    await s.script(['SUBTRACT', '0,5', '', '13,5', '']);
    final r = d.modelSpaceEntities.whereType<RegionEntity>().single;
    expect(r.area, closeTo(100 - math.pi * 9 / 2, 1e-9));
    await s.script(['MASSPROP', 'ALL', '']);
    expect(s.history.any((l) => l.contains('Area:') && l.contains((100 - math.pi * 4.5).toStringAsFixed(4))), isTrue);
    await s.script(['U']);
    expect(d.modelSpaceEntities.whereType<RegionEntity>(), hasLength(2));
  });

  test('2D booleans work directly on closed objects', () async {
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['CIRCLE', '10,5', '3']);
    await s.script(['SUBTRACT', '0,5', '', '13,5', '']);
    var r = d.modelSpaceEntities.whereType<RegionEntity>().single;
    expect(r.area, closeTo(100 - math.pi * 9 / 2, 1e-6), reason: 'rectangle minus circle');
    expect(d.modelSpaceEntities.whereType<LwPolylineEntity>(), isEmpty, reason: 'sources consumed');
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['CIRCLE', '10,5', '3']);
    await s.script(['UNION', 'ALL', '']);
    r = d.modelSpaceEntities.whereType<RegionEntity>().single;
    expect(r.area, closeTo(100 + math.pi * 9 / 2, 1e-6), reason: 'rectangle plus circle half-overlap');
    // Open objects are rejected.
    await s.script(['LINE', '0,0', '5,5', '']);
    await s.script(['INTERSECT', 'ALL', '']);
    expect(s.history.any((l) => l.contains('closed objects')), isTrue);
  });

  test('primitives and booleans', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['CYLINDER', '5,5', '2', '20']);
    expect(solids(), hasLength(2));
    expect(vol(solids().first), closeTo(1000, 1e-6));
    await s.script(['SUBTRACT', '0,0.01', '', '7,5', '']);
    expect(vol(solids().single), closeTo(1000 - math.pi * 4 * 10, 1e-6));
    await s.script(['SPHERE', '20,0', '3']);
    await s.script(['UNION', 'ALL', '']);
    expect(solids(), hasLength(1));
    expect(vol(solids().single), closeTo(1000 - math.pi * 40 + 4 / 3 * math.pi * 27, 1e-5));
    await s.script(['BOX', '0,0', 'C', '4']);
    await s.script(['WEDGE', '30,0', '40,4', '6']);
    expect(vol(solids().last), closeTo(120, 1e-6));
    await s.script(['CONE', '50,0', '3', 'H', '9']);
    await s.script(['TORUS', '70,0', '10', '2']);
    expect(solids(), hasLength(5));
  }, skip: skip);

  test('extrude (incl. region with hole and taper), revolve, fillet edge', () async {
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['CIRCLE', '5,5', '2']);
    await s.script(['REGION', 'ALL', '']);
    await s.script(['SUBTRACT', '0,5', '', '7,5', '']);
    await s.script(['EXTRUDE', 'ALL', '', '5']);
    expect(vol(solids().single), closeTo((100 - math.pi * 4) * 5, 1e-6));
    await s.script(['ERASE', 'ALL', '']);
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['EXTRUDE', 'L', '', 'T', '45', '2']);
    expect(vol(solids().single), closeTo(2 / 3 * (100 + 36 + 60), 1e-6));
    await s.script(['ERASE', 'ALL', '']);
    await s.script(['REC', '5,0', '7,2']);
    await s.script(['REVOLVE', 'L', '', '0,0', '0,10', '360']);
    // Revolving about the Y axis in the XY plane.
    expect(vol(solids().single), closeTo(math.pi * (49 - 25) * 2, 1e-6));
    await s.script(['ERASE', 'ALL', '']);
    await s.script(['BOX', '0,0', '10,10', '10']);
    final before = solids().single;
    expect(before.edgeIds, isNotEmpty);
    await s.script(['FILLETEDGE', 'R', '1', '10,5', '']);
    expect(vol(solids().single), lessThan(1000));
    expect(vol(solids().single), greaterThan(990));
    // Deleting the fillet result releases its consumed box; erase twice.
    await s.script(['ERASE', 'ALL', '']);
    await s.script(['ERASE', 'ALL', '']);
    await s.script(['BOX', '0,0', '10,10', '10']);
    // A bare number at the edge prompt sets the radius directly.
    await s.script(['FILLETEDGE', '10,5', '2', '']);
    expect(vol(solids().single), lessThan(1000));
    expect(vol(solids().single), greaterThan(980));
  }, skip: skip);

  test('BOX Length option accepts signed dimensions', () async {
    await s.script(['BOX', '0,0', 'L', '10', '20', '5']);
    expect(vol(solids().single), closeTo(1000, 1e-6));
    expect(solids().single.bbox3.min, closeVec3(Vec3.zero));
    // Negative length/width extend the box into -X/-Y.
    await s.script(['BOX', '0,0', 'L', '-4', '-6', '2']);
    expect(vol(solids().last), closeTo(48, 1e-6));
    expect(solids().last.bbox3.min, closeVec3(const Vec3(-4, -6, 0)));
  }, skip: skip);

  test('MASSPROP, STL out/in, STEP export/import, DXF round trip and refresh', () async {
    await s.script(['BOX', '0,0', '10,20', '30']);
    await s.script(['MASSPROP', 'ALL', '']);
    expect(s.history.any((l) => l.contains('Volume:') && l.contains('6000.0000')), isTrue);
    final dir = Directory.systemTemp.createTempSync('rover_model');
    final stl = '${dir.path}/box.stl';
    await s.script(['STLOUT', 'ALL', '', 'Yes', stl]);
    final mesh = decodeStl(File(stl).readAsBytesSync());
    expect(mesh.volume, closeTo(6000, 1e-3));
    expect(mesh.isClosed, isTrue);
    await s.script(['EXPORT3D', 'ALL', '', '${dir.path}/box.step']);
    await s.script(['IMPORT3D', '${dir.path}/box.step']);
    await s.script(['IMPORT3D', stl]);
    // A watertight STL imports as a real solid, not a mesh entity.
    expect(solids(), hasLength(3));
    expect(d.modelSpaceEntities.whereType<MeshEntity>(), isEmpty);
    final back = readDxf(writeDxf(d));
    final solid = back.modelSpaceEntities.whereType<Solid3dEntity>().first;
    expect(solid.edgeIds, isEmpty);
    expect(refreshSolids(back), 3);
    expect(back.modelSpaceEntities.whereType<Solid3dEntity>().first.edgeIds, isNotEmpty);
    expect(vol(back.modelSpaceEntities.whereType<Solid3dEntity>().first), closeTo(6000, 1e-6));
    dir.deleteSync(recursive: true);
  }, skip: skip);

  test('3MF export/import round trip (no kernel needed)', () async {
    final dir = Directory.systemTemp.createTempSync('rover_3mf');
    final path = '${dir.path}/tri.3mf';
    // A tetrahedron mesh.
    d.transaction((tx) => tx.add(MeshEntity(Mesh3.fromTriangles(
      [const Vec3(0, 0, 0), const Vec3(10, 0, 0), const Vec3(0, 10, 0), const Vec3(0, 0, 10)],
      [0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3]))));
    await s.script(['EXPORT3D', 'ALL', '', path]);
    await s.script(['IMPORT3D', path]);
    final meshes = d.modelSpaceEntities.whereType<MeshEntity>().toList();
    final imported = d.modelSpaceEntities.last;
    // Watertight → solid on kernel platforms, mesh entity otherwise.
    if (OcctKernel.available) {
      expect(imported, isA<Solid3dEntity>());
      expect(shapeOf(imported as Solid3dEntity).mass.volume, closeTo(1000 / 6, 1e-3));
    } else {
      expect(meshes, hasLength(2));
      expect((imported as MeshEntity).mesh.triangleCount, 4);
    }
    expect(imported.bbox3.max, closeVec3(const Vec3(10, 10, 10), 1e-6));
    // Model declared in mm read into an inch drawing shrinks coordinates 25.4x.
    final inch = await importFile(path, units: Units.inches);
    expect(inch.single.bbox3.max.x, closeTo(10 / 25.4, 1e-6));
    dir.deleteSync(recursive: true);
  });

  test('3MF with component objects in separate parts (slicer-style)', () async {
    final dir = Directory.systemTemp.createTempSync('rover_3mfc');
    final path = '${dir.path}/comp.3mf';
    final leaf =
        '<model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">'
        '<resources><object id="1" type="model"><mesh>'
        '<vertices><vertex x="0" y="0" z="0"/><vertex x="10" y="0" z="0"/><vertex x="0" y="10" z="0"/></vertices>'
        '<triangles><triangle v1="0" v2="1" v3="2"/></triangles>'
        '</mesh></object></resources></model>';
    final root =
        '<model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" '
        'xmlns:p="http://schemas.microsoft.com/3dmanufacturing/production/2015/06">'
        '<resources><object id="2" type="model"><components>'
        '<component p:path="/3D/Objects/leaf.model" objectid="1" transform="1 0 0 0 1 0 0 0 1 100 0 0"/>'
        '</components></object></resources>'
        '<build><item objectid="2"/></build></model>';
    ArchiveFile f(String name, String text) => ArchiveFile(name, text.length, utf8.encode(text));
    final archive = Archive()
      ..addFile(f('3D/3dmodel.model', root))
      ..addFile(f('3D/Objects/leaf.model', leaf));
    await File(path).writeAsBytes(ZipEncoder().encode(archive));
    final made = await importFile(path);
    final m = (made.single as MeshEntity).mesh;
    expect(m.triangleCount, 1);
    // Component transform translated the triangle +100 in x.
    expect(m.vertex(1), closeVec3(const Vec3(110, 0, 0), 1e-9));
    dir.deleteSync(recursive: true);
  });

  test('F3D import reads Fusion cached meshes (no kernel needed)', () async {
    // tools/fixtures/test.f3d holds a 10x10x10 cube 20mm above the origin.
    final made = await importFile('../../tools/fixtures/test.f3d', units: Units.millimeters);
    expect(made, hasLength(1));
    final e = made.single;
    if (OcctKernel.available) {
      // The ASM B-rep blob decodes to a real solid: 6 planar faces, 12
      // edges, 1000 mm^3 — not a sewn display mesh (that would be 12
      // triangular faces).
      expect(e, isA<Solid3dEntity>());
      final shape = shapeOf(e as Solid3dEntity);
      expect(shape.faceCount, 6);
      expect(shape.edgeCount, 12);
      expect(shape.mass.volume, closeTo(1000, 1e-3));
    } else {
      final mesh = (e as MeshEntity).mesh;
      expect(mesh.triangleCount, 12);
      expect(mesh.edges, hasLength(12));
    }
    final b = e.bbox3;
    expect(b.min, closeVec3(const Vec3(0, 0, 20), 1e-6));
    expect(b.max, closeVec3(const Vec3(10, 10, 30), 1e-6));
    // Centimetre-source data shrinks into an inch drawing.
    final inch = await importFile('../../tools/fixtures/test.f3d', units: Units.inches);
    expect(inch.single.bbox3.max.z, closeTo(30 / 25.4, 1e-6));
  });

  test('ACIS 3DSOLID import: SAT carriers convert to real solids', () {
    final dxf = readDxf(File('../../tools/fixtures/ezdxf_3dsolids.dxf').readAsBytesSync());
    final carriers = dxf.allEntities.whereType<Solid3dEntity>().toList();
    expect(carriers, hasLength(5));
    expect(carriers.every((e) => e.brep.startsWith('SAT:') && e.localMesh.isEmpty), isTrue);
    expect(refreshSolids(dxf), 5);
    for (final e in dxf.allEntities.whereType<Solid3dEntity>()) {
      expect(e.brep.startsWith('SAT:'), isFalse, reason: 'converted to native B-rep');
      expect(e.localMesh.isEmpty, isFalse);
      expect(shapeOf(e).mass.volume, greaterThan(0));
    }
    // Converted solids keep working through the normal round-trip.
    final back = readDxf(writeDxf(dxf));
    expect(back.allEntities.whereType<Solid3dEntity>(), hasLength(5));
  }, skip: skip);


  test('feature recipes: kept profiles drive solids', () async {
    // EXTRUDE keeps its profile and records a recipe on the solid.
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['EXTRUDE', 'L', '', '5']);
    expect(vol(solids().single), closeTo(500, 1e-6));
    final solid = solids().single;
    final recipe = featureRecipe(solid);
    expect(recipe, isNotNull);
    expect(recipe!.op, 'extrude');
    expect(d.modelSpaceEntities.whereType<LwPolylineEntity>(), hasLength(1), reason: 'profile kept as driver');
    // Editing the profile regenerates the solid in the same undo step.
    await s.script(['SCALE', '5,0', '', '0,0', '2']);
    expect(vol(solids().single), closeTo(20 * 20 * 5, 1e-6), reason: '2x profile -> 4x volume');
    // Consumed profiles are not offered to new features: LOFT ALL ignores it.
    await s.script(['CIRCLE', '50,0', '5']);
    await s.script(['CIRCLE', '50,0', '2']);
    await s.script(['MOVE', 'L', '', '0,0,0', '0,0,10']);
    await s.script(['LOFT', 'ALL', '', '']);
    expect(solids().last.bbox3.min.x, closeTo(45, 1e-6), reason: 'loft skipped the consumed profile');
    expect(solids().last.bbox3.max.z, closeTo(10, 1e-6));
  }, skip: skip);

  test('EDITFEATURE re-runs a feature with new parameters', () async {
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['EXTRUDE', 'L', '', '5']);
    await s.script(['EDITFEATURE', '5,5', '10', '0']);
    expect(vol(solids().single), closeTo(1000, 1e-6), reason: 'height 5 -> 10');
    // Deleting a driving profile leaves the solid as-is.
    await s.script(['ERASE', '5,0', '']);
    expect(solids(), hasLength(1));
    expect(d.modelSpaceEntities.whereType<LwPolylineEntity>(), isEmpty);
  }, skip: skip);

  test('primitives record editable feature recipes', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    final box = solids().single;
    expect(featureRecipe(box)?.op, 'box');
    // Resize via EDITFEATURE: length, width, height.
    await s.script(['EDITFEATURE', '5,5', '20', '10', '5']);
    expect(vol(solids().single), closeTo(1000, 1e-6));
    // Moving the box then resizing it keeps the new position.
    await s.script(['MOVE', 'L', '', '0,0,0', '100,0,0']);
    await s.script(['EDITFEATURE', '110,5', '20', '10', '8']);
    final moved = solids().single;
    expect(vol(moved), closeTo(1600, 1e-6));
    expect(moved.bbox3.min.x, closeTo(100, 1e-6), reason: 'placement survives regen');
    // CYLINDER/SPHERE recipes too.
    await s.script(['CYLINDER', '0,50', '5', '10']);
    expect(featureRecipe(solids().last)?.op, 'cylinder');
    await s.script(['EDITFEATURE', '0,52', '4', '20']);
    expect(vol(solids().last), closeTo(math.pi * 16 * 20, 1e-6));
    // A plain solid without a recipe reports it.
    final imp = solidFromShape(OcctShape.box(const Vec3(0, 0, 0), 1, 1, 1));
    d.transaction((tx) => tx.add(imp));
    await s.script(['EDITFEATURE', '0.5,0.5', '']);
    expect(s.history.any((l) => l.contains('no editable feature')), isTrue);
  }, skip: skip);

  test('solid booleans consume sources and record recipes', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['CYLINDER', '5,5', '2', '20']);
    await s.script(['SUBTRACT', '0,0.01', '', '7,5', '']);
    expect(solids(), hasLength(1), reason: 'sources hidden, result added');
    final result = solids().single;
    final r = featureRecipe(result)!;
    expect(r.op, 'subtract');
    expect(r.sources, hasLength(2));
    expect(r.params.single.round(), 1, reason: 'one keep source');
    expect(vol(result), closeTo(1000 - math.pi * 4 * 10, 1e-6));
    // Sources still exist, flagged consumed and invisible.
    final all = d.modelSpaceEntities.whereType<Solid3dEntity>().toList();
    expect(all, hasLength(3));
    expect(all.where(isFeatureConsumed), hasLength(2));
    // Deleting the feature releases (un-hides) its sources.
    await s.script(['ERASE', '1,1', '']);
    expect(solids(), hasLength(2), reason: 'consumed sources restored');
    expect(vol(solids().first), closeTo(1000, 1e-6));
  }, skip: skip);

  test('feature chains regenerate downstream solids', () async {
    // extrude -> union -> shell: edit the profile, everything re-derives.
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['EXTRUDE', 'L', '', '5']);
    await s.script(['BOX', '40,0', '50,10', '5']);
    await s.script(['UNION', '5,5', '45,5', '']);
    expect(solids(), hasLength(1));
    expect(featureRecipe(solids().single)?.op, 'union');
    expect(vol(solids().single), closeTo(500 + 500, 1e-6));
    // Union consumed both solids.
    expect(d.modelSpaceEntities.where(isFeatureConsumed), hasLength(2));
    // Scaling the driving profile rebuilds the extrude, then the union.
    await s.script(['SCALE', '5,0', '', '0,0', '2']);
    expect(vol(solids().single), closeTo(20 * 20 * 5 + 500, 1e-3),
        reason: 'extrude regen chains into the union');
    // EDITFEATURE reaches a hidden mid-chain feature by handle.
    final box = d.modelSpaceEntities
        .whereType<Solid3dEntity>()
        .firstWhere((e) => featureRecipe(e)?.op == 'box');
    expect(box.common.invisible, isTrue);
    await s.script(['EDITFEATURE', 'Handle', box.handle.hex, '20', '10', '10']);
    expect(vol(solids().single), closeTo(20 * 20 * 5 + 20 * 10 * 10, 1e-2),
        reason: 'resized hidden box chains into the union');
    // Undo restores the whole chain in one step.
    await s.script(['U']);
    expect(vol(solids().single), closeTo(2000 + 500, 1e-3));
  }, skip: skip);

  test('shell and slice record recipes', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['SHELL', '5,5', '1', '', '']);
    expect(solids(), hasLength(1));
    expect(vol(solids().single), closeTo(1000 - 512, 1e-3));
    expect(featureRecipe(solids().single)?.op, 'shell');
    expect(d.modelSpaceEntities.where(isFeatureConsumed), hasLength(1),
        reason: 'source box consumed');
    // EDITFEATURE: wall 1 -> 2 on all layers.
    await s.script(['EDITFEATURE', '5,5', '2', '2', '2']);
    expect(vol(solids().single), closeTo(1000 - 216, 1e-3), reason: 'wall 2 -> 6^3 cavity');
    // SLICE 'Both' produces two slice features sharing one consumed source.
    await s.script(['BOX', '20,0', '30,10', '10']);
    await s.script(['SLICE', '25,5', '', 'XY', '0,0,5', 'Both', 'Cut']);
    final halves = solids().where((e) => featureRecipe(e)?.op == 'slice').toList();
    expect(halves, hasLength(2));
    for (final h in halves) {
      expect(vol(h), closeTo(500, 1e-6));
    }
    // Resizing the hidden source regenerates both halves.
    final src = d[featureRecipe(halves.first)!.sources.single]!;
    expect(isFeatureConsumed(src), isTrue);
    await s.script(['EDITFEATURE', 'Handle', src.handle.hex, '10', '10', '20']);
    final vols = solids()
        .where((e) => featureRecipe(e)?.op == 'slice')
        .map(vol)
        .toList()
      ..sort();
    // The regen'd 10x10x20 box, still sliced at z=5 -> 500 + 1500.
    expect(vols, hasLength(2));
    expect(vols[0], closeTo(500, 1e-3));
    expect(vols[1], closeTo(1500, 1e-3));
  }, skip: skip);

  test('fillet edge probes survive upstream regeneration', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['FILLETEDGE', 'R', '1', '10,5', '']);
    final f = solids().single;
    expect(featureRecipe(f)?.op, 'fillet');
    expect(vol(f), lessThan(1000));
    expect(vol(f), greaterThan(990));
    // Resize the consumed box: the fillet's edge probe re-resolves to the
    // grown edge, so the fillet travels with it.
    final src = d[featureRecipe(f)!.sources.single]!;
    await s.script(['EDITFEATURE', 'Handle', src.handle.hex, '10', '10', '20']);
    final f2 = solids().single;
    expect(featureError(f2), isNull);
    expect(f2.bbox3.max.z, closeTo(20, 1e-6));
    expect(vol(f2), closeTo(2000 - (1 - math.pi / 4) * 10, 1e-2), reason: 'r1 fillet on the grown edge');
  }, skip: skip);

  test('failed regeneration marks feat.err and recovers', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['SLICE', '5,5', '', 'XY', '0,0,5', 'Both', 'Cut']);
    final halves = solids().where((e) => featureRecipe(e)?.op == 'slice').toList();
    expect(halves, hasLength(2));
    // Shrink the source below the cutting plane: the top half can't
    // regenerate — it keeps its last geometry and records feat.err.
    final src = d[featureRecipe(halves.first)!.sources.single]!;
    await s.script(['EDITFEATURE', 'Handle', src.handle.hex, '10', '10', '2']);
    final errs = solids().map(featureError).where((e) => e != null).toList();
    expect(errs, hasLength(1));
    expect(vol(solids().firstWhere((e) => featureError(e) != null)), closeTo(500, 1e-3),
        reason: 'failed half keeps its last geometry');
    // Restoring the size regenerates it and clears the error.
    await s.script(['EDITFEATURE', 'Handle', src.handle.hex, '10', '10', '10']);
    expect(solids().where((e) => featureError(e) != null), isEmpty);
    for (final h in solids().where((e) => featureRecipe(e)?.op == 'slice')) {
      expect(vol(h), closeTo(500, 1e-3));
    }
  }, skip: skip);

  test('slice gadget: flip, typed offset, default plane', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    // Cube: default plane bisects the longest axis (x tie-break) at the
    // center; the centroid side wins, so the +x half stays.
    await s.script(['SLICE', 'L', '', 'Cut']);
    expect(solids(), hasLength(1));
    expect(vol(solids().single), closeTo(500, 1e-3));
    expect(solids().single.bbox3.min.x, closeTo(5, 1e-6));
    // Flip keeps the other half.
    await s.script(['BOX', '20,0', '30,10', '10']);
    await s.script(['SLICE', 'L', '', 'Flip', 'Cut']);
    final h2 = solids().last;
    expect(vol(h2), closeTo(500, 1e-3));
    expect(h2.bbox3.max.x, closeTo(25, 1e-6));
    // A YZ keyword plane then a typed number slides it along the normal.
    await s.script(['BOX', '40,0', '50,10', '10']);
    await s.script(['SLICE', 'L', '', 'YZ', '40,0,0', '2', 'Cut']);
    final h3 = solids().last;
    expect(vol(h3), closeTo(800, 1e-3), reason: 'x 42..50 kept');
    expect(h3.bbox3.min.x, closeTo(42, 1e-6));
  }, skip: skip);

  test('moveface records a regenerating feature', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    // Top face down 2 -> 10x10x8.
    await s.script(['MOVEFACE', '5,5', '', '0,0,0', '0,0,-2']);
    expect(solids(), hasLength(1));
    final mf = solids().single;
    expect(featureRecipe(mf)?.op, 'moveface');
    expect(vol(mf), closeTo(800, 1e-3));
    expect(d.modelSpaceEntities.where(isFeatureConsumed), hasLength(1));
    // Resizing the hidden source box re-runs the face move: +20 box, top -2.
    final src = d[featureRecipe(mf)!.sources.single]!;
    await s.script(['EDITFEATURE', 'Handle', src.handle.hex, '10', '10', '20']);
    expect(featureError(solids().single), isNull);
    expect(vol(solids().single), closeTo(1800, 1e-3));
    // EDITFEATURE on the moveface itself re-prompts the displacement.
    await s.script(['EDITFEATURE', '5,5', '0,0,0', '0,0,3']);
    expect(vol(solids().single), closeTo(2000 + 300, 1e-3), reason: 'top face +3 on 20-box');
  }, skip: skip);

  test('draftface records a regenerating feature', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    // Draft the top face with pull +X, neutral plane x=0, angle 10°: the top
    // slopes down from the x=0 hinge edge by 10·tan10° at x=10.
    await s.script(['DRAFTFACE', '5,5', '', 'Xaxis', '0,5,10', '10']);
    expect(solids(), hasLength(1));
    final df = solids().single;
    expect(featureRecipe(df)?.op, 'draft');
    final drop = 10 * math.tan(degToRad(10));
    expect(vol(df), closeTo(1000 - 50 * drop, 1e-3));
    expect(df.bbox3.max.z, closeTo(10, 1e-6), reason: 'hinge edge stays');
    // Resizing the hidden source box re-runs the draft on the grown face.
    final src = d[featureRecipe(df)!.sources.single]!;
    await s.script(['EDITFEATURE', 'Handle', src.handle.hex, '10', '10', '20']);
    final grown = solids().single;
    expect(featureError(grown), isNull);
    expect(vol(grown), closeTo(2000 - 50 * drop, 1e-3));
    expect(grown.bbox3.max.z, closeTo(20, 1e-3), reason: 'probe re-resolves to the grown top face');
    // EDITFEATURE on the draft re-prompts the angle.
    await s.script(['EDITFEATURE', '5,5', '20']);
    expect(vol(solids().single), closeTo(2000 - 50 * 10 * math.tan(degToRad(20)), 1e-2));
  }, skip: skip);

  test('mitre: snap to an edge, set the angle, offcut drops', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    // Face = top; edge = the y=0 silhouette; blade at 45° removes the
    // x−y>5 corner wedge (a 5·5·10/2 triangular prism).
    await s.script(['MITRE', '5,5', '5,0', '45', 'Cut']);
    expect(solids(), hasLength(1));
    expect(featureRecipe(solids().single)?.op, 'mitre');
    expect(vol(solids().single), closeTo(875, 1e-3));
    // A second mitre on the opposite corner halves the top again.
    await s.script(['MITRE', '5,5', '5,10', 'Angle', '45', 'Cut']);
    expect(vol(solids().single), closeTo(750, 1e-3));
  }, skip: skip);

  test('mitre: reposition click and Flip keeps the other side', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    // Same wedge as above, but flipped: the small corner is kept.
    await s.script(['MITRE', '5,5', '5,0', 'Flip', '45', 'Cut']);
    expect(vol(solids().single), closeTo(125, 1e-3));
  }, skip: skip);

  test('drillpress: bit depth, through, thread, regen', () async {
    await s.script(['BOX', '0,0', '20,20', '10']);
    // Ø6 × 4 deep into the top face — bit via keyword, depth via keyword.
    await s.script(['DRILLPRESS', '5,5', 'Bit', '6', 'Depth', '4', 'Drill']);
    expect(solids(), hasLength(1));
    expect(featureRecipe(solids().single)?.op, 'drill');
    expect(vol(solids().single), closeTo(4000 - math.pi * 9 * 4, 1e-3));
    // Reposition by clicking, a bare number is the bit size, Through.
    await s.script(['DRILLPRESS', '13,15', '15,15', '2', 'Through', 'Drill']);
    expect(vol(solids().single), closeTo(4000 - math.pi * (9 * 4 + 1 * 10), 1e-3));
    // Thread M6 picks the Ø5 tap drill and drops a cosmetic circle.
    final n0 = d.modelSpaceEntities.whereType<CircleEntity>().length;
    await s.script(['DRILLPRESS', '15,5', 'Thread', 'M6', 'Through', '']);
    expect(vol(solids().single), closeTo(4000 - math.pi * (9 * 4 + 10 + 6.25 * 10), 1e-3));
    expect(d.modelSpaceEntities.whereType<CircleEntity>(), hasLength(n0 + 1));
    // Regen: the hole positions track the face when the source box grows;
    // through-holes re-extend to the new height. The box is the chain root.
    final src = d.modelSpaceEntities.where((e) => featureRecipe(e)?.op == 'box').single;
    await s.script(['EDITFEATURE', 'Handle', src.handle.hex, '20', '20', '20']);
    for (final e in solids()) {
      expect(featureError(e), isNull);
    }
    expect(vol(solids().single), closeTo(8000 - math.pi * (9 * 4 + 20 + 6.25 * 20), 1e-3));
  }, skip: skip);

  test('drillpress: tilted hole stores the axis and regenerates', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    // Tilt 45° toward +x: the hole pierces the top and exits the +x wall.
    await s.script(['DRILLPRESS', '5,5', 'Tilt', '45', '9,5', 'Drill']);
    final r = featureRecipe(solids().single)!;
    expect(r.op, 'drill');
    final axis = Vec3(r.params[4], r.params[5], r.params[6]).normalized;
    expect(axis.x, closeTo(math.sqrt(0.5), 1e-9));
    expect(axis.y, closeTo(0, 1e-9));
    expect(axis.z, closeTo(-math.sqrt(0.5), 1e-9));
    expect(vol(solids().single), inInclusiveRange(600, 1000 - math.pi * 9 * 5));
    // The tilted hole still cuts when the source box grows taller.
    final src = d.modelSpaceEntities.where((e) => featureRecipe(e)?.op == 'box').single;
    await s.script(['EDITFEATURE', 'Handle', src.handle.hex, '10', '10', '20']);
    expect(featureError(solids().single), isNull);
    expect(vol(solids().single), lessThan(2000 - math.pi * 9 * 5));
  }, skip: skip);

  test('router: flat-bottom channel across a face', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    // Ø4 bit, 3 deep, from (2,5) to (8,5) — a 4×3×6 slot.
    await s.script(['ROUTER', '5,5', 'Start', '2,5', 'End', '8,5', 'Bit', '4', 'Depth', '3', 'Route']);
    expect(solids(), hasLength(1));
    expect(featureRecipe(solids().single)?.op, 'route');
    expect(vol(solids().single), closeTo(1000 - 4 * 3 * 6, 1e-3));
    // The slot follows the face when the source box grows.
    final src = d[featureRecipe(solids().single)!.sources.single]!;
    await s.script(['EDITFEATURE', 'Handle', src.handle.hex, '10', '10', '20']);
    expect(featureError(solids().single), isNull);
    expect(vol(solids().single), closeTo(2000 - 4 * 3 * 6, 1e-3));
  }, skip: skip);

  test('EDITFEATURE edits fillet radius', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['FILLETEDGE', 'R', '1', '10,5', '']);
    await s.script(['EDITFEATURE', '5,5', '2']);
    expect(vol(solids().single), closeTo(1000 - (1 - math.pi / 4) * 4 * 10, 1e-2));
  }, skip: skip);

  test('sweep, loft, shell, slice, section', () async {
    // SWEEP: circle r=1 along an L-shaped polyline (length 16).
    await s.script(['CIRCLE', '8,0', '1']);
    await s.script(['PLINE', '8,0', '8,8', '0,8', '']);
    await s.script(['SWEEP', '9,0', '8,4']);
    expect(solids(), hasLength(1));
    expect(vol(solids().single), closeTo(math.pi * 16, 3), reason: 'pipe along 16-unit path');
    // LOFT: two circles at different heights -> frustum.
    await s.script(['CIRCLE', '50,0', '5']);
    await s.script(['CIRCLE', '50,0', '2']);
    await s.script(['MOVE', 'L', '', '0,0,0', '0,0,10']);
    await s.script(['LOFT', 'ALL', '', '']);
    expect(solids(), hasLength(2));
    final lofted = solids().last;
    expect(vol(lofted), closeTo(math.pi * 10 / 3 * (25 + 10 + 4), 2), reason: 'frustum r5->r2, h10');
    expect(lofted.bbox3.min.z, closeTo(0, 1e-6));
    expect(lofted.bbox3.max.z, closeTo(10, 1e-6));
    // SHELL: hollow a 10-cube with wall 1 -> 1000 - 8^3.
    await s.script(['BOX', '0,50', '10,60', '10']);
    await s.script(['SHELL', '5,55', '1', '', '']);
    expect(vol(solids().last), closeTo(1000 - 512, 1e-3));
    // SLICE: cut a cube at z=5 keeping both halves.
    await s.script(['BOX', '20,50', '30,60', '10']);
    await s.script(['SLICE', 'L', '', 'XY', '0,0,5', 'Both', 'Cut']);
    expect(solids().length, greaterThanOrEqualTo(4), reason: 'both halves kept');
    for (final half in solids().sublist(solids().length - 2)) {
      expect(vol(half), closeTo(500, 1e-6));
    }
    // SECTION: region of the cube's cross-section at z=7.
    await s.script(['BOX', '40,50', '50,60', '10']);
    await s.script(['SECTION', 'L', '', 'XY', '0,0,7']);
    final region = d.modelSpaceEntities.whereType<RegionEntity>().last;
    expect(region.area, closeTo(100, 1e-6));
    expect(region.frame.zAxis.z, closeTo(1, 1e-9));
  }, skip: skip);

  test('shell on closed 2D profiles (no kernel needed)', () async {
    // A closed rectangle shells into a frame region: outer 10x10, hole 8x8.
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['SHELL', '5,0', '1']);
    var region = d.modelSpaceEntities.whereType<RegionEntity>().single;
    expect(d.modelSpaceEntities.whereType<LwPolylineEntity>(), isEmpty, reason: 'profile replaced');
    expect(region.loops, hasLength(2));
    expect(region.area, closeTo(100 - 64, 1e-6));
    // A circle shells into a ring (outer r5, hole r3).
    await s.script(['CIRCLE', '30,5', '5']);
    await s.script(['SHELL', '35,5', '2']);
    region = d.modelSpaceEntities.whereType<RegionEntity>().last;
    expect(region.area, closeTo(math.pi * (25 - 9), 0.5));
  });

  test('shell: top/bottom caps and cut-through', () async {
    // Open top (0): void = inner 8x8, z in [1,10] -> 1000 - 576.
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['SHELL', '5,5', '1', '0', '']);
    expect(vol(solids().last), closeTo(1000 - 8 * 8 * 9, 1e-3));
    // Both ends 0: a tube, void 8x8x10 -> 1000 - 640.
    await s.script(['BOX', '20,0', '30,10', '10']);
    await s.script(['SHELL', '25,5', '1', '0', '0']);
    expect(vol(solids().last), closeTo(1000 - 640, 1e-3));
    // Top cap 3, bottom cap 1: void 8x8x6 -> 1000 - 384.
    await s.script(['BOX', '40,0', '50,10', '10']);
    await s.script(['SHELL', '45,5', '1', '3', '1']);
    expect(vol(solids().last), closeTo(1000 - 8 * 8 * 6, 1e-3));
  }, skip: skip);

  test('move face: push/pull the top face of a box', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    // Top face down 2: 10x10x8.
    await s.script(['MOVEFACE', '5,5', '', '0,0,0', '0,0,-2']);
    expect(vol(solids().last), closeTo(800, 1e-3));
    // Top face up 3: 10x10x11.
    await s.script(['MOVEFACE', '5,5', '', '0,0,0', '0,0,3']);
    expect(vol(solids().last), closeTo(1100, 1e-3));
    // A direction parallel to the face changes nothing.
    await s.script(['MOVEFACE', '5,5', '', '0,0,0', '5,0,0']);
    expect(vol(solids().last), closeTo(1100, 1e-3));
  }, skip: skip);

  test('subtract picks the other solid under a stacked click; empty result deletes', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['BOX', '2,2', '8,8', '10']);
    // Both clicks land inside both footprints: the second must hit the
    // other solid, not re-pick the first.
    await s.script(['SUBTRACT', '9,9', '', '7,7', '']);
    expect(solids(), hasLength(1), reason: 'A - A would be empty');
    expect(vol(solids().single), closeTo(1000 - 360, 1e-6));
    await s.script(['U']);
    // Subtracting the larger box from the smaller leaves nothing; the
    // inputs are deleted.
    await s.script(['SUBTRACT', 'L', '', '0.5,0.5', '']);
    expect(s.history.any((l) => l.contains('Result is empty; objects deleted.')), isTrue);
    expect(solids(), isEmpty);
  }, skip: skip);

  test('ALIGN mates edges and points', () async {
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['LINE', '20,20', '20,40', '']);
    // Bottom edge of the rectangle (dir +X) mated to the line (dir +Y):
    // rotates 90°, anchors (5,0) onto (20,30).
    await s.script(['ALIGN', '5,0', '', '5,0', '20,30']);
    final rect = d.modelSpaceEntities.whereType<LwPolylineEntity>().single;
    expect(rect.bbox.min.equals(const Vec2(10, 25), 1e-9), isTrue);
    expect(rect.bbox.max.equals(const Vec2(20, 35), 1e-9), isTrue);
    await s.script(['CIRCLE', '50,50', '5']);
    // Center point to a bare point on empty space: pure translation.
    await s.script(['ALIGN', 'L', '', '50,50', '80,80']);
    final c = d.modelSpaceEntities.whereType<CircleEntity>().single;
    expect(c.center.xy.equals(const Vec2(80, 80), 1e-9), isTrue);
  });

  test('moving a solid keeps its B-rep exact through placement', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['MOVE', 'ALL', '', '0,0', '100,0']);
    final b = solids().single;
    expect(b.placement, isNot(Matrix4.identity()));
    expect(shapeOf(b).mass.centroid.x, closeTo(105, 1e-9));
    await s.script(['BOX', '100,0', '110,10', '10']);
    await s.script(['INTERSECT', 'ALL', '']);
    expect(vol(solids().single), closeTo(1000, 1e-6));
  }, skip: skip);

  test('FLATSHOT projects solids to a 2D block', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['CYLINDER', '20,0', '3', '12']);
    await s.script(['FLATSHOT', 'ALL', '', 'SHOT', '100,0']);
    final ins = d.modelSpaceEntities.whereType<InsertEntity>().single;
    expect(ins.blockName, 'SHOT');
    expect(ins.insertion.xy, const Vec2(100, 0));
    final block = d.block('SHOT')!;
    final plines = d.blockEntities(block).whereType<LwPolylineEntity>().toList();
    expect(plines, isNotEmpty);
    expect(plines.any((e) => e.common.linetype == 'HIDDEN'), isTrue, reason: 'back edges go on the hidden linetype');
    expect(plines.any((e) => e.common.linetype != 'HIDDEN'), isTrue, reason: 'front edges are continuous');
    final xs = [for (final e in plines) for (final v in e.vertices) v.point.x];
    expect(xs.reduce(math.max), closeTo(23, 0.1), reason: 'projection spans both solids in plan view');
    // A repeated FLATSHOT auto-uniques the block name.
    await s.script(['FLATSHOT', 'ALL', '', 'SHOT', '']);
    expect(d.modelSpaceEntities.whereType<InsertEntity>().map((e) => e.blockName), containsAll(['SHOT', 'SHOT1']));
  }, skip: skip);

  test('split body: profile tool; parts regenerate when the tool moves', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['CIRCLE', '5,5', '20']);
    await s.script(['MOVE', '25,5', '', '0,0,0', '0,0,5']); // circle up to z=5
    await s.script(['SPLITBODY', '5,5', '', 'Object', '25,5']);
    final handles = solids()
        .where((e) => featureRecipe(e)?.op == 'splitbody')
        .map((e) => e.handle)
        .toList();
    expect(handles, hasLength(2));
    Solid3dEntity part(Handle h) => d.modelSpaceEntities
        .whereType<Solid3dEntity>()
        .firstWhere((e) => e.handle == h);
    expect(handles.fold<double>(0, (a, h) => a + vol(part(h))), closeTo(1000, 1e-6));
    // The source box is consumed; the tool profile stays editable.
    final box = d.modelSpaceEntities.whereType<Solid3dEntity>()
        .firstWhere((e) => featureRecipe(e)?.op == 'box');
    expect(box.common.invisible, isTrue);
    expect(featureSources(d).contains(box.handle), isTrue);
    // Move the tool from z=5 to z=7: parts become 700 + 300.
    await s.script(['MOVE', '25,5', '', '0,0,0', '0,0,2']);
    final vols = handles.map((h) => vol(part(h))).toList()..sort();
    expect(vols[0], closeTo(300, 1e-3));
    expect(vols[1], closeTo(700, 1e-3));
    // A tool that no longer cuts the solid marks the parts as failed.
    await s.script(['MOVE', '25,5', '', '0,0,0', '0,0,20']);
    expect(featureError(part(handles[0])), isNotNull);
    // Moving it back recovers.
    await s.script(['MOVE', '25,5', '', '0,0,0', '0,0,-20']);
    expect(featureError(part(handles[0])), isNull);
    expect(handles.fold<double>(0, (a, h) => a + vol(part(h))), closeTo(1000, 1e-6));
    // Erasing the parts releases the source box.
    await s.script(['ERASE', 'ALL', '']);
    expect(d.modelSpaceEntities.whereType<Solid3dEntity>(), hasLength(1));
    expect(d.modelSpaceEntities.whereType<Solid3dEntity>().single.common.invisible, isFalse);
  }, skip: skip);

  test('split body: clicking a solid uses the whole solid as tool', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['BOX', '5,-1', '15,11', '10']); // tool overlaps x in 5..10
    await s.script(['SPLITBODY', '2,5', '', '13,5']);
    final handles = solids()
        .where((e) => featureRecipe(e)?.op == 'splitbody')
        .map((e) => e.handle)
        .toList();
    expect(handles, hasLength(2));
    Solid3dEntity part(Handle h) => d.modelSpaceEntities
        .whereType<Solid3dEntity>()
        .firstWhere((e) => e.handle == h);
    var vols = handles.map((h) => vol(part(h))).toList()..sort();
    expect(vols[0], closeTo(500, 1e-3));
    expect(vols[1], closeTo(500, 1e-3));
    // The tool stays a live solid; moving it regenerates the split.
    await s.script(['MOVE', '13,5', '', '0,0,0', '-2,0,0']); // tool to x 3..13
    vols = handles.map((h) => vol(part(h))).toList()..sort();
    expect(vols[0], closeTo(300, 1e-3));
    expect(vols[1], closeTo(700, 1e-3));
    // Clicking a solid that is being split is rejected.
    await s.script(['BOX', '50,0', '60,10', '10']);
    await s.script(['SPLITBODY', '55,5', '', '55,5']);
    expect(s.history.last, contains('cannot be one of the solids'));
    expect(d.modelSpaceEntities.whereType<Solid3dEntity>()
        .where((e) => !e.common.invisible), hasLength(4));
    // An open curve works too: it is swept along ±Z into a curtain face.
    await s.script(['LINE', '53,-5', '53,15', '']);
    await s.script(['SPLITBODY', '57,5', '', '53,-5']);
    expect(solids().where((e) => featureRecipe(e)?.op == 'splitbody'),
        hasLength(4), reason: '2 more parts from the curtain split');
  }, skip: skip);

  test('split body: line tool sweeps a curtain; moving the line regenerates', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['LINE', '5,-5', '5,15', '']); // vertical curtain at x=5
    await s.script(['SPLITBODY', '8,5', '', '5,-5']);
    final handles = solids()
        .where((e) => featureRecipe(e)?.op == 'splitbody')
        .map((e) => e.handle)
        .toList();
    expect(handles, hasLength(2));
    Solid3dEntity part(Handle h) => d.modelSpaceEntities
        .whereType<Solid3dEntity>()
        .firstWhere((e) => e.handle == h);
    var vols = handles.map((h) => vol(part(h))).toList()..sort();
    expect(vols[0], closeTo(500, 1e-3));
    expect(vols[1], closeTo(500, 1e-3));
    // Move the line to x=8: the curtain cut follows it.
    await s.script(['MOVE', '5,-5', '', '0,0,0', '3,0,0']);
    vols = handles.map((h) => vol(part(h))).toList()..sort();
    expect(vols[0], closeTo(200, 1e-3));
    expect(vols[1], closeTo(800, 1e-3));
  }, skip: skip);

  test('split face: curve projects onto a face; regen follows the curve', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['LINE', '5,-5', '5,15', '']);
    await s.script(['SPLITFACE', '5,5', '5,-5']);
    Solid3dEntity the() => solids().single;
    expect(featureRecipe(the())?.op, 'splitface');
    expect(the().localMesh.faceIds.toSet(), hasLength(7), reason: 'top face split in two');
    expect(vol(the()), closeTo(1000, 1e-6));
    // Move the curve: the face split relocates without a failure.
    await s.script(['MOVE', '5,-5', '', '0,0,0', '3,0,0']);
    expect(featureError(the()), isNull);
    expect(the().localMesh.faceIds.toSet(), hasLength(7));
    expect(vol(the()), closeTo(1000, 1e-6));
    // Move it off the solid entirely: the feature fails but keeps geometry.
    await s.script(['MOVE', '8,-5', '', '0,0,0', '20,0,0']);
    expect(featureError(the()), isNotNull);
    expect(vol(the()), closeTo(1000, 1e-6));
  }, skip: skip);

  test('array: rectangular members regenerate from source edits', () async {
    await s.script(['REC', '0,0', '4,4']);
    // type Rectangular, 3 cols x 2 rows x 1 lvl, unit cell 6x8 (typed as one point).
    await s.script(['ARRAY', '2,0', '', 'Rectangular', '3', '2', '1', '6,8', '']);
    final plines = d.modelSpaceEntities.whereType<LwPolylineEntity>().toList();
    expect(plines, hasLength(7), reason: 'hidden source + 6 members');
    final members = plines.where((e) => !e.common.invisible).toList();
    expect(members, hasLength(6));
    expect(members.every((e) => featureRecipe(e)?.op == 'array'), isTrue);
    final src = plines.singleWhere((e) => e.common.invisible);
    expect(isFeatureConsumed(src), isTrue);
    final xs = members.map((e) => e.bbox.minX).toList()..sort();
    final ys = members.map((e) => e.bbox.minY).toList()..sort();
    expect(xs, orderedEquals([0, 0, 6, 6, 12, 12]));
    expect(ys, orderedEquals([0, 0, 0, 8, 8, 8]));
    // Moving the (hidden) source regenerates every member in the same step.
    d.transaction((tx) => tx.replace(src.transform3(Matrix4.translation(const Vec3(30, 0, 0)))!),
        name: 'MOVE');
    final moved = d.modelSpaceEntities.whereType<LwPolylineEntity>().where((e) => !e.common.invisible);
    expect(moved.map((e) => e.bbox.minX).toList()..sort(), orderedEquals([30, 30, 36, 36, 42, 42]));
  }, skip: skip);

  test('array: polar around a center; EDITFEATURE changes item count', () async {
    await s.script(['BOX', '18,19', '20,21', '2']);
    await s.script(['ARRAY', '19,20', '', 'POlar', '10,10', '6', '360']);
    var members = solids().where((e) => featureRecipe(e)?.op == 'array').toList();
    expect(members, hasLength(6));
    expect(d.modelSpaceEntities.whereType<Solid3dEntity>()
        .where((e) => e.common.invisible), hasLength(1), reason: 'source box consumed');
    // Members sit on a circle of radius sqrt(200) around (10,10).
    for (final e in members) {
      final c = shapeOf(e).mass.centroid;
      expect(math.sqrt((c.x - 10) * (c.x - 10) + (c.y - 10) * (c.y - 10)), closeTo(math.sqrt(181), 1e-3));
    }
    // EDITFEATURE on a member rebuilds the whole group: 6 -> 4 items.
    await s.script(['EDITFEATURE', 'Handle', members.first.handle.hex, '4', '', '360']);
    members = solids().where((e) => featureRecipe(e)?.op == 'array').toList();
    expect(members, hasLength(4));
  }, skip: skip);

  test('array: path array follows the curve and respaces on edits', () async {
    await s.script(['CIRCLE', '5,3', '2']);
    await s.script(['LINE', '0,0', '30,0', '']);
    await s.script(['ARRAY', '7,3', '', 'PAth', '15,0', '4', 'Yes']);
    var members = d.modelSpaceEntities.whereType<CircleEntity>()
        .where((e) => !e.common.invisible).toList();
    expect(members, hasLength(4));
    final cx = members.map((e) => e.center.x).toList()..sort();
    expect(cx, orderedEquals([5, 15, 25, 35]));
    // Moving the path shifts the whole array.
    await s.script(['MOVE', '15,0', '', '0,0,0', '0,5,0']);
    members = d.modelSpaceEntities.whereType<CircleEntity>()
        .where((e) => !e.common.invisible).toList();
    expect(members.map((e) => e.center.y).toSet(), {8});
    // Erasing all members releases the source circle.
    await s.script(['ERASE', '7,8', '17,8', '27,8', '37,8', '']);
    final circles = d.modelSpaceEntities.whereType<CircleEntity>().toList();
    expect(circles, hasLength(1));
    expect(circles.single.common.invisible, isFalse);
  }, skip: skip);

  test('section plane: create with keep side, toggle, move', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    // XY plane through z=5; the gadget's +normal side keeps +Z.
    await s.script(['SECTIONPLANE', 'XY', '0,0,5', 'Plane']);
    var p = d.modelSpaceEntities.whereType<SectionPlaneEntity>().single;
    expect(p.normal.equals(Vec3.unitZ, 1e-9), isTrue);
    expect(p.clipPlane.origin.z, closeTo(5, 1e-9));
    expect(keptByPlanes(const Vec3(5, 5, 8), [p.clipPlane]), isTrue);
    expect(keptByPlanes(const Vec3(5, 5, 2), [p.clipPlane]), isFalse);

    // Keep-side flip: Flip keeps -Z.
    await s.script(['SECTIONPLANE', 'XY', '0,0,3', 'Flip', 'Plane']);
    final planes = d.modelSpaceEntities.whereType<SectionPlaneEntity>().toList();
    expect(planes, hasLength(2));
    expect(planes[1].normal.equals(const Vec3(0, 0, -1), 1e-9), isTrue);

    // Off hides all planes; On restores them.
    await s.script(['SECTIONPLANE', 'Off']);
    expect(d.modelSpaceEntities.whereType<SectionPlaneEntity>().every((e) => e.common.invisible), isTrue);
    await s.script(['SECTIONPLANE', 'On']);
    expect(d.modelSpaceEntities.whereType<SectionPlaneEntity>().every((e) => !e.common.invisible), isTrue);

    // MOVE repositions the plane in 3D.
    await s.script(['MOVE', 'L', '', '0,0,0', '0,0,4']);
    p = d.modelSpaceEntities.whereType<SectionPlaneEntity>().singleWhere((e) => e.normal.z < 0);
    expect(p.clipPlane.origin.z, closeTo(3 + 4, 1e-9));
  }, skip: skip);

}
