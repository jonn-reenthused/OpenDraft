import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

Drawing child() {
  final d = Drawing.create();
  d.transaction((tx) {
    tx.putRecord(const LayerRecord(name: 'Walls', color: AcColor.red));
    tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(100, 0, 0), EntityCommon(layer: 'Walls')));
    final rec = tx.putRecord(const BlockRecord(name: 'POST'));
    tx.putBlock(BlockDef(name: 'POST', recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next()));
    tx.add(const CircleEntity(Vec3(0, 0, 0), 2, EntityCommon(color: AcColor.byBlock)), owner: rec.handle);
    tx.add(InsertEntity('POST', const Vec3(50, 0, 0), common: const EntityCommon(layer: 'Walls', color: AcColor.green)));
  });
  return d;
}

void main() {
  test('flattening prefixes layers and expands child blocks', () {
    final c = flattenXref(child(), 'SITE');
    expect(c.entities.map((e) => e.layer).toSet(), {'SITE|Walls'});
    final circle = c.entities.whereType<CircleEntity>().single;
    expect(circle.center.x, 50);
    expect(circle.color, AcColor.green, reason: 'ByBlock resolves to the reference color');
    final deps = dependentRecords(child(), 'SITE');
    expect(deps.whereType<LayerRecord>().single.name, 'SITE|Walls');
    expect(deps.whereType<LayerRecord>().single.flags & 48, 48);
  });

  test('xref inserts resolve through the drawing resolver; clips limit geometry', () {
    final host = Drawing.create();
    final content = flattenXref(child(), 'SITE');
    host.xrefResolver = (b) => b.name == 'SITE' ? content : null;
    final rec = host.transaction((tx) => tx.putRecord(const BlockRecord(name: 'SITE')));
    host.transaction((tx) {
      tx.putBlock(BlockDef(name: 'SITE', recordHandle: rec.handle, beginHandle: host.handles.next(), endHandle: host.handles.next(),
          flags: 4, xrefPath: 'site.dxf'));
      for (final r in dependentRecords(child(), 'SITE')) {
        tx.putRecord(r);
      }
    });
    final ins = host.transaction((tx) => tx.add(InsertEntity('SITE', const Vec3(1000, 0, 0))));
    expect(host.curvesOf(ins), hasLength(2));
    expect(host.bboxOf(ins).minX, 1000);
    expect(host.effectiveColor(host.explodeInsert(ins).whereType<LineEntity>().single), AcColor.red);
    final clipped = host.transaction((tx) {
      final c = withClip(ins, const ClipBoundary([Vec2(40, -5), Vec2(60, 5)]));
      tx.replace(c);
      return c;
    });
    expect(host.clipOf(clipped)!.polygon, hasLength(4));
    expect(host.bboxOf(clipped).width, closeTo(20, 1e-9));
  });

  test('image and pdf definitions are created with dictionaries', () {
    final d = Drawing.create();
    final (img, pdf) = d.transaction((tx) => (tx.addImageDef('plan.png', 640, 480), tx.addPdfDef('sheets/A1.pdf', 2)));
    expect(d.namedObject('ACAD_IMAGE_DICT'), isNotNull);
    expect(d.namedObject('ACAD_IMAGE_VARS'), isNotNull);
    expect(d.namedObject('ACAD_PDFDEFINITIONS'), isNotNull);
    expect(d.referenceDef(img)!.pixelSize, const Vec2(640, 480));
    expect(d.referenceDef(pdf)!.page, '2');
    final im = ImageEntity(insertion: const Vec3(10, 20, 0), u: const Vec3(0.1, 0, 0), v: const Vec3(0, 0.1, 0),
        widthPx: 640, heightPx: 480, definition: img, clipping: true, clipBoundary: const [Vec2(0, 0), Vec2(320, 240)]);
    expect(im.corners[2], const Vec2(74, 68));
    expect(im.worldClip!.first.equals(const Vec2(10.05, 67.95), 1e-9), isTrue);
    d.undo();
    expect(d.namedObject('ACAD_IMAGE_DICT'), isNull);
  });
}
