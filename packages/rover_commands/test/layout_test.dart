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

  test('switching to a layout puts new objects and selection in paper space', () async {
    await s.script(['LINE', '0,0', '1000,500', '']);
    await s.script(['LAYOUT', 'S', 'Layout1']);
    final ps = d.layoutNamed('Layout1')!.blockRecord;
    expect(s.space, ps);
    await s.script(['CIRCLE', '10,10', '5']);
    expect(d.entitiesOf(ps).single, isA<CircleEntity>());
    await s.script(['ERASE', 'ALL', '']);
    expect(d.entitiesOf(ps), isEmpty);
    expect(d.modelSpaceEntities, hasLength(1), reason: 'model space untouched');
  });

  test('MVIEW creates a viewport fitted to model extents; VPSCALE sets scale', () async {
    await s.script(['LINE', '0,0', '1000,500', '']);
    await s.script(['MVIEW']);
    expect(s.history.last, contains('works only in a layout'));
    await s.script(['LAYOUT', 'S', 'Layout1']);
    await s.script(['MVIEW', '20,20', '220,170']);
    final vp = d.entitiesOf(s.space).whereType<ViewportEntity>().single;
    expect(vp.width, 200);
    expect(vp.id, greaterThanOrEqualTo(2));
    expect(vp.rect.containsPoint(vp.modelToPaper(const Vec2(500, 250))), isTrue);
    expect(vp.rect.containsPoint(vp.modelToPaper(const Vec2(1000, 500))), isTrue);
    s.pixelSize = 0.1;
    await s.script(['VPSCALE', '20,100', '1:10']);
    expect(d.entitiesOf(s.space).whereType<ViewportEntity>().single.scale, closeTo(0.1, 1e-12));
    await s.script(['MVIEW', 'F']);
    final vps = d.entitiesOf(s.space).whereType<ViewportEntity>().toList();
    expect(vps, hasLength(2));
    expect(vps[1].rect, d.layoutNamed('Layout1')!.printableArea);
  });

  test('LAYOUT new, rename, delete', () async {
    await s.script(['LAYOUT', 'N', 'Plans']);
    expect(d.layoutForSpace(s.space)!.name, 'Plans');
    await s.script(['LAYOUT', 'R', 'Plans', 'Floor plans']);
    expect(d.layoutNamed('Floor plans'), isNotNull);
    await s.script(['LAYOUT', 'D', 'Floor plans']);
    expect(d.layoutNamed('Floor plans'), isNull);
    expect(s.space, d.modelSpace);
    expect(parseScale('1:50'), 0.02);
    expect(parseScale('2'), 2);
  });
}
