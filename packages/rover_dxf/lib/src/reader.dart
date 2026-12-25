import 'dart:math' as math;
import 'dart:typed_data';

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'acis.dart';
import 'tokenizer.dart';
import 'writer.dart' show unescapeCaret;

/// Reads a DXF file (ASCII or binary) into a [Drawing].
Drawing readDxf(Uint8List bytes) => DxfReader(tokenizeDxf(bytes)).read();

double _d(RawTag t) => double.tryParse(t.value.trim()) ?? 0.0;
int _i(RawTag t) => int.tryParse(t.value.trim()) ?? 0;

class _Common {
  Handle handle = Handle.none;
  Handle owner = Handle.none;
  String layer = '0';
  String linetype = 'ByLayer';
  int aci = 256;
  int? rgb;
  int lineweight = Lineweight.byLayer;
  double ltscale = 1;
  bool invisible = false;
  bool paperSpace = false;
  int? transparency;
  Handle material = Handle.none;
  final List<RawTag> appData = [];
  final List<RawTag> xdata = [];

  /// Tags not consumed as common properties.
  final List<RawTag> rest = [];

  EntityCommon build(List<RawTag> extra) => EntityCommon(
        handle: handle,
        owner: owner,
        layer: layer,
        color: AcColor(aci, rgb),
        linetype: linetype,
        lineweight: lineweight,
        linetypeScale: ltscale,
        transparency: transparency,
        material: material,
        invisible: invisible,
        paperSpace: paperSpace,
        appData: List.unmodifiable(appData),
        xdata: List.unmodifiable(xdata),
        extra: List.unmodifiable(extra),
      );
}

/// Splits [tags] into handle/owner/app-data/xdata and the remaining tags.
_Common _splitCommon(List<RawTag> tags, {bool entity = true}) {
  final c = _Common();
  var ownerSeen = false;
  for (var i = 0; i < tags.length; i++) {
    final t = tags[i];
    if (t.code >= 1000) {
      c.xdata.addAll(tags.sublist(i));
      break;
    }
    if (t.code == 102 && t.value.startsWith('{')) {
      c.appData.add(t);
      while (++i < tags.length) {
        c.appData.add(tags[i]);
        if (tags[i].code == 102) break;
      }
      continue;
    }
    switch (t.code) {
      case 5 || 105:
        c.handle = Handle.tryParse(t.value) ?? Handle.none;
      case 330 when !ownerSeen:
        ownerSeen = true;
        c.owner = Handle.tryParse(t.value) ?? Handle.none;
      case 100:
        break;
      case 8 when entity:
        c.layer = t.value;
      case 6 when entity:
        c.linetype = t.value;
      case 62 when entity:
        c.aci = _i(t);
      case 420 when entity:
        c.rgb = _i(t) & 0xFFFFFF;
      case 370 when entity:
        c.lineweight = _i(t);
      case 48 when entity:
        c.ltscale = _d(t);
      case 60 when entity:
        c.invisible = _i(t) != 0;
      case 67 when entity:
        c.paperSpace = _i(t) != 0;
      case 347 when entity:
        c.material = Handle.tryParse(t.value) ?? Handle.none;
      case 440 when entity:
        c.transparency = _i(t);
      default:
        c.rest.add(t);
    }
  }
  return c;
}

class DxfReader {
  final List<RawTag> tags;
  int _pos = 0;
  late final Drawing _dwg;
  final List<(Entity, List<RawTag>)> _entities = [];
  final List<BlockDef> _blocks = [];

  DxfReader(this.tags);

  Drawing read() {
    var maxHandle = 0;
    for (var i = 0; i < tags.length; i++) {
      final t = tags[i];
      if ((t.code == 5 || t.code == 105) && !(i > 0 && tags[i - 1].value == r'$HANDSEED')) {
        maxHandle = math.max(maxHandle, Handle.tryParse(t.value)?.value ?? 0);
      }
    }
    _dwg = Drawing.blank(maxHandle + 1);
    while (_pos < tags.length) {
      final t = tags[_pos];
      if (t.code == 0 && t.value == 'SECTION' && _pos + 1 < tags.length) {
        final name = tags[_pos + 1].value;
        _pos += 2;
        switch (name) {
          case 'HEADER':
            _readHeader();
          case 'CLASSES':
            _readClasses();
          case 'TABLES':
            _readTables();
          case 'BLOCKS':
            _readBlocks();
          case 'ENTITIES':
            _readEntities(null);
          case 'OBJECTS':
            _readObjects();
          default:
            _skipSection();
        }
      } else if (t.code == 0 && t.value == 'EOF') {
        break;
      } else {
        _pos++;
      }
    }
    _finish();
    return _dwg;
  }

  bool _atEndSec() => _pos >= tags.length || (tags[_pos].code == 0 && tags[_pos].value == 'ENDSEC');

  void _skipSection() {
    while (!_atEndSec()) {
      _pos++;
    }
    _pos++;
  }

  /// Reads tags after the current `0 TYPE` until the next code 0.
  List<RawTag> _readObject() {
    _pos++;
    final start = _pos;
    while (_pos < tags.length && tags[_pos].code != 0) {
      _pos++;
    }
    return tags.sublist(start, _pos);
  }

  void _readHeader() {
    while (!_atEndSec()) {
      final t = tags[_pos];
      if (t.code == 9) {
        final name = t.value;
        _pos++;
        final vals = <RawTag>[];
        while (_pos < tags.length && tags[_pos].code != 9 && tags[_pos].code != 0) {
          vals.add(tags[_pos++]);
        }
        _dwg.header[name] = vals;
      } else {
        _pos++;
      }
    }
    _pos++;
  }

  void _readClasses() {
    while (!_atEndSec()) {
      if (tags[_pos].code == 0) {
        _dwg.classes.add(_readObject());
      } else {
        _pos++;
      }
    }
    _pos++;
  }

  void _readObjects() {
    while (!_atEndSec()) {
      final t = tags[_pos];
      if (t.code == 0) {
        _dwg.objects.add(RawObject(t.value, _readObject()));
      } else {
        _pos++;
      }
    }
    _pos++;
  }

  void _readTables() {
    while (!_atEndSec()) {
      final t = tags[_pos];
      if (t.code == 0 && t.value == 'TABLE') {
        final head = _readObject();
        final name = head.firstWhere((x) => x.code == 2, orElse: () => const RawTag(2, '')).value;
        final type = TableType.fromDxf(name);
        final hc = _splitCommon(head, entity: false);
        if (type != null) {
          final extra = [
            ...hc.appData,
            for (final x in hc.rest)
              if (x.code != 2 && x.code != 70 && !(type == TableType.dimstyle && x.code == 71)) x
          ];
          final table = _dwg.tables[type] = SymbolTable(type, hc.handle.isNone ? _dwg.handles.next() : hc.handle, extra);
          _dwg.handles.reserve(table.handle);
        }
        while (_pos < tags.length && !(tags[_pos].code == 0 && tags[_pos].value == 'ENDTAB')) {
          if (tags[_pos].code == 0) {
            final rtype = tags[_pos].value;
            final rtags = _readObject();
            final rt = TableType.fromDxf(rtype);
            if (rt != null) _dwg.loadRecord(_parseRecord(rt, rtags));
          } else {
            _pos++;
          }
        }
        _pos++;
      } else {
        _pos++;
      }
    }
    _pos++;
  }

  TableRecord _parseRecord(TableType type, List<RawTag> rtags) {
    final c = _splitCommon(rtags, entity: false);
    var name = '';
    var flags = 0;
    var nameSeen = false, flagsSeen = false;
    final rest = <RawTag>[];
    for (final t in c.rest) {
      if (t.code == 2 && !nameSeen) {
        nameSeen = true;
        name = t.value;
      } else if (t.code == 70 && !flagsSeen && type != TableType.blockRecord) {
        flagsSeen = true;
        flags = _i(t);
      } else {
        rest.add(t);
      }
    }
    final handle = c.handle.isNone ? _dwg.handles.next() : c.handle;
    final owner = c.owner.isNone ? _dwg.table(type).handle : c.owner;
    switch (type) {
      case TableType.layer:
        var aci = 7;
        int? rgb;
        var lt = 'Continuous';
        var lw = Lineweight.byDefault;
        var plot = true;
        var ps = Handle.none;
        final extra = <RawTag>[];
        for (final t in rest) {
          switch (t.code) {
            case 62:
              aci = _i(t);
            case 420:
              rgb = _i(t) & 0xFFFFFF;
            case 6:
              lt = t.value;
            case 370:
              lw = _i(t);
            case 290:
              plot = _i(t) != 0;
            case 390:
              ps = Handle.tryParse(t.value) ?? Handle.none;
            default:
              extra.add(t);
          }
        }
        return LayerRecord(
            handle: handle, owner: owner, name: name, flags: flags,
            color: AcColor(aci.abs() == 0 ? 7 : aci.abs(), rgb), on: aci >= 0,
            linetype: lt, lineweight: lw, plot: plot, plotStyle: ps,
            appData: c.appData, xdata: c.xdata, extra: extra);
      case TableType.ltype:
        var desc = '';
        final pattern = <double>[];
        for (final t in rest) {
          if (t.code == 3) desc = t.value;
          if (t.code == 49) pattern.add(_d(t));
        }
        return LinetypeRecord(
            handle: handle, owner: owner, name: name, flags: flags, description: desc,
            pattern: pattern, appData: c.appData, xdata: c.xdata, extra: rest);
      case TableType.blockRecord:
        var layout = Handle.none;
        final extra = <RawTag>[];
        for (final t in rest) {
          if (t.code == 340 && layout.isNone) {
            layout = Handle.tryParse(t.value) ?? Handle.none;
          } else {
            extra.add(t);
          }
        }
        return BlockRecord(
            handle: handle, owner: owner, name: name, layout: layout,
            appData: c.appData, xdata: c.xdata, extra: extra);
      default:
        return GenericRecord(
            type: type, handle: handle, owner: owner, name: name, flags: flags,
            appData: c.appData, xdata: c.xdata, extra: rest);
    }
  }

  void _readBlocks() {
    while (!_atEndSec()) {
      final t = tags[_pos];
      if (t.code == 0 && t.value == 'BLOCK') {
        final begin = _splitCommon(_readObject());
        var name = '', xref = '';
        var flags = 0;
        var base = Vec3.zero;
        double bx = 0, by = 0, bz = 0;
        final beginExtra = <RawTag>[...begin.appData];
        for (final x in begin.rest) {
          switch (x.code) {
            case 2:
              name = x.value;
            case 3:
              break;
            case 70:
              flags = _i(x);
            case 10:
              bx = _d(x);
            case 20:
              by = _d(x);
            case 30:
              bz = _d(x);
            case 1:
              xref = x.value;
            default:
              beginExtra.add(x);
          }
        }
        base = Vec3(bx, by, bz);
        var rec = _dwg.table(TableType.blockRecord)[name] as BlockRecord?;
        if (rec == null) {
          rec = BlockRecord(handle: _dwg.handles.next(), owner: _dwg.table(TableType.blockRecord).handle, name: name);
          _dwg.loadRecord(rec);
        }
        _readEntities(rec.handle);
        var endHandle = Handle.none;
        final endExtra = <RawTag>[];
        if (_pos < tags.length && tags[_pos].value == 'ENDBLK') {
          final end = _splitCommon(_readObject());
          endHandle = end.handle;
          endExtra.addAll([...end.appData, ...end.rest, ...end.xdata]);
        }
        _blocks.add(BlockDef(
          name: name,
          recordHandle: rec.handle,
          beginHandle: begin.handle.isNone ? _dwg.handles.next() : begin.handle,
          endHandle: endHandle.isNone ? _dwg.handles.next() : endHandle,
          basePoint: base,
          flags: flags,
          xrefPath: xref,
          layer: begin.layer,
          beginExtra: [...beginExtra, ...begin.xdata],
          endExtra: endExtra,
        ));
      } else {
        _pos++;
      }
    }
    _pos++;
  }

  /// Reads entities until ENDSEC or ENDBLK. [owner] is the block record for
  /// block content, or `null` for the ENTITIES section.
  void _readEntities(Handle? owner) {
    while (_pos < tags.length) {
      final t = tags[_pos];
      if (t.code != 0) {
        _pos++;
        continue;
      }
      if (t.value == 'ENDSEC' || t.value == 'ENDBLK') break;
      final type = t.value;
      final etags = _readObject();
      final trailing = <List<RawTag>>[];
      final hasAttribs = type == 'INSERT' && etags.any((x) => x.code == 66 && _i(x) == 1);
      if (type == 'POLYLINE' || hasAttribs) {
        while (_pos < tags.length && tags[_pos].code == 0) {
          final st = tags[_pos].value;
          if (st != 'VERTEX' && st != 'ATTRIB' && st != 'SEQEND') break;
          trailing.add([RawTag(0, st), ..._readObject()]);
          if (st == 'SEQEND') break;
        }
      }
      final e = parseEntity(type, etags, trailing);
      var c = e.common;
      if (c.owner.isNone) {
        c = c.copyWith(owner: owner ?? Handle.none);
      }
      _entities.add((identical(c, e.common) ? e : e.withCommon(c), etags));
    }
  }

  void _finish() {
    for (final b in _blocks) {
      _dwg.loadBlock(b);
    }
    ensureStandardContent(_dwg);
    final ms = _dwg.modelSpace;
    final ps = (_dwg.table(TableType.blockRecord)['*Paper_Space'] as BlockRecord).handle;
    // Reserve attribute handles first so new allocations cannot collide.
    for (final (e, _) in _entities) {
      if (e is InsertEntity) {
        _dwg.handles.reserve(e.seqend);
        for (final a in e.attributes) {
          _dwg.handles.reserve(a.handle);
        }
      }
    }
    for (var (e, raw) in _entities) {
      var c = e.common;
      final complete = !c.handle.isNone && !c.owner.isNone;
      if (c.handle.isNone) c = c.copyWith(handle: _dwg.handles.next());
      if (c.owner.isNone) c = c.copyWith(owner: c.paperSpace ? ps : ms);
      if (!identical(c, e.common)) e = e.withCommon(c);
      if (e is InsertEntity) e = e.ownAttributes(_dwg.handles.next);
      if (complete && verbatimTypes.contains(e.dxfType)) dxfSource[e] = raw;
      _dwg.loadEntity(e);
    }
    _extractAppData();
    _convertClips();
    _convertRoverEntities();
    // Anonymous blocks owned by dimensions and OpenDraft dynamic references
    // are regenerated on edit; let writers drop them once unreferenced.
    for (final e in _dwg.allEntities) {
      if (e is DimensionEntity && e.blockName.toUpperCase().startsWith('*D')) {
        _dwg.purgeableBlocks.add(e.blockName.toUpperCase());
      } else if (e is InsertEntity && e.blockName.toUpperCase().startsWith('*U') && roverXdata(e.common).containsKey('dynbase')) {
        _dwg.purgeableBlocks.add(e.blockName.toUpperCase());
      }
    }
    final seed = Handle.tryParse(_dwg.header.getString(r'$HANDSEED'));
    if (seed != null && seed.value > 0) _dwg.handles.reserve(Handle(seed.value - 1));
    _dwg.reindex();
  }
}

extension on DxfReader {
  /// Rebuilds OpenDraft solids (MESH + B-rep) and regions (tagged polylines).
  void _convertRoverEntities() {
    final regions = <String, List<LwPolylineEntity>>{};
    for (final e in _dwg.allEntities.toList()) {
      final x = roverXdata(e.common);
      if (e is MeshEntity && x['solid'] != null) {
        final brep = _dwg.appData['brep:${x['solid']}'];
        if (brep == null) continue;
        final vals = (x['placement'] ?? '').split(',').map(double.tryParse).toList();
        final placement = vals.length == 16 && !vals.contains(null) ? Matrix4([for (final v in vals) v!]) : Matrix4.identity();
        final rest = Map<String, String>.from(x)
          ..remove('solid')
          ..remove('placement');
        Mesh3 local = e.mesh;
        if (placement != Matrix4.identity()) local = e.mesh.transform(placement.inverted());
        _dwg.loadEntity(Solid3dEntity(brep: brep, localMesh: local, placement: placement, common: withRoverXdata(e.common, rest)));
      } else if (e is LwPolylineEntity && x['sectionplane'] != null) {
        final f = (x['frame'] ?? '').split(',').map(double.tryParse).toList();
        final sz = (x['size'] ?? '').split(',').map(double.tryParse).toList();
        if (f.length == 9 && !f.contains(null)) {
          final rest = Map<String, String>.from(x)
            ..remove('sectionplane')
            ..remove('frame')
            ..remove('size');
          _dwg.loadEntity(SectionPlaneEntity(
            frame: Frame3(Vec3(f[0]!, f[1]!, f[2]!), Vec3(f[3]!, f[4]!, f[5]!), Vec3(f[6]!, f[7]!, f[8]!)),
            halfSize: sz.length == 2 && !sz.contains(null) ? Vec2(sz[0]!, sz[1]!) : null,
            common: withRoverXdata(e.common, rest),
          ));
        }
      } else if (e is LwPolylineEntity && x['region'] != null) {
        regions.putIfAbsent(x['region']!, () => []).add(e);
      }
    }
    for (final group in regions.values) {
      final first = group.firstWhere((p) => p.handle.hex == roverXdata(p.common)['region'], orElse: () => group.first);
      final x = Map<String, String>.from(roverXdata(first.common));
      Frame3? frame;
      final f = (x.remove('frame') ?? '').split(',').map(double.tryParse).toList();
      if (f.length == 9 && !f.contains(null)) {
        frame = Frame3(Vec3(f[0]!, f[1]!, f[2]!), Vec3(f[3]!, f[4]!, f[5]!), Vec3(f[6]!, f[7]!, f[8]!));
      }
      x.remove('region');
      final ordered = [first, ...group.where((p) => p != first)];
      for (var k = 1; k < ordered.length; k++) {
        _dwg.removeLoaded(ordered[k].handle);
        _dwg.appDataHandles['region:${first.handle.hex}:$k'] = ordered[k].handle;
      }
      group
        ..clear()
        ..addAll(ordered);
      _dwg.loadEntity(RegionEntity([for (final p in group) p.polyline], frame: frame, common: withRoverXdata(first.common, x)));
    }
    _dwg.appData.removeWhere((k, _) => k.startsWith('brep:'));
  }

  /// Converts AutoCAD xref/block clips (SPATIAL_FILTER in the reference's
  /// extension dictionary) into OpenDraft clip data, removing the objects
  /// when the dictionary holds nothing else.
  void _convertClips() {
    final objs = _dwg.objects;
    RawObject? byHandle(Handle? h) => h == null ? null : objs.where((o) => o.handle == h).firstOrNull;
    Map<String, Handle> entries(RawObject d) => {
          for (var i = 0; i + 1 < d.tags.length; i++)
            if (d.tags[i].code == 3) d.tags[i].value: Handle.tryParse(d.tags[i + 1].value) ?? Handle.none
        };
    for (final e in _dwg.allEntities.whereType<InsertEntity>().toList()) {
      final app = e.common.appData;
      final i = app.indexWhere((t) => t.code == 102 && t.value == '{ACAD_XDICTIONARY');
      if (i < 0 || i + 1 >= app.length) continue;
      final xdict = byHandle(Handle.tryParse(app[i + 1].value));
      if (xdict == null) continue;
      final xe = entries(xdict);
      final filterDict = byHandle(xe['ACAD_FILTER']);
      if (filterDict == null) continue;
      final fe = entries(filterDict);
      final sf = byHandle(fe['SPATIAL']);
      if (sf == null || sf.type != 'SPATIAL_FILTER') continue;
      final pts = <Vec2>[];
      final m = <double>[];
      var enabled = true;
      double? x;
      for (final t in sf.tags) {
        if (t.code == 10) x = _d(t);
        if (t.code == 20 && x != null) {
          pts.add(Vec2(x, _d(t)));
          x = null;
        }
        if (t.code == 40) m.add(_d(t));
        if (t.code == 71) enabled = _i(t) != 0;
      }
      // Inverse insert matrix (3x4, row-major) maps boundary to block space.
      List<Vec2> block = pts;
      if (m.length >= 12) {
        block = [for (final p in pts) Vec2(m[0] * p.x + m[1] * p.y + m[3], m[4] * p.x + m[5] * p.y + m[7])];
      }
      if (block.length < 2) continue;
      var updated = roverXdata(e.common).containsKey('clip') ? e : withClip(e, ClipBoundary(block, enabled: enabled));
      if (xe.length == 1 && fe.length == 1) {
        final j = app.indexWhere((t) => t.code == 102 && t.value == '}', i);
        final newApp = [...app.sublist(0, i), ...app.sublist(j + 1)];
        updated = updated.copyWith(common: updated.common.copyWith(appData: newApp));
        objs
          ..remove(sf)
          ..remove(filterDict)
          ..remove(xdict);
        // Reuse these handles when the clip is written back.
        _dwg.appDataHandles['clip:${e.handle.hex}:x'] = xdict.handle;
        _dwg.appDataHandles['clip:${e.handle.hex}:f'] = filterDict.handle;
        _dwg.appDataHandles['clip:${e.handle.hex}:s'] = sf.handle;
      }
      _dwg.loadEntity(updated);
    }
  }

  /// Moves the `ROVERCAD` dictionary's XRECORDs into [Drawing.appData].
  void _extractAppData() {
    final objs = _dwg.objects;
    final root = objs.where((o) => o.type == 'DICTIONARY').firstOrNull;
    if (root == null) return;
    final i = root.tags.indexWhere((t) => t.code == 3 && (t.value == roverApp || t.value == legacyRoverApp));
    if (i < 0 || i + 1 >= root.tags.length) return;
    final dictHandle = Handle.tryParse(root.tags[i + 1].value);
    final dict = objs.where((o) => o.handle == dictHandle).firstOrNull;
    if (dict == null) return;
    _dwg.appDataHandles['\u0000dict'] = dict.handle;
    for (var k = 0; k + 1 < dict.tags.length; k++) {
      if (dict.tags[k].code != 3) continue;
      final key = dict.tags[k].value;
      final h = Handle.tryParse(dict.tags[k + 1].value);
      final xr = objs.where((o) => o.handle == h && o.type == 'XRECORD').firstOrNull;
      if (xr == null) continue;
      _dwg.appData[key] = unescapeCaret([for (final t in xr.tags) if (t.code == 1) t.value].join());
      _dwg.appDataHandles[key] = xr.handle;
      objs.remove(xr);
    }
    objs.remove(dict);
    final rootIndex = objs.indexOf(root);
    objs[rootIndex] = RawObject(root.type, [...root.tags.sublist(0, i), ...root.tags.sublist(i + 2)]);
  }
}

/// Parses one entity from its tags (excluding the leading `0 TYPE`).
Entity parseEntity(String type, List<RawTag> tags, [List<List<RawTag>> trailing = const []]) {
  final c = _splitCommon(tags);
  final r = c.rest;
  final extra = <RawTag>[];
  double x10 = 0, y20 = 0, z30 = 0, x11 = 0, y21 = 0, z31 = 0;
  double ex = 0, ey = 0, ez = 1;
  final values = <int, double>{};

  // Simple fixed-field entities.
  void simple(Set<int> codes) {
    for (final t in r) {
      switch (t.code) {
        case 10:
          x10 = _d(t);
        case 20:
          y20 = _d(t);
        case 30:
          z30 = _d(t);
        case 11:
          x11 = _d(t);
        case 21:
          y21 = _d(t);
        case 31:
          z31 = _d(t);
        case 210:
          ex = _d(t);
        case 220:
          ey = _d(t);
        case 230:
          ez = _d(t);
        default:
          if (codes.contains(t.code) && !values.containsKey(t.code)) {
            values[t.code] = _d(t);
          } else {
            extra.add(t);
          }
      }
    }
  }

  bool flippedOcs() => ex.abs() < 1e-12 && ey.abs() < 1e-12 && ez < 0;
  void keepExtrusion() {
    if (!flippedOcs() && !(ex.abs() < 1e-12 && ey.abs() < 1e-12 && ez > 0)) {
      extra.addAll([RawTag(210, '$ex'), RawTag(220, '$ey'), RawTag(230, '$ez')]);
    }
  }

  switch (type) {
    case 'LINE':
      simple({});
      keepExtrusion();
      return LineEntity(Vec3(x10, y20, z30), Vec3(x11, y21, z31), c.build(extra));
    case 'POINT':
      simple({});
      keepExtrusion();
      return PointEntity(Vec3(x10, y20, z30), c.build(extra));
    case 'CIRCLE':
      simple({40});
      keepExtrusion();
      final flip = flippedOcs();
      return CircleEntity(Vec3(flip ? -x10 : x10, y20, flip ? -z30 : z30), values[40] ?? 0, c.build(extra));
    case 'ARC':
      simple({40, 50, 51});
      keepExtrusion();
      final s = degToRad(values[50] ?? 0), e = degToRad(values[51] ?? 360);
      if (flippedOcs()) {
        return ArcEntity(Vec3(-x10, y20, -z30), values[40] ?? 0, normalizeAngle(math.pi - e),
            normalizeAngle(math.pi - s), c.build(extra));
      }
      return ArcEntity(Vec3(x10, y20, z30), values[40] ?? 0, s, e, c.build(extra));
    case 'ELLIPSE':
      simple({40, 41, 42});
      keepExtrusion();
      var sp = values[41] ?? 0, ep = values[42] ?? kTwoPi;
      if (flippedOcs()) (sp, ep) = (normalizeAngle(-ep), normalizeAngle(-sp));
      return EllipseEntity(Vec3(x10, y20, z30), Vec3(x11, y21, z31), values[40] ?? 1, sp, ep, c.build(extra));
    case 'LWPOLYLINE':
      return _parseLwPolyline(c, r);
    case 'SPLINE':
      return _parseSpline(c, r);
    case 'INSERT':
      simple({41, 42, 43, 50, 66});
      keepExtrusion();
      final name = extra.firstWhere((t) => t.code == 2, orElse: () => const RawTag(2, '')).value;
      extra.removeWhere((t) => t.code == 2);
      final attribs = <AttribEntity>[];
      final rawTrailing = <List<RawTag>>[];
      var seqend = Handle.none;
      for (final sub in trailing) {
        final st = sub.first.value;
        if (st == 'ATTRIB') {
          final a = parseEntity('ATTRIB', sub.sublist(1));
          if (a is AttribEntity) attribs.add(a);
        } else if (st == 'SEQEND') {
          seqend = Handle.tryParse(sub.firstWhere((t) => t.code == 5, orElse: () => const RawTag(5, '0')).value) ?? Handle.none;
        } else {
          rawTrailing.add(sub);
        }
      }
      return InsertEntity(name, Vec3(x10, y20, z30),
          scale: Vec3(values[41] ?? 1, values[42] ?? 1, values[43] ?? 1),
          rotation: degToRad(values[50] ?? 0),
          attributes: attribs,
          seqend: seqend,
          trailing: rawTrailing.isEmpty ? const [] : [...rawTrailing, if (attribs.isEmpty) ...trailing.where((t) => t.first.value == 'SEQEND')],
          common: c.build(extra));
    case 'TEXT':
      final p = _textProps(r, extra, valignCode: 73);
      return TextEntity(p, c.build(extra));
    case 'ATTDEF' || 'ATTRIB':
      final rest = <RawTag>[];
      String tag = '', prompt = '';
      var flags = 0;
      for (final t in r) {
        switch (t.code) {
          case 2:
            tag = t.value;
          case 3 when type == 'ATTDEF':
            prompt = t.value;
          case 70:
            flags = _i(t);
          default:
            rest.add(t);
        }
      }
      final p = _textProps(rest, extra, valignCode: 74);
      return type == 'ATTDEF'
          ? AttDefEntity(p, tag: tag, prompt: prompt, flags: flags, common: c.build(extra))
          : AttribEntity(p, tag: tag, flags: flags, common: c.build(extra));
    case 'MTEXT':
      return _parseMText(c, r);
    case 'SOLID':
      final pts = List.generate(4, (_) => [0.0, 0.0, 0.0]);
      for (final t in r) {
        final k = t.code % 10, axis = t.code ~/ 10 - 1;
        if (t.code >= 10 && t.code <= 33 && k <= 3 && axis >= 0 && axis <= 2) {
          pts[k][axis] = _d(t);
        } else {
          extra.add(t);
        }
      }
      return SolidEntity([for (final p in pts) Vec3(p[0], p[1], p[2])], c.build(extra));
    case 'DIMENSION':
      return _parseDimension(c, r);
    case 'VIEWPORT':
      simple({40, 41, 45, 68, 69, 12, 22});
      final vc = extra.where((t) => t.code == 12 || t.code == 22).toList();
      extra.removeWhere((t) => t.code == 12 || t.code == 22);
      double vx = 0, vy = 0;
      for (final t in vc) {
        if (t.code == 12) vx = _d(t);
        if (t.code == 22) vy = _d(t);
      }
      return ViewportEntity(
        center: Vec3(x10, y20, z30),
        width: values[40] ?? 0,
        height: values[41] ?? 0,
        status: (values[68] ?? 1).round(),
        id: (values[69] ?? 1).round(),
        viewCenter: Vec2(values[12] ?? vx, values[22] ?? vy),
        viewHeight: values[45] ?? 1,
        common: c.build(extra),
      );
    case 'IMAGE':
      return _parseImage(c, r);
    case 'MESH':
      final mesh = _parseMesh(r);
      if (mesh != null) return MeshEntity(mesh, common: c.build(const []));
    case 'PDFUNDERLAY':
      return _parseUnderlay(c, r);
    case 'HATCH':
      return _parseHatch(c, r) ?? UnknownEntity(type, tags, common: c.build(const []));
    case 'POLYLINE':
      final converted = _convertPolyline(c, r, trailing);
      if (converted != null) return converted;
    case '3DSOLID' || 'BODY' || 'SURFACE' || 'REGION' || 'PLANESURFACE':
      // ACIS entities carry modeler data in obfuscated SAT text (pre-2013);
      // 2013+ stores binary SAB in AcDsData instead, which we can't read yet.
      // The carrier's mesh is built by the modeling layer (refreshSolids).
      final sat = acisLinesFromTags(r).join('\n');
      if (sat.trim().isNotEmpty) {
        return Solid3dEntity(brep: 'SAT:$sat', localMesh: Mesh3(Float64List(0), Uint32List(0)), common: c.build(const []));
      }
  }
  return UnknownEntity(type, tags, trailing: trailing, common: c.build(const []));
}

Entity _parseLwPolyline(_Common c, List<RawTag> r) {
  final extra = <RawTag>[];
  final vs = <LwVertex>[];
  double? x;
  double y = 0, sw = 0, ew = 0, bulge = 0;
  var flags = 0;
  double elevation = 0, cw = 0;
  double ex = 0, ey = 0, ez = 1;
  void flush() {
    if (x != null) vs.add(LwVertex(Vec2(x!, y), bulge: bulge, startWidth: sw, endWidth: ew));
    x = null;
    y = sw = ew = bulge = 0;
  }

  for (final t in r) {
    switch (t.code) {
      case 10:
        flush();
        x = _d(t);
      case 20:
        y = _d(t);
      case 40:
        sw = _d(t);
      case 41:
        ew = _d(t);
      case 42:
        bulge = _d(t);
      case 90 || 91:
        break;
      case 70:
        flags = _i(t);
      case 38:
        elevation = _d(t);
      case 43:
        cw = _d(t);
      case 210:
        ex = _d(t);
      case 220:
        ey = _d(t);
      case 230:
        ez = _d(t);
      default:
        extra.add(t);
    }
  }
  flush();
  final flip = ex.abs() < 1e-12 && ey.abs() < 1e-12 && ez < 0;
  if (!flip && !(ex.abs() < 1e-12 && ey.abs() < 1e-12)) {
    extra.addAll([RawTag(210, '$ex'), RawTag(220, '$ey'), RawTag(230, '$ez')]);
  }
  return LwPolylineEntity(
    [
      for (final v in vs)
        flip
            ? LwVertex(Vec2(-v.point.x, v.point.y), bulge: -v.bulge, startWidth: v.startWidth, endWidth: v.endWidth)
            : v
    ],
    closed: flags & 1 != 0,
    plinegen: flags & 128 != 0,
    elevation: flip ? -elevation : elevation,
    constantWidth: cw,
    common: c.build(extra),
  );
}

Entity _parseSpline(_Common c, List<RawTag> r) {
  final extra = <RawTag>[];
  var degree = 3, flags = 0;
  final knots = <double>[], weights = <double>[];
  final cps = <List<double>>[], fits = <List<double>>[];
  for (final t in r) {
    switch (t.code) {
      case 70:
        flags = _i(t);
      case 71:
        degree = _i(t);
      case 72 || 73 || 74 || 42 || 43 || 44 || 210 || 220 || 230:
        break;
      case 40:
        knots.add(_d(t));
      case 41:
        weights.add(_d(t));
      case 10:
        cps.add([_d(t), 0, 0]);
      case 20 when cps.isNotEmpty:
        cps.last[1] = _d(t);
      case 30 when cps.isNotEmpty:
        cps.last[2] = _d(t);
      case 11:
        fits.add([_d(t), 0, 0]);
      case 21 when fits.isNotEmpty:
        fits.last[1] = _d(t);
      case 31 when fits.isNotEmpty:
        fits.last[2] = _d(t);
      default:
        extra.add(t);
    }
  }
  return SplineEntity(
    degree: degree,
    flags: flags,
    knots: knots,
    controlPoints: [for (final p in cps) Vec3(p[0], p[1], p[2])],
    weights: weights,
    fitPoints: [for (final p in fits) Vec3(p[0], p[1], p[2])],
    common: c.build(extra),
  );
}

/// Converts a 2D heavy POLYLINE into an LWPOLYLINE (as AutoCAD does with
/// PLINETYPE=2), or returns `null` for 3D polylines and meshes.
Entity? _convertPolyline(_Common c, List<RawTag> r, List<List<RawTag>> trailing) {
  var flags = 0;
  double z = 0;
  for (final t in r) {
    if (t.code == 70) flags = _i(t);
    if (t.code == 30) z = _d(t);
  }
  if (flags & (8 | 16 | 64) != 0) return null;
  final vs = <LwVertex>[];
  for (final v in trailing) {
    if (v.first.value != 'VERTEX') continue;
    double x = 0, y = 0, b = 0, sw = 0, ew = 0;
    var vf = 0;
    for (final t in v.skip(1)) {
      switch (t.code) {
        case 10:
          x = _d(t);
        case 20:
          y = _d(t);
        case 42:
          b = _d(t);
        case 40:
          sw = _d(t);
        case 41:
          ew = _d(t);
        case 70:
          vf = _i(t);
      }
    }
    if (vf & 16 != 0) continue;
    vs.add(LwVertex(Vec2(x, y), bulge: b, startWidth: sw, endWidth: ew));
  }
  if (vs.isEmpty) return null;
  return LwPolylineEntity(vs, closed: flags & 1 != 0, plinegen: flags & 128 != 0, elevation: z, common: c.build(const []));
}

/// Entity types written back verbatim when unmodified.
const verbatimTypes = {'MTEXT', 'HATCH', 'DIMENSION', 'VIEWPORT', 'IMAGE', 'PDFUNDERLAY', 'MESH'};

TextProps _textProps(List<RawTag> r, List<RawTag> extra, {required int valignCode}) {
  double x = 0, y = 0, z = 0, ax = 0, ay = 0, az = 0;
  var hasAlign = false;
  double h = 2.5, rot = 0, wf = 1, obl = 0;
  var value = '', style = 'Standard';
  var gen = 0, ha = 0, va = 0;
  for (final t in r) {
    switch (t.code) {
      case 10:
        x = _d(t);
      case 20:
        y = _d(t);
      case 30:
        z = _d(t);
      case 11:
        ax = _d(t);
        hasAlign = true;
      case 21:
        ay = _d(t);
      case 31:
        az = _d(t);
      case 40:
        h = _d(t);
      case 1:
        value = t.value;
      case 50:
        rot = degToRad(_d(t));
      case 41:
        wf = _d(t);
      case 51:
        obl = degToRad(_d(t));
      case 7:
        style = t.value;
      case 71:
        gen = _i(t);
      case 72:
        ha = _i(t);
      default:
        if (t.code == valignCode) {
          va = _i(t);
        } else {
          extra.add(t);
        }
    }
  }
  return TextProps(
    insertion: Vec3(x, y, z),
    alignPoint: hasAlign ? Vec3(ax, ay, az) : null,
    height: h,
    value: value,
    rotation: rot,
    widthFactor: wf,
    oblique: obl,
    style: style,
    halign: ha,
    valign: va,
    generation: gen,
  );
}

Entity _parseMText(_Common c, List<RawTag> r) {
  final extra = <RawTag>[];
  double x = 0, y = 0, z = 0, h = 2.5, w = 0, spacing = 1;
  double? dx, dy, rot;
  var att = 1;
  var style = 'Standard';
  final chunks = StringBuffer();
  var last = '';
  for (final t in r) {
    switch (t.code) {
      case 10:
        x = _d(t);
      case 20:
        y = _d(t);
      case 30:
        z = _d(t);
      case 40:
        h = _d(t);
      case 41:
        w = _d(t);
      case 71:
        att = _i(t);
      case 3:
        chunks.write(t.value);
      case 1:
        last = t.value;
      case 7:
        style = t.value;
      case 11:
        dx = _d(t);
      case 21:
        dy = _d(t);
      case 31 || 42 || 43 || 210 || 220 || 230:
        break;
      case 50 when rot == null:
        rot = _d(t);
      case 44:
        spacing = _d(t);
      default:
        extra.add(t);
    }
  }
  final rotation = dx != null ? math.atan2(dy ?? 0, dx) : (rot ?? 0);
  return MTextEntity(
    insertion: Vec3(x, y, z),
    text: '$chunks$last',
    height: h,
    width: w,
    attachment: att.clamp(1, 9),
    rotation: normalizeAngle(rotation),
    style: style,
    lineSpacing: spacing,
    common: c.build(extra),
  );
}

Entity _parseDimension(_Common c, List<RawTag> r) {
  final extra = <RawTag>[];
  final pts = <int, List<double>>{};
  var block = '', override = '', style = 'Standard';
  var flags = 0;
  double meas = 0, rot = 0, trot = 0, leader = 0;
  for (final t in r) {
    final code = t.code;
    final base = code % 10, axis = code ~/ 10;
    if (code >= 10 && code <= 36 && base <= 6 && axis >= 1 && axis <= 3 && base != 2) {
      pts.putIfAbsent(base, () => [0.0, 0.0, 0.0])[axis - 1] = _d(t);
      continue;
    }
    switch (code) {
      case 2:
        block = t.value;
      case 70:
        flags = _i(t);
      case 1:
        override = t.value;
      case 3:
        style = t.value;
      case 42:
        meas = _d(t);
      case 50:
        rot = degToRad(_d(t));
      case 53:
        trot = degToRad(_d(t));
      case 40:
        leader = _d(t);
      default:
        extra.add(t);
    }
  }
  Vec3? p(int k) => pts[k] == null ? null : Vec3(pts[k]![0], pts[k]![1], pts[k]![2]);
  return DimensionEntity(
    dimType: DimType.fromCode(flags),
    blockName: block,
    defPoint: p(0) ?? Vec3.zero,
    textMid: p(1) ?? Vec3.zero,
    userText: flags & 128 != 0,
    textOverride: override,
    style: style,
    measurement: meas,
    rotation: rot,
    textRotation: trot,
    p13: p(3),
    p14: p(4),
    p15: p(5),
    p16: p(6),
    leaderLength: leader,
    common: c.build(extra),
  );
}

double _ellipseParam(double ratio, double angle) => math.atan2(math.sin(angle) / ratio, math.cos(angle));

/// Parses a HATCH. Edge paths are converted to polylines (ellipse and spline
/// edges are tessellated); unmodified hatches are written back verbatim.
Entity? _parseHatch(_Common c, List<RawTag> r) {
  var i = 0;
  RawTag? peek([int k = 0]) => i + k < r.length ? r[i + k] : null;
  RawTag next() => r[i++];
  final extra = <RawTag>[];
  double elevation = 0;
  var pattern = 'SOLID';
  var solid = false;
  var patternType = 1, style = 0;
  double angle = 0, scale = 1;
  final loops = <Polyline2>[];
  final lines = <HatchPatternLine>[];
  try {
    while (i < r.length) {
      final t = next();
      switch (t.code) {
        case 30:
          elevation = _d(t);
        case 10 || 20 || 210 || 220 || 230 || 71:
          break;
        case 2:
          pattern = t.value;
        case 70:
          solid = _i(t) == 1;
        case 91:
          final n = _i(t);
          for (var k = 0; k < n; k++) {
            final flags = _i(next());
            final verts = <PolyVertex>[];
            if (flags & 2 != 0) {
              var hasBulge = false;
              var nv = 0;
              while (peek() != null && peek()!.code != 10) {
                final x = next();
                if (x.code == 72) hasBulge = _i(x) != 0;
                if (x.code == 93) {
                  nv = _i(x);
                  break;
                }
              }
              for (var v = 0; v < nv; v++) {
                final x = _d(next()), y = _d(next());
                var b = 0.0;
                if (hasBulge && peek()?.code == 42) b = _d(next());
                verts.add(PolyVertex(Vec2(x, y), b));
              }
            } else {
              final ne = _i(next());
              for (var e = 0; e < ne; e++) {
                final type = _i(next());
                final v = <int, double>{};
                switch (type) {
                  case 1:
                    for (final code in [10, 20, 11, 21]) {
                      v[code] = _d(next());
                    }
                    verts.add(PolyVertex(Vec2(v[10]!, v[20]!)));
                    if (e == ne - 1) verts.add(PolyVertex(Vec2(v[11]!, v[21]!)));
                  case 2:
                    for (final code in [10, 20, 40, 50, 51, 73]) {
                      v[code] = _d(next());
                    }
                    final ctr = Vec2(v[10]!, v[20]!), rad = v[40]!;
                    final ccw = v[73]! != 0;
                    final s0 = degToRad(v[50]!), s1 = degToRad(v[51]!);
                    final (start, end) = ccw ? (s0, s1) : (-s0, -s1);
                    final sweep = ccw ? ccwSweep(start, end) : -ccwSweep(end, start);
                    verts.add(PolyVertex(ctr + Vec2.polar(rad, start), math.tan(sweep / 4)));
                    if (e == ne - 1) verts.add(PolyVertex(ctr + Vec2.polar(rad, end)));
                  case 3:
                    for (final code in [10, 20, 11, 21, 40, 50, 51, 73]) {
                      v[code] = _d(next());
                    }
                    final ctr = Vec2(v[10]!, v[20]!), major = Vec2(v[11]!, v[21]!), ratio = v[40]!;
                    final ccw = v[73]! != 0;
                    var a0 = degToRad(v[50]!), a1 = degToRad(v[51]!);
                    if (!ccw) (a0, a1) = (-a1, -a0);
                    final el = Ellipse2(ctr, major, ratio, _ellipseParam(ratio, a0), _ellipseParam(ratio, a1));
                    var pts = el.tessellate(major.length * 1e-5);
                    if (!ccw) pts = pts.reversed.toList();
                    for (final pt in pts.sublist(0, pts.length - 1)) {
                      verts.add(PolyVertex(pt));
                    }
                    if (e == ne - 1) verts.add(PolyVertex(pts.last));
                  case 4:
                    var degree = 3, nk = 0, nc = 0;
                    final knots = <double>[], cps = <Vec2>[], weights = <double>[];
                    degree = _i(next());
                    next(); // rational
                    next(); // periodic
                    nk = _i(next());
                    nc = _i(next());
                    for (var k2 = 0; k2 < nk; k2++) {
                      knots.add(_d(next()));
                    }
                    for (var k2 = 0; k2 < nc; k2++) {
                      final x = _d(next()), y = _d(next());
                      cps.add(Vec2(x, y));
                      if (peek()?.code == 42) weights.add(_d(next()));
                    }
                    if (peek()?.code == 97 && (peek(1)?.code == 11 || peek(1)?.code == 97 || (peek(1)?.code == 12))) {
                      final nf = _i(next());
                      for (var k2 = 0; k2 < nf; k2++) {
                        next();
                        next();
                      }
                    }
                    while (peek() != null && (peek()!.code == 12 || peek()!.code == 22 || peek()!.code == 13 || peek()!.code == 23)) {
                      next();
                    }
                    if (cps.length > degree && knots.length == cps.length + degree + 1) {
                      final sp = Spline2(degree: degree, controlPoints: cps, knots: knots, weights: weights.length == cps.length ? weights : null);
                      final pts = sp.tessellate((sp.bbox.width + sp.bbox.height) * 1e-4 + 1e-12);
                      for (final pt in pts.sublist(0, pts.length - 1)) {
                        verts.add(PolyVertex(pt));
                      }
                      if (e == ne - 1) verts.add(PolyVertex(pts.last));
                    }
                }
              }
            }
            // Source boundary objects.
            if (peek()?.code == 97) {
              final ns = _i(next());
              for (var k2 = 0; k2 < ns && peek()?.code == 330; k2++) {
                next();
              }
            }
            if (verts.length >= 2) {
              // Drop a duplicated closing vertex.
              if (verts.length > 2 && verts.first.point.equals(verts.last.point, 1e-9)) verts.removeLast();
              loops.add(Polyline2(verts, closed: true));
            }
          }
        case 75:
          style = _i(t);
        case 76:
          patternType = _i(t);
        case 52:
          angle = degToRad(_d(t));
        case 41:
          scale = _d(t);
        case 78:
          final n = _i(t);
          for (var k = 0; k < n; k++) {
            final a = degToRad(_d(next()));
            final bx = _d(next()), by = _d(next()), ox = _d(next()), oy = _d(next());
            final nd = _i(next());
            final dashes = [for (var d = 0; d < nd; d++) _d(next())];
            lines.add(HatchPatternLine(a, Vec2(bx, by), Vec2(ox, oy), dashes));
          }
        case 98:
          final n = _i(t);
          for (var k = 0; k < n * 2 && peek() != null && (peek()!.code == 10 || peek()!.code == 20); k++) {
            next();
          }
        case 77 || 47:
          break;
        default:
          extra.add(t);
      }
    }
  } catch (_) {
    return null;
  }
  return HatchEntity(
    loops: loops,
    pattern: pattern,
    solid: solid,
    patternAngle: angle,
    patternScale: scale,
    patternType: patternType,
    style: style,
    patternLines: lines,
    elevation: elevation,
    common: c.build(extra),
  );
}

Entity _parseImage(_Common c, List<RawTag> r) {
  final extra = <RawTag>[];
  final v = <int, double>{};
  final clip = <Vec2>[];
  double? cx;
  var def = Handle.none, reactor = Handle.none;
  var flags = 7, clipping = false, brightness = 50, contrast = 50, fade = 0;
  for (final t in r) {
    switch (t.code) {
      case 10 || 20 || 30 || 11 || 21 || 31 || 12 || 22 || 32 || 13 || 23:
        v[t.code] = _d(t);
      case 14:
        cx = _d(t);
      case 24 when cx != null:
        clip.add(Vec2(cx, _d(t)));
        cx = null;
      case 340:
        def = Handle.tryParse(t.value) ?? Handle.none;
      case 360:
        reactor = Handle.tryParse(t.value) ?? Handle.none;
      case 70:
        flags = _i(t);
      case 280:
        clipping = _i(t) != 0;
      case 281:
        brightness = _i(t);
      case 282:
        contrast = _i(t);
      case 283:
        fade = _i(t);
      case 71 || 91 || 90:
        break;
      default:
        extra.add(t);
    }
  }
  double g(int k) => v[k] ?? 0;
  return ImageEntity(
    insertion: Vec3(g(10), g(20), g(30)),
    u: Vec3(g(11), g(21), g(31)),
    v: Vec3(g(12), g(22), g(32)),
    widthPx: g(13),
    heightPx: g(23),
    definition: def,
    reactor: reactor,
    displayFlags: flags,
    clipping: clipping,
    brightness: brightness,
    contrast: contrast,
    fade: fade,
    clipBoundary: clip,
    common: c.build(extra),
  );
}

Entity _parseUnderlay(_Common c, List<RawTag> r) {
  final extra = <RawTag>[];
  final v = <int, double>{};
  final clip = <Vec2>[];
  double? cx;
  var def = Handle.none;
  var flags = 10, contrast = 100, fade = 0;
  for (final t in r) {
    switch (t.code) {
      case 10 || 20 || 30 || 41 || 42 || 43 || 50:
        v[t.code] = _d(t);
      case 11:
        cx = _d(t);
      case 21 when cx != null:
        clip.add(Vec2(cx, _d(t)));
        cx = null;
      case 340:
        def = Handle.tryParse(t.value) ?? Handle.none;
      case 280:
        flags = _i(t);
      case 281:
        contrast = _i(t);
      case 282:
        fade = _i(t);
      default:
        extra.add(t);
    }
  }
  return PdfUnderlayEntity(
    insertion: Vec3(v[10] ?? 0, v[20] ?? 0, v[30] ?? 0),
    definition: def,
    scale: Vec3(v[41] ?? 1, v[42] ?? 1, v[43] ?? 1),
    rotation: degToRad(v[50] ?? 0),
    flags: flags,
    contrast: contrast,
    fade: fade,
    clipBoundary: clip,
    common: c.build(extra),
  );
}

Mesh3? _parseMesh(List<RawTag> r) {
  final verts = <double>[];
  final faces = <int>[];
  var i = 0;
  int? vertexCount;
  while (i < r.length) {
    final t = r[i];
    if (t.code == 92 && vertexCount == null) {
      vertexCount = _i(t);
      i++;
      while (i < r.length && verts.length < vertexCount * 3) {
        if (r[i].code == 10 || r[i].code == 20 || r[i].code == 30) verts.add(_d(r[i]));
        i++;
      }
      continue;
    }
    if (t.code == 93) {
      final size = _i(t);
      i++;
      final list = <int>[];
      while (i < r.length && r[i].code == 90 && list.length < size) {
        list.add(_i(r[i]));
        i++;
      }
      var k = 0;
      while (k < list.length) {
        final n = list[k];
        final poly = list.sublist(k + 1, (k + 1 + n).clamp(0, list.length));
        for (var j = 1; j + 1 < poly.length; j++) {
          faces.addAll([poly[0], poly[j], poly[j + 1]]);
        }
        k += 1 + n;
      }
      continue;
    }
    i++;
  }
  if (verts.isEmpty) return null;
  return Mesh3(Float64List.fromList(verts), Uint32List.fromList(faces));
}
