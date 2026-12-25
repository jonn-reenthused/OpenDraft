import 'dart:math' as math;

import 'package:flutter/material.dart' hide ImageInfo;
import 'package:flutter_test/flutter_test.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_render/rover_render.dart';

Mesh3 boxMesh(Vec3 o, double sx, double sy, double sz) {
  final v = [
    for (final z in [0.0, sz])
      for (final y in [0.0, sy])
        for (final x in [0.0, sx]) o + Vec3(x, y, z)
  ];
  const quads = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]];
  final m = Mesh3.fromTriangles(v, [for (final q in quads) ...[q[0], q[1], q[2], q[0], q[2], q[3]]]);
  return Mesh3(m.positions, m.indices, edges: m.featureEdges());
}

void main() {
  test('pickFeature3d resolves faces, edges, vertices', () {
    final d = Drawing.create();
    late Handle bigH, smallH;
    d.transaction((tx) {
      bigH = tx.add(Solid3dEntity(brep: 'b', localMesh: boxMesh(Vec3.zero, 40, 30, 20))).handle;
      smallH = tx.add(Solid3dEntity(brep: 'b', localMesh: boxMesh(const Vec3(50, 0, 0), 10, 10, 10))).handle;
    });
    final scene = BBox3.fromPoints(const [Vec3(0, 0, 0), Vec3(60, 30, 20)]);
    final view = ProjectedViewTransform(
        Camera3.named(NamedView.swIso).fit(scene, 800 / 600), scene, const Size(800, 600));
    (Entity, AlignFeature)? at(Vec3 p) => pickFeature3d(d, view, view.project(p));

    final top = at(const Vec3(55, 5, 10))!.$2;
    expect(top.kind, AlignFeatureKind.face, reason: 'top-face centre is a face');
    expect(top.direction, Vec3.unitZ);
    final front = at(const Vec3(55, 0, 5))!.$2;
    expect(front.kind, AlignFeatureKind.face);
    expect(front.direction, -Vec3.unitY);
    final edge = at(const Vec3(55, 0, 10))!.$2;
    expect(edge.kind, AlignFeatureKind.line, reason: 'top-front edge midpoint is a line');
    expect(edge.direction!.cross(Vec3.unitX).length, closeTo(0, 1e-9), reason: 'along X');
    final corner = at(const Vec3(60, 0, 10))!.$2;
    expect(corner.kind, AlignFeatureKind.point, reason: 'corner is a point');
    expect(corner.point, const Vec3(60, 0, 10));
    expect(at(const Vec3(55, 5, 10))!.$1.handle, smallH);
    expect(at(const Vec3(20, 15, 20))!.$1.handle, bigH);
    // A far edge hidden behind a face must not win the pick (covered by the
    // face assertion above: the pick is a face, not a line).
  });

  test('pickSolidEdge3d resolves B-rep edge ids with occlusion', () {
    final d = Drawing.create();
    late Handle bigH, smallH;
    d.transaction((tx) {
      bigH = tx.add(Solid3dEntity(
          brep: 'b',
          localMesh: boxMesh(Vec3.zero, 40, 30, 20),
          edgeIds: [for (var i = 0; i < 12; i++) i + 1])).handle;
      smallH = tx.add(Solid3dEntity(
          brep: 'b',
          localMesh: boxMesh(const Vec3(50, 0, 0), 10, 10, 10),
          edgeIds: [for (var i = 0; i < 12; i++) i + 1])).handle;
    });
    final scene = BBox3.fromPoints(const [Vec3(0, 0, 0), Vec3(60, 30, 20)]);
    final view = ProjectedViewTransform(
        Camera3.named(NamedView.swIso).fit(scene, 800 / 600), scene, const Size(800, 600));
    (Solid3dEntity, int)? at(Vec3 p) => pickSolidEdge3d(d, view, view.project(p));

    // Clicking a visible edge returns its entity and the matching edge id.
    final hit = at(const Vec3(55, 0, 10))!;
    expect(hit.$1.handle, smallH);
    final seg = hit.$1.mesh.edges[hit.$2 - 1];
    final probe = Ray3(const Vec3(55, 0, 10), Vec3.unitX);
    expect(
      [for (var i = 1; i < seg.length; i++) (probe.closestPointOnSegment(seg[i - 1], seg[i]) - const Vec3(55, 0, 10)).length]
          .fold(double.infinity, (a, b) => math.min(a, b)),
      closeTo(0, 1e-9),
      reason: 'returned edge polyline passes through the clicked point',
    );

    // The small box's far top edge projects onto its top-face centre, but it
    // is hidden by the face — no edge resolves there.
    expect(at(const Vec3(55, 5, 10)), isNull);
    // Away from any solid: nothing.
    expect(pickSolidEdge3d(d, view, const Offset(2, 2)), isNull);
    // An edge on the big box resolves too (and against the right entity).
    expect(at(const Vec3(20, 0, 20))!.$1.handle, bigH);
  });
}
