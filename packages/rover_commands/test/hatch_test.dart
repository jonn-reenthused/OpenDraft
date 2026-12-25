import 'dart:math' as math;

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

void main() {
  late Drawing d;
  late CommandSession s;
  setUp(() {
    d = Drawing.create();
    s = CommandSession(d, registry: createDefaultRegistry())..settings.osnap = false;
  });

  HatchEntity hatch() => d.modelSpaceEntities.whereType<HatchEntity>().single;

  test('pick point inside lines with an island circle', () async {
    await s.script(['LINE', '0,0', '100,0', '100,50', '0,50', 'C']);
    await s.script(['CIRCLE', '50,25', '10']);
    await s.script(['HATCH', '20,20', '']);
    final h = hatch();
    expect(h.loops, hasLength(2));
    expect(h.area, closeTo(5000 - math.pi * 100, 1e-6));
    expect(h.pattern, 'ANSI31');
    expect(h.contains(const Vec2(20, 20)), isTrue);
    expect(h.contains(const Vec2(50, 25)), isFalse);
    expect(h.patternSegments(), isNotEmpty);
  });

  test('select objects with solid pattern; scale and angle options', () async {
    await s.script(['CIRCLE', '0,0', '5']);
    await s.script(['HATCH', 'P', 'SOLID', 'S', 'ALL', '', '']);
    expect(hatch().solid, isTrue);
    expect(hatch().area, closeTo(math.pi * 25, 1e-6));
    await s.script(['ERASE', 'L', '']);
    await s.script(['HATCH', 'P', 'NET', 'SC', '2', 'A', '30', '0,0', '']);
    final h = hatch();
    expect(h.patternScale, 2);
    expect(h.patternLines.first.angle, closeTo(math.pi / 6, 1e-12));
  });

  test('no boundary reports a message', () async {
    await s.script(['LINE', '0,0', '10,0', '']);
    await s.script(['HATCH', '5,5', '']);
    expect(s.history, contains('Valid hatch boundary not found.'));
    expect(d.modelSpaceEntities.whereType<HatchEntity>(), isEmpty);
  });

  test('hatch moves and is picked inside, but lines on top win', () async {
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['HATCH', '5,5', '']);
    await s.script(['LINE', '0,5', '10,5', '']);
    s.pixelSize = 0.1;
    expect(pickEntity(d, const Vec2(3, 3), 0.5), isA<HatchEntity>());
    expect(pickEntity(d, const Vec2(3, 5.1), 0.5), isA<LineEntity>());
    await s.script(['MOVE', '3,3', '', '0,0', '100,0']);
    expect(hatch().bbox.minX, closeTo(100, 1e-9));
  });
}
