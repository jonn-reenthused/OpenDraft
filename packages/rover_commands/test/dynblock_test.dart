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
    s.pixelSize = 1;
  });

  InsertEntity ins() => d.modelSpaceEntities.whereType<InsertEntity>().single;

  Future<void> authorDoor() async {
    // Geometry: a 900 wide panel (rectangle) and a label hidden in one state.
    await s.script(['REC', '0,0', '900,50']);
    await s.script(['TEXT', '0,-200', '50', '0', 'FIRE', '']);
    await s.script(['BLOCK', 'PANEL', '0,0', 'ALL', '', 'Convert']);
    expect(ins().blockName, 'PANEL');
    s.select([ins().handle]);
    await s.script(['BEDIT', '']);
    expect(s.editingBlock?.name, 'PANEL');
    await s.script(['BPARAMETER', 'Linear', 'Width', '0,0', '900,0', 'Increment', '100', '600', '1500']);
    await s.script(['BACTION', 'Width', 'Stretch', '800,-20', '1000,100', 'C', '800,-20', '1000,100', '']);
    await s.script(['BPARAMETER', 'Flip', 'Hand', '450,0', '450,100']);
    await s.script(['BACTION', 'Hand', 'ALL', '']);
    await s.script(['BPARAMETER', 'Visibility', 'Rating', '0,-400']);
    await s.script(['BVSTATE', 'Rename', 'Fire']);
    await s.script(['BVSTATE', 'New', 'Standard']);
    await s.script(['BVSTATE', 'Hide', '10,-180', '']);
    await s.script(['BPARAMETER', 'Lookup', 'Size', '0,-500']);
    await s.script(['BLOOKUP', 'Add', 'Small', '700', 'No', 'Standard']);
    await s.script(['BCLOSE']);
    expect(s.editingBlock, isNull);
    expect(s.space, d.modelSpace);
  }

  test('author a dynamic block in the block editor', () async {
    await authorDoor();
    final def = d.dynamicDef(d.block('PANEL')!)!;
    expect(def.params.map((p) => p.name), ['Width', 'Hand', 'Rating', 'Size']);
    expect(def.actions.map((a) => a.type), [DynActionType.stretch, DynActionType.flip]);
    expect(def.visibility!.states, ['Fire', 'Standard']);
    expect(def.visibility!.hidden['Standard'], hasLength(1));
    expect(def.lookup!.rows.single.values['Width'], 700.0);
    expect(d.isDynamic(ins()), isTrue);
  });

  test('instance grips: drag width (snapped), toggle flip, pick lookup; undo', () async {
    await authorDoor();
    s.select([ins().handle]);
    final grips = dynamicGrips(d, ins());
    final width = grips.firstWhere((g) => g.param.name == 'Width');
    expect(width.world, const Vec2(900, 0));
    await s.click(width.world);
    expect(s.activeCommand?.name, 'DYNGRIP');
    await s.script(['1234,0']);
    expect(d.dynamicValues(ins())['Width'], 1200.0);
    expect(ins().blockName, startsWith('*U'));
    final pl = d.explodeInsert(ins()).whereType<LwPolylineEntity>().single;
    expect(pl.polyline.bbox.maxX, closeTo(1200, 1e-9));

    s.select([ins().handle]);
    final flip = dynamicGrips(d, ins()).firstWhere((g) => g.param.name == 'Hand');
    await s.click(flip.world);
    expect(d.dynamicValues(ins())['Hand'], isTrue);

    s.select([ins().handle]);
    final lookup = dynamicGrips(d, ins()).firstWhere((g) => g.param.name == 'Size');
    await s.click(lookup.world);
    await s.script(['Small']);
    final v = d.dynamicValues(ins());
    expect(v['Width'], 700.0);
    expect(v['Rating'], 'Standard');
    expect(d.explodeInsert(ins()).whereType<TextEntity>(), isEmpty, reason: 'label hidden in Standard');

    await s.script(['U', 'U', 'U']);
    expect(ins().blockName, 'PANEL');
  });

  test('copies share values; editing the definition refreshes references', () async {
    await authorDoor();
    setDynamicValue(d, ins(), 'Width', 1000.0);
    await s.script(['COPY', 'ALL', '', '0,0', '0,500', '']);
    final refs = d.modelSpaceEntities.whereType<InsertEntity>().toList();
    expect(refs.map((r) => d.dynamicValues(r)['Width']), [1000.0, 1000.0]);
    // Add a circle in the block editor; after BCLOSE both references show it.
    await s.script(['BEDIT', 'PANEL']);
    await s.script(['CIRCLE', '450,25', '10']);
    await s.script(['BCLOSE']);
    for (final r in d.modelSpaceEntities.whereType<InsertEntity>()) {
      expect(d.explodeInsert(r).whereType<CircleEntity>(), hasLength(1));
      expect(d.dynamicValues(r)['Width'], 1000.0);
    }
  });
}
