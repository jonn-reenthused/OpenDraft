import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:rover_document/rover_document.dart';
import 'package:rover_dxf/rover_dxf.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_storage/rover_storage.dart';
import 'package:test/test.dart';

Drawing drawingWith(void Function(Drawing d, Transaction tx) f) {
  final d = Drawing.create();
  d.transaction((tx) => f(d, tx));
  return d;
}

void addXrefBlock(Drawing d, Transaction tx, String name, String path, {bool overlay = false}) {
  final rec = tx.putRecord(BlockRecord(name: name));
  tx.putBlock(BlockDef(name: name, recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next(),
      flags: 4 | (overlay ? 8 : 0), xrefPath: path));
  tx.add(InsertEntity(name, Vec3.zero));
}

class DeniedFiles extends ReferenceFiles {
  const DeniedFiles();
  @override
  Future<bool> exists(String path) async => true;
  @override
  Future<Uint8List> read(String path) async => throw FileSystemException('Operation not permitted', path, const OSError('', 1));
}

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('opendraft_refs'));
  tearDown(() async => dir.delete(recursive: true));

  void save(String rel, Drawing d) {
    final f = File(p.join(dir.path, rel))..createSync(recursive: true);
    f.writeAsBytesSync(writeDxf(d));
  }

  test('relative, nested, overlay, and cyclic xrefs', () async {
    // host.dxf -> refs/site.dxf -> grid.dxf (attached) and notes.dxf (overlay)
    save('refs/grid.dxf', drawingWith((d, tx) => tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(0, 50, 0)))));
    save('refs/notes.dxf', drawingWith((d, tx) => tx.add(const CircleEntity(Vec3(0, 0, 0), 5))));
    save('refs/site.dxf', drawingWith((d, tx) {
      tx.putRecord(const LayerRecord(name: 'Walls', color: AcColor.red));
      tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(100, 0, 0), EntityCommon(layer: 'Walls')));
      addXrefBlock(d, tx, 'GRID', 'grid.dxf');
      addXrefBlock(d, tx, 'NOTES', 'notes.dxf', overlay: true);
      addXrefBlock(d, tx, 'BACK', '../host.dxf');
    }));
    final host = drawingWith((d, tx) {
      addXrefBlock(d, tx, 'SITE', 'refs/site.dxf');
      addXrefBlock(d, tx, 'MISSING', 'nowhere.dxf');
    });
    save('host.dxf', host);
    final m = ReferenceManager(host, formats: defaultFormats(odaConverter: ''), hostPath: p.join(dir.path, 'host.dxf'));
    final refs = await m.loadAll();
    expect(refs.firstWhere((r) => r.name == 'SITE').status, RefStatus.loaded);
    expect(refs.firstWhere((r) => r.name == 'MISSING').status, RefStatus.notFound);
    final ins = host.modelSpaceEntities.whereType<InsertEntity>().first;
    final parts = host.explodeInsert(ins);
    expect(parts.whereType<LineEntity>(), hasLength(2), reason: 'site line + nested grid line');
    expect(parts.whereType<CircleEntity>(), isEmpty, reason: 'nested overlay not loaded');
    expect(host.layer('SITE|Walls')!.color, AcColor.red);
    expect(host.effectiveColor(parts.firstWhere((e) => e.layer == 'SITE|Walls')), AcColor.red);
    // Freezing the dependent layer hides that content.
    host.transaction((tx) => tx.putRecord(host.layer('SITE|Walls')!.copyWith(on: false)));
    expect(host.isVisible(parts.firstWhere((e) => e.layer == 'SITE|Walls')), isFalse);
    // Reload keeps the host override.
    await m.reload(m.references.first);
    expect(host.layer('SITE|Walls')!.on, isFalse);
    m.dispose();
  });

  test('attach, bind, detach, set path, images; watching reports changes', () async {
    save('child.dxf', drawingWith((d, tx) {
      tx.putRecord(const LayerRecord(name: 'A', color: AcColor.blue));
      tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(10, 0, 0), EntityCommon(layer: 'A')));
    }));
    File(p.join(dir.path, 'pic.png')).writeAsBytesSync(File('../../tools/fixtures/plan.png').readAsBytesSync());
    final host = Drawing.create();
    final m = ReferenceManager(host, formats: defaultFormats(odaConverter: ''), hostPath: p.join(dir.path, 'host.dxf'));
    final name = await m.attachXref(p.join(dir.path, 'child.dxf'));
    expect(name, 'child');
    expect(host.block('child')!.xrefPath, 'child.dxf', reason: 'stored relative to the host');
    host.transaction((tx) => tx.add(InsertEntity(name, const Vec3(5, 5, 0))));
    expect(host.curvesOf(host.modelSpaceEntities.single), hasLength(1));

    final img = host.transaction((tx) => tx.addImageDef('pic.png', 64, 48));
    await m.loadAll();
    expect(m.bytesFor(img), isNotNull);
    expect(m.references.firstWhere((r) => r.kind == RefKind.image).status, RefStatus.loaded);

    final changed = m.fileChanges.first;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    save('child.dxf', drawingWith((d, tx) => tx.add(const CircleEntity(Vec3(0, 0, 0), 3))));
    final info = await changed.timeout(const Duration(seconds: 5));
    expect(info.name, 'child');
    await m.reload(info);
    expect(host.explodeInsert(host.modelSpaceEntities.single as InsertEntity).single, isA<CircleEntity>());

    // Move the file and repoint the path.
    File(p.join(dir.path, 'child.dxf')).renameSync(p.join(dir.path, 'moved.dxf'));
    await m.reload(m.references.first);
    expect(m.references.first.status, RefStatus.notFound);
    await m.setPath(m.references.first, p.join(dir.path, 'moved.dxf'));
    expect(m.references.first.status, RefStatus.loaded);

    m.bind(name);
    expect(host.block('child')!.isXref, isFalse);
    expect(host.blockEntities(host.block('child')!).single, isA<CircleEntity>());

    final again = await m.attachXref(p.join(dir.path, 'moved.dxf'), overlay: true);
    expect(host.block(again)!.flags & 8, 8);
    host.transaction((tx) => tx.add(InsertEntity(again, Vec3.zero)));
    m.detach(again);
    expect(host.block(again), isNull);
    expect(host.modelSpaceEntities.whereType<InsertEntity>().where((i) => i.blockName == again), isEmpty);
    m.dispose();
  });

  test('image dimensions and PDF page sizes from headers', () {
    expect(imageDimensions(File('../../tools/fixtures/plan.png').readAsBytesSync()), (64, 48));
    final gif = Uint8List.fromList([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 10, 0, 20, 0]);
    expect(imageDimensions(gif), (10, 20));
    final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 0, 0, 0xFF, 0xC0, 0, 11, 8, 0, 30, 0, 40, 3, 0, 0, 0]);
    expect(imageDimensions(jpeg), (40, 30));
    expect(pdfPageSizes(File('../../tools/fixtures/sheet.pdf').readAsBytesSync()), [const Vec2(595, 842)]);
  });

  test('permission errors report needs access', () async {
    final host = drawingWith((d, tx) => addXrefBlock(d, tx, 'X', '/elsewhere/x.dxf'));
    final m = ReferenceManager(host, formats: defaultFormats(odaConverter: ''), files: const DeniedFiles(), hostPath: '/work/host.dxf');
    final refs = await m.loadAll();
    expect(refs.single.status, RefStatus.needsAccess);
    m.dispose();
  });

  test('DWG provider drives the converter', () async {
    // A fake converter that "converts" by copying with the new extension.
    final script = File(p.join(dir.path, 'oda.sh'))
      ..writeAsStringSync('#!/bin/sh\nfor f in "\$1"/*; do b=\$(basename "\$f"); cp "\$f" "\$2/\${b%.*}.\$(echo \$4 | tr A-Z a-z)"; done\n');
    await Process.run('chmod', ['+x', script.path]);
    final prov = DwgProvider(script.path);
    final d = drawingWith((d, tx) => tx.add(const CircleEntity(Vec3(1, 2, 0), 3)));
    final dwg = await prov.write(d);
    final back = await prov.read(dwg);
    expect(back.modelSpaceEntities.single, isA<CircleEntity>());
    expect(defaultFormats(odaConverter: script.path).forExtension('.dwg'), isNotNull);
    expect(DwgProvider.findConverter(environment: {'ODA_FILE_CONVERTER': script.path}), script.path);
  }, testOn: '!windows');
}
