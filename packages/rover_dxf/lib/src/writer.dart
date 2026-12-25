import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'acis.dart';

enum DxfVersion {
  r2000('AC1015'),
  r2004('AC1018'),
  r2007('AC1021'),
  r2010('AC1024'),
  r2013('AC1027'),
  r2018('AC1032');

  final String code;
  const DxfVersion(this.code);
  bool get isUtf8 => code.compareTo('AC1021') >= 0;
}

/// Serializes [d] as ASCII DXF.
Uint8List writeDxf(Drawing d, {DxfVersion version = DxfVersion.r2013}) =>
    DxfWriter(d, version: version).write();

String _num(double v) {
  if (v.isNaN || v.isInfinite) return '0.0';
  if (v == v.roundToDouble() && v.abs() < 1e15) return '${v.toInt()}.0';
  return v.toString();
}

String _escapeNonAscii(String s) {
  final b = StringBuffer();
  for (final r in s.runes) {
    if (r < 0x80) {
      b.writeCharCode(r);
    } else {
      b.write('\\U+${r.toRadixString(16).toUpperCase().padLeft(4, '0')}');
    }
  }
  return b.toString();
}

class DxfWriter {
  final Drawing d;
  final DxfVersion version;
  final _b = StringBuffer();

  DxfWriter(this.d, {this.version = DxfVersion.r2013});

  void _tag(int code, Object value) {
    final c = '$code';
    _b
      ..write(c.length >= 3 ? c : c.padLeft(3))
      ..write('\n')
      ..write(value is double ? _num(value) : (version.isUtf8 ? '$value' : _escapeNonAscii('$value')))
      ..write('\n');
  }

  void _raw(Iterable<RawTag> tags) {
    for (final t in tags) {
      _tag(t.code, t.value);
    }
  }

  void _point(int code, Vec3 p) {
    _tag(code, p.x);
    _tag(code + 10, p.y);
    _tag(code + 20, p.z);
  }

  /// Anonymous OpenDraft blocks no entity references (not written).
  late final Set<String> _purged = _computePurge();

  /// Extra objects holding [Drawing.appData], and the root dictionary entry.
  final List<RawObject> _appObjects = [];
  Handle? _appDict;

  /// Extra objects generated for this write (clip filters, image reactors).
  final List<RawObject> _generated = [];

  Handle _stable(String key) {
    final h = d.appDataHandles[key];
    if (h != null && !d.objects.any((o) => o.handle == h)) return h;
    final n = d.handles.next();
    d.appDataHandles[key] = n;
    return n;
  }

  /// Pre-allocates handles for generated objects so `$HANDSEED` covers them.
  void _prepareGenerated() {
    for (final e in d.allEntities) {
      if (e is InsertEntity && d.clipOf(e) != null) {
        for (final k in ['x', 'f', 's']) {
          _stable('clip:${e.handle.hex}:$k');
        }
      } else if (e is RegionEntity) {
        for (var k = 1; k < e.loops.length; k++) {
          _stable('region:${e.handle.hex}:$k');
        }
      } else if (e is ImageEntity && dxfSource[e] == null && !d.objects.any((o) => o.handle == e.reactor)) {
        _stable('reactor:${e.handle.hex}');
      }
    }
  }

  Set<String> _computePurge() {
    if (d.purgeableBlocks.isEmpty) return const {};
    final used = <String>{};
    void visit(Iterable<Entity> es) {
      for (final e in es) {
        final name = switch (e) {
          InsertEntity(:final blockName) => blockName.toUpperCase(),
          DimensionEntity(:final blockName) => blockName.toUpperCase(),
          _ => null,
        };
        if (name == null || !used.add(name)) continue;
        final b = d.block(name);
        if (b != null) visit(d.blockEntities(b));
      }
    }

    for (final b in d.blocks) {
      if (!d.purgeableBlocks.contains(b.key)) visit(d.blockEntities(b));
    }
    return {for (final n in d.purgeableBlocks) if (!used.contains(n)) n};
  }

  /// App data written for this file: [Drawing.appData] plus solid B-reps.
  late final Map<String, String> _appData = {
    ...d.appData,
    for (final e in d.allEntities)
      if (e is Solid3dEntity) 'brep:${brepId(e.brep)}': e.brep,
  };

  void _prepareAppData() {
    if (_appData.isEmpty) return;
    final root = d.objects.where((o) => o.type == 'DICTIONARY').firstOrNull;
    if (root == null) return;
    Handle reuse(String key) {
      final h = d.appDataHandles[key];
      if (h != null && !d.objects.any((o) => o.handle == h)) return h;
      final n = d.handles.next();
      d.appDataHandles[key] = n;
      return n;
    }

    final dictH = reuse('\u0000dict');
    _appDict = dictH;
    final entries = <RawTag>[];
    final keys = _appData.keys.toList()..sort();
    for (final key in keys) {
      final h = reuse(key);
      final value = escapeCaret(_appData[key]!);
      _appObjects.add(RawObject('XRECORD', [
        RawTag(5, h.hex),
        const RawTag(102, '{ACAD_REACTORS'),
        RawTag(330, dictH.hex),
        const RawTag(102, '}'),
        RawTag(330, dictH.hex),
        const RawTag(100, 'AcDbXrecord'),
        const RawTag(280, '1'),
        for (final chunk in chunkEscaped(value, 250)) RawTag(1, chunk),
        if (value.isEmpty) const RawTag(1, ''),
      ]));
      entries
        ..add(RawTag(3, key))
        ..add(RawTag(350, h.hex));
    }
    _appObjects.insert(
        0,
        RawObject('DICTIONARY', [
          RawTag(5, dictH.hex),
          const RawTag(102, '{ACAD_REACTORS'),
          RawTag(330, root.handle.hex),
          const RawTag(102, '}'),
          RawTag(330, root.handle.hex),
          const RawTag(100, 'AcDbDictionary'),
          const RawTag(281, '1'),
          ...entries,
        ]));
  }

  Uint8List write() {
    ensureStandardContent(d);
    if (d.allEntities.any((e) => e.common.xdata.any((t) => t.code == 1001 && t.value == roverApp)) &&
        !d.table(TableType.appid).contains(roverApp)) {
      final t = d.table(TableType.appid);
      d.loadRecord(GenericRecord(type: TableType.appid, handle: d.handles.next(), owner: t.handle, name: roverApp, extra: const []));
    }
    _prepareAppData();
    _prepareGenerated();
    _header();
    _classes();
    _tables();
    _blocks();
    _entities();
    _objects();
    _tag(0, 'EOF');
    final s = _b.toString();
    return version.isUtf8 ? Uint8List.fromList(utf8.encode(s)) : Uint8List.fromList(latin1.encode(s));
  }

  void _section(String name, void Function() body) {
    _tag(0, 'SECTION');
    _tag(2, name);
    body();
    _tag(0, 'ENDSEC');
  }

  void _header() {
    final h = d.header;
    h.setString(r'$ACADVER', version.code);
    h.setString(r'$DWGCODEPAGE', 'ANSI_1252', 3);
    final ext = d.extents;
    if (!ext.isEmpty) {
      h.setPoint(r'$EXTMIN', Vec3(ext.minX, ext.minY, 0));
      h.setPoint(r'$EXTMAX', Vec3(ext.maxX, ext.maxY, 0));
    }
    // $HANDSEED must exceed every handle in the file.
    h.setString(r'$HANDSEED', d.handles.seed.hex, 5);
    _section('HEADER', () {
      _tag(9, r'$ACADVER');
      _raw(h[r'$ACADVER']!);
      for (final name in h.names) {
        if (name == r'$ACADVER') continue;
        _tag(9, name);
        _raw(h[name]!);
      }
    });
  }

  void _classes() => _section('CLASSES', () {
        for (final c in d.classes) {
          _tag(0, 'CLASS');
          _raw(c);
        }
      });

  void _tables() => _section('TABLES', () {
        for (final type in TableType.values) {
          final table = d.table(type);
          _tag(0, 'TABLE');
          _tag(2, type.dxfName);
          _tag(5, table.handle.hex);
          _tag(330, '0');
          _tag(100, 'AcDbSymbolTable');
          _tag(70, type == TableType.blockRecord ? table.records.where((r) => !_purged.contains(r.key)).length : table.length);
          if (type == TableType.dimstyle) {
            _tag(100, 'AcDbDimStyleTable');
            _tag(71, table.length);
          }
          _raw(table.extra);
          for (final r in table.records) {
            if (type == TableType.blockRecord && _purged.contains(r.key)) continue;
            _record(r);
          }
          _tag(0, 'ENDTAB');
        }
      });

  void _record(TableRecord r) {
    _tag(0, r.type.dxfName);
    _tag(r.type == TableType.dimstyle ? 105 : 5, r.handle.hex);
    _raw(r.appData);
    _tag(330, r.owner.hex);
    _tag(100, 'AcDbSymbolTableRecord');
    _tag(100, r.type.subclass);
    _tag(2, r.name);
    switch (r) {
      case LayerRecord():
        _tag(70, r.flags);
        _tag(62, r.on ? r.color.aci : -r.color.aci);
        if (r.color.rgb != null) _tag(420, r.color.rgb!);
        _tag(6, r.linetype);
        if (!r.plot) _tag(290, 0);
        _tag(370, r.lineweight);
        if (!r.plotStyle.isNone) _tag(390, r.plotStyle.hex);
        _raw(r.extra);
      case LinetypeRecord():
        _tag(70, r.flags);
        if (r.extra.isNotEmpty) {
          _raw(r.extra);
        } else {
          _tag(3, r.description);
          _tag(72, 65);
          _tag(73, r.pattern.length);
          _tag(40, r.patternLength);
          for (final p in r.pattern) {
            _tag(49, p);
            _tag(74, 0);
          }
        }
      case BlockRecord():
        if (!r.layout.isNone) _tag(340, r.layout.hex);
        _raw(r.extra);
      case GenericRecord():
        _tag(70, r.flags);
        _raw(r.extra);
    }
    _raw(r.xdata);
  }

  void _blocks() => _section('BLOCKS', () {
        final blocks = d.blocks.toList()
          ..sort((a, b) => (a.isLayout ? 0 : 1).compareTo(b.isLayout ? 0 : 1));
        for (final b in blocks) {
          if (_purged.contains(b.key)) continue;
          _tag(0, 'BLOCK');
          _tag(5, b.beginHandle.hex);
          _tag(330, b.recordHandle.hex);
          _tag(100, 'AcDbEntity');
          if (b.isPaperSpace) _tag(67, 1);
          _tag(8, b.layer);
          _tag(100, 'AcDbBlockBegin');
          _tag(2, b.name);
          _tag(70, b.flags);
          _point(10, b.basePoint);
          _tag(3, b.name);
          _tag(1, b.xrefPath);
          _raw(b.beginExtra);
          final isActiveLayout = b.key == '*MODEL_SPACE' || b.key == '*PAPER_SPACE';
          if (!isActiveLayout) {
            for (final e in d.blockEntities(b)) {
              _entity(e);
            }
          }
          _tag(0, 'ENDBLK');
          _tag(5, b.endHandle.hex);
          _tag(330, b.recordHandle.hex);
          _tag(100, 'AcDbEntity');
          if (b.isPaperSpace) _tag(67, 1);
          _tag(8, b.layer);
          _tag(100, 'AcDbBlockEnd');
          _raw(b.endExtra);
        }
      });

  void _entities() => _section('ENTITIES', () {
        for (final e in d.modelSpaceEntities) {
          _entity(e);
        }
        final ps = d.block('*Paper_Space');
        if (ps != null) {
          for (final e in d.blockEntities(ps)) {
            _entity(e);
          }
        }
      });

  void _objects() => _section('OBJECTS', () {
        var first = true;
        for (final o in d.objects) {
          _tag(0, o.type);
          if (first && o.type == 'DICTIONARY' && _appDict != null) {
            _raw(o.tags);
            _tag(3, roverApp);
            _tag(350, _appDict!.hex);
          } else {
            _raw(o.tags);
          }
          first = false;
        }
        for (final o in [..._appObjects, ..._generated]) {
          _tag(0, o.type);
          _raw(o.tags);
        }
      });

  void _common(Entity e, {List<RawTag> extraAppData = const [], String? type, Handle? handle}) {
    final c = e.common;
    _tag(0, type ?? e.dxfType);
    _tag(5, (handle ?? c.handle).hex);
    _raw(c.appData);
    _raw(extraAppData);
    _tag(330, c.owner.hex);
    _tag(100, 'AcDbEntity');
    if (c.paperSpace || _isPaperSpace(c.owner)) _tag(67, 1);
    _tag(8, c.layer);
    if (c.linetype.toUpperCase() != 'BYLAYER') _tag(6, c.linetype);
    if (!c.color.isByLayer) _tag(62, c.color.aci);
    if (c.color.rgb != null) _tag(420, c.color.rgb!);
    if (c.lineweight != Lineweight.byLayer) _tag(370, c.lineweight);
    if (c.linetypeScale != 1.0) _tag(48, c.linetypeScale);
    if (c.invisible) _tag(60, 1);
    if (!c.material.isNone) _tag(347, c.material.hex);
    if (c.transparency != null) _tag(440, c.transparency!);
  }

  bool _isPaperSpace(Handle owner) {
    final ps = d.block('*Paper_Space');
    return ps != null && ps.recordHandle == owner;
  }

  void _meshBody(Mesh3 m) {
    _tag(100, 'AcDbSubDMesh');
    _tag(71, 2);
    _tag(72, 0);
    _tag(91, 0);
    _tag(92, m.vertexCount);
    for (var i = 0; i < m.vertexCount; i++) {
      _point(10, m.vertex(i));
    }
    _tag(93, m.triangleCount * 4);
    for (var t = 0; t < m.triangleCount; t++) {
      _tag(90, 3);
      _tag(90, m.indices[t * 3]);
      _tag(90, m.indices[t * 3 + 1]);
      _tag(90, m.indices[t * 3 + 2]);
    }
    _tag(94, 0);
    _tag(95, 0);
    _tag(90, 0);
  }

  void _tail(Entity e) {
    _raw(e.common.extra);
    _raw(e.common.xdata);
  }

  void _textBody(TextProps p) {
    _tag(100, 'AcDbText');
    _point(10, p.insertion);
    _tag(40, p.height);
    _tag(1, p.value);
    if (p.rotation != 0) _tag(50, radToDeg(normalizeAngle(p.rotation)));
    if (p.widthFactor != 1) _tag(41, p.widthFactor);
    if (p.oblique != 0) _tag(51, radToDeg(p.oblique));
    _tag(7, p.style);
    if (p.generation != 0) _tag(71, p.generation);
    if (p.halign != 0) _tag(72, p.halign);
    if (!p.isDefaultAlignment) _point(11, p.alignPoint ?? p.insertion);
  }

  void _attrib(AttribEntity a) {
    _common(a);
    _textBody(a.props);
    _raw(a.common.extra);
    _tag(100, 'AcDbAttribute');
    _tag(2, a.tag);
    _tag(70, a.flags);
    if (a.props.valign != 0) _tag(74, a.props.valign);
    _raw(a.common.xdata);
  }

  void _entity(Entity e) {
    final src = dxfSource[e];
    if (src != null) {
      _tag(0, e.dxfType);
      _raw(src);
      return;
    }
    switch (e) {
      case TextEntity():
        _common(e);
        _textBody(e.props);
        _raw(e.common.extra);
        _tag(100, 'AcDbText');
        if (e.props.valign != 0) _tag(73, e.props.valign);
        _raw(e.common.xdata);
        return;
      case AttDefEntity():
        _common(e);
        _textBody(e.props);
        _tag(100, 'AcDbAttributeDefinition');
        _tag(3, e.prompt);
        _tag(2, e.tag);
        _tag(70, e.flags);
        if (e.props.valign != 0) _tag(74, e.props.valign);
        _tail(e);
        return;
      case AttribEntity():
        _attrib(e);
        return;
      case MTextEntity():
        _common(e);
        _tag(100, 'AcDbMText');
        _point(10, e.insertion);
        _tag(40, e.height);
        _tag(41, e.width);
        _tag(71, e.attachment);
        _tag(72, 1);
        var text = e.text;
        while (text.length > 250) {
          _tag(3, text.substring(0, 250));
          text = text.substring(250);
        }
        _tag(1, text);
        _tag(7, e.style);
        _point(11, Vec3(math.cos(e.rotation), math.sin(e.rotation), 0));
        _tag(73, 1);
        _tag(44, e.lineSpacing);
        _tail(e);
        return;
      case UnknownEntity():
        _tag(0, e.dxfType);
        var layerDone = false;
        for (final t in e.tags) {
          if (t.code == 5) {
            _tag(5, e.handle.hex);
          } else if (t.code == 8 && !layerDone) {
            layerDone = true;
            _tag(8, e.layer);
          } else {
            _tag(t.code, t.value);
          }
        }
        for (final s in e.trailing) {
          _raw(s);
        }
        return;
      case LineEntity():
        _common(e);
        _tag(100, 'AcDbLine');
        _point(10, e.start);
        _point(11, e.end);
      case PointEntity():
        _common(e);
        _tag(100, 'AcDbPoint');
        _point(10, e.location);
      case CircleEntity():
        _common(e);
        _tag(100, 'AcDbCircle');
        _point(10, e.center);
        _tag(40, e.radius);
      case ArcEntity():
        _common(e);
        _tag(100, 'AcDbCircle');
        _point(10, e.center);
        _tag(40, e.radius);
        _tag(100, 'AcDbArc');
        _tag(50, radToDeg(normalizeAngle(e.startAngle)));
        _tag(51, radToDeg(normalizeAngle(e.endAngle)));
      case LwPolylineEntity():
        _common(e);
        _tag(100, 'AcDbPolyline');
        _tag(90, e.vertices.length);
        _tag(70, (e.closed ? 1 : 0) | (e.plinegen ? 128 : 0));
        if (e.constantWidth != 0) _tag(43, e.constantWidth);
        if (e.elevation != 0) _tag(38, e.elevation);
        for (final v in e.vertices) {
          _tag(10, v.point.x);
          _tag(20, v.point.y);
          if (v.startWidth != 0 || v.endWidth != 0) {
            _tag(40, v.startWidth);
            _tag(41, v.endWidth);
          }
          if (v.bulge != 0) _tag(42, v.bulge);
        }
      case EllipseEntity():
        _common(e);
        _tag(100, 'AcDbEllipse');
        _point(10, e.center);
        _point(11, e.majorAxis);
        _point(210, Vec3.unitZ);
        _tag(40, e.ratio);
        _tag(41, e.startParam);
        _tag(42, e.endParam);
      case SplineEntity():
        _common(e);
        _tag(100, 'AcDbSpline');
        _point(210, Vec3.unitZ);
        final rational = e.weights.isNotEmpty && e.weights.any((w) => w != 1.0);
        _tag(70, (e.flags & ~4) | (rational ? 4 : 0));
        _tag(71, e.degree);
        _tag(72, e.knots.length);
        _tag(73, e.controlPoints.length);
        _tag(74, e.fitPoints.length);
        _tag(42, 1e-10);
        _tag(43, 1e-10);
        if (e.fitPoints.isNotEmpty) _tag(44, 1e-10);
        for (final k in e.knots) {
          _tag(40, k);
        }
        if (rational) {
          for (final w in e.weights) {
            _tag(41, w);
          }
        }
        for (final p in e.controlPoints) {
          _point(10, p);
        }
        for (final p in e.fitPoints) {
          _point(11, p);
        }
      case SolidEntity():
        _common(e);
        _tag(100, 'AcDbTrace');
        for (var i = 0; i < 4; i++) {
          _point(10 + i, e.corners[i]);
        }
      case ViewportEntity():
        _common(e);
        _tag(100, 'AcDbViewport');
        _point(10, e.center);
        _tag(40, e.width);
        _tag(41, e.height);
        _tag(68, e.status);
        _tag(69, e.id);
        _tag(12, e.viewCenter.x);
        _tag(22, e.viewCenter.y);
        if (e.common.extra.isEmpty) {
          _raw(_viewportDefaults(e.viewHeight));
        } else {
          _tag(45, e.viewHeight);
        }
      case Solid3dEntity():
        if (e.brep.startsWith('SAT:')) {
          // An unconverted ACIS import: write it back as a real 3DSOLID so
          // files round-trip. (2013+ officially stores SAB in AcDsData, but
          // readers still accept the SAT payload in the modeler subclass.)
          _common(e);
          _tag(100, 'AcDbModelerGeometry');
          _tag(70, 1);
          _raw(acisTagsFromLines(e.brep.substring(4).split('\n')));
          _tag(100, 'AcDb3dSolid');
          _tag(350, '0');
          _tail(e);
          return;
        }
        _common(e, type: 'MESH');
        _meshBody(e.mesh);
        _raw(e.common.extra);
        _raw(withRoverXdata(e.common, {
          ...roverXdata(e.common),
          'solid': brepId(e.brep),
          'placement': [for (final v in e.placement.m) v].join(','),
        }).xdata);
        return;
      case MeshEntity():
        _common(e);
        _meshBody(e.mesh);
      case SectionPlaneEntity():
        // Written as a closed polyline of the indicator quad in the plane's
        // frame, tagged with the section-plane state.
        final f = e.frame;
        _common(e, type: 'LWPOLYLINE');
        _tag(100, 'AcDbPolyline');
        _tag(90, 4);
        _tag(70, 1);
        _tag(38, f.origin.dot(f.zAxis));
        for (final (x, y) in [(-e.halfSize.x, -e.halfSize.y), (e.halfSize.x, -e.halfSize.y), (e.halfSize.x, e.halfSize.y), (-e.halfSize.x, e.halfSize.y)]) {
          _tag(10, x);
          _tag(20, y);
        }
        _tag(210, f.zAxis.x);
        _tag(220, f.zAxis.y);
        _tag(230, f.zAxis.z);
        _raw(withRoverXdata(e.common, {
          ...roverXdata(e.common),
          'sectionplane': '1',
          'frame': [f.origin, f.xAxis, f.yAxis].expand((v) => [v.x, v.y, v.z]).join(','),
          'size': '${e.halfSize.x},${e.halfSize.y}',
        }).xdata);
        return;
      case RegionEntity():
        // Written as closed polylines tagged with the region; ACIS REGION
        // output is planned for M5b.
        for (var k = 0; k < e.loops.length; k++) {
          final l = e.loops[k];
          _common(e, type: 'LWPOLYLINE', handle: k == 0 ? e.handle : _stable('region:${e.handle.hex}:$k'));
          _tag(100, 'AcDbPolyline');
          _tag(90, l.vertices.length);
          _tag(70, 1);
          for (final v in l.vertices) {
            _tag(10, v.point.x);
            _tag(20, v.point.y);
            if (v.bulge != 0) _tag(42, v.bulge);
          }
          final f = e.frame;
          _raw(withRoverXdata(e.common, {
            ...roverXdata(e.common),
            'region': e.handle.hex,
            if (!f.isWorld) 'frame': [f.origin, f.xAxis, f.yAxis].expand((v) => [v.x, v.y, v.z]).join(','),
          }).xdata);
        }
        return;
      case ImageEntity():
        var reactor = e.reactor;
        if (!d.objects.any((o) => o.handle == reactor)) {
          reactor = _stable('reactor:${e.handle.hex}');
          _generated.add(RawObject('IMAGEDEF_REACTOR', [
            RawTag(5, reactor.hex), RawTag(330, e.handle.hex), const RawTag(100, 'AcDbRasterImageDefReactor'),
            const RawTag(90, '2'), RawTag(330, e.handle.hex),
          ]));
        }
        _common(e);
        _tag(100, 'AcDbRasterImage');
        _tag(90, 0);
        _point(10, e.insertion);
        _point(11, e.u);
        _point(12, e.v);
        _tag(13, e.widthPx);
        _tag(23, e.heightPx);
        _tag(340, e.definition.hex);
        _tag(70, e.displayFlags | (e.clipping ? 4 : 0));
        _tag(280, e.clipping ? 1 : 0);
        _tag(281, e.brightness);
        _tag(282, e.contrast);
        _tag(283, e.fade);
        _tag(360, reactor.hex);
        final cb = e.clipBoundary.length >= 2
            ? e.clipBoundary
            : [const Vec2(-0.5, -0.5), Vec2(e.widthPx - 0.5, e.heightPx - 0.5)];
        _tag(71, cb.length == 2 ? 1 : 2);
        _tag(91, cb.length);
        for (final p in cb) {
          _tag(14, p.x);
          _tag(24, p.y);
        }
      case PdfUnderlayEntity():
        _common(e);
        _tag(100, 'AcDbUnderlayReference');
        _tag(340, e.definition.hex);
        _point(10, e.insertion);
        _tag(41, e.scale.x);
        _tag(42, e.scale.y);
        _tag(43, e.scale.z);
        _tag(50, radToDeg(normalizeAngle(e.rotation)));
        _tag(280, e.flags);
        _tag(281, e.contrast);
        _tag(282, e.fade);
        for (final p in e.clipBoundary) {
          _tag(11, p.x);
          _tag(21, p.y);
        }
      case HatchEntity():
        _common(e);
        _tag(100, 'AcDbHatch');
        _point(10, Vec3(0, 0, e.elevation));
        _point(210, Vec3.unitZ);
        _tag(2, e.pattern);
        _tag(70, e.solid ? 1 : 0);
        _tag(71, 0);
        _tag(91, e.loops.length);
        for (final l in e.loops) {
          final bulges = l.vertices.any((v) => v.bulge != 0);
          _tag(92, 3);
          _tag(72, bulges ? 1 : 0);
          _tag(73, 1);
          _tag(93, l.vertices.length);
          for (final v in l.vertices) {
            _tag(10, v.point.x);
            _tag(20, v.point.y);
            if (bulges) _tag(42, v.bulge);
          }
          _tag(97, 0);
        }
        _tag(75, e.style);
        _tag(76, e.patternType);
        if (!e.solid) {
          _tag(52, radToDeg(e.patternAngle));
          _tag(41, e.patternScale);
          _tag(77, 0);
          _tag(78, e.patternLines.length);
          for (final pl in e.patternLines) {
            _tag(53, radToDeg(pl.angle));
            _tag(43, pl.base.x);
            _tag(44, pl.base.y);
            _tag(45, pl.offset.x);
            _tag(46, pl.offset.y);
            _tag(79, pl.dashes.length);
            for (final d in pl.dashes) {
              _tag(49, d);
            }
          }
        }
        _tag(98, 0);
      case DimensionEntity():
        _common(e);
        _tag(100, 'AcDbDimension');
        _tag(2, e.blockName);
        _point(10, e.defPoint);
        _point(11, e.textMid);
        _tag(70, e.dimType.code | 32 | (e.userText ? 128 : 0));
        _tag(71, 5);
        if (e.textOverride.isNotEmpty) _tag(1, e.textOverride);
        if (e.textRotation != 0) _tag(53, radToDeg(e.textRotation));
        _tag(42, e.measurement);
        _tag(3, e.style);
        switch (e.dimType) {
          case DimType.linear || DimType.aligned:
            _tag(100, 'AcDbAlignedDimension');
            _point(13, e.p13 ?? Vec3.zero);
            _point(14, e.p14 ?? Vec3.zero);
            if (e.dimType == DimType.linear) {
              _tag(50, radToDeg(normalizeAngle(e.rotation)));
              _tag(100, 'AcDbRotatedDimension');
            }
          case DimType.angular3p:
            _tag(100, 'AcDb3PointAngularDimension');
            _point(13, e.p13 ?? Vec3.zero);
            _point(14, e.p14 ?? Vec3.zero);
            _point(15, e.p15 ?? Vec3.zero);
          case DimType.angular:
            _tag(100, 'AcDb2LineAngularDimension');
            _point(13, e.p13 ?? Vec3.zero);
            _point(14, e.p14 ?? Vec3.zero);
            _point(15, e.p15 ?? Vec3.zero);
            _point(16, e.p16 ?? Vec3.zero);
          case DimType.radius || DimType.diameter:
            _tag(100, e.dimType == DimType.radius ? 'AcDbRadialDimension' : 'AcDbDiametricDimension');
            _point(15, e.p15 ?? Vec3.zero);
            _tag(40, e.leaderLength);
          case DimType.ordinate:
            _tag(100, 'AcDbOrdinateDimension');
            _point(13, e.p13 ?? Vec3.zero);
            _point(14, e.p14 ?? Vec3.zero);
        }
      case InsertEntity():
        final clip = d.clipOf(e);
        if (clip != null) {
          final xd = _stable('clip:${e.handle.hex}:x'), fd = _stable('clip:${e.handle.hex}:f'), sf = _stable('clip:${e.handle.hex}:s');
          _generated.addAll(_clipObjects(e, clip, xd, fd, sf));
          _common(e, extraAppData: [const RawTag(102, '{ACAD_XDICTIONARY'), RawTag(360, xd.hex), const RawTag(102, '}')]);
        } else {
          _common(e);
        }
        _tag(100, 'AcDbBlockReference');
        if (e.trailing.isNotEmpty || e.attributes.isNotEmpty) _tag(66, 1);
        _tag(2, e.blockName);
        _point(10, e.insertion);
        if (e.scale.x != 1) _tag(41, e.scale.x);
        if (e.scale.y != 1) _tag(42, e.scale.y);
        if (e.scale.z != 1) _tag(43, e.scale.z);
        if (e.rotation != 0) _tag(50, radToDeg(normalizeAngle(e.rotation)));
        _tail(e);
        if (e.attributes.isNotEmpty) {
          for (final a in e.attributes) {
            _attrib(a);
          }
          _tag(0, 'SEQEND');
          _raw(seqendTags(e.seqend.isNone ? d.handles.next() : e.seqend, e.handle, e.layer));
        } else {
          for (final s in e.trailing) {
            _raw(s);
          }
        }
        return;
      default:
        throw UnsupportedError('Cannot write ${e.dxfType}');
    }
    _tail(e);
  }
}

List<RawTag> _viewportDefaults(double viewHeight) => [
      const RawTag(13, '0.0'), const RawTag(23, '0.0'),
      const RawTag(14, '10.0'), const RawTag(24, '10.0'),
      const RawTag(15, '10.0'), const RawTag(25, '10.0'),
      const RawTag(16, '0.0'), const RawTag(26, '0.0'), const RawTag(36, '1.0'),
      const RawTag(17, '0.0'), const RawTag(27, '0.0'), const RawTag(37, '0.0'),
      const RawTag(42, '50.0'), const RawTag(43, '0.0'), const RawTag(44, '0.0'),
      RawTag(45, '$viewHeight'),
      const RawTag(50, '0.0'), const RawTag(51, '0.0'), const RawTag(72, '100'), const RawTag(90, '0'),
      const RawTag(1, ''), const RawTag(281, '0'), const RawTag(71, '0'), const RawTag(74, '0'),
      const RawTag(110, '0.0'), const RawTag(120, '0.0'), const RawTag(130, '0.0'),
      const RawTag(111, '1.0'), const RawTag(121, '0.0'), const RawTag(131, '0.0'),
      const RawTag(112, '0.0'), const RawTag(122, '1.0'), const RawTag(132, '0.0'),
      const RawTag(79, '0'), const RawTag(146, '0.0'), const RawTag(282, '0'),
    ];

List<RawObject> _clipObjects(InsertEntity e, ClipBoundary clip, Handle xd, Handle fd, Handle sf) => [
      RawObject('DICTIONARY', [
        RawTag(5, xd.hex), RawTag(330, e.handle.hex), const RawTag(100, 'AcDbDictionary'), const RawTag(280, '1'),
        const RawTag(281, '1'), const RawTag(3, 'ACAD_FILTER'), RawTag(360, fd.hex),
      ]),
      RawObject('DICTIONARY', [
        RawTag(5, fd.hex), RawTag(330, xd.hex), const RawTag(100, 'AcDbDictionary'), const RawTag(280, '1'),
        const RawTag(281, '1'), const RawTag(3, 'SPATIAL'), RawTag(360, sf.hex),
      ]),
      RawObject('SPATIAL_FILTER', [
        RawTag(5, sf.hex),
        const RawTag(102, '{ACAD_REACTORS'), RawTag(330, fd.hex), const RawTag(102, '}'),
        RawTag(330, fd.hex),
        const RawTag(100, 'AcDbFilter'),
        const RawTag(100, 'AcDbSpatialFilter'),
        RawTag(70, '${clip.points.length}'),
        for (final p in clip.points) ...[RawTag(10, '${p.x}'), RawTag(20, '${p.y}')],
        const RawTag(210, '0.0'), const RawTag(220, '0.0'), const RawTag(230, '1.0'),
        const RawTag(11, '0.0'), const RawTag(21, '0.0'), const RawTag(31, '0.0'),
        RawTag(71, clip.enabled ? '1' : '0'),
        const RawTag(72, '0'), const RawTag(73, '0'),
        // Inverse insert matrix and transform matrix: identity (boundary in block space).
        for (var k = 0; k < 2; k++)
          for (final v in [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0]) RawTag(40, '$v.0'),
      ]),
    ];

/// Stable content id for a B-rep (FNV-1a 64-bit, hex).
String brepId(String brep) {
  var h = 0xcbf29ce484222325;
  for (final c in brep.codeUnits) {
    h ^= c;
    h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return h.toUnsigned(64).toRadixString(16).padLeft(16, '0');
}

/// Escapes control characters with DXF caret notation (`^J`, `^M`, `^I`)
/// and a literal caret as `^ `, so values fit in single-line group values.
String escapeCaret(String s) {
  if (!s.contains(RegExp(r'[\^\n\r\t]'))) return s;
  final b = StringBuffer();
  for (final c in s.codeUnits) {
    switch (c) {
      case 0x5E:
        b.write('^ ');
      case 0x0A:
        b.write('^J');
      case 0x0D:
        b.write('^M');
      case 0x09:
        b.write('^I');
      default:
        b.writeCharCode(c);
    }
  }
  return b.toString();
}

/// Reverses [escapeCaret].
String unescapeCaret(String s) {
  if (!s.contains('^')) return s;
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (s[i] == '^' && i + 1 < s.length) {
      final n = s[++i];
      b.write(switch (n) { 'J' => '\n', 'M' => '\r', 'I' => '\t', ' ' => '^', _ => '^$n' });
    } else {
      b.write(s[i]);
    }
  }
  return b.toString();
}

/// Splits an escaped string into chunks of at most [size] characters
/// without breaking a caret sequence.
List<String> chunkEscaped(String s, int size) {
  if (s.isEmpty) return [''];
  final out = <String>[];
  var i = 0;
  while (i < s.length) {
    var end = (i + size).clamp(0, s.length);
    if (end < s.length && s[end - 1] == '^') end--;
    out.add(s.substring(i, end));
    i = end;
  }
  return out;
}
