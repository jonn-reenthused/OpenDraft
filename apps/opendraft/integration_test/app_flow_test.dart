import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_constraints/rover_constraints.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_dxf/rover_dxf.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_modeling/rover_modeling.dart';
import 'package:rover_occt/rover_occt.dart';
import 'package:rover_plot/rover_plot.dart';
import 'package:rover_render/rover_render.dart';
import 'package:rover_storage/rover_storage.dart';
import 'package:opendraft/main.dart';
import 'package:opendraft/src/app_state.dart';

class _FilePlotHost extends PlotHost {
  final String dir;
  final DocumentState? doc;
  _FilePlotHost(this.dir, [this.doc]);

  @override
  Future<PlotRasters?> prepareRasters(Drawing d) async => doc == null ? null : preparePlotRasters(doc!);
  @override
  Future<bool> savePlot(Uint8List bytes, String suggestedName) async {
    File('$dir/$suggestedName').writeAsBytesSync(bytes);
    return true;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('draw -> save -> reopen, with a Lua plugin command', (tester) async {
    final container = ProviderContainer();
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const OpenDraftApp()));
    await tester.pumpAndSettle();
    // Wait for bundled plugins (loaded after the first frame).
    for (var i = 0; i < 50 && container.read(registryProvider).lookup('STAR') == null; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(container.read(registryProvider).lookup('STAR'), isNotNull, reason: 'bundled Lua plugin should load');

    final doc = container.read(activeDocumentProvider)!;
    final input = find.byKey(const Key('commandInput'));
    Future<void> type(String t) async {
      await tester.enterText(input, t);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 20));
    }

    for (final t in ['LINE', '0,0', '@100<0', '@100<90', 'C', 'CIRCLE', '50,50', '25', 'STAR', '50,50', '20', '6']) {
      await type(t);
    }
    expect(doc.drawing.modelSpaceEntities.length, 5);
    final star = doc.drawing.modelSpaceEntities.whereType<LwPolylineEntity>().single;
    expect(star.vertices.length, 12);

    final dir = await Directory.systemTemp.createTemp('opendraft_it');
    final path = '${dir.path}/flow.dxf';
    await container.read(documentsProvider.notifier).save(doc, path);
    expect(doc.dirty, isFalse);
    expect(File(path).existsSync(), isTrue);

    container.read(documentsProvider.notifier).newDrawing();
    await tester.pump();
    await container.read(documentsProvider.notifier).open(path);
    await tester.pump();
    final reopened = container.read(activeDocumentProvider)!;
    expect(reopened.path, path);
    expect(reopened.drawing.modelSpaceEntities.map((e) => e.dxfType).toList(),
        ['LINE', 'LINE', 'LINE', 'CIRCLE', 'LWPOLYLINE']);
    await dir.delete(recursive: true);
  });

  testWidgets('M2: annotate, block, hatch, layout, plot, save and reopen', (tester) async {
    final container = ProviderContainer();
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const OpenDraftApp()));
    await tester.pumpAndSettle();
    final doc = container.read(activeDocumentProvider)!;
    final dir = await Directory.systemTemp.createTemp('opendraft_m2');
    doc.session.services[plotHostService] = _FilePlotHost(dir.path);
    final input = find.byKey(const Key('commandInput'));
    Future<void> type(String t) async {
      await tester.enterText(input, t);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 20));
    }

    doc.session.pixelSize = 0.5;
    for (final t in [
      'REC', '0,0', '4000,3000',
      'CIRCLE', '2000,1500', '500',
      'HATCH', '100,100', '',
      'TEXT', '200,2700', '100', '0', 'GROUND FLOOR', '',
      'DIMLINEAR', '0,0', '4000,0', '2000,-400',
      'LINE', '0,0', '0,900', '',
      'ATTDEF', '', 'NUM', 'Door number', 'D1', '50,-100', '80', '0',
      'BLOCK', 'DOOR', '0,0', 'L', '', 'Delete',
      'INSERT', 'DOOR', '4000,1000', '1', '90', 'D7',
      'LAYOUT', 'S', 'Layout1',
      'MVIEW', 'F',
      'PLOT', '', 'PDF',
    ]) {
      await type(t);
    }
    final types = doc.drawing.modelSpaceEntities.map((e) => e.dxfType).toSet();
    expect(types, containsAll(['LWPOLYLINE', 'CIRCLE', 'HATCH', 'TEXT', 'DIMENSION', 'INSERT']));
    expect(doc.view.isPaper, isTrue);
    expect(File('${dir.path}/Layout1.pdf').existsSync(), isTrue);

    final path = '${dir.path}/m2.dxf';
    await container.read(documentsProvider.notifier).save(doc, path);
    container.read(documentsProvider.notifier).newDrawing();
    await container.read(documentsProvider.notifier).open(path);
    await tester.pump();
    final re = container.read(activeDocumentProvider)!.drawing;
    expect(re.modelSpaceEntities.map((e) => e.dxfType).toSet(), containsAll(types));
    final ins = re.modelSpaceEntities.whereType<InsertEntity>().single;
    expect(ins.attributes.single.props.value, 'D7');
    expect(re.entitiesOf(re.layoutNamed('Layout1')!.blockRecord).whereType<ViewportEntity>(), hasLength(1));
    final out = Directory('${Directory.systemTemp.path}/opendraft_dxf_out')..createSync(recursive: true);
    File(path).copySync('${out.path}/m2_app.dxf');
    await dir.delete(recursive: true);
  });

  testWidgets('M3: constraints and dynamic blocks survive save and reopen', (tester) async {
    final container = ProviderContainer();
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const OpenDraftApp()));
    await tester.pumpAndSettle();
    final doc = container.read(activeDocumentProvider)!;
    final s = doc.session..pixelSize = 0.5;
    await s.script(['REC', '0,0', '400,200', 'AUTOCONSTRAIN', 'ALL', '', 'GCF', '0,0',
      'DCHORIZONTAL', '0,0', '400,0', '200,-40', '500']);
    await s.script(['LINE', '600,0', '900,0', '', 'BLOCK', 'BAR', '600,0', 'L', '', 'Convert',
      'BEDIT', 'BAR', 'BPARAMETER', 'Linear', 'Len', '600,0', '900,0', 'None',
      'BACTION', 'Len', 'Stretch', '850,-20', '950,20', 'C', '850,-20', '950,20', '', 'BCLOSE']);
    final ins = doc.drawing.modelSpaceEntities.whereType<InsertEntity>().single;
    setDynamicValue(doc.drawing, ins, 'Len', 450.0);
    final dir = await Directory.systemTemp.createTemp('opendraft_m3');
    final path = '${dir.path}/m3.dxf';
    await container.read(documentsProvider.notifier).save(doc, path);
    container.read(documentsProvider.notifier).newDrawing();
    await container.read(documentsProvider.notifier).open(path);
    await tester.pump();
    final re = container.read(activeDocumentProvider)!;
    final d = re.drawing;
    expect(d.constraintSet.constraints, hasLength(6));
    final pl = d.modelSpaceEntities.whereType<LwPolylineEntity>().single;
    expect(pl.polyline.bbox.width, closeTo(500, 1e-6));
    // Constraints are enforced in the reopened drawing.
    await re.session.script(['PARAMETERS', 'Edit', 'd1', '320']);
    expect(d.modelSpaceEntities.whereType<LwPolylineEntity>().single.polyline.bbox.width, closeTo(320, 1e-6));
    final rIns = d.modelSpaceEntities.whereType<InsertEntity>().single;
    expect(d.dynamicValues(rIns)['Len'], 450.0);
    expect(d.curvesOf(rIns).single.bbox.width, closeTo(450, 1e-9));
    final out = Directory('${Directory.systemTemp.path}/opendraft_dxf_out')..createSync(recursive: true);
    File(path).copySync('${out.path}/m3_app.dxf');
    await dir.delete(recursive: true);
  });

  testWidgets('M4: xref, image, and PDF underlay attach, render, plot, save, and reopen', (tester) async {
    final container = ProviderContainer();
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const OpenDraftApp()));
    await tester.pumpAndSettle();
    final dir = await Directory.systemTemp.createTemp('opendraft_m4');
    // Fixtures are bundled as test data next to the host drawing.
    final child = Drawing.create()
      ..transaction((tx) {
        tx.putRecord(const LayerRecord(name: 'Walls', color: AcColor.red));
        tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(500, 0, 0), EntityCommon(layer: 'Walls')));
      });
    File('${dir.path}/site.dxf').writeAsBytesSync(writeDxf(child));
    File('${dir.path}/plan.png').writeAsBytesSync(base64Decode(_planPng));
    File('${dir.path}/sheet.pdf').writeAsStringSync(_sheetPdf, encoding: latin1);
    final docs = container.read(documentsProvider.notifier);
    final doc = container.read(activeDocumentProvider)!;
    final hostPath = '${dir.path}/host.dxf';
    await docs.save(doc, hostPath);
    final files = _FilePlotHost(dir.path, doc);
    doc.session.services[plotHostService] = files;
    final s = doc.session..pixelSize = 1;
    await s.script(['XATTACH', '${dir.path}/site.dxf', 'Attach', '0,0', '1', '0']);
    await s.script(['IMAGEATTACH', '${dir.path}/plan.png', '0,100', '64', '0']);
    await s.script(['PDFATTACH', '${dir.path}/sheet.pdf', '1', '200,100', '1', '0']);
    expect(doc.refs.references.map((r) => r.status), everyElement(RefStatus.loaded));
    final u = doc.drawing.modelSpaceEntities.whereType<PdfUnderlayEntity>().single;
    expect(doc.drawing.bboxOf(u).width, closeTo(595 / 72 * 25.4, 1e-6), reason: 'metric drawing: page sized in mm');
    // Real decoding and PDFium rendering.
    final img = doc.drawing.modelSpaceEntities.whereType<ImageEntity>().single;
    for (var i = 0; i < 100 && (doc.rasters.image(img.definition) == null || doc.rasters.pdfPage(u.definition, 512) == null); i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(doc.rasters.image(img.definition)!.width, 64);
    expect(doc.rasters.pdfPage(u.definition, 512), isNotNull);
    await s.script(['PLOT', '', 'A4', 'L', 'Fit', 'N', 'PDF']);
    final plotted = File('${dir.path}/Model.pdf').readAsStringSync(encoding: latin1);
    expect(RegExp(r'/Subtype /Image').allMatches(plotted).length, greaterThanOrEqualTo(2));
    await docs.save(doc, hostPath);
    docs.newDrawing();
    await docs.open(hostPath);
    final re = container.read(activeDocumentProvider)!;
    for (var i = 0; i < 40 && re.refs.references.any((r) => r.status != RefStatus.loaded); i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(re.refs.references.map((r) => '${r.name}:${r.status.name}'), ['site:loaded', 'plan.png:loaded', 'sheet.pdf:loaded']);
    expect(re.drawing.block('site')!.xrefPath, 'site.dxf');
    final out = Directory('${Directory.systemTemp.path}/opendraft_dxf_out')..createSync(recursive: true);
    File(hostPath).copySync('${out.path}/m4_app.dxf');
    await dir.delete(recursive: true);
  });

  testWidgets('M5a: solids with the kernel, GPU 3D view, STL/STEP, save and reopen', (tester) async {
    expect(OcctKernel.available, isTrue, reason: 'rover_occt bundled in the app');
    final container = ProviderContainer();
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const OpenDraftApp()));
    await tester.pumpAndSettle();
    final doc = container.read(activeDocumentProvider)!;
    final s = doc.session..pixelSize = 0.1;
    await s.script(['BOX', '0,0', '40,30', '20']);
    await s.script(['CYLINDER', '20,15', '8', '30']);
    await s.script(['SUBTRACT', '0.05,15', '', '28,15', '']);
    // SUBTRACT consumes its sources (hidden feature bodies); the result is
    // the only visible solid.
    final solid = doc.drawing.modelSpaceEntities
        .whereType<Solid3dEntity>()
        .where((e) => !e.common.invisible)
        .single;
    expect(shapeOf(solid).mass.volume, closeTo(40 * 30 * 20 - math.pi * 64 * 20, 1e-6));
    await s.script(['REC', '60,0', '80,20', 'EXTRUDE', 'L', '', '10']);
    expect(
        doc.drawing.modelSpaceEntities.whereType<Solid3dEntity>().where((e) => !e.common.invisible),
        hasLength(2));

    // 3D view rendered with Flutter GPU.
    doc.view.setNamedView(NamedView.swIso);
    for (var i = 0; i < 40 && !GpuScene3DRenderer.ready; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(GpuScene3DRenderer.ready, isTrue, reason: 'FLTEnableFlutterGPU is set in Info.plist');
    await tester.pump();
    expect(doc.view.lastRenderUsedGpu, isTrue);
    final img = GpuScene3DRenderer(doc.drawing).render(doc.view.view as ProjectedViewTransform, const Size(400, 300), 1,
        style: VisualStyle.conceptual)!;
    final px = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final png = (await img.toByteData(format: ui.ImageByteFormat.png))!;
    final shots = Directory('${Directory.systemTemp.path}/opendraft_dxf_out')..createSync(recursive: true);
    File('${shots.path}/gpu3d.png').writeAsBytesSync(png.buffer.asUint8List());
    final center = doc.view.view as ProjectedViewTransform;
    final p = center.project(const Vec3(5, 5, 20));
    // Sample the rendered box top (scaled to the 400x300 render).
    final sx = (p.dx / center.size.width * 400).round(), sy = (p.dy / center.size.height * 300).round();
    final i0 = (sy * 400 + sx) * 4;
    expect([px.getUint8(i0), px.getUint8(i0 + 1), px.getUint8(i0 + 2)], isNot([0x21, 0x28, 0x30]), reason: 'solid drawn, not background');
    final dir = await Directory.systemTemp.createTemp('opendraft_m5');
    await s.script(['STLOUT', 'ALL', '', 'Yes', '${dir.path}/parts.stl']);
    expect(decodeStl(File('${dir.path}/parts.stl').readAsBytesSync()).triangleCount, greaterThan(20));
    await s.script(['EXPORT3D', 'ALL', '', '${dir.path}/parts.step']);
    expect(File('${dir.path}/parts.step').readAsStringSync(), contains('ISO-10303-21'));
    final path = '${dir.path}/m5.dxf';
    await container.read(documentsProvider.notifier).save(doc, path);
    container.read(documentsProvider.notifier).newDrawing();
    await container.read(documentsProvider.notifier).open(path);
    await tester.pump();
    final re = container.read(activeDocumentProvider)!.drawing;
    final solids =
        re.modelSpaceEntities.whereType<Solid3dEntity>().where((e) => !e.common.invisible).toList();
    expect(solids, hasLength(2));
    expect(solids.first.edgeIds, isNotEmpty, reason: 'refreshed with the kernel on open');
    final out = Directory('${Directory.systemTemp.path}/opendraft_dxf_out')..createSync(recursive: true);
    File(path).copySync('${out.path}/m5_app.dxf');
    await dir.delete(recursive: true);
  });
}

const _planPng = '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';

const _sheetPdf = '%PDF-1.4\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R >>\nendobj\n4 0 obj\n<< /Length 51 >>\nstream\n0 0 1 RG 4 w 50 50 495 742 re S 50 50 m 545 792 l S\nendstream\nendobj\nxref\n0 5\n0000000000 65535 f \n0000000009 00000 n \n0000000058 00000 n \n0000000115 00000 n \n0000000202 00000 n \ntrailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n303\n%%EOF\n';
