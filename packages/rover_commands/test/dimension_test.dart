import 'dart:math' as math;

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:test/test.dart';

void main() {
  late Drawing d;
  late CommandSession s;
  setUp(() {
    d = Drawing.create();
    s = CommandSession(d, registry: createDefaultRegistry())..settings.osnap = false;
  });

  DimensionEntity dim() => d.modelSpaceEntities.whereType<DimensionEntity>().single;
  List<Entity> parts() => d.dimensionParts(dim());
  String text() => parts().whereType<MTextEntity>().single.text;

  test('DIMLINEAR horizontal: geometry, text, and block', () async {
    await s.script(['DIMLINEAR', '0,0', '100,30', '50,50']);
    final dm = dim();
    expect(dm.rotation, 0);
    expect(dm.measurement, closeTo(100, 1e-9));
    expect(dm.blockName, startsWith('*D'));
    expect(d.block(dm.blockName), isNotNull);
    expect(text(), '100');
    expect(parts().whereType<SolidEntity>(), hasLength(2));
    // Extension lines run from the origins to past the dimension line.
    final ext = parts().whereType<LineEntity>().where((l) => l.start.x == l.end.x).toList();
    expect(ext, hasLength(2));
    expect(ext.first.end.y, closeTo(50 + 1.25, 1e-9));
    expect(d.layer('Defpoints')!.plot, isFalse);
  });

  test('DIMLINEAR picks vertical when located to the side', () async {
    await s.script(['DLI', '0,0', '100,30', '150,10']);
    expect(dim().rotation, closeTo(math.pi / 2, 1e-12));
    expect(dim().measurement, closeTo(30, 1e-9));
  });

  test('DIMALIGNED with text override, select-object origins', () async {
    await s.script(['LINE', '0,0', '30,40', '']);
    s.pixelSize = 0.1;
    await s.script(['DIMALIGNED', '', '15,20', 'T', 'L=<>', '0,10']);
    expect(dim().measurement, closeTo(50, 1e-9));
    expect(text(), 'L=50');
  });

  test('DIMRADIUS and DIMDIAMETER', () async {
    await s.script(['CIRCLE', '0,0', '10']);
    s.pixelSize = 0.1;
    await s.script(['DIMRADIUS', '10,0', '20,20']);
    expect(text(), 'R10');
    await s.script(['ERASE', 'L', '']);
    await s.script(['DIMDIAMETER', '0,10', '-20,20']);
    expect(text(), '⌀20');
  });

  test('DIMANGULAR between two lines', () async {
    await s.script(['LINE', '0,0', '100,0', '']);
    await s.script(['LINE', '0,0', '0,100', '']);
    s.pixelSize = 0.1;
    await s.script(['DIMANGULAR', '50,0', '0,50', '30,30']);
    expect(dim().measurement, closeTo(math.pi / 2, 1e-9));
    expect(text(), '90°');
    expect(parts().whereType<ArcEntity>().single.radius, closeTo(math.sqrt(1800), 1e-9));
  });

  test('editing regenerates the block; undo restores it; copies get their own block', () async {
    await s.script(['DIMLINEAR', '0,0', '100,0', '50,20']);
    final block = dim().blockName;
    await s.script(['SCALE', 'ALL', '', '0,0', '2']);
    expect(dim().measurement, closeTo(200, 1e-9));
    expect(dim().blockName, block);
    expect(text(), '200');
    await s.script(['U']);
    expect(text(), '100');
    await s.script(['COPY', 'ALL', '', '0,0', '0,100', '']);
    final dims = d.modelSpaceEntities.whereType<DimensionEntity>().toList();
    expect(dims, hasLength(2));
    expect(dims[0].blockName, isNot(dims[1].blockName));
  });

  test('DIMSTYLE changes regenerate dimensions', () async {
    await s.script(['DIMLINEAR', '0,0', '12.345,0', '5,10']);
    expect(text(), '12,35');
    await s.script(['DIMSTYLE', 'DIMDSEP', '.', 'DIMDEC', '1', '']);
    expect(text(), '12.3');
  });
}
