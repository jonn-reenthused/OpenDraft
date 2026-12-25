import 'dart:io';

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_storage/rover_storage.dart';
import 'package:test/test.dart';

void main() {
  test('save, list, and reopen a DXF', () async {
    final dir = await Directory.systemTemp.createTemp('rover_store');
    addTearDown(() => dir.delete(recursive: true));
    final store = LocalFileStore();
    final d = Drawing.create();
    d.transaction((tx) => tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(5, 5, 0))));
    final path = '${dir.path}/a.dxf';
    await store.save(path, d);
    final listed = await store.list(dir.path);
    expect(listed.single.name, 'a.dxf');
    final back = await store.open(path);
    expect(back.modelSpaceEntities.single, isA<LineEntity>());
    expect(() => store.open('${dir.path}/x.dwg'), throwsUnsupportedError);
  });
}
