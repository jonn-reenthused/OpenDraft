import 'dart:io';
import 'dart:math' as math;

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_modeling/rover_modeling.dart';
import 'package:rover_occt/rover_occt.dart';
import 'package:test/test.dart';

void main() {
  final skipKernel = OcctKernel.available ? null : 'OpenCascade not built';
  final openscad = findOpenscad();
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
  double vol(Entity e) => shapeOf(e as Solid3dEntity).mass.volume;

  test('scad export: primitives and booleans read as CSG', () async {
    await s.script(['BOX', '0,0', '10,10', '10']);
    await s.script(['CYLINDER', '5,5', '2', '20']);
    await s.script(['SUBTRACT', '0,0.01', '', '7,5', '']);
    final scad = encodeScad(solids(), drawing: d);
    expect(scad, contains('difference()'));
    expect(scad, contains('cube([10, 10, 10])'));
    expect(scad, contains('cylinder(r = 2, h = 20)'));
    // The cylinder's position arrives via its placement matrix.
    expect(scad, contains('multmatrix('));
    // The emitted script is itself valid CSG and re-imports to the same solid.
    final back = decodeCsg(scad);
    expect(back, hasLength(1));
    expect(vol(back.single), closeTo(1000 - math.pi * 4 * 10, 1e-3));
  }, skip: skipKernel);

  test('scad export: extrude produces linear_extrude over a polygon', () async {
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['EXTRUDE', 'L', '', '5']);
    final scad = encodeScad(solids(), drawing: d);
    expect(scad, contains('linear_extrude(height = 5)'));
    expect(scad, contains('polygon('));
    final back = decodeCsg(scad);
    expect(vol(back.single), closeTo(500, 1e-6));
  }, skip: skipKernel);

  test('scad export: revolve produces rotate_extrude', () async {
    await s.script(['REC', '5,-1', '7,1']);
    await s.script(['REVOLVE', 'L', '', '0,0', '0,10', '360']);
    final scad = encodeScad(solids(), drawing: d);
    expect(scad, contains('rotate_extrude(angle = 360)'));
    final back = decodeCsg(scad);
    expect(vol(back.single), closeTo(math.pi * (49 - 25) * 2, 1e-6));
  }, skip: skipKernel);

  test('scad export: meshes and recipe-less solids become polyhedron', () async {
    d.transaction((tx) => tx.add(MeshEntity(Mesh3.fromTriangles(
        [const Vec3(0, 0, 0), const Vec3(10, 0, 0), const Vec3(0, 10, 0), const Vec3(0, 0, 10)],
        [0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3]))));
    final scad = encodeScad(d.modelSpaceEntities.toList());
    expect(scad, contains('polyhedron(points = ['));
    final back = decodeCsg(scad);
    if (OcctKernel.available) {
      expect(back.single, isA<Solid3dEntity>());
      expect(vol(back.single), closeTo(1000 / 6, 1e-3));
    } else {
      expect((back.single as MeshEntity).mesh.triangleCount, 4);
    }
  });

  test('csg import: analytic primitives, booleans, transforms', () {
    var made = decodeCsg('cube(size = [10, 10, 10], center = false);');
    expect(made.single, isA<Solid3dEntity>());
    expect(vol(made.single), closeTo(1000, 1e-6));

    made = decodeCsg('''
        difference() {
          cube(size = [10, 10, 10], center = true);
          cylinder(\$fn = 0, \$fa = 12, \$fs = 2, h = 20, r1 = 2, r2 = 2, center = true);
        }''');
    expect(vol(made.single), closeTo(1000 - math.pi * 4 * 10, 1e-6));

    made = decodeCsg('''
        multmatrix([[1, 0, 0, 20], [0, 1, 0, 0], [0, 0, 1, 5], [0, 0, 0, 1]]) {
          sphere(\$fn = 0, \$fa = 12, \$fs = 2, r = 3);
        }''');
    final e = made.single as Solid3dEntity;
    expect(vol(e), closeTo(4 / 3 * math.pi * 27, 1e-6));
    final b = shapeOf(e).mass.bbox; // exact B-rep bounds — the mesh undershoots
    expect(b.min.z, closeTo(2, 1e-9));
    expect(b.min.x, closeTo(17, 1e-9));

    made = decodeCsg('''
        linear_extrude(height = 5, center = false, convexity = 1, twist = 0, scale = 1) {
          polygon(points = [[0, 0], [10, 0], [10, 10], [0, 10]], paths = [[0, 1, 2, 3]], convexity = 1);
        }''');
    expect(vol(made.single), closeTo(500, 1e-6));

    // An explicit $fn keeps the requested faceting.
    made = decodeCsg('cylinder(\$fn = 6, \$fa = 12, \$fs = 2, h = 10, r1 = 5, r2 = 5, center = false);');
    expect(vol(made.single), closeTo(3 * math.sqrt(3) / 2 * 25 * 10, 1e-6), reason: 'hexagonal prism');

    // Coordinates are mm — an inch drawing shrinks them 25.4x.
    made = decodeCsg('cube(size = [10, 10, 10]);', units: Units.inches);
    expect(made.single.bbox3.max.x, closeTo(10 / 25.4, 1e-9));
  }, skip: skipKernel);

  test('csg import: rotate_extrude spins a polygon profile', () {
    final made = decodeCsg('''
        rotate_extrude(angle = 360, convexity = 2) {
          polygon(points = [[5, -1], [7, -1], [7, 1], [5, 1]], paths = [[0, 1, 2, 3]], convexity = 1);
        }''');
    expect(vol(made.single), closeTo(math.pi * (49 - 25) * 2, 1e-6));
  }, skip: skipKernel);

  test('csg import: polyhedron without the kernel stays a mesh', () {
    final made = decodeCsg('''
        polyhedron(points = [[0, 0, 0], [10, 0, 0], [0, 10, 0], [0, 0, 10]],
                   faces = [[0, 1, 2], [0, 3, 1], [0, 2, 3], [1, 3, 2]], convexity = 1);''');
    expect(made, hasLength(1));
    if (OcctKernel.available) {
      expect(made.single, isA<Solid3dEntity>());
      expect(vol(made.single), closeTo(1000 / 6, 1e-3));
    } else {
      expect((made.single as MeshEntity).mesh.triangleCount, 4);
    }
  });

  test('csg import: unsupported ops need openscad', () async {
    final dir = Directory.systemTemp.createTempSync('rover_scad');
    final hull = '${dir.path}/hull.csg';
    File(hull).writeAsStringSync('hull() { sphere(r = 5); sphere(r = 3); }');
    if (openscad == null) {
      await expectLater(importFile(hull), throwsUnsupportedError);
    } else {
      // openscad renders the hull to STL as a fallback.
      final made = await importFile(hull);
      expect(made, isNotEmpty);
    }
    dir.deleteSync(recursive: true);
  });

  test('scad import through the openscad CLI', () async {
    final dir = Directory.systemTemp.createTempSync('rover_scad');
    final path = '${dir.path}/part.scad';
    File(path).writeAsStringSync('difference() { cube(10, center = true); cylinder(h = 20, r = 2, center = true); }');
    final made = await importFile(path);
    expect(made, isNotEmpty);
    if (OcctKernel.available) {
      expect(made.single, isA<Solid3dEntity>());
      // The CSG path builds analytic solids: 1000 minus the drilled hole.
      expect(vol(made.single), closeTo(1000 - math.pi * 4 * 10, 1e-2));
    }
    dir.deleteSync(recursive: true);
  }, skip: openscad == null ? 'openscad not installed' : null);
}
