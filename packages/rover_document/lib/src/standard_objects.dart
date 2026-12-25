import 'package:rover_geometry/rover_geometry.dart';

import 'color.dart';
import 'dimensions.dart';
import 'drawing.dart';
import 'handle.dart';
import 'header.dart';
import 'tables.dart';
import 'tags.dart';

List<RawTag> _t(List<Object> pairs) => [
      for (var i = 0; i < pairs.length; i += 2) RawTag(pairs[i] as int, '${pairs[i + 1]}'),
    ];

List<RawTag> _reactors(Handle owner) => _t([102, '{ACAD_REACTORS', 330, owner.hex, 102, '}', 330, owner.hex]);

/// Standard AutoCAD linetypes (ISO scaling).
const standardLinetypes = <String, (String, List<double>)>{
  'DASHED': ('Dashed __ __ __ __ __ __', [12.7, -6.35]),
  'HIDDEN': ('Hidden __ __ __ __ __ __', [6.35, -3.175]),
  'CENTER': ('Center ____ _ ____ _ ____', [31.75, -6.35, 6.35, -6.35]),
  'PHANTOM': ('Phantom ______  __  __  ______', [31.75, -6.35, 6.35, -6.35, 6.35, -6.35]),
  'DOT': ('Dot . . . . . . . . . . . .', [0.0, -6.35]),
  'DASHDOT': ('Dash dot __ . __ . __ . __', [12.7, -6.35, 0.0, -6.35]),
};

/// Populates [d] with header variables, tables, blocks, and objects matching
/// a new AutoCAD drawing.
void createStandardContent(Drawing d, Units units) {
  final h = d.header;
  final metric = units != Units.inches && units != Units.feet;
  h.setString(r'$ACADVER', 'AC1027');
  h.setString(r'$DWGCODEPAGE', 'ANSI_1252', 3);
  h.setPoint(r'$INSBASE', Vec3.zero);
  h.setPoint(r'$EXTMIN', Vec3.zero);
  h.setPoint(r'$EXTMAX', Vec3.zero);
  h.setPoint(r'$LIMMIN', Vec3.zero, is2d: true);
  h.setPoint(r'$LIMMAX', metric ? const Vec3(420, 297, 0) : const Vec3(12, 9, 0), is2d: true);
  h.setDouble(r'$LTSCALE', 1.0);
  h.setString(r'$CLAYER', '0', 8);
  h.setString(r'$CELTYPE', 'ByLayer', 6);
  h.setInt(r'$CECOLOR', 256, 62);
  h.setString(r'$TEXTSTYLE', 'Standard', 7);
  h.setString(r'$DIMSTYLE', 'Standard', 2);
  h.setInt(r'$LUNITS', 2);
  h.setInt(r'$LUPREC', 4);
  h.setInt(r'$AUNITS', 0);
  h.setInt(r'$AUPREC', 0);
  h.setInt(r'$MEASUREMENT', metric ? 1 : 0);
  h.setInt(r'$INSUNITS', units.code);
  h.setInt(r'$PDMODE', 0);
  h.setDouble(r'$PDSIZE', 0);
  ensureStandardContent(d);
  for (final (name, desc, pattern) in [
    for (final e in standardLinetypes.entries) (e.key, e.value.$1, e.value.$2),
  ]) {
    d.loadRecord(LinetypeRecord(
        handle: d.handles.next(), owner: d.table(TableType.ltype).handle,
        name: name, description: desc, pattern: pattern));
  }
}

/// Adds any tables, records, blocks, and objects that AutoCAD requires but
/// [d] lacks. Existing content is never modified, except that block records
/// are linked to newly created layouts.
void ensureStandardContent(Drawing d) {
  final metric = d.header.getInt(r'$MEASUREMENT') != 0;
  for (final t in TableType.values) {
    d.table(t);
  }
  void ensure(TableType t, String name, TableRecord Function(Handle h, Handle owner) make) {
    if (d.table(t).contains(name)) return;
    d.loadRecord(make(d.handles.next(), d.table(t).handle));
  }

  for (final (name, desc) in [('ByBlock', ''), ('ByLayer', ''), ('Continuous', 'Solid line')]) {
    ensure(TableType.ltype, name, (h, o) => LinetypeRecord(handle: h, owner: o, name: name, description: desc));
  }
  ensure(TableType.layer, '0', (h, o) => LayerRecord(handle: h, owner: o, name: '0', color: AcColor.white));
  ensure(TableType.style, 'Standard', (h, o) => GenericRecord(
      type: TableType.style, handle: h, owner: o, name: 'Standard',
      extra: _t([40, 0.0, 41, 1.0, 50, 0.0, 71, 0, 42, 2.5, 3, 'txt', 4, ''])));
  ensure(TableType.appid, 'ACAD', (h, o) => GenericRecord(
      type: TableType.appid, handle: h, owner: o, name: 'ACAD'));
  ensure(TableType.dimstyle, 'Standard', (h, o) => GenericRecord(
      type: TableType.dimstyle, handle: h, owner: o, name: 'Standard',
      extra: metric ? iso25DimVars() : const []));
  ensure(TableType.vport, '*Active', (h, o) => GenericRecord(
      type: TableType.vport, handle: h, owner: o, name: '*Active',
      extra: _t([
        10, 0.0, 20, 0.0, 11, 1.0, 21, 1.0, 12, 210.0, 22, 148.5, 13, 0.0, 23, 0.0, //
        14, 10.0, 24, 10.0, 15, 10.0, 25, 10.0, 16, 0.0, 26, 0.0, 36, 1.0, //
        17, 0.0, 27, 0.0, 37, 0.0, 40, 297.0, 41, 1.6, 42, 50.0, 43, 0.0, 44, 0.0, //
        50, 0.0, 51, 0.0, 71, 0, 72, 1000, 73, 1, 74, 3, 75, 0, 76, 0, 77, 0, 78, 0, //
        281, 0, 65, 1, 110, 0.0, 120, 0.0, 130, 0.0, 111, 1.0, 121, 0.0, 131, 0.0, //
        112, 0.0, 122, 1.0, 132, 0.0, 79, 0, 146, 0.0,
      ])));
  ensure(TableType.blockRecord, '*Model_Space', (h, o) => BlockRecord(handle: h, owner: o, name: '*Model_Space'));
  ensure(TableType.blockRecord, '*Paper_Space', (h, o) => BlockRecord(handle: h, owner: o, name: '*Paper_Space'));
  for (final r in d.table(TableType.blockRecord).records) {
    if (d.block(r.name) == null) {
      d.loadBlock(BlockDef(
          name: r.name, recordHandle: r.handle,
          beginHandle: d.handles.next(), endHandle: d.handles.next()));
    }
  }

  if (d.objects.any((o) => o.type == 'DICTIONARY')) return;

  // Objects skeleton for drawings without an OBJECTS section (e.g. R12).
  final root = d.handles.next();
  final groupDict = d.handles.next();
  final layoutDict = d.handles.next();
  final plotStyleDict = d.handles.next();
  final materialDict = d.handles.next();
  final normal = d.handles.next();
  final modelLayout = d.handles.next();
  final paperLayout = d.handles.next();
  final matGlobal = d.handles.next();
  final matByLayer = d.handles.next();
  final matByBlock = d.handles.next();
  final ms = d.table(TableType.blockRecord)['*Model_Space'] as BlockRecord;
  final ps = d.table(TableType.blockRecord)['*Paper_Space'] as BlockRecord;
  d.loadRecord(ms.copyWith(layout: modelLayout));
  d.loadRecord(ps.copyWith(layout: paperLayout));
  for (final l in d.layers.toList()) {
    if (l.plotStyle.isNone) d.loadRecord(l.copyWith(plotStyle: normal));
  }

  d.objects.addAll([
    RawObject('DICTIONARY', _t([
      5, root.hex, 330, 0, 100, 'AcDbDictionary', 281, 1, //
      3, 'ACAD_GROUP', 350, groupDict.hex, //
      3, 'ACAD_LAYOUT', 350, layoutDict.hex, //
      3, 'ACAD_MATERIAL', 350, materialDict.hex, //
      3, 'ACAD_PLOTSTYLENAME', 350, plotStyleDict.hex,
    ])),
    RawObject('DICTIONARY', [
      ..._t([5, materialDict.hex]), ..._reactors(root), //
      ..._t([100, 'AcDbDictionary', 281, 1, //
        3, 'ByBlock', 350, matByBlock.hex, 3, 'ByLayer', 350, matByLayer.hex, 3, 'Global', 350, matGlobal.hex]),
    ]),
    RawObject('MATERIAL', [
      ..._t([5, matGlobal.hex]), ..._reactors(materialDict), ..._t([100, 'AcDbMaterial', 1, 'Global', 72, 1, 94, 127]),
    ]),
    RawObject('MATERIAL', [
      ..._t([5, matByLayer.hex]), ..._reactors(materialDict),
      ..._t([100, 'AcDbMaterial', 1, 'ByLayer', 71, 1, 91, -1023410177, 72, 1, 94, 127]),
    ]),
    RawObject('MATERIAL', [
      ..._t([5, matByBlock.hex]), ..._reactors(materialDict),
      ..._t([100, 'AcDbMaterial', 1, 'ByBlock', 71, 1, 91, -1023410177, 72, 1, 94, 127]),
    ]),
    RawObject('DICTIONARY', [
      ..._t([5, groupDict.hex]), ..._reactors(root), ..._t([100, 'AcDbDictionary', 281, 1]),
    ]),
    RawObject('DICTIONARY', [
      ..._t([5, layoutDict.hex]), ..._reactors(root), //
      ..._t([100, 'AcDbDictionary', 281, 1, 3, 'Layout1', 350, paperLayout.hex, 3, 'Model', 350, modelLayout.hex]),
    ]),
    RawObject('ACDBDICTIONARYWDFLT', [
      ..._t([5, plotStyleDict.hex]), ..._reactors(root), //
      ..._t([100, 'AcDbDictionary', 281, 1, 3, 'Normal', 350, normal.hex, 100, 'AcDbDictionaryWithDefault', 340, normal.hex]),
    ]),
    RawObject('ACDBPLACEHOLDER', [..._t([5, normal.hex]), ..._reactors(plotStyleDict)]),
    RawObject('LAYOUT', layoutTags(modelLayout, layoutDict, 'Model', 0, ms.handle, true, metric)),
    RawObject('LAYOUT', layoutTags(paperLayout, layoutDict, 'Layout1', 1, ps.handle, false, metric)),
  ]);
  for (final o in d.objects) {
    d.handles.reserve(o.handle);
  }
}

/// LAYOUT object tags with default plot settings.
List<RawTag> layoutTags(Handle h, Handle dict, String name, int tab, Handle record, bool model, bool metric) => [
      ..._t([5, h.hex]),
      ..._reactors(dict),
      ..._t([
        100, 'AcDbPlotSettings', 1, '', 4, metric ? 'ISO_A3_(420.00_x_297.00_MM)' : 'ANSI_B_(11.00_x_17.00_Inches)', //
        6, '', 40, 7.5, 41, 20.0, 42, 7.5, 43, 20.0, 44, metric ? 420.0 : 279.4, 45, metric ? 297.0 : 431.8, //
        46, 0.0, 47, 0.0, 48, 0.0, 49, 0.0, 140, 0.0, 141, 0.0, 142, 1.0, 143, 1.0, //
        70, model ? 1712 : 688, 72, metric ? 1 : 0, 73, 0, 74, model ? 0 : 5, 7, '', 75, 0, 76, 0, 77, 2, 78, 300, //
        147, 1.0, 148, 0.0, 149, 0.0, //
        100, 'AcDbLayout', 1, name, 70, 1, 71, tab, //
        10, 0.0, 20, 0.0, 11, metric ? 420.0 : 12.0, 21, metric ? 297.0 : 9.0, //
        12, 0.0, 22, 0.0, 32, 0.0, //
        14, 1e20, 24, 1e20, 34, 1e20, 15, -1e20, 25, -1e20, 35, -1e20, //
        146, 0.0, 13, 0.0, 23, 0.0, 33, 0.0, 16, 1.0, 26, 0.0, 36, 0.0, 17, 0.0, 27, 1.0, 37, 0.0, //
        76, 0, 330, record.hex,
      ]),
    ];
