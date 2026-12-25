import 'dart:typed_data';

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

/// A 10x10x10 box mesh with feature edges and per-face triangle ids.
Mesh3 boxMesh([Vec3 o = Vec3.zero, double s = 10]) {
  final v = [
    for (final z in [0.0, s])
      for (final y in [0.0, s])
        for (final x in [0.0, s]) o + Vec3(x, y, z)
  ];
  const quads = [
    [0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]
  ];
  final m = Mesh3.fromTriangles(v, [for (final q in quads) ...[q[0], q[1], q[2], q[0], q[2], q[3]]]);
  return Mesh3(m.positions, m.indices,
      faceIds: Uint32List.fromList([for (var i = 0; i < 6; i++) ...[i, i]]),
      edges: m.featureEdges());
}

void main() {
  final solid = Solid3dEntity(brep: 'b', localMesh: boxMesh());

  test('a box offers 8 corner, 12 edge-centre and 6 face-centre grips', () {
    final gs = solid.gripPoints3;
    final ks = solid.gripKinds3!;
    expect(gs, hasLength(26));
    expect(ks, hasLength(26));
    for (var k in Grip3Kind.values) {
      expect(
          [for (var i = 0; i < 26; i++) if (ks[i] == k) gs[i]],
          hasLength(switch (k) { Grip3Kind.corner => 8, Grip3Kind.edge => 12, Grip3Kind.face => 6, _ => 0 }));
    }
    // Face centres sit at the middle of each face plane.
    expect(gs.where((g) => g.equals(const Vec3(5, 5, 10), 1e-9)), hasLength(1));
    // Edge midpoints, e.g. the top front edge.
    expect(gs.any((g) => g.equals(const Vec3(5, 0, 10), 1e-9)), isTrue);
  });

  test('gripPoints projects the 3D grips; indexes correspond', () {
    expect(solid.gripPoints, hasLength(solid.gripPoints3.length));
    for (var i = 0; i < solid.gripPoints.length; i++) {
      expect(solid.gripPoints[i], solid.gripPoints3[i].xy);
    }
  });

  test('moveGrip3 translates the whole solid so the grip lands on the target', () {
    final i = solid.gripPoints3.indexWhere((g) => g == Vec3.zero);
    final moved = solid.moveGrip3(i, const Vec3(30, 40, 20)) as Solid3dEntity;
    expect(moved.gripPoints3[i], const Vec3(30, 40, 20));
    expect(moved.bbox3.min, const Vec3(30, 40, 20));
    expect(moved.bbox3.max, const Vec3(40, 50, 30));
  });

  test('moveGrip (2D) translates in plan, keeping Z', () {
    final i = solid.gripPoints3.indexWhere((g) => g.equals(const Vec3(5, 5, 10), 1e-9));
    final moved = solid.moveGrip(i, const Vec2(20, 20)) as Solid3dEntity;
    expect(moved.bbox3.min, const Vec3(15, 15, 0));
    expect(moved.bbox3.max, const Vec3(25, 25, 10));
  });
}
