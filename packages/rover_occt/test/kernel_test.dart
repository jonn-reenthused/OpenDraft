import 'dart:io';
import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_occt/rover_occt.dart';
import 'package:test/test.dart';

void main() {
  final skip = OcctKernel.available ? null : 'OpenCascade not built (tools/build_occt.sh)';

  test('kernel loads', () {
    expect(OcctKernel.version, startsWith('8.0'));
  }, skip: skip);

  test('primitives: volumes and topology', () {
    final box = OcctShape.box(Vec3.zero, 10, 20, 30);
    expect(box.mass.volume, closeTo(6000, 1e-6));
    expect(box.faceCount, 6);
    expect(box.edgeCount, 12);
    expect(box.isValid, isTrue);
    expect(OcctShape.cylinder(Vec3.zero, 5, 10).mass.volume, closeTo(math.pi * 250, 1e-6));
    expect(OcctShape.sphere(Vec3.zero, 3).mass.volume, closeTo(4 / 3 * math.pi * 27, 1e-6));
    expect(OcctShape.cone(Vec3.zero, 3, 0, 9).mass.volume, closeTo(math.pi * 9 * 9 / 3, 1e-6));
    expect(OcctShape.torus(Vec3.zero, 10, 2).mass.volume, closeTo(2 * math.pi * math.pi * 10 * 4, 1e-6));
    expect(OcctShape.wedge(Vec3.zero, 10, 4, 6).mass.volume, closeTo(120, 1e-6));
    final m = box.mass;
    expect(m.centroid.equals(const Vec3(5, 10, 15), 1e-9), isTrue);
    expect(m.bbox.max.equals(const Vec3(10, 20, 30), 1e-6), isTrue);
  }, skip: skip);

  test('profile faces, extrude (with taper), revolve', () {
    final sq = OcctShape.face([
      [
        const LineSegment3(Vec3(0, 0, 0), Vec3(10, 0, 0)),
        const LineSegment3(Vec3(10, 0, 0), Vec3(10, 10, 0)),
        const LineSegment3(Vec3(10, 10, 0), Vec3(0, 10, 0)),
        const LineSegment3(Vec3(0, 10, 0), Vec3(0, 0, 0)),
      ],
      [const CircleSegment3(Vec3(5, 5, 0), Vec3.unitZ, 2)],
    ]);
    expect(sq.mass.area, closeTo(100 - math.pi * 4, 1e-6));
    final prism = sq.extrude(const Vec3(0, 0, 5));
    expect(prism.mass.volume, closeTo((100 - math.pi * 4) * 5, 1e-6));
    final solidSq = OcctShape.face([
      [
        const LineSegment3(Vec3(0, 0, 0), Vec3(10, 0, 0)),
        const ArcSegment3(Vec3(10, 0, 0), Vec3(15, 5, 0), Vec3(10, 10, 0)),
        const LineSegment3(Vec3(10, 10, 0), Vec3(0, 10, 0)),
        const LineSegment3(Vec3(0, 10, 0), Vec3(0, 0, 0)),
      ]
    ]);
    expect(solidSq.mass.area, closeTo(100 + math.pi * 25 / 2, 1e-6));
    final tapered = OcctShape.face([
      [
        const LineSegment3(Vec3(0, 0, 0), Vec3(10, 0, 0)),
        const LineSegment3(Vec3(10, 0, 0), Vec3(10, 10, 0)),
        const LineSegment3(Vec3(10, 10, 0), Vec3(0, 10, 0)),
        const LineSegment3(Vec3(0, 10, 0), Vec3(0, 0, 0)),
      ]
    ]).extrude(const Vec3(0, 0, 2), taper: math.atan(1));
    // Frustum 10x10 -> 6x6 over height 2.
    expect(tapered.mass.volume, closeTo(2 / 3 * (100 + 36 + 60), 1e-6));
    final ring = OcctShape.face([
      [
        const LineSegment3(Vec3(5, 0, 0), Vec3(7, 0, 0)),
        const LineSegment3(Vec3(7, 0, 0), Vec3(7, 0, 2)),
        const LineSegment3(Vec3(7, 0, 2), Vec3(5, 0, 2)),
        const LineSegment3(Vec3(5, 0, 2), Vec3(5, 0, 0)),
      ]
    ]).revolve(Vec3.zero, Vec3.unitZ, 2 * math.pi);
    expect(ring.mass.volume, closeTo(math.pi * (49 - 25) * 2, 1e-6));
  }, skip: skip);

  test('booleans, fillet, chamfer, transform', () {
    final a = OcctShape.box(Vec3.zero, 10, 10, 10);
    final b = OcctShape.box(const Vec3(5, 5, 5), 10, 10, 10);
    expect(a.union(b).mass.volume, closeTo(1875, 1e-6));
    expect(a.subtract(b).mass.volume, closeTo(875, 1e-6));
    expect(a.intersect(b).mass.volume, closeTo(125, 1e-6));
    expect(a.union(OcctShape.box(const Vec3(10, 0, 0), 10, 10, 10)).faceCount, 6, reason: 'coplanar faces unified');
    final drilled = a.subtract(OcctShape.cylinder(const Vec3(5, 5, -1), 2, 12));
    expect(drilled.mass.volume, closeTo(1000 - math.pi * 40, 1e-6));
    final fillet = a.fillet([1], 1);
    expect(fillet.mass.volume, closeTo(1000 - (1 - math.pi / 4) * 10, 1e-4));
    final chamfer = a.chamfer([1, 2], 1);
    expect(chamfer.mass.volume, closeTo(1000 - 2 * 0.5 * 10 + 1 / 3, 0.5));
    final moved = a.transform(Matrix4.translation(const Vec3(100, 0, 0)) * Matrix4.rotation(Vec3.unitZ, math.pi / 4));
    expect(moved.mass.volume, closeTo(1000, 1e-6));
    expect(moved.mass.centroid.x, closeTo(100, 1e-6));
    expect(() => a.fillet([999], 1), throwsA(isA<OcctException>()));
  }, skip: skip);

  test('tessellation, BREP round trip, STEP/IGES exchange', () {
    final cyl = OcctShape.cylinder(Vec3.zero, 5, 10);
    final t = cyl.tessellate(linear: 0.01);
    expect(t.mesh.welded(1e-7).isClosed, isTrue, reason: 'faces share edges once welded');
    expect(t.mesh.volume, closeTo(math.pi * 250, 2));
    expect(t.mesh.edges.length, t.edgeIds.length);
    expect(t.edgeIds, isNotEmpty);
    final brep = cyl.toBrep();
    expect(brep, contains('CASCADE Topology'));
    expect(OcctShape.fromBrep(brep).mass.volume, closeTo(math.pi * 250, 1e-6));
    final dir = Directory.systemTemp.createTempSync('rover_occt');
    for (final f in ExchangeFormat.values) {
      final path = '${dir.path}/part.${f.name}';
      OcctShape.export([cyl, OcctShape.box(const Vec3(20, 0, 0), 1, 1, 1)], path, f);
      final back = OcctShape.import(path, f);
      expect(back.solidCount, 2, reason: f.name);
      expect(back.mass.volume, closeTo(math.pi * 250 + 1, 1e-3), reason: f.name);
    }
    dir.deleteSync(recursive: true);
  }, skip: skip);

  test('loft: cone through two circles', () {
    final lofted = OcctShape.loft([
      [const CircleSegment3(Vec3(0, 0, 0), Vec3.unitZ, 5)],
      [const CircleSegment3(Vec3(0, 0, 10), Vec3.unitZ, 2)],
    ], ruled: true);
    expect(lofted.mass.volume, closeTo(math.pi * 10 / 3 * (25 + 10 + 4), 1));
    expect(lofted.mass.bbox.min.z, closeTo(0, 1e-6));
    expect(lofted.mass.bbox.max.z, closeTo(10, 1e-6));
  }, skip: skip);

  test('sweep: circle profile along straight and bent paths', () {
    final circle = OcctShape.face([
      [const CircleSegment3(Vec3(8, 0, 0), Vec3.unitZ, 1)],
    ]);
    // Profile is rotated perpendicular to the path start automatically.
    final straight = circle.sweep([
      const LineSegment3(Vec3(8, 0, 0), Vec3(8, 8, 0)),
    ]);
    expect(straight.mass.volume, closeTo(math.pi * 8, 0.05));
    // Sharp corners keep the full volume (RoundCorner transition).
    final bent = circle.sweep([
      const LineSegment3(Vec3(8, 0, 0), Vec3(8, 8, 0)),
      const LineSegment3(Vec3(8, 8, 0), Vec3(0, 8, 0)),
    ]);
    expect(bent.mass.volume, closeTo(math.pi * 16, 1));
    // Hole profiles stay hollow.
    final ring = OcctShape.face([
      [const CircleSegment3(Vec3(8, 0, 0), Vec3.unitZ, 2)],
      [const CircleSegment3(Vec3(8, 0, 0), Vec3.unitZ, 1)],
    ]);
    final tube = ring.sweep([
      const LineSegment3(Vec3(8, 0, 0), Vec3(8, 8, 0)),
      const LineSegment3(Vec3(8, 8, 0), Vec3(0, 8, 0)),
    ]);
    expect(tube.mass.volume, closeTo(3 * math.pi * 16, 3));
  }, skip: skip);

  test('shell: hollow box keeps outer boundary', () {
    final shell = OcctShape.box(Vec3.zero, 10, 10, 10).shell(-1);
    expect(shell.faceCount, 12);
    expect(shell.mass.volume, closeTo(1000 - 512, 1e-6));
    expect(shell.mass.bbox.max, equals(const Vec3(10, 10, 10)));
  }, skip: skip);

  test('slice and section', () {
    final box = OcctShape.box(Vec3.zero, 10, 10, 10);
    for (final side in [true, false]) {
      final half = box.slice(const Vec3(0, 0, 5), Vec3.unitZ, positiveSide: side);
      expect(half.mass.volume, closeTo(500, 1e-6), reason: 'positiveSide=$side');
    }
    final sec = box.section(const Vec3(0, 0, 5), Vec3.unitZ);
    final t = sec.tessellate();
    expect(t.mesh.edges, hasLength(4), reason: 'square cross-section');
    expect(() => box.slice(const Vec3(0, 0, 99), Vec3.unitZ), throwsA(isA<OcctException>()));
  }, skip: skip);

  test('hlr: hidden-line projection onto world XY', () {
    // A box with a blind pocket in its top face: viewed from +Z, the pocket's
    // circles are visible; the bottom square outline is hidden.
    final solid = OcctShape.box(Vec3.zero, 10, 10, 10)
        .boolean(OcctShape.cylinder(const Vec3(5, 5, 7), 2, 3), BooleanOp.subtract);
    final (vis, hid) = solid.hlr(Vec3.zero, Vec3.unitX, Vec3.unitZ);
    final visEdges = vis.tessellate().mesh.edges;
    expect(visEdges, isNotEmpty);
    for (final e in visEdges) {
      for (final p in e) {
        expect(p.z, closeTo(0, 1e-9), reason: 'projection is flat on world XY');
      }
    }
    expect(
      visEdges.where((e) => e.length > 4).length, greaterThanOrEqualTo(1),
      reason: 'the pocket rim projects as a sampled curve, not a 2-point edge',
    );
    expect(hid, isNotNull, reason: 'a closed solid always has back edges');
    final hidEdges = hid!.tessellate().mesh.edges;
    expect(hidEdges, isNotEmpty);
    // The square footprint shows in both projections (front top, back bottom).
    final pts = [for (final e in visEdges) ...e];
    expect(pts.map((p) => p.x).fold(-double.infinity, math.max), closeTo(10, 1e-6));
    expect(pts.map((p) => p.y).fold(-double.infinity, math.max), closeTo(10, 1e-6));
  }, skip: skip);

  test('SAT: analytic subset parses into a solid', () {
    // A v2800 SAT of a solid cylinder (rod, r=1.5875, z -50..50) — a real
    // file emitted by ANSYS.
    final sat = File('test/rod.sat').readAsStringSync();
    final shape = OcctShape.fromSat(sat);
    expect(shape.mass.volume, closeTo(math.pi * 1.5875 * 1.5875 * 100, 0.01));
    final bb = shape.mass.bbox;
    expect(bb.min.z, closeTo(-50, 1e-6));
    expect(bb.max.z, closeTo(50, 1e-6));
    expect(() => OcctShape.fromSat('garbage'), throwsA(anything));
  }, skip: skip);

  test('mesh to solid: welded and coplanar faces unified', () {
    // A 1-unit cube as triangle soup: 8 welded corners, 12 triangles.
    final corners = [
      const Vec3(0, 0, 0), const Vec3(1, 0, 0), const Vec3(1, 1, 0), const Vec3(0, 1, 0),
      const Vec3(0, 0, 1), const Vec3(1, 0, 1), const Vec3(1, 1, 1), const Vec3(0, 1, 1),
    ];
    final mesh = Mesh3.fromTriangles(corners, const [
      0, 3, 2, 0, 2, 1, // bottom
      4, 5, 6, 4, 6, 7, // top
      0, 1, 5, 0, 5, 4, // front
      1, 2, 6, 1, 6, 5, // right
      2, 3, 7, 2, 7, 6, // back
      3, 0, 4, 3, 4, 7, // left
    ]);
    final solid = OcctShape.fromMesh(mesh);
    expect(solid.isValid, isTrue);
    expect(solid.mass.volume, closeTo(1, 1e-9));
    expect(solid.faceCount, 6, reason: 'triangle pairs merged into quad faces');
    // An open mesh cannot become a solid.
    final open = Mesh3.fromTriangles(corners, const [0, 3, 2, 0, 2, 1]);
    expect(() => OcctShape.fromMesh(open), throwsA(anything));
  }, skip: skip);

  test('joinFaces merges coplanar adjacent faces', () {
    // Extrude a rectangle whose top edge carries a mid-vertex: the two
    // collinear profile edges produce two coplanar side faces that prism
    // leaves unmerged.
    final profile = OcctShape.face([
      [
        const LineSegment3(Vec3(0, 0, 0), Vec3(10, 0, 0)),
        const LineSegment3(Vec3(10, 0, 0), Vec3(10, 10, 0)),
        const LineSegment3(Vec3(10, 10, 0), Vec3(5, 10, 0)),
        const LineSegment3(Vec3(5, 10, 0), Vec3(0, 10, 0)),
        const LineSegment3(Vec3(0, 10, 0), Vec3(0, 0, 0)),
      ]
    ]);
    final solid = profile.extrude(const Vec3(0, 0, 5));
    expect(solid.faceCount, 7);
    // Only one pair of faces is coplanar — find and join it.
    OcctShape? joined;
    for (var i = 1; i <= 7 && joined == null; i++) {
      for (var j = i + 1; j <= 7; j++) {
        try {
          joined = solid.joinFaces([i, j]);
        } catch (_) {}
      }
    }
    expect(joined, isNotNull, reason: 'one coplanar pair must exist');
    expect(joined!.faceCount, 6);
    expect(joined.mass.volume, closeTo(500, 1e-9));
    expect(() => joined!.joinFaces([1]), throwsA(anything));
  }, skip: skip);

  test('split: solid by a face/solid tool', () {
    final box = OcctShape.box(Vec3.zero, 10, 10, 10);
    // A solid tool overlapping half the box splits it into two parts.
    final tool = OcctShape.box(const Vec3(5, -1, -1), 10, 12, 12);
    final parts = box.split(tool);
    expect(parts.solidCount, 2);
    final vols = [for (var i = 1; i <= parts.solidCount; i++) parts.solid(i).mass.volume]..sort();
    expect(vols[0], closeTo(500, 1e-6));
    expect(vols[1], closeTo(500, 1e-6));
    // A planar face tool works too.
    final plane = OcctShape.face([
      [const CircleSegment3(Vec3(5, 5, 5), Vec3.unitZ, 20)]
    ]);
    final halves = box.split(plane);
    expect(halves.solidCount, 2);
    expect(halves.solid(1).mass.volume + halves.solid(2).mass.volume, closeTo(1000, 1e-6));
    // A tool that misses the solid throws.
    final away = OcctShape.face([
      [const CircleSegment3(Vec3(5, 5, 50), Vec3.unitZ, 20)]
    ]);
    expect(() => box.split(away), throwsA(anything));
  }, skip: skip);

  test('splitFace: split a solid face along a curve', () {
    final box = OcctShape.box(Vec3.zero, 10, 10, 10);
    // Find the top face (z=10) by its surface centroid.
    var top = -1;
    for (var i = 1; i <= box.faceCount; i++) {
      if ((box.faceAt(i).mass.centroid.z - 10).abs() < 1e-9) top = i;
    }
    expect(top, greaterThan(0));
    final wire = OcctShape.wire(
        [const LineSegment3(Vec3(5, -1, 15), Vec3(5, 11, 15))]);
    final split = box.splitFace(top, wire, const Vec3(0, 0, -1));
    expect(split.faceCount, 7, reason: 'top face split in two');
    expect(split.mass.volume, closeTo(1000, 1e-9));
    // A wire that misses the face throws.
    final miss = OcctShape.wire(
        [const LineSegment3(Vec3(50, -1, 15), Vec3(50, 11, 15))]);
    expect(() => box.splitFace(top, miss, const Vec3(0, 0, -1)), throwsA(anything));
  }, skip: skip);

  test('draftFaces: taper about a neutral plane', () {
    final box = OcctShape.box(Vec3.zero, 10, 10, 10);
    var side = -1;
    for (var i = 1; i <= box.faceCount; i++) {
      if ((box.faceAt(i).mass.centroid.x - 10).abs() < 1e-9) side = i;
    }
    expect(side, greaterThan(0));
    // +10° with pull +Z about the z=0 plane: the x=10 wall leans inward going
    // up, so the solid is a trapezoidal prism (top edge in by 10·tan10°).
    final drafted = box.draftFaces([side], Vec3.unitZ, math.pi / 18, const Vec3(5, 5, 0));
    expect(drafted.isValid, isTrue);
    expect(drafted.mass.volume,
        closeTo(10 * 10 * (10 + 10 - 10 * math.tan(math.pi / 18)) / 2, 1e-6));
    // Negative angle flares outward.
    final flared = box.draftFaces([side], Vec3.unitZ, -math.pi / 18, const Vec3(5, 5, 0));
    expect(flared.mass.volume, greaterThan(1000));
    // A pull direction whose neutral plane misses the face fails.
    expect(() => box.draftFaces([side], Vec3.unitX, math.pi / 18, const Vec3(0, 5, 5)), throwsA(anything));
  }, skip: skip);
}
