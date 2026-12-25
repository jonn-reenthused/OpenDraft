import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_render/rover_render.dart';

import 'section_test.dart' show boxMesh;

void main() {
  const size = Size(400, 300);

  ProjectedViewTransform view(BBox3 scene) => ProjectedViewTransform(
      Camera3.named(NamedView.swIso).fit(scene, size.aspectRatio), scene, size);

  Drawing scene() {
    final d = Drawing.create();
    d.transaction((tx) {
      tx.add(Solid3dEntity(brep: 'b1', localMesh: boxMesh(Vec3.zero, 10, 10, 10)));
      tx.add(Solid3dEntity(brep: 'b2', localMesh: boxMesh(const Vec3(30, 0, 0), 10, 10, 10)));
    });
    return d;
  }

  test('gripSnap3d snaps to the nearest corner keeping its Z', () {
    final d = scene();
    final v = view(d.modelSpaceEntities.fold(BBox3.empty, (b, e) => b.union(e.bbox3)));
    final corner = const Vec3(10, 10, 10);
    final s = gripSnap3d(d, v, v.worldToScreen3(corner), tolerancePx: 6);
    expect(s, isNotNull);
    expect(s!.$1.equals(corner, 1e-9), isTrue);
    expect(s.$2, OsnapMode.endpoint);
    expect(s.$3, d.modelSpaceEntities.first.handle);
  });

  test('gripSnap3d excludes the dragged entity and misses empty space', () {
    final d = scene();
    final v = view(d.modelSpaceEntities.fold(BBox3.empty, (b, e) => b.union(e.bbox3)));
    final first = d.modelSpaceEntities.first.handle;
    // Corner of box 1, excluded: nearest grip of box 2 is far away -> null.
    expect(
        gripSnap3d(d, v, v.worldToScreen3(const Vec3(10, 10, 10)),
            exclude: first, tolerancePx: 4),
        isNull);
    // The same spot snaps to box 2's own corner when that's what's there.
    final s = gripSnap3d(d, v, v.worldToScreen3(const Vec3(30, 0, 10)), tolerancePx: 6);
    expect(s!.$3, d.modelSpaceEntities.last.handle);
  });

  test('gripHit3d finds the selected entity grip under the pointer', () {
    final d = scene();
    final e = d.modelSpaceEntities.first;
    final v = view(d.modelSpaceEntities.fold(BBox3.empty, (b, x) => b.union(x.bbox3)));
    // Face-centre grip of the top face (z=10).
    final i = e.gripPoints3.indexWhere((g) => g.z > 9 && g.x > 4 && g.x < 6);
    final hit = gripHit3d(d, [e.handle], v, v.worldToScreen3(e.gripPoints3[i]),
        tolerancePx: 4);
    expect(hit, isNotNull);
    expect(hit!.$1.handle, e.handle);
    expect(hit.$2, i);
    // Off a grip: nothing.
    expect(gripHit3d(d, [e.handle], v, const Offset(10, 10), tolerancePx: 1),
        isNull);
  });
}
