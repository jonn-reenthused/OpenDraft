import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

List<RawTag> tags(List<Object> pairs) =>
    [for (var i = 0; i < pairs.length; i += 2) RawTag(pairs[i] as int, '${pairs[i + 1]}')];

void main() {
  late Drawing d;
  setUp(() => d = Drawing.create());

  group('MaterialDef', () {
    test('parses a real ODA ByBlock record', () {
      // From ezdxf_3dsolids.dxf (ODA-generated).
      final m = MaterialDef.fromTags(tags([
        5, '46', 102, '{ACAD_REACTORS', 330, '44', 102, '}', 330, '44',
        100, 'AcDbMaterial', 1, 'ByBlock', 71, 1, 91, -1023410177, 72, 1, 94, 127, 0, 'MATERIAL',
      ]));
      expect(m.name, 'ByBlock');
      expect(m.diffuseMethod, 1);
      expect(m.diffuseRgb, 0xFFFFFF); // 0xC2FFFFFF packed
      expect(m.channelFlags, 127);
      expect(m.extra.map((t) => t.code), isNot(contains(5)));
    });

    test('round-trips modeled fields', () {
      final m = MaterialDef.fromTags(MaterialDef(
        name: 'Steel',
        diffuseMethod: 1,
        diffuseColor: MaterialColor.rgb(0x804020),
        opacity: 0.75,
        specularGlossFactor: 0.9,
      ).toTags());
      expect(m.name, 'Steel');
      expect(m.diffuseMethod, 1);
      expect(m.diffuseRgb, 0x804020);
      expect(m.opacity, 0.75);
      expect(m.specularGlossFactor, 0.9);
    });

    test('second code-73 is the specular method', () {
      final m = MaterialDef.fromTags(const MaterialDef(name: 'X', specularMethod: 1).toTags());
      expect(m.specularMethod, 1);
    });
  });

  group('Drawing materials', () {
    test('standard materials exist', () {
      for (final n in ['Global', 'ByLayer', 'ByBlock']) {
        expect(d.materialByName(n), isNotNull, reason: n);
      }
    });

    test('putMaterial stores under ACAD_MATERIAL and replaces by name', () {
      final m = d.transaction((tx) => d.putMaterial(
          tx,
          MaterialDef(
              name: 'Copper',
              diffuseMethod: 1,
              diffuseColor: MaterialColor.rgb(0xB87333),
              opacity: 0.5)));
      expect(m.handle.isNone, isFalse);
      expect(d.material(m.handle)!.name, 'Copper');
      final dict = d.objects.firstWhere((o) =>
          o.type == 'DICTIONARY' &&
          o.tags.any((t) => t.code == 350 && Handle.tryParse(t.value) == m.handle));
      expect(dict, isNotNull);
      // Re-put same name reuses the handle.
      final m2 = d.transaction((tx) => d.putMaterial(tx, const MaterialDef(name: 'copper')));
      expect(m2.handle, m.handle);
      expect(d.materials.where((x) => x.name.toUpperCase() == 'COPPER').length, 1);
    });

    test('materialOf resolves diffuse and special names', () {
      final m = d.transaction((tx) => d.putMaterial(
          tx, MaterialDef(name: 'Red', diffuseMethod: 1, diffuseColor: MaterialColor.rgb(0xFF0000))));
      final e = LineEntity(Vec3.zero, Vec3.unitX, EntityCommon(material: m.handle));
      expect(d.materialOf(e)!.diffuseRgb, 0xFF0000);
      final byLayer = d.materialByName('ByLayer')!;
      final e2 = LineEntity(Vec3.zero, Vec3.unitX, EntityCommon(material: byLayer.handle));
      expect(d.materialOf(e2), isNull);
      // ByBlock follows the insert; top-level falls back to the def (white).
      final byBlock = d.materialByName('ByBlock')!;
      final e3 = LineEntity(Vec3.zero, Vec3.unitX, EntityCommon(material: byBlock.handle));
      expect(d.materialOf(e3)!.diffuseRgb, 0xFFFFFF);
    });

    test('undo of putMaterial removes it from the index', () {
      d.transaction((tx) => d.putMaterial(tx, const MaterialDef(name: 'Gone')));
      expect(d.materialByName('gone'), isNotNull);
      d.undo();
      expect(d.materialByName('gone'), isNull);
      d.redo();
      expect(d.materialByName('gone'), isNotNull);
    });
  });
}
