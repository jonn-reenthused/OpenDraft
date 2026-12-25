import 'dart:ui' as ui;
import 'dart:typed_data';
import 'dart:io';
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_render/rover_render.dart';

void main() {
  group('ViewTransform', () {
    const v = ViewTransform(center: Vec2(10, 10), scale: 2, size: Size(200, 100));
    test('world <-> screen round trip, Y flipped', () {
      expect(v.worldToScreen(const Vec2(10, 10)), const Offset(100, 50));
      expect(v.worldToScreen(const Vec2(11, 11)), const Offset(102, 48));
      final w = v.screenToWorld(const Offset(37, 81));
      expect(v.worldToScreen(w).dx, closeTo(37, 1e-9));
      expect(v.worldToScreen(w).dy, closeTo(81, 1e-9));
    });
    test('zoom keeps the anchor fixed', () {
      const anchor = Offset(30, 70);
      final before = v.screenToWorld(anchor);
      final z = v.zoomAt(anchor, 3.7);
      expect(z.scale, closeTo(7.4, 1e-12));
      expect(z.screenToWorld(anchor).equals(before, 1e-9), isTrue);
    });
    test('fit shows the whole box', () {
      final f = v.fit(const BBox2(0, 0, 100, 50), margin: 0);
      expect(f.scale, 2);
      expect(f.center, const Vec2(50, 25));
      final pan = f.pan(const Offset(10, 0));
      expect(pan.center.x, closeTo(45, 1e-12));
    });
  });

  Widget host(CommandSession s, ViewController c) => MaterialApp(
        home: Scaffold(body: SizedBox(width: 400, height: 300, child: CadViewport(session: s, controller: c))),
      );

  testWidgets('viewport renders and forwards clicks to the session', (tester) async {
    final d = Drawing.create();
    d.transaction((tx) {
      tx.putRecord(const LayerRecord(name: 'Red', color: AcColor.red));
      tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(100, 50, 0), EntityCommon(layer: 'Red')));
      tx.add(const CircleEntity(Vec3(50, 25, 0), 20));
      tx.add(const ArcEntity(Vec3(0, 50, 0), 10, 0, 3));
      tx.add(LwPolylineEntity(const [LwVertex(Vec2(70, 0), bulge: 0.5), LwVertex(Vec2(100, 0)), LwVertex(Vec2(100, 20))]));
      tx.add(const EllipseEntity(Vec3(20, 10, 0), Vec3(10, 0, 0), 0.5));
    });
    final s = CommandSession(d, registry: createDefaultRegistry())..settings.osnap = true;
    final c = ViewController(d);
    await tester.pumpWidget(host(s, c));
    await tester.pump();
    expect(c.view.size, const Size(400, 300));
    expect(c.view.visibleWorld.containsBox(d.extents), isTrue);

    // Start LINE and click two points through the viewport.
    unawaited(s.runCommand('LINE'));
    await tester.pump();
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    final origin = tester.getTopLeft(find.byType(CadViewport));
    final p0 = c.view.worldToScreen(const Vec2(0, 0));
    await gesture.addPointer(location: origin + p0 + const Offset(2, -2));
    await gesture.moveTo(origin + p0 + const Offset(2, -2));
    await tester.pump();
    expect(s.snap?.mode, OsnapMode.endpoint);
    await gesture.down(origin + p0 + const Offset(2, -2));
    await gesture.up();
    await tester.pump();
    expect(s.lastPoint, const Vec3(0, 0, 0));
    await gesture.moveTo(origin + c.view.worldToScreen(const Vec2(100, 0)) + const Offset(0, 40));
    await tester.pump();
    expect(s.preview, isNotEmpty);
    await s.escape();
    await tester.pump();

    // Scroll zoom changes scale around the cursor.
    final before = c.view.scale;
    await tester.sendEventToBinding(PointerScrollEvent(position: origin + const Offset(200, 150), scrollDelta: const Offset(0, -200)));
    await tester.pump();
    expect(c.view.scale, greaterThan(before));
    await gesture.removePointer();
  });

  testWidgets('golden: basic drawing', (tester) async {
    final d = Drawing.create();
    d.transaction((tx) {
      tx.putRecord(const LayerRecord(name: 'Walls', color: AcColor.red));
      tx.putRecord(const LayerRecord(name: 'Pipes', color: AcColor.cyan, linetype: 'DASHED'));
      tx.add(LwPolylineEntity.fromPolyline(
          Polyline2.fromPoints(const [Vec2(0, 0), Vec2(200, 0), Vec2(200, 120), Vec2(0, 120)], closed: true),
          common: const EntityCommon(layer: 'Walls')));
      tx.add(const LineEntity(Vec3(10, 60, 0), Vec3(190, 60, 0), EntityCommon(layer: 'Pipes')));
      tx.add(const CircleEntity(Vec3(100, 60, 0), 30, EntityCommon(color: AcColor.yellow)));
      tx.add(const ArcEntity(Vec3(0, 0, 0), 40, 0, 1.5707963267948966, EntityCommon(color: AcColor.green)));
      tx.add(const TextEntity(TextProps(insertion: Vec3(100, 100, 0), alignPoint: Vec3(100, 100, 0), height: 8, value: 'ROOM 101',
          halign: HAlign.center, valign: VAlign.middle)));
      tx.add(const MTextEntity(insertion: Vec3(10, 115, 0), text: r'Line one\PLine two', height: 4, common: EntityCommon(color: AcColor.cyan)));
      tx.add(const TextEntity(TextProps(insertion: Vec3(150, 10, 0), height: 6, value: 'Rotated', rotation: 0.6)));
      tx.add(HatchEntity.withPattern([
        Polyline2.fromPoints(const [Vec2(140, 70), Vec2(195, 70), Vec2(195, 115), Vec2(140, 115)], closed: true),
        Polyline2([const PolyVertex(Vec2(160, 92), 1), const PolyVertex(Vec2(175, 92), 1)], closed: true),
      ], 'ANSI31', scale: 1.5, common: const EntityCommon(color: AcColor.magenta)));
      tx.add(HatchEntity.withPattern([
        Polyline2.fromPoints(const [Vec2(5, 5), Vec2(25, 5), Vec2(25, 25)], closed: true),
      ], 'SOLID', common: const EntityCommon(color: AcColor.blue)));
      tx.add(const DimensionEntity(dimType: DimType.linear, defPoint: Vec3(100, -12, 0), textMid: Vec3(100, -12, 0),
          p13: Vec3(0, 0, 0), p14: Vec3(200, 0, 0), common: EntityCommon(color: AcColor.green)));
    });
    final s = CommandSession(d, registry: createDefaultRegistry())..settings.grid = false;
    final c = ViewController(d);
    await tester.pumpWidget(host(s, c));
    await tester.pump();
    await expectLater(find.byType(CadViewport), matchesGoldenFile('goldens/basic_drawing.png'));
  });

  testWidgets('golden: paper space layout with a viewport', (tester) async {
    final d = Drawing.create();
    final ps = d.layoutNamed('Layout1')!.blockRecord;
    d.transaction((tx) {
      tx.add(LwPolylineEntity.fromPolyline(
          Polyline2.fromPoints(const [Vec2(0, 0), Vec2(2000, 0), Vec2(2000, 1200), Vec2(0, 1200)], closed: true),
          common: const EntityCommon(color: AcColor.red)));
      tx.add(const CircleEntity(Vec3(1000, 600, 0), 400));
      tx.add(const ViewportEntity(center: Vec3(210, 160, 0), width: 360, height: 220, id: 2,
          viewCenter: Vec2(1000, 600), viewHeight: 1400), owner: ps);
      tx.add(const TextEntity(TextProps(insertion: Vec3(30, 30, 0), height: 6, value: 'TITLE BLOCK')), owner: ps);
    });
    final s = CommandSession(d, registry: createDefaultRegistry());
    final c = ViewController(d);
    await tester.pumpWidget(host(s, c));
    await tester.pump();
    s.setSpace(ps);
    await tester.pump();
    expect(c.isPaper, isTrue);
    expect(c.view.visibleWorld.containsBox(const BBox2(0, 0, 420, 297)), isTrue);
    await expectLater(find.byType(CadViewport), matchesGoldenFile('goldens/paper_layout.png'));
    s.setSpace(d.modelSpace);
    await tester.pump();
    expect(c.isPaper, isFalse);
  });

  testWidgets('golden: raster image, PDF underlay, clipped and faded xref', (tester) async {
    final d = Drawing.create();
    // An xref (resolved in memory) clipped to its left half.
    final child = Drawing.create()
      ..transaction((tx) {
        tx.add(LwPolylineEntity.fromPolyline(
            Polyline2.fromPoints(const [Vec2(0, 0), Vec2(200, 0), Vec2(200, 100), Vec2(0, 100)], closed: true),
            common: const EntityCommon(color: AcColor.yellow)));
        tx.add(const CircleEntity(Vec3(100, 50, 0), 40, EntityCommon(color: AcColor.yellow)));
      });
    final content = flattenXref(child, 'SITE');
    d.xrefResolver = (b) => b.name == 'SITE' ? content : null;
    late Handle img, pdf;
    d.transaction((tx) {
      final rec = tx.putRecord(const BlockRecord(name: 'SITE'));
      tx.putBlock(BlockDef(name: 'SITE', recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next(),
          flags: 4, xrefPath: 'site.dxf'));
      tx.add(withClip(InsertEntity('SITE', const Vec3(250, 0, 0)), const ClipBoundary([Vec2(-10, -10), Vec2(120, 110)])));
      img = tx.addImageDef('plan.png', 64, 48);
      tx.add(ImageEntity(insertion: Vec3.zero, u: const Vec3(3, 0, 0), v: const Vec3(0, 3, 0), widthPx: 64, heightPx: 48,
          definition: img, clipping: true, clipBoundary: const [Vec2(0, 0), Vec2(48, 47)]));
      pdf = tx.addPdfDef('sheet.pdf', 1);
      tx.add(PdfUnderlayEntity(insertion: const Vec3(0, 160, 0), definition: pdf, scale: const Vec3(0.5, 0.5, 1), flags: 2));
    });
    d.underlaySize = (h) => h == pdf ? const Vec2(210, 120) : null;
    final pngBytes = File('../../tools/fixtures/plan.png').readAsBytesSync();
    Future<ui.Image?> fakePdf(Uint8List _, int page, int width) async {
      final rec = ui.PictureRecorder();
      final c = Canvas(rec);
      final h = (width * 120 / 210).round();
      c.drawRect(Rect.fromLTWH(0, 0, width.toDouble(), h.toDouble()), Paint()..color = const Color(0xFFFFFFFF));
      c.drawLine(Offset.zero, Offset(width.toDouble(), h.toDouble()), Paint()
        ..color = const Color(0xFF0000FF)
        ..strokeWidth = width / 50);
      return rec.endRecording().toImage(width, h);
    }

    final rasters = ReferenceRasterCache(d, bytes: (h) => h == img || h == pdf ? Uint8List.fromList(pngBytes) : null, pdfRasterizer: fakePdf);
    final s = CommandSession(d, registry: createDefaultRegistry());
    final c = ViewController(d);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SizedBox(width: 800, height: 600, child: CadViewport(session: s, controller: c, rasters: rasters)))));
    await tester.pump();
    c.zoomWindow(const BBox2(-10, -10, 480, 230));
    await tester.pump();
    await tester.runAsync(() async {
      for (var i = 0; i < 50 && (rasters.image(img) == null || rasters.pdfPage(pdf, 400) == null); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pump();
    expect(rasters.image(img), isNotNull);
    expect(rasters.pdfPage(pdf, 400), isNotNull);
    await expectLater(find.byType(CadViewport), matchesGoldenFile('goldens/references.png'));
  });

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

  testWidgets('3D view: projection, picking, and visual style goldens', (tester) async {
    final d = Drawing.create();
    late Handle boxH;
    d.transaction((tx) {
      boxH = tx.add(Solid3dEntity(brep: 'b', localMesh: boxMesh(Vec3.zero, 40, 30, 20), common: const EntityCommon(color: AcColor.white))).handle;
      tx.add(MeshEntity(boxMesh(const Vec3(60, 0, 0), 20, 20, 50), common: const EntityCommon(color: AcColor.cyan)));
      tx.add(const CircleEntity(Vec3(0, 60, 0), 15, EntityCommon(color: AcColor.yellow)));
      tx.add(const LineEntity(Vec3(-20, -20, 0), Vec3(100, -20, 0), EntityCommon(color: AcColor.red)));
    });
    final s = CommandSession(d, registry: createDefaultRegistry());
    final c = ViewController(d);
    await tester.pumpWidget(host(s, c));
    await tester.pump();
    c.setNamedView(NamedView.swIso);
    await tester.pump();
    expect(c.is3D, isTrue);
    final v = c.view as ProjectedViewTransform;
    // Ground points round-trip through the screen.
    const p = Vec2(12, -7);
    expect(v.screenToWorld(v.worldToScreen(p)).equals(p, 1e-6), isTrue);
    // A ray through the projected top-centre of the box hits it.
    final top = v.project(const Vec3(20, 15, 20));
    expect(pick3d(d, v, top)?.handle, boxH);
    expect(s.pick(v.screenToWorld(top), 1), isNull, reason: 'no pointer yet: 2D fallback');
    await expectLater(find.byType(CadViewport), matchesGoldenFile('goldens/view3d_conceptual.png'));
    c.visualStyle = VisualStyle.hidden;
    await tester.pump();
    await expectLater(find.byType(CadViewport), matchesGoldenFile('goldens/view3d_hidden.png'));
    // Orbit keeps Z up; plan returns to 2D.
    c.orbit(const Offset(40, 0));
    expect(c.camera!.up, Vec3.unitZ);
    c.setNamedView(null);
    await tester.pump();
    expect(c.is3D, isFalse);
  });
}
