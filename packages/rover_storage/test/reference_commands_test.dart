import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_dxf/rover_dxf.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_storage/rover_storage.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late Drawing d;
  late CommandSession s;
  late ReferenceManager refs;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('opendraft_refcmd');
    final child = Drawing.create();
    child.transaction((tx) {
      tx.putRecord(const LayerRecord(name: 'Walls', color: AcColor.red));
      tx.add(LwPolylineEntity.fromPolyline(
          Polyline2.fromPoints(const [Vec2(0, 0), Vec2(100, 0), Vec2(100, 60), Vec2(0, 60)], closed: true),
          common: const EntityCommon(layer: 'Walls')));
    });
    File(p.join(dir.path, 'child.dxf')).writeAsBytesSync(writeDxf(child));
    File(p.join(dir.path, 'plan.png')).writeAsBytesSync(File('../../tools/fixtures/plan.png').readAsBytesSync());
    File(p.join(dir.path, 'sheet.pdf')).writeAsBytesSync(File('../../tools/fixtures/sheet.pdf').readAsBytesSync());
    d = Drawing.create();
    refs = ReferenceManager(d, formats: defaultFormats(odaConverter: ''), hostPath: p.join(dir.path, 'host.dxf'));
    s = CommandSession(d, registry: createDefaultRegistry())
      ..settings.osnap = false
      ..services[referenceServiceKey] = refs;
    s.pixelSize = 0.5;
  });
  tearDown(() async {
    refs.dispose();
    await dir.delete(recursive: true);
  });

  test('XATTACH, XCLIP, XREF unload/reload/bind', () async {
    await s.script(['XATTACH', p.join(dir.path, 'child.dxf'), 'Attach', '1000,0', '2', '0']);
    final ins = d.modelSpaceEntities.whereType<InsertEntity>().single;
    expect(d.block(ins.blockName)!.xrefPath, 'child.dxf');
    expect(d.bboxOf(ins).width, closeTo(200, 1e-9));
    await s.script(['XCLIP', '1000,0', '', 'New', 'Rectangular', '1000,0', '1100,120']);
    final clipped = d.modelSpaceEntities.whereType<InsertEntity>().single;
    expect(d.clipOf(clipped)!.polygon.first, Vec2.zero);
    expect(d.bboxOf(clipped).width, closeTo(100, 1e-9));
    await s.script(['XREF', '?']);
    expect(s.history.last, contains('Loaded'));
    await s.script(['XREF', 'Unload', 'child']);
    expect(d.curvesOf(clipped), isEmpty);
    await s.script(['XREF', 'Reload', 'child']);
    expect(d.curvesOf(clipped), isNotEmpty);
    await s.script(['XREF', 'Bind', 'child']);
    expect(d.block('child')!.isXref, isFalse);
    expect(d.layer(r'child$0$Walls'), isNotNull);
  });

  test('IMAGEATTACH, IMAGECLIP, IMAGEADJUST', () async {
    await s.script(['IMAGEATTACH', p.join(dir.path, 'plan.png'), '0,0', '640', '0']);
    final img = d.modelSpaceEntities.whereType<ImageEntity>().single;
    expect(img.widthPx, 64);
    expect(img.corners[2].equals(const Vec2(640, 480), 1e-9), isTrue);
    expect(d.referenceDef(img.definition)!.path, 'plan.png');
    expect(d.objects.any((o) => o.handle == img.reactor), isTrue);
    expect(refs.bytesFor(img.definition), isNotNull);
    await s.script(['IMAGECLIP', '320,240', 'New', 'Rectangular', '0,0', '320,240']);
    final c = d.modelSpaceEntities.whereType<ImageEntity>().single;
    expect(c.clipping, isTrue);
    final clip = BBox2.fromPoints(c.worldClip!);
    expect(clip.max.equals(const Vec2(320, 240), 1e-9), isTrue, reason: "$clip ${c.clipBoundary}");
    await s.script(['IMAGEADJUST', 'ALL', '', '60', '55', '30']);
    expect(d.modelSpaceEntities.whereType<ImageEntity>().single.fade, 30);
    // Round trip through DXF keeps the image and its definition.
    final back = readDxf(writeDxf(d));
    expect(back.referenceDef(back.modelSpaceEntities.whereType<ImageEntity>().single.definition)!.path, 'plan.png');
  });

  test('PDFATTACH sizes the underlay from the page; PDFCLIP', () async {
    d.header.units = Units.millimeters;
    await s.script(['PDFATTACH', p.join(dir.path, 'sheet.pdf'), '1', '0,0', '1', '0']);
    final u = d.modelSpaceEntities.whereType<PdfUnderlayEntity>().single;
    final box = d.bboxOf(u);
    expect(box.width, closeTo(595 / 72 * 25.4, 1e-6));
    expect(box.height, closeTo(842 / 72 * 25.4, 1e-6));
    await s.script(['PDFCLIP', '0,0', 'New', 'Rectangular', '10,10', '100,100']);
    final c = d.modelSpaceEntities.whereType<PdfUnderlayEntity>().single;
    expect(c.clipping, isTrue);
    expect(BBox2.fromPoints(c.worldClip()!).max.equals(const Vec2(100, 100), 1e-9), isTrue);
    expect(refs.describe().single, contains('pdf'));
  });
}
