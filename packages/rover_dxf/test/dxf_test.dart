import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:rover_document/rover_document.dart';
import 'package:rover_dxf/rover_dxf.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

Uint8List fixture(String name) => File('../../tools/fixtures/$name').readAsBytesSync();

Map<String, List<Entity>> byType(Drawing d) {
  final m = <String, List<Entity>>{};
  for (final e in d.modelSpaceEntities) {
    m.putIfAbsent(e.dxfType, () => []).add(e);
  }
  return m;
}

/// Comparable signature of an entity for round-trip checks.
String sig(Entity e) => [
      e.dxfType,
      e.handle.hex,
      e.layer,
      e.color,
      ...e.gripPoints.map((p) => '${p.x.toStringAsFixed(9)},${p.y.toStringAsFixed(9)}'),
      e.common.xdata.length,
      if (e is UnknownEntity) e.tags.length,
    ].join('|');

void main() {
  group('reading ezdxf R2013', () {
    late Drawing d;
    setUpAll(() => d = readDxf(fixture('ezdxf_r2013.dxf')));

    test('header and tables', () {
      expect(d.header.acadVersion, 'AC1027');
      expect(d.header.units, Units.millimeters);
      expect(d.layer('Walls')!.color.aci, 1);
      expect(d.layer('Hidden')!.on, isFalse);
      expect(d.layer('Frozen')!.frozen, isTrue);
      expect(d.layer('Locked')!.locked, isTrue);
      expect(d.layer('Electrical')!.linetype, 'DASHED');
      expect(d.linetype('DASHED')!.pattern, isNotEmpty);
    });

    test('entities', () {
      final t = byType(d);
      expect(t['LINE']!.length, 2);
      final line = t['LINE']!.first as LineEntity;
      expect(line.end.x, 100);
      expect(line.color.rgb, 0x0A141E);
      expect(line.common.xdata.first, const RawTag(1001, 'ROVERTEST'));
      expect((t['CIRCLE']!.single as CircleEntity).radius, 10);
      final pl = t['LWPOLYLINE']!.single as LwPolylineEntity;
      expect(pl.closed, isTrue);
      expect(pl.vertices.first.bulge, 0.5);
      expect(t['ELLIPSE'], hasLength(1));
      expect((t['SPLINE']!.single as SplineEntity).fitPoints, hasLength(4));
      expect(t['SPLINE']!.single.curves, isNotEmpty);
      final text = t['TEXT']!.single as TextEntity;
      expect(text.props.value, 'Hello OpenDraft');
      expect(text.props.height, 2.5);
      final mtext = t['MTEXT']!.single as MTextEntity;
      expect(mtext.plainText, 'Multi\nline');
      expect(dxfSource[mtext], isNotNull, reason: 'unmodified MTEXT is written verbatim');
      final hatch = t['HATCH']!.single as HatchEntity;
      expect(hatch.solid, isTrue);
      expect(hatch.area, closeTo(400, 1e-9));
      expect(dxfSource[hatch], isNotNull);
      final ins = t['INSERT']!.single as InsertEntity;
      expect(ins.blockName, 'DOOR');
      expect(ins.attributes.single.tag, 'TAG');
      expect(ins.attributes.single.props.value, 'D1');
      expect(ins.attributes.single.owner, ins.handle);
      expect(ins.seqend.isNone, isFalse);
      expect(d.blockEntities(d.block('DOOR')!).whereType<AttDefEntity>().single.tag, 'TAG');
      expect(ins.rotation, closeTo(math.pi / 2, 1e-12));
    });

    test('flipped-extrusion arc converted to WCS', () {
      final arcs = byType(d)['ARC']!.cast<ArcEntity>();
      final flipped = arcs.firstWhere((a) => a.radius == 5);
      // OCS center (10,10) with extrusion -Z is WCS (-10,10); OCS 0..90° maps to 90..180°.
      expect(flipped.center.xy.equals(const Vec2(-10, 10)), isTrue);
      expect(flipped.arc.start.equals(const Vec2(-10, 15), 1e-9), isTrue);
      expect(flipped.arc.end.equals(const Vec2(-15, 10), 1e-9), isTrue);
    });

    test('block content and insert geometry', () {
      final door = d.block('DOOR')!;
      expect(d.blockEntities(door).length, 3);
      final ins = byType(d)['INSERT']!.single as InsertEntity;
      final box = d.bboxOf(ins);
      expect(box.containsBox(const BBox2(50, 500, 500, 950)), isTrue);
    });
  });

  test('hatch edge paths: clockwise arcs and ellipses', () {
    final d = readDxf(fixture('ezdxf_hatch.dxf'));
    final hs = d.modelSpaceEntities.whereType<HatchEntity>().toList();
    expect(hs, hasLength(2));
    expect(hs[0].pattern, 'ANSI31');
    expect(hs[0].solid, isFalse);
    expect(hs[0].patternLines.single.angle, closeTo(math.pi / 4, 1e-9));
    expect(hs[0].area, closeTo(5000 - math.pi * 1250, 1e-6));
    expect(hs[1].area, closeTo(math.pi * 800, 1.0));
    // Editing a hatch regenerates it; the result must read back the same.
    final moved = hs[0].transform(Matrix3.translation(const Vec2(10, 0)));
    d.transaction((tx) => tx.replace(moved));
    final b = readDxf(writeDxf(d));
    final h2 = b.modelSpaceEntities.whereType<HatchEntity>().first;
    expect(h2.area, closeTo(5000 - math.pi * 1250, 1e-6));
    expect(h2.bbox.minX, closeTo(10, 1e-9));
    expect(h2.patternLines.single.offset.length, closeTo(3.175, 1e-9));
    File('${Directory.systemTemp.path}/opendraft_dxf_out/hatch.dxf')
      ..createSync(recursive: true)
      ..writeAsBytesSync(writeDxf(b));
  });

  test('xref host: xref block, XCLIP, image, and PDF underlay', () {
    final d = readDxf(fixture('xref_host.dxf'));
    final x = d.block('CHILD')!;
    expect(x.isXref, isTrue);
    expect(x.xrefPath, 'xref_child.dxf');
    final ins = d.modelSpaceEntities.whereType<InsertEntity>().single;
    final clip = d.clipOf(ins)!;
    expect(clip.points, [const Vec2(0, 0), const Vec2(500, 600)]);
    expect(ins.common.appData.any((t) => t.value == '{ACAD_XDICTIONARY'), isFalse);
    expect(d.objects.any((o) => o.type == 'SPATIAL_FILTER'), isFalse, reason: 'converted to OpenDraft clip data');
    final img = d.modelSpaceEntities.whereType<ImageEntity>().single;
    expect(img.widthPx, 64);
    expect(d.referenceDef(img.definition)!.path, 'plan.png');
    expect(img.corners[2].equals(const Vec2(64, -52), 1e-9), isTrue);
    final pdf = d.modelSpaceEntities.whereType<PdfUnderlayEntity>().single;
    expect(pdf.scale.x, 2);
    expect(d.referenceDef(pdf.definition)!.isPdf, isTrue);
    // Round trip keeps everything; the clip is written back as SPATIAL_FILTER.
    final bytes = writeDxf(d);
    final b = readDxf(bytes);
    expect(b.clipOf(b.modelSpaceEntities.whereType<InsertEntity>().single)!.points, clip.points);
    expect(b.modelSpaceEntities.whereType<ImageEntity>().single.definition, img.definition);
    expect(writeDxf(b), bytes);
    File('${Directory.systemTemp.path}/opendraft_dxf_out/xref_host.dxf')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    // Editing generates new tags (image moved, clip changed) that read back.
    b.transaction((tx) {
      tx.replace(b.modelSpaceEntities.whereType<ImageEntity>().single.transform(Matrix3.translation(const Vec2(5, 5))));
      tx.replace(withClip(b.modelSpaceEntities.whereType<InsertEntity>().single,
          const ClipBoundary([Vec2(0, 0), Vec2(100, 0), Vec2(100, 100)])));
    });
    final edited = writeDxf(b);
    final c = readDxf(edited);
    expect(c.modelSpaceEntities.whereType<ImageEntity>().single.insertion.x, closeTo(5, 1e-9));
    expect(c.clipOf(c.modelSpaceEntities.whereType<InsertEntity>().single)!.points, hasLength(3));
    File('${Directory.systemTemp.path}/opendraft_dxf_out/xref_host_edited.dxf').writeAsBytesSync(edited);
  });

  test('binary DXF reads the same entities as ASCII', () {
    final a = readDxf(fixture('ezdxf_r2013.dxf'));
    final b = readDxf(fixture('ezdxf_r2013_binary.dxf'));
    expect(b.modelSpaceEntities.map(sig).toList(), a.modelSpaceEntities.map(sig).toList());
  });

  test('R12 file: handles, heavy polyline conversion, standard objects added', () {
    final d = readDxf(fixture('ezdxf_r12.dxf'));
    final t = byType(d);
    expect(t['LWPOLYLINE']!.single, isA<LwPolylineEntity>());
    expect(d.modelSpaceEntities.every((e) => !e.handle.isNone), isTrue);
    expect(d.objects.any((o) => o.type == 'LAYOUT'), isTrue);
    final out = readDxf(writeDxf(d));
    expect(out.modelSpaceEntities.length, d.modelSpaceEntities.length);
  });

  group('round trip', () {
    for (final name in ['ezdxf_r2013.dxf', 'ezdxf_r12.dxf']) {
      test('$name: read -> write -> read preserves entities, tables, objects', () {
        final a = readDxf(fixture(name));
        final bytes = writeDxf(a);
        final b = readDxf(bytes);
        expect(b.modelSpaceEntities.map(sig).toList(), a.modelSpaceEntities.map(sig).toList());
        expect(b.layers.map((l) => '${l.name}${l.color}${l.on}${l.flags}').toList(),
            a.layers.map((l) => '${l.name}${l.color}${l.on}${l.flags}').toList());
        expect(b.objects.length, a.objects.length);
        for (var i = 0; i < a.objects.length; i++) {
          expect(b.objects[i].tags, a.objects[i].tags);
        }
        // Writing again is byte-stable.
        expect(writeDxf(b), bytes);
      });
    }

    test('new drawing with all entity types', () {
      final d = Drawing.create();
      d.transaction((tx) {
        tx.putRecord(const LayerRecord(name: 'Pipes', color: AcColor.cyan, linetype: 'HIDDEN'));
        tx.add(const LineEntity(Vec3(0.1, 0.2, 0), Vec3(1e6 / 3, -2.5, 0), EntityCommon(layer: 'Pipes')));
        tx.add(const CircleEntity(Vec3(5, 5, 0), 2.125, EntityCommon(color: AcColor.rgb(0x123456))));
        tx.add(const ArcEntity(Vec3(0, 0, 0), 3, 0.25, 4.5));
        tx.add(LwPolylineEntity(const [LwVertex(Vec2(0, 0), bulge: -0.4), LwVertex(Vec2(5, 0)), LwVertex(Vec2(5, 5))], closed: true));
        tx.add(const EllipseEntity(Vec3(1, 1, 0), Vec3(4, 1, 0), 0.3, 0.5, 2.5));
        tx.add(SplineEntity(degree: 3, knots: const [0, 0, 0, 0, 1, 1, 1, 1],
            controlPoints: const [Vec3(0, 0, 0), Vec3(1, 2, 0), Vec3(3, 2, 0), Vec3(4, 0, 0)]));
        tx.add(const PointEntity(Vec3(7, 7, 0)));
      });
      final b = readDxf(writeDxf(d));
      expect(b.modelSpaceEntities.map(sig).toList(), d.modelSpaceEntities.map(sig).toList());
      final l = b.modelSpaceEntities.first as LineEntity;
      expect(l.end.x, 1e6 / 3); // full double precision
      expect(b.layer('Pipes')!.linetype, 'HIDDEN');
      expect(d.handles.seed.value, lessThanOrEqualTo(Handle.parse(b.header.getString(r'$HANDSEED')!).value));
    });

    test('text, mtext, attributes round trip', () {
      final d = Drawing.create();
      d.transaction((tx) {
        tx.add(const TextEntity(TextProps(insertion: Vec3(1, 2, 0), height: 3.5, value: 'Centered %%d', rotation: 0.5,
            halign: HAlign.center, valign: VAlign.middle, alignPoint: Vec3(10, 10, 0))));
        tx.add(const MTextEntity(insertion: Vec3(0, 50, 0), text: 'Line one\\PLine two', width: 40, attachment: 5, rotation: 0.25));
        final rec = tx.putRecord(const BlockRecord(name: 'TAGGED'));
        tx.putBlock(BlockDef(name: 'TAGGED', recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next()));
        tx.add(const AttDefEntity(TextProps(insertion: Vec3(0, 0, 0), value: 'X'), tag: 'ROOM', prompt: 'Room?'), owner: rec.handle);
        tx.add(InsertEntity('TAGGED', const Vec3(5, 5, 0), attributes: const [
          AttribEntity(TextProps(insertion: Vec3(5, 5, 0), value: '101'), tag: 'ROOM'),
        ]));
      });
      final bytes = writeDxf(d);
      final b = readDxf(bytes);
      final t = b.modelSpaceEntities.whereType<TextEntity>().single;
      expect(t.props.value, 'Centered %%d');
      expect(t.props.halign, HAlign.center);
      expect(t.props.valign, VAlign.middle);
      expect(t.props.alignPoint!.x, 10);
      expect(t.props.rotation, closeTo(0.5, 1e-12));
      final m = b.modelSpaceEntities.whereType<MTextEntity>().single;
      expect(m.text, 'Line one\\PLine two');
      expect(m.attachment, 5);
      expect(m.rotation, closeTo(0.25, 1e-12));
      final ins = b.modelSpaceEntities.whereType<InsertEntity>().single;
      expect(ins.attributes.single.props.value, '101');
      expect(ins.attributes.single.handle.isNone, isFalse);
      expect(b.blockEntities(b.block('TAGGED')!).whereType<AttDefEntity>().single.prompt, 'Room?');
      // Handles stay unique across entities, attributes and seqends.
      final hs = <int>[
        for (final e in b.allEntities) ...[
          e.handle.value,
          if (e is InsertEntity) ...[e.seqend.value, for (final a in e.attributes) a.handle.value],
        ]
      ];
      expect(hs.toSet().length, hs.length);
      expect(writeDxf(b), bytes);
      File('${Directory.systemTemp.path}/opendraft_dxf_out/text.dxf')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
    });

    test('copying an insert gives its attributes new handles', () {
      final d = readDxf(fixture('ezdxf_r2013.dxf'));
      final ins = d.modelSpaceEntities.whereType<InsertEntity>().single;
      final copy = d.transaction((tx) => tx.add(ins.transform(Matrix3.translation(const Vec2(10, 0)))
          .withCommon(ins.common.copyWith(handle: Handle.none, owner: Handle.none))));
      expect(copy.attributes.single.handle, isNot(ins.attributes.single.handle));
      expect(copy.attributes.single.owner, copy.handle);
      expect(copy.seqend, isNot(ins.seqend));
    });

    test('dimensions and solids round trip; unmodified dims are verbatim', () {
      final d = Drawing.create();
      d.transaction((tx) {
        tx.add(const DimensionEntity(dimType: DimType.linear, defPoint: Vec3(50, 20, 0), textMid: Vec3(50, 20, 0),
            p13: Vec3(0, 0, 0), p14: Vec3(100, 0, 0)));
        tx.add(const DimensionEntity(dimType: DimType.radius, defPoint: Vec3(200, 0, 0), textMid: Vec3(240, 20, 0),
            userText: true, p15: Vec3(225, 0, 0)));
        tx.add(const DimensionEntity(dimType: DimType.angular3p, defPoint: Vec3(30, -30, 0), textMid: Vec3(30, -30, 0),
            p13: Vec3(80, -50, 0), p14: Vec3(25, -25, 0), p15: Vec3(0, -50, 0)));
        tx.add(SolidEntity(const [Vec3(0, 0, 0), Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(1, 1, 0)]));
      });
      final bytes = writeDxf(d);
      final b = readDxf(bytes);
      final dims = b.modelSpaceEntities.whereType<DimensionEntity>().toList();
      expect(dims.map((e) => e.dimType), [DimType.linear, DimType.radius, DimType.angular3p]);
      expect(dims[0].measurement, closeTo(100, 1e-9));
      expect(dims[1].userText, isTrue);
      for (final dm in dims) {
        expect(b.block(dm.blockName), isNotNull);
        expect(b.blockEntities(b.block(dm.blockName)!), isNotEmpty);
        expect(dxfSource[dm], isNotNull);
      }
      expect(b.modelSpaceEntities.whereType<SolidEntity>().single.polygon[2], const Vec2(1, 1));
      expect(writeDxf(b), bytes);
      File('${Directory.systemTemp.path}/opendraft_dxf_out/dims.dxf')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
    });

    test('layouts and viewports: add, rename, delete, round trip, undo', () {
      final d = Drawing.create();
      expect(d.layouts.map((l) => l.name), ['Model', 'Layout1']);
      final l1 = d.layouts[1];
      expect(l1.paperSize, const Vec2(420, 297));
      d.transaction((tx) {
        tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(1000, 500, 0)));
        tx.add(const ViewportEntity(center: Vec3(200, 150, 0), width: 300, height: 200, id: 2,
            viewCenter: Vec2(500, 250), viewHeight: 600), owner: l1.blockRecord);
      });
      final l2 = d.transaction((tx) => tx.addLayout('Details'));
      d.transaction((tx) => tx.add(const CircleEntity(Vec3(10, 10, 0), 5), owner: l2.blockRecord));
      d.transaction((tx) => tx.renameLayout(d.layoutNamed('Details')!, 'Sheet 2'));
      expect(d.layouts.map((l) => l.name), ['Model', 'Layout1', 'Sheet 2']);
      expect(d.query(const BBox2(0, 0, 20, 20), space: l2.blockRecord).single, isA<CircleEntity>());
      expect(d.isPaperSpace(l2.blockRecord), isTrue);
      final bytes = writeDxf(d);
      final b = readDxf(bytes);
      expect(b.layouts.map((l) => l.name), ['Model', 'Layout1', 'Sheet 2']);
      final vp = b.entitiesOf(b.layouts[1].blockRecord).whereType<ViewportEntity>().single;
      expect(vp.scale, closeTo(1 / 3, 1e-12));
      expect(vp.modelToPaper(const Vec2(500, 250)), const Vec2(200, 150));
      expect(dxfSource[vp], isNotNull);
      expect(b.entitiesOf(b.layoutNamed('Sheet 2')!.blockRecord).single, isA<CircleEntity>());
      File('${Directory.systemTemp.path}/opendraft_dxf_out/layouts.dxf')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      // Undo the rename, the circle, and the layout itself.
      d.undo();
      d.undo();
      d.undo();
      expect(d.layouts.map((l) => l.name), ['Model', 'Layout1']);
      expect(d.block('*Paper_Space0'), isNull);
      // Deleting a non-active layout.
      final l3 = d.transaction((tx) => tx.addLayout('Temp'));
      d.transaction((tx) => tx.deleteLayout(d.layoutNamed('Temp')!));
      expect(d.layoutNamed('Temp'), isNull);
      expect(d.table(TableType.blockRecord).records.any((r) => r.handle == l3.blockRecord), isFalse);
      expect(() => d.transaction((tx) => tx.deleteLayout(d.layoutNamed('Layout1')!)), throwsStateError);
    });

    test('app data, rover xdata, and purge of unused OpenDraft anonymous blocks', () {
      final d = Drawing.create();
      final json = '{"a":"${'y' * 700}"}';
      d.transaction((tx) {
        tx.setAppData('dynblock:1F', json);
        tx.add(LineEntity(Vec3.zero, const Vec3(1, 1, 0), withRoverXdata(const EntityCommon(), {'k': 'v'})));
        tx.add(const DimensionEntity(dimType: DimType.aligned, defPoint: Vec3(0, 5, 0), textMid: Vec3(0, 5, 0),
            p13: Vec3(0, 0, 0), p14: Vec3(10, 0, 0)));
      });
      final dim = d.modelSpaceEntities.whereType<DimensionEntity>().single;
      final oldBlock = dim.blockName;
      // Copy-like regeneration: a new block is made and the old one is unused.
      d.transaction((tx) {
        tx.erase(dim.handle);
        tx.add(dim.withCommon(dim.common.copyWith(handle: Handle.none, owner: Handle.none)));
      });
      final bytes = writeDxf(d);
      final b = readDxf(bytes);
      expect(b.appData['dynblock:1F'], json);
      expect(roverXdata(b.modelSpaceEntities.first.common), {'k': 'v'});
      expect(roverXdata(const EntityCommon().copyWith(xdata: const [
        RawTag(1001, 'ROVERCAD'), RawTag(1000, 'k'), RawTag(1071, '1'), RawTag(1000, 'v'),
      ])), {'k': 'v'}, reason: 'pre-rename files still read');
      expect(b.table(TableType.appid).contains('OPENDRAFT'), isTrue);
      expect(b.block(oldBlock), isNull, reason: 'unreferenced OpenDraft *D block purged');
      expect(b.block(b.modelSpaceEntities.whereType<DimensionEntity>().single.blockName), isNotNull);
      expect(writeDxf(b), bytes, reason: 'app data objects keep their handles');
      File('${Directory.systemTemp.path}/opendraft_dxf_out/appdata.dxf')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
    });

    test('dynamic block definitions and instances round trip', () {
      final d = Drawing.create();
      final rec = d.transaction((tx) => tx.putRecord(const BlockRecord(name: 'BAR')));
      late Handle line;
      d.transaction((tx) {
        tx.putBlock(BlockDef(name: 'BAR', recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next()));
        line = tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(100, 0, 0)), owner: rec.handle).handle;
      });
      final b = d.block('BAR')!;
      d.transaction((tx) => tx.setDynamicDef(b, DynamicBlockDef(
            params: const [LinearParam('Len', Vec2(0, 0), Vec2(100, 0))],
            actions: [DynAction(DynActionType.stretch, 'Len', {line.hex}, frame: const BBox2(90, -1, 110, 1))],
          )));
      var ins = d.transaction((tx) => tx.add(InsertEntity('BAR', const Vec3(0, 0, 0))));
      ins = d.transaction((tx) => tx.updateDynamic(ins, {'Len': 300.0}));
      // An abandoned intermediate *U block is purged on save.
      ins = d.transaction((tx) => tx.updateDynamic(ins, {'Len': 400.0}));
      final bytes = writeDxf(d);
      final r = readDxf(bytes);
      final rIns = r.modelSpaceEntities.whereType<InsertEntity>().single;
      expect(r.isDynamic(rIns), isTrue);
      expect(r.dynamicValues(rIns)['Len'], 400.0);
      expect(r.curvesOf(rIns).single.bbox.width, closeTo(400, 1e-9));
      expect(r.blocks.where((x) => x.name.startsWith('*U')), hasLength(1));
      File('${Directory.systemTemp.path}/opendraft_dxf_out/dynblock.dxf')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
    });

    test('solids (MESH + B-rep), meshes, and regions round trip', () {
      final d = Drawing.create();
      final tet = Mesh3.fromTriangles(
          const [Vec3(0, 0, 0), Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1)], const [0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3]);
      final placement = Matrix4.translation(const Vec3(10, 0, 0));
      d.transaction((tx) {
        tx.add(Solid3dEntity(brep: 'CASCADE Topology V1, (c) Matra-Datavision\nfake', localMesh: tet, placement: placement));
        tx.add(Solid3dEntity(brep: 'CASCADE Topology V1, (c) Matra-Datavision\nfake', localMesh: tet));
        tx.add(MeshEntity(tet.transform(Matrix4.translation(const Vec3(0, 5, 0)))));
        tx.add(RegionEntity([
          Polyline2.fromPoints(const [Vec2(0, 0), Vec2(4, 0), Vec2(4, 4), Vec2(0, 4)], closed: true),
          Polyline2([const PolyVertex(Vec2(2, 1), 1), const PolyVertex(Vec2(2, 3), 1)], closed: true).reversed(),
        ]));
      });
      final bytes = writeDxf(d);
      final b = readDxf(bytes);
      final solids = b.modelSpaceEntities.whereType<Solid3dEntity>().toList();
      expect(solids, hasLength(2));
      expect(solids.first.placement, placement);
      expect(solids.first.mesh.bbox.min.x, closeTo(10, 1e-9));
      expect(solids.first.localMesh.bbox.min.x, closeTo(0, 1e-9));
      expect(solids.first.brep, contains('fake'));
      expect(b.appData.keys.where((k) => k.startsWith('brep:')), isEmpty);
      final mesh = b.modelSpaceEntities.whereType<MeshEntity>().single;
      expect(mesh.mesh.volume, closeTo(1 / 6, 1e-12));
      final region = b.modelSpaceEntities.whereType<RegionEntity>().single;
      expect(region.loops, hasLength(2));
      expect(region.area, closeTo(16 - 3.141592653589793, 1e-9));
      expect(writeDxf(b), bytes);
      File('${Directory.systemTemp.path}/opendraft_dxf_out/solids.dxf')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
    });

    test('unicode text survives (UTF-8 for R2007+)', () {
      final d = Drawing.create();
      d.transaction((tx) => tx.putRecord(const LayerRecord(name: 'Wände_électrique')));
      final b = readDxf(writeDxf(d));
      expect(b.layer('Wände_électrique'), isNotNull);
    });
  });

  group('ACIS 3DSOLID', () {
    test('reads obfuscated SAT into carriers and writes it back', () {
      final d = readDxf(fixture('ezdxf_3dsolids.dxf'));
      final solids = d.allEntities.whereType<Solid3dEntity>().toList();
      expect(solids, hasLength(5));
      for (final s in solids) {
        expect(s.brep, startsWith('SAT:'));
        expect(s.brep, contains('body '));
        expect(s.localMesh.isEmpty, isTrue);
      }
      // Unconverted carriers write back as real 3DSOLID entities that decode
      // to the same SAT text.
      final b = readDxf(writeDxf(d));
      final again = b.allEntities.whereType<Solid3dEntity>().toList();
      String norm(String s) => s.split('\n').map((l) => l.trimRight()).join('\n');
      expect(again.map((e) => norm(e.brep)).toSet(), solids.map((e) => norm(e.brep)).toSet());
    });
  });

  test('materials: objects and entity 347 refs round-trip', () {
    final d = Drawing.create();
    late Handle mh;
    d.transaction((tx) {
      mh = d.putMaterial(
          tx,
          MaterialDef(
              name: 'Copper',
              diffuseMethod: 1,
              diffuseColor: MaterialColor.rgb(0xB87333),
              opacity: 0.6,
              specularGlossFactor: 0.8)).handle;
      tx.add(LineEntity(const Vec3(0, 0, 0), const Vec3(10, 0, 0), EntityCommon(material: mh)));
      tx.add(const LineEntity(Vec3(0, 5, 0), Vec3(10, 5, 0))); // no material
    });
    final bytes = writeDxf(d);
    final b = readDxf(bytes);
    final m = b.materialByName('Copper')!;
    expect(m.diffuseRgb, 0xB87333);
    expect(m.opacity, 0.6);
    expect(m.specularGlossFactor, 0.8);
    final lines = b.modelSpaceEntities.whereType<LineEntity>().toList();
    expect(lines[0].common.material, m.handle);
    expect(b.materialOf(lines[0])!.name, 'Copper');
    expect(lines[1].common.material.isNone, isTrue);
    expect(writeDxf(b), bytes);
  });

  test('reads real MATERIAL objects (ezdxf fixture)', () {
    final d = readDxf(fixture('ezdxf_3dsolids.dxf'));
    final bb = d.materialByName('ByBlock')!;
    expect(bb.diffuseRgb, 0xFFFFFF);
    expect(d.materialByName('Global'), isNotNull);
    // The ACAD_MATERIAL dictionary and objects survive a round-trip.
    final b = readDxf(writeDxf(d));
    expect(b.materialByName('ByBlock')!.diffuseRgb, 0xFFFFFF);
    expect(b.materials.length, d.materials.length);
  });

  test('saved views: VPORT camera and VIEW records round-trip', () {
    final d = Drawing.create();
    d.savedCamera = Camera3(
        target: const Vec3(10, 20, 5),
        direction: const Vec3(1, 1, 1).normalized,
        height: 320,
        perspective: true,
        lens: 35);
    d.transaction((tx) =>
        d.putSavedView(tx, 'ISO1', Camera3(direction: const Vec3(-1, -1, 1).normalized, target: const Vec3(50, 50, 0), height: 200)));

    final b = readDxf(writeDxf(d));
    final cam = b.savedCamera!;
    expect(cam.direction.dot(const Vec3(1, 1, 1).normalized), closeTo(1, 1e-9));
    expect(cam.target, const Vec3(10, 20, 5));
    expect(cam.height, closeTo(320, 1e-9));
    expect(cam.perspective, isTrue);
    expect(cam.lens, closeTo(35, 1e-9));

    final v = b.savedView('iso1')!;
    expect(v.direction.dot(const Vec3(-1, -1, 1).normalized), closeTo(1, 1e-9));
    expect(v.target, const Vec3(50, 50, 0));
    expect(v.height, closeTo(200, 1e-9));
    expect(b.savedViews.map((x) => x.$1), ['ISO1']);
  });

  test('writes validation outputs for external audit', () {
    final dir = Directory('${Directory.systemTemp.path}/opendraft_dxf_out')..createSync(recursive: true);
    final d = Drawing.create();
    d.transaction((tx) {
      tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(100, 100, 0)));
      tx.add(const CircleEntity(Vec3(50, 50, 0), 25));
    });
    File('${dir.path}/new.dxf').writeAsBytesSync(writeDxf(d));
    File('${dir.path}/r2013_roundtrip.dxf').writeAsBytesSync(writeDxf(readDxf(fixture('ezdxf_r2013.dxf'))));
    File('${dir.path}/r12_upgraded.dxf').writeAsBytesSync(writeDxf(readDxf(fixture('ezdxf_r12.dxf'))));
    File('${dir.path}/new_r2000.dxf').writeAsBytesSync(writeDxf(d, version: DxfVersion.r2000));
  });

  test('section plane entity round trips', () {
    final d = Drawing.create();
    d.transaction((tx) {
      tx.add(SectionPlaneEntity(
        frame: Frame3.fromNormal(const Vec3(0, 0, 1), const Vec3(5, 5, 3)),
        halfSize: const Vec2(7, 7),
      ));
      tx.add(SectionPlaneEntity(
        frame: Frame3(Vec3.zero, Vec3.unitY, -Vec3.unitX), // vertical plane, normal +Z? x×y = z
        halfSize: const Vec2(3, 2),
      ));
    });
    final b = readDxf(writeDxf(d));
    final planes = b.modelSpaceEntities.whereType<SectionPlaneEntity>().toList();
    expect(planes, hasLength(2));
    expect(planes[0].normal.equals(Vec3.unitZ, 1e-9), isTrue);
    expect(planes[0].origin.z, closeTo(3, 1e-9));
    expect(planes[0].halfSize, const Vec2(7, 7));
    // Frame3(origin, unitY, -unitX) → zAxis = unitY × -unitX = +Z.
    expect(planes[1].normal.equals(Vec3.unitZ, 1e-9), isTrue);
    expect(planes[1].halfSize, const Vec2(3, 2));
  });

}
