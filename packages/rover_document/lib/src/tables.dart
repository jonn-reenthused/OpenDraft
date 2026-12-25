import 'package:rover_geometry/rover_geometry.dart';

import 'color.dart';
import 'entity.dart';
import 'handle.dart';
import 'tags.dart';

enum TableType {
  vport('VPORT', 'AcDbViewportTableRecord'),
  ltype('LTYPE', 'AcDbLinetypeTableRecord'),
  layer('LAYER', 'AcDbLayerTableRecord'),
  style('STYLE', 'AcDbTextStyleTableRecord'),
  view('VIEW', 'AcDbViewTableRecord'),
  ucs('UCS', 'AcDbUCSTableRecord'),
  appid('APPID', 'AcDbRegAppTableRecord'),
  dimstyle('DIMSTYLE', 'AcDbDimStyleTableRecord'),
  blockRecord('BLOCK_RECORD', 'AcDbBlockTableRecord');

  final String dxfName;
  final String subclass;
  const TableType(this.dxfName, this.subclass);

  static TableType? fromDxf(String name) {
    for (final t in values) {
      if (t.dxfName == name) return t;
    }
    return null;
  }
}

/// Base class for symbol table records (immutable).
abstract class TableRecord {
  final Handle handle;
  final Handle owner;
  final String name;

  /// Standard flags (DXF 70).
  final int flags;
  final List<RawTag> appData;
  final List<RawTag> xdata;

  /// Uninterpreted tags following the record's subclass marker.
  final List<RawTag> extra;

  const TableRecord({
    required this.handle,
    required this.owner,
    required this.name,
    this.flags = 0,
    this.appData = const [],
    this.xdata = const [],
    this.extra = const [],
  });

  TableType get type;
  String get key => name.toUpperCase();
  TableRecord withIds(Handle handle, Handle owner);
}

class LayerRecord extends TableRecord {
  final AcColor color;
  final bool on;
  final String linetype;
  final int lineweight;
  final bool plot;
  final Handle plotStyle;

  const LayerRecord({
    super.handle = Handle.none,
    super.owner = Handle.none,
    required super.name,
    super.flags = 0,
    this.color = AcColor.white,
    this.on = true,
    this.linetype = 'Continuous',
    this.lineweight = Lineweight.byDefault,
    this.plot = true,
    this.plotStyle = Handle.none,
    super.appData,
    super.xdata,
    super.extra,
  });

  bool get frozen => flags & 1 != 0;
  bool get locked => flags & 4 != 0;
  bool get isXrefDependent => flags & 16 != 0;

  @override
  TableType get type => TableType.layer;

  LayerRecord copyWith({
    Handle? handle,
    Handle? owner,
    String? name,
    AcColor? color,
    bool? on,
    bool? frozen,
    bool? locked,
    String? linetype,
    int? lineweight,
    bool? plot,
    Handle? plotStyle,
  }) {
    var f = flags;
    if (frozen != null) f = frozen ? f | 1 : f & ~1;
    if (locked != null) f = locked ? f | 4 : f & ~4;
    return LayerRecord(
      handle: handle ?? this.handle,
      owner: owner ?? this.owner,
      name: name ?? this.name,
      flags: f,
      color: color ?? this.color,
      on: on ?? this.on,
      linetype: linetype ?? this.linetype,
      lineweight: lineweight ?? this.lineweight,
      plot: plot ?? this.plot,
      plotStyle: plotStyle ?? this.plotStyle,
      appData: appData,
      xdata: xdata,
      extra: extra,
    );
  }

  @override
  LayerRecord withIds(Handle handle, Handle owner) => copyWith(handle: handle, owner: owner);
}

class LinetypeRecord extends TableRecord {
  final String description;

  /// Dash pattern: positive = dash, negative = gap, zero = dot.
  final List<double> pattern;

  const LinetypeRecord({
    super.handle = Handle.none,
    super.owner = Handle.none,
    required super.name,
    super.flags = 0,
    this.description = '',
    this.pattern = const [],
    super.appData,
    super.xdata,
    super.extra,
  });

  double get patternLength => pattern.fold(0.0, (s, d) => s + d.abs());

  @override
  TableType get type => TableType.ltype;

  @override
  LinetypeRecord withIds(Handle handle, Handle owner) => LinetypeRecord(
      handle: handle, owner: owner, name: name, flags: flags, description: description,
      pattern: pattern, appData: appData, xdata: xdata, extra: extra);
}

class BlockRecord extends TableRecord {
  final Handle layout;

  const BlockRecord({
    super.handle = Handle.none,
    super.owner = Handle.none,
    required super.name,
    super.flags = 0,
    this.layout = Handle.none,
    super.appData,
    super.xdata,
    super.extra,
  });

  bool get isModelSpace => key == '*MODEL_SPACE';
  bool get isPaperSpace => key.startsWith('*PAPER_SPACE');

  @override
  TableType get type => TableType.blockRecord;

  BlockRecord copyWith({Handle? handle, Handle? owner, Handle? layout}) => BlockRecord(
      handle: handle ?? this.handle, owner: owner ?? this.owner, name: name, flags: flags,
      layout: layout ?? this.layout, appData: appData, xdata: xdata, extra: extra);

  @override
  BlockRecord withIds(Handle handle, Handle owner) => copyWith(handle: handle, owner: owner);
}

/// A record whose content is kept as raw tags (VPORT, STYLE, VIEW, UCS,
/// APPID, DIMSTYLE).
class GenericRecord extends TableRecord {
  @override
  final TableType type;

  const GenericRecord({
    required this.type,
    super.handle = Handle.none,
    super.owner = Handle.none,
    required super.name,
    super.flags = 0,
    super.appData,
    super.xdata,
    super.extra,
  });

  @override
  GenericRecord withIds(Handle handle, Handle owner) => GenericRecord(
      type: type, handle: handle, owner: owner, name: name, flags: flags,
      appData: appData, xdata: xdata, extra: extra);
}

/// A symbol table: an ordered collection of records.
class SymbolTable {
  final TableType type;
  Handle handle;

  /// Uninterpreted tags on the TABLE header (e.g. DIMSTYLE 340 handles).
  List<RawTag> extra;
  final Map<String, TableRecord> _records = {};

  SymbolTable(this.type, this.handle, [this.extra = const []]);

  Iterable<TableRecord> get records => _records.values;
  int get length => _records.length;
  TableRecord? operator [](String name) => _records[name.toUpperCase()];
  bool contains(String name) => _records.containsKey(name.toUpperCase());

  /// Low-level mutation; use transactions for undoable edits.
  void put(TableRecord r) => _records[r.key] = r;
  TableRecord? removeKey(String key) => _records.remove(key.toUpperCase());
}

/// A block definition (BLOCK ... ENDBLK) whose entities live in the drawing,
/// owned by [recordHandle].
class BlockDef {
  final String name;
  final Handle recordHandle;
  final Handle beginHandle;
  final Handle endHandle;
  final Vec3 basePoint;

  /// Block type flags (DXF 70): 1 anonymous, 2 has attributes, 4 xref, ...
  final int flags;
  final String xrefPath;
  final String layer;
  final List<RawTag> beginExtra;
  final List<RawTag> endExtra;

  const BlockDef({
    required this.name,
    required this.recordHandle,
    required this.beginHandle,
    required this.endHandle,
    this.basePoint = Vec3.zero,
    this.flags = 0,
    this.xrefPath = '',
    this.layer = '0',
    this.beginExtra = const [],
    this.endExtra = const [],
  });

  String get key => name.toUpperCase();
  bool get isXref => flags & 4 != 0;
  bool get isLayout => key.startsWith('*MODEL_SPACE') || key.startsWith('*PAPER_SPACE');
  bool get isPaperSpace => key == '*PAPER_SPACE';
}
