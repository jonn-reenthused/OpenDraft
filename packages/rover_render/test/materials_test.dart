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

  Future<Uint8List> render(Drawing d) async {
    final scene = BBox3.fromPoints(const [Vec3(0, 0, 0), Vec3(40, 30, 20)]);
    final view = ProjectedViewTransform(
        Camera3.named(NamedView.swIso).fit(scene, size.aspectRatio), scene, size);
    final rec = ui.PictureRecorder();
    Scene3DRenderer(d).paint(
        Canvas(rec), view, style: VisualStyle.shaded, background: bg);
    final img = await rec.endRecording().toImage(size.width.round(), size.height.round());
    return (await img.toByteData())!.buffer.asUint8List();
  }

  int px(Uint8List rgba, int x, int y) {
    final i = (y * size.width.round() + x) * 4;
    return (rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2];
  }

  test('material diffuse overrides the entity color', () async {
    final d = Drawing.create();
    d.transaction((tx) {
      final m = d.putMaterial(
          tx, MaterialDef(name: 'Blue', diffuseMethod: 1, diffuseColor: MaterialColor.rgb(0x2040C0)));
      tx.add(Solid3dEntity(
          brep: 'b',
          localMesh: boxMesh(Vec3.zero, 40, 30, 20),
          common: EntityCommon(color: const AcColor(1), material: m.handle)));
    });
    final scene = BBox3.fromPoints(const [Vec3(0, 0, 0), Vec3(40, 30, 20)]);
    final view = ProjectedViewTransform(
        Camera3.named(NamedView.swIso).fit(scene, size.aspectRatio), scene, size);
    final p = view.project(const Vec3(20, 15, 20)); // top face centre
    final c = px(await render(d), p.dx.round(), p.dy.round());
    expect(c >> 16 & 0xFF, lessThan(0x80), reason: 'red channel of a blue material');
    expect(c & 0xFF, greaterThan(0x60), reason: 'blue channel dominates');
  });

  test('material opacity composites against the background', () async {
    Drawing scene0({MaterialDef? mat}) {
      final d = Drawing.create();
      d.transaction((tx) {
        Handle h = Handle.none;
        if (mat != null) h = d.putMaterial(tx, mat).handle;
        tx.add(Solid3dEntity(
            brep: 'b',
            localMesh: boxMesh(Vec3.zero, 40, 30, 20),
            common: EntityCommon(material: h)));
      });
      return d;
    }

    final scene = BBox3.fromPoints(const [Vec3(0, 0, 0), Vec3(40, 30, 20)]);
    final view = ProjectedViewTransform(
        Camera3.named(NamedView.swIso).fit(scene, size.aspectRatio), scene, size);
    final p = view.project(const Vec3(20, 15, 20));
    final x = p.dx.round(), y = p.dy.round();

    final opaque = px(await render(scene0()), x, y);
    final half = px(await render(scene0(mat: const MaterialDef(name: 'Glass', opacity: 0.5))), x, y);
    final bgi = bg.toARGB32() & 0xFFFFFF;
    // Half-opacity lies between the opaque shade and the background.
    for (var ch = 16; ch >= 0; ch -= 8) {
      final o = (opaque >> ch) & 0xFF, h = (half >> ch) & 0xFF, b = (bgi >> ch) & 0xFF;
      final lo = o < b ? o : b, hi = o < b ? b : o;
      expect(h, inInclusiveRange(lo - 4, hi + 4), reason: 'channel $ch: $o vs $h vs $b');
    }
    expect(half, isNot(opaque), reason: 'opacity must change the shade');
  });
}
