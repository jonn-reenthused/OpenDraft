import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide ImageInfo, MaterialColor;
import 'package:flutter_test/flutter_test.dart';
import 'package:rover_commands/rover_commands.dart';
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
  const size = Size(400, 300);
  const bg = Color(0xFF212830);

  /// Big box at x∈[0,40] (half removed), small box at x∈[-15,-10] (fully
  /// removed), plus the plane keeping x>=20.
  Drawing scene({bool plane = false, bool hidden = false}) {
    final d = Drawing.create();
    d.transaction((tx) {
      tx.add(Solid3dEntity(brep: 'b1', localMesh: boxMesh(Vec3.zero, 40, 30, 20)));
      // Above and to the left of the big box, so a ray through it does not
      // continue into kept geometry behind.
      tx.add(Solid3dEntity(brep: 'b2', localMesh: boxMesh(const Vec3(-15, 10, 25), 5, 10, 10)));
      if (plane) {
        tx.add(SectionPlaneEntity(
          frame: Frame3.fromNormal(Vec3.unitX, const Vec3(20, 0, 0)),
          halfSize: const Vec2(60, 60),
          common: EntityCommon(invisible: hidden),
        ));
      }
    });
    return d;
  }

  ProjectedViewTransform view() {
    final scene = BBox3.fromPoints(const [Vec3(-15, 0, 0), Vec3(40, 30, 35)]);
    return ProjectedViewTransform(
        Camera3.named(NamedView.swIso).fit(scene, size.aspectRatio), scene, size);
  }

  Future<Uint8List> render(Drawing d) async {
    final rec = ui.PictureRecorder();
    Scene3DRenderer(d).paint(Canvas(rec), view(), style: VisualStyle.shaded, background: bg);
    final img = await rec.endRecording().toImage(size.width.round(), size.height.round());
    return (await img.toByteData())!.buffer.asUint8List();
  }

  int px(Uint8List rgba, int x, int y) {
    final i = (y * size.width.round() + x) * 4;
    return (rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2];
  }

  test('a fully removed solid is not pickable; kept geometry is', () {
    final v = view();
    final whole = scene();
    final removedFace = v.project(const Vec3(-15, 15, 30)); // small box face
    expect(pick3d(whole, v, removedFace), isA<Solid3dEntity>());

    final sectioned = scene(plane: true);
    expect(pick3d(sectioned, v, removedFace) is Solid3dEntity, isFalse,
        reason: 'the clipped-away box cannot be picked');

    final keptFace = v.project(const Vec3(40, 15, 10));
    expect(pick3d(sectioned, v, keptFace), isA<Solid3dEntity>());

    // And the plane's indicator quad is itself pickable.
    final planeSpot = v.project(const Vec3(20, 45, 25)); // inside the quad, off the solids
    expect(pick3d(sectioned, v, planeSpot), isA<SectionPlaneEntity>());
  });

  test('the removed half renders clipped + capped; hidden plane disables it', () async {
    final v = view();
    final whole = await render(scene());
    final cut = await render(scene(plane: true));
    final off = await render(scene(plane: true, hidden: true));

    final removedSpot = v.project(const Vec3(0, 15, 10)); // removed face of the big box
    final wholePx = px(whole, removedSpot.dx.round(), removedSpot.dy.round());
    expect(wholePx, isNot(bg.toARGB32() >> 8), reason: 'solid face is drawn');
    expect(px(cut, removedSpot.dx.round(), removedSpot.dy.round()), isNot(wholePx),
        reason: 'removed half is clipped away (background or plane tint)');
    expect(px(off, removedSpot.dx.round(), removedSpot.dy.round()), wholePx,
        reason: 'a hidden plane does not clip');

    // The cut face is capped: a pixel on the section plane shows solid colour.
    final capSpot = v.project(const Vec3(20, 15, 10));
    expect(px(cut, capSpot.dx.round(), capSpot.dy.round()), isNot(bg.toARGB32() >> 8),
        reason: 'cut face is capped');
  });
}
