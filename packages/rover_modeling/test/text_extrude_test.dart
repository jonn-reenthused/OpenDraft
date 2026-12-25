import 'dart:io';

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_modeling/rover_modeling.dart';
import 'package:rover_occt/rover_occt.dart';
import 'package:test/test.dart';

import 'package:rover_modeling/src/text_outlines.dart';
import 'package:rover_modeling/src/ttf.dart';

void main() {
  final noKernel = OcctKernel.available ? null : 'OpenCascade not built';
  final fontPath = [
    '/System/Library/Fonts/Supplemental/Arial.ttf',
    '/System/Library/Fonts/Helvetica.ttc',
    'C:\\Windows\\Fonts\\arial.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  ].where((p) => File(p).existsSync()).firstOrNull;

  group('ttf', () {
    test('parses glyph outlines', () {
      final font = TtfFont.load(fontPath!);
      expect(font, isNotNull);
      expect(font!.unitsPerEm, greaterThan(0));
      final b = font.glyphPolygons(font.glyphIndex('B'.runes.first))!;
      expect(b, hasLength(3), reason: 'B = outer + two holes');
      final a = font.glyphPolygons(font.glyphIndex('A'.runes.first))!;
      expect(a, hasLength(2), reason: 'A = outer + hole');
    }, skip: fontPath == null ? 'no system font found' : null);

    test('ttc collections', () {
      const p = '/System/Library/Fonts/Helvetica.ttc';
      if (!File(p).existsSync()) return;
      expect(TtfFont.load(p), isNotNull);
    }, skip: Platform.isMacOS ? null : 'macOS only');
  });

  group('text outlines', () {
    late Drawing d;
    setUp(() => d = Drawing.create());

    test('winding: outers positive, holes negative', () {
      final e = const TextEntity(
        TextProps(insertion: Vec3.zero, height: 10, value: 'BA'),
      );
      final loops = textOutlines(d, e.layout)!;
      expect(loops.length, 5, reason: 'B(3) + A(2)');
      expect(loops.where((l) => l.signedArea > 0), hasLength(2));
      expect(loops.where((l) => l.signedArea < 0), hasLength(3));
    }, skip: fontPath == null ? 'no system font found' : null);

    test('outline matches layout position', () {
      final e = const TextEntity(
        TextProps(insertion: Vec3(5, 7, 0), height: 10, value: 'I', rotation: 0),
      );
      final loops = textOutlines(d, e.layout)!;
      var box = loops.first.bbox;
      for (final l in loops.skip(1)) { box = box.union(l.bbox); }
      expect(box.min.x, closeTo(5, 1.5));
      expect(box.min.y, closeTo(7, 0.5));
      expect(box.maxY - box.minY, closeTo(10, 1.5));
    }, skip: fontPath == null ? 'no system font found' : null);
  });

  group('extrude', () {
    late Drawing d;
    late CommandSession s;
    setUp(() {
      d = Drawing.create();
      final reg = createDefaultRegistry();
      registerModelingCommands(reg);
      s = CommandSession(d, registry: reg)..settings.osnap = false;
      s.pixelSize = 0.05;
    });

    test('TEXT -> solid with glyph holes', () async {
      await s.script(['TEXT', '0,0', '10', '0', 'BA', '']);
      expect(d.modelSpaceEntities.whereType<TextEntity>(), hasLength(1));
      await s.script(['EXTRUDE', 'ALL', '', '2']);
      final solid = d.modelSpaceEntities.whereType<Solid3dEntity>().single;
      expect(d.modelSpaceEntities.whereType<TextEntity>(), hasLength(1), reason: 'text kept as driving profile');
      final m = shapeOf(solid).mass;
      expect(m.volume, greaterThan(20), reason: 'two extruded letters');
      expect(m.volume, lessThan(2000));
      expect(m.bbox.min.z, closeTo(0, 1e-6));
      expect(m.bbox.max.z, closeTo(2, 1e-6));
      expect(m.bbox.max.y - m.bbox.min.y, closeTo(10, 3), reason: '~cap height');
    }, skip: noKernel ?? (fontPath == null ? 'no system font found' : null));

    test('MTEXT extrudes', () async {
      await s.script(['MTEXT', '0,20', '40,10', 'HI']);
      await s.script(['EXTRUDE', 'ALL', '', '1']);
      final solid = d.modelSpaceEntities.whereType<Solid3dEntity>().single;
      expect(shapeOf(solid).mass.volume, greaterThan(1));
    }, skip: noKernel ?? (fontPath == null ? 'no system font found' : null));

    test('REVOLVE accepts text profiles', () async {
      await s.script(['TEXT', '10,0', '8', '0', 'O', '']);
      await s.script(['REVOLVE', 'ALL', '', '0,0', '0,10', '360']);
      expect(d.modelSpaceEntities.whereType<Solid3dEntity>().single, isNotNull);
    }, skip: noKernel ?? (fontPath == null ? 'no system font found' : null));
  });
}
