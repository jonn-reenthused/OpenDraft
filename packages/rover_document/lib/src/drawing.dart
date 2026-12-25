import 'dart:math' as math;
import 'dart:async';

import 'package:rover_geometry/rover_geometry.dart';

import 'color.dart';
import 'dimensions.dart';
import 'entities.dart';
import 'entity.dart';
import 'handle.dart';
import 'materials.dart';
import 'raster.dart';
import 'references.dart';
import 'saved_views.dart';
import 'header.dart';
import 'standard_objects.dart';
import 'styles.dart';
import 'tables.dart';
import 'text_entities.dart';
import 'tags.dart';

/// A non-graphical object from the OBJECTS section, kept verbatim.
class RawObject {
  final String type;
  final List<RawTag> tags;
  RawObject(this.type, List<RawTag> tags) : tags = List.unmodifiable(tags);

  Handle get handle {
    for (final t in tags) {
      if (t.code == 5 || t.code == 105) return Handle.tryParse(t.value) ?? Handle.none;
    }
    return Handle.none;
  }
}

/// Summary of a committed change.
class DrawingChange {
  final Set<Handle> added;
  final Set<Handle> modified;
  final Set<Handle> erased;
  final bool tablesChanged;
  final bool headerChanged;

  /// Entities inside block definitions changed (references must refresh).
  final bool blockContentChanged;

  /// Keys of app data entries that changed.
  final Set<String> appDataChanged;
  final String? undoName;

  const DrawingChange({
    this.added = const {},
    this.modified = const {},
    this.erased = const {},
    this.tablesChanged = false,
    this.headerChanged = false,
    this.blockContentChanged = false,
    this.appDataChanged = const {},
    this.undoName,
  });

  bool get entitiesChanged => added.isNotEmpty || modified.isNotEmpty || erased.isNotEmpty;
}

sealed class _Op {
  const _Op();
}

final class _EntityOp extends _Op {
  final Handle handle;
  final Entity? before, after;
  final int index;
  const _EntityOp(this.handle, this.before, this.after, this.index);
}

final class _RecordOp extends _Op {
  final TableType table;
  final String key;
  final TableRecord? before, after;
  const _RecordOp(this.table, this.key, this.before, this.after);
}

final class _HeaderOp extends _Op {
  final String name;
  final List<RawTag>? before, after;
  const _HeaderOp(this.name, this.before, this.after);
}

final class _ObjectOp extends _Op {
  final Handle handle;
  final RawObject? before, after;
  final int index;
  const _ObjectOp(this.handle, this.before, this.after, this.index);
}

final class _AppDataOp extends _Op {
  final String key;
  final String? before, after;
  const _AppDataOp(this.key, this.before, this.after);
}

final class _BlockOp extends _Op {
  final String key;
  final BlockDef? before, after;
  const _BlockOp(this.key, this.before, this.after);
}

class _UndoRecord {
  final String name;
  final List<_Op> ops;
  _UndoRecord(this.name, this.ops);
}

/// The in-memory drawing database, shaped after the DXF/DWG object model.
class Drawing {
  final Header header = Header();
  final Map<TableType, SymbolTable> tables = {};
  final Map<String, BlockDef> _blocks = {};
  final Map<Handle, Entity> _entities = {};
  final Map<Handle, List<Handle>> _order = {};

  /// Raw CLASSES section entries.
  final List<List<RawTag>> classes = [];

  /// Raw OBJECTS section entries.
  final List<RawObject> objects = [];

  final HandleAllocator handles;

  /// Application data (OpenDraft features such as dynamic blocks and
  /// constraints), persisted by file writers in a `ROVERCAD` dictionary.
  final Map<String, String> appData = {};

  /// Object handles last used to store [appData] (keeps files stable).
  final Map<String, Handle> appDataHandles = {};

  /// Anonymous blocks created by OpenDraft that writers may drop when no
  /// entity references them.
  final Set<String> purgeableBlocks = {};

  /// Supplies the content of xref blocks (set by the host app).
  XrefResolver? xrefResolver;

  /// Supplies PDF underlay page sizes (set by the host app).
  UnderlaySizeResolver? underlaySize;

  /// Run inside every transaction just before it commits; changes they make
  /// join the same undo step.
  final List<void Function(Transaction tx)> transactionHooks = [];
  final Map<Handle, RTree<Handle>> _indexes = {};

  RTree<Handle> _indexFor(Handle owner) => _indexes.putIfAbsent(owner, RTree<Handle>.new);

  final List<_UndoRecord> _undo = [];
  final List<_UndoRecord> _redo = [];
  int maxUndo = 500;

  final _changes = StreamController<DrawingChange>.broadcast(sync: true);
  Transaction? _tx;

  Drawing.blank([int handseed = 1]) : handles = HandleAllocator(handseed);

  /// A new drawing with the standard tables, blocks, and objects that AutoCAD
  /// expects.
  factory Drawing.create({Units units = Units.millimeters}) {
    final d = Drawing.blank();
    createStandardContent(d, units);
    return d;
  }

  Stream<DrawingChange> get changes => _changes.stream;

  // ---------------------------------------------------------------- queries

  SymbolTable table(TableType t) => tables.putIfAbsent(t, () => SymbolTable(t, handles.next()));

  Iterable<LayerRecord> get layers => table(TableType.layer).records.whereType<LayerRecord>();
  LayerRecord? layer(String name) => table(TableType.layer)[name] as LayerRecord?;
  Iterable<LinetypeRecord> get linetypes => table(TableType.ltype).records.whereType<LinetypeRecord>();
  LinetypeRecord? linetype(String name) => table(TableType.ltype)[name] as LinetypeRecord?;

  Iterable<BlockDef> get blocks => _blocks.values;
  BlockDef? block(String name) => _blocks[name.toUpperCase()];

  BlockRecord get modelSpaceRecord =>
      table(TableType.blockRecord)['*Model_Space'] as BlockRecord;
  Handle get modelSpace => modelSpaceRecord.handle;

  Entity? operator [](Handle h) => _entities[h];
  int get entityCount => _entities.length;
  Iterable<Entity> get allEntities => _entities.values;

  /// Entities owned by a block record, in drawing order.
  Iterable<Entity> entitiesOf(Handle owner) =>
      (_order[owner] ?? const <Handle>[]).map((h) => _entities[h]!);

  Iterable<Entity> get modelSpaceEntities => entitiesOf(modelSpace);
  Iterable<Entity> blockEntities(BlockDef b) => entitiesOf(b.recordHandle);

  /// Re-indexes and notifies listeners after external content (xrefs,
  /// images, underlays) was loaded or reloaded.
  void notifyExternalChange() {
    reindex();
    if (_changes.hasListener) _changes.add(const DrawingChange(blockContentChanged: true, undoName: 'REFERENCES'));
  }

  /// Block records of model space and the paper space layouts.
  Set<Handle> get layoutSpaces => {
        for (final r in table(TableType.blockRecord).records)
          if (r.key == '*MODEL_SPACE' || r.key.startsWith('*PAPER_SPACE')) r.handle
      };

  /// Model-space entities whose bounding boxes intersect [box].
  /// Entities in [space] (default model space) whose boxes intersect [box].
  List<Entity> query(BBox2 box, {Handle? space}) =>
      [for (final h in (_indexes[space ?? modelSpace]?.search(box) ?? const <Handle>[])) _entities[h]!];

  BBox2 get extents => extentsOf(modelSpace);

  BBox2 extentsOf(Handle space) => _indexes[space]?.bounds ?? BBox2.empty;

  bool isLayerVisible(String name) {
    final l = layer(name);
    return l == null || (l.on && !l.frozen);
  }

  bool isLayerLocked(String name) => layer(name)?.locked ?? false;

  bool isVisible(Entity e) => !e.common.invisible && isLayerVisible(e.layer);

  /// Effective color, resolving ByLayer (and ByBlock against [parent]).
  AcColor effectiveColor(Entity e, {Entity? parent, String? parentLayer}) {
    var c = e.color;
    if (c.isByBlock && parent != null) c = parent.color;
    if (c.isByLayer) {
      final lname = (e.layer == '0' && parentLayer != null) ? parentLayer : e.layer;
      return layer(lname)?.color ?? AcColor.white;
    }
    return c;
  }

  Map<Handle, MaterialDef>? _materialsCache;

  /// Parsed MATERIAL objects, keyed by handle.
  Map<Handle, MaterialDef> get materialsByHandle => _materialsCache ??= {
        for (final o in objects)
          if (o.type == 'MATERIAL') o.handle: MaterialDef.fromTags(o.tags).copyWith(handle: o.handle),
      };

  /// Parsed MATERIAL objects.
  Iterable<MaterialDef> get materials => materialsByHandle.values;

  /// The material with [handle], or `null`.
  MaterialDef? material(Handle handle) => materialsByHandle[handle];

  /// The named material, or `null`.
  MaterialDef? materialByName(String name) {
    final k = name.toUpperCase();
    for (final m in materialsByHandle.values) {
      if (m.name.toUpperCase() == k) return m;
    }
    return null;
  }

  /// The material governing [e], or `null` when it should render with the
  /// entity color. `ByLayer`, `Global`, and unresolved references yield
  /// `null`; `ByBlock` resolves against [parent].
  MaterialDef? materialOf(Entity e, {Entity? parent}) {
    final m = material(e.common.material);
    if (m == null) return null;
    switch (m.name.toUpperCase()) {
      case 'BYLAYER' || 'GLOBAL':
        return null;
      case 'BYBLOCK':
        return parent == null ? m : materialOf(parent);
    }
    return m;
  }

  /// Creates or replaces [m] as a MATERIAL object under the `ACAD_MATERIAL`
  /// dictionary (created on demand). Undoable via the surrounding
  /// transaction; returns the stored def with its handle assigned.
  MaterialDef putMaterial(Transaction tx, MaterialDef m) {
    RawObject dictFor(String type, Handle owner, List<RawTag> body) => RawObject(type, [
          ...[RawTag(5, handles.next().hex), const RawTag(102, '{ACAD_REACTORS'), RawTag(330, owner.hex), const RawTag(102, '}'), RawTag(330, owner.hex)],
          ...body,
        ]);
    void setDictEntry(RawObject dict, String key, Handle h) {
      final t = [...dict.tags];
      for (var i = 0; i + 1 < t.length; i++) {
        if (t[i].code == 3 && t[i].value.toUpperCase() == key.toUpperCase() && t[i + 1].code == 350) {
          t[i + 1] = RawTag(350, h.hex);
          tx.putObject(RawObject(dict.type, t));
          return;
        }
      }
      t.addAll([RawTag(3, key), RawTag(350, h.hex)]);
      tx.putObject(RawObject(dict.type, t));
    }

    if (!objects.any((o) => o.type == 'DICTIONARY')) ensureStandardContent(this);
    final root = objects.firstWhere((o) => o.type == 'DICTIONARY');
    // The ACAD_MATERIAL dictionary itself.
    var matDictH = Handle.none;
    for (var i = 0; i + 1 < root.tags.length; i++) {
      if (root.tags[i].code == 3 && root.tags[i].value.toUpperCase() == 'ACAD_MATERIAL' && root.tags[i + 1].code == 350) {
        matDictH = Handle.tryParse(root.tags[i + 1].value) ?? Handle.none;
      }
    }
    if (matDictH.isNone) {
      final dict = dictFor('DICTIONARY', root.handle, _tObj([100, 'AcDbDictionary', 281, 1]));
      matDictH = dict.handle;
      tx.putObject(dict);
      setDictEntry(root, 'ACAD_MATERIAL', matDictH);
    }
    var matDict = objects.firstWhere((o) => o.type == 'DICTIONARY' && o.handle == matDictH);

    var def = m.handle.isNone ? m.copyWith(handle: handles.next()) : m;
    // Reuse the existing object's handle when replacing by name.
    final existing = materialByName(def.name);
    if (existing != null && def.name.isNotEmpty) def = def.copyWith(handle: existing.handle);
    tx.putObject(RawObject('MATERIAL', [
      RawTag(5, def.handle.hex),
      const RawTag(102, '{ACAD_REACTORS'),
      RawTag(330, matDictH.hex),
      const RawTag(102, '}'),
      RawTag(330, matDictH.hex),
      const RawTag(100, 'AcDbMaterial'),
      ...def.toTags(),
    ]));
    matDict = objects.firstWhere((o) => o.handle == matDictH);
    setDictEntry(matDict, def.name, def.handle);
    _materialsCache = null;
    return def;
  }

  static List<RawTag> _tObj(List<Object> pairs) => [
        for (var i = 0; i < pairs.length; i += 2) RawTag(pairs[i] as int, '${pairs[i + 1]}'),
      ];

  // ---------------------------------------------------------- saved views

  /// The model-space camera stored in the `*Active` VPORT record, or
  /// `null` when the record has no view data (a flat plan view).
  Camera3? get savedCamera {
    final r = table(TableType.vport)['*Active'];
    return r == null ? null : SavedView.fromVport(r)?.toCamera();
  }

  /// Stores [c] in the `*Active` VPORT record (`null` = plan view). A
  /// low-level mutation like the rest of the view state: not undoable and
  /// does not dirty the undo stack.
  set savedCamera(Camera3? c) {
    final t = table(TableType.vport);
    var r = t['*Active'];
    if (r == null) {
      r = GenericRecord(
          type: TableType.vport, handle: handles.next(), owner: t.handle, name: '*Active');
      loadRecord(r);
    }
    final sv = c == null ? const SavedView() : SavedView.fromCamera(c);
    t.put(_replace(r, sv.mergeInto(r.extra, vport: true)));
  }

  static GenericRecord _replace(TableRecord r, List<RawTag> extra) => GenericRecord(
      type: r.type, handle: r.handle, owner: r.owner, name: r.name,
      flags: r.flags, appData: r.appData, xdata: r.xdata, extra: extra);

  /// The named views in the VIEW table: (name, camera), in table order.
  Iterable<(String, Camera3)> get savedViews => [
        for (final r in table(TableType.view).records)
          if (SavedView.fromView(r) case final v?) (r.name, v.toCamera()),
      ];

  /// The camera stored under [name] in the VIEW table, or `null`.
  Camera3? savedView(String name) {
    final r = table(TableType.view)[name];
    return r == null ? null : SavedView.fromView(r)?.toCamera();
  }

  /// Stores [c] as a VIEW record named [name] (undoable via [tx]).
  void putSavedView(Transaction tx, String name, Camera3 c) {
    final sv = SavedView.fromCamera(c);
    final r = table(TableType.view)[name];
    if (r != null) {
      tx.putRecord(_replace(r, sv.mergeInto(r.extra, vport: false)));
    } else {
      tx.putRecord(GenericRecord(
          type: TableType.view,
          handle: handles.next(),
          owner: table(TableType.view).handle,
          name: name,
          extra: sv.tags(vport: false)));
    }
  }

  String effectiveLinetype(Entity e) {
    final lt = e.common.linetype;
    if (lt.toUpperCase() == 'BYLAYER') return layer(e.layer)?.linetype ?? 'Continuous';
    return lt;
  }

  int effectiveLineweight(Entity e) {
    final lw = e.common.lineweight;
    if (lw == Lineweight.byLayer) return layer(e.layer)?.lineweight ?? Lineweight.byDefault;
    return lw;
  }

  /// Block-space to world matrix of an INSERT (including the base point).
  Matrix3 insertMatrix(InsertEntity ins) {
    final base = block(ins.blockName)?.basePoint ?? Vec3.zero;
    return ins.matrix * Matrix3.translation(-base.xy);
  }

  /// Transformed copies of the entities referenced by [ins].
  List<Entity> explodeInsert(InsertEntity ins) {
    final b = block(ins.blockName);
    if (b == null) return const [];
    if (b.isXref) {
      final c = xrefResolver?.call(b);
      if (c == null) return const [];
      final m = ins.matrix * Matrix3.translation(-c.basePoint.xy);
      return [for (final e in c.entities) ?e.transform(m)];
    }
    final m = insertMatrix(ins);
    final out = <Entity>[];
    for (final e in blockEntities(b)) {
      final t = e.transform(m);
      if (t != null) out.add(t);
    }
    return out;
  }

  /// Variable attribute definitions of block [name], in definition order.
  List<AttDefEntity> attributeDefinitions(String name) {
    final b = block(name);
    if (b == null) return const [];
    return [for (final e in blockEntities(b)) if (e is AttDefEntity && !e.isConstant) e];
  }

  /// Attribute values for [ins] from its block's definitions; [values] maps
  /// tags to values (missing tags use the definition default).
  List<AttribEntity> buildAttributes(InsertEntity ins, Map<String, String> values) {
    final m = insertMatrix(ins);
    return [
      for (final def in attributeDefinitions(ins.blockName))
        AttribEntity(
          def.props.transform(m).copyWith(value: values[def.tag.toUpperCase()] ?? values[def.tag] ?? def.defaultValue),
          tag: def.tag,
          flags: def.flags & (AttFlags.invisible | AttFlags.verify | AttFlags.preset),
          common: EntityCommon(layer: def.layer == '0' ? ins.layer : def.layer, color: def.color),
        ),
    ];
  }

  /// What a block reference displays: block content (without variable
  /// attribute definitions; constant ones show their value) plus its
  /// visible attributes.
  List<Entity> renderParts(InsertEntity ins) => [
        for (final s in explodeInsert(ins))
          if (s is AttDefEntity)
            if (s.isConstant && !s.isInvisible)
              TextEntity(s.props, s.common)
            else
              ...const <Entity>[]
          else
            s,
        for (final a in ins.attributes)
          if (!a.isInvisible) a,
      ];

  /// WCS curves of [e], expanding block references.
  List<Curve2> curvesOf(Entity e, [int depth = 0]) {
    if (e is DimensionEntity) return [for (final s in dimensionParts(e)) if (s is! PointEntity) ...curvesOf(s, depth + 1)];
    if (e is! InsertEntity) return e.curves;
    if (depth > 16) return const [];
    final all = [for (final s in explodeInsert(e)) ...curvesOf(s, depth + 1)];
    final clip = worldClip(e);
    if (clip == null) return all;
    final box = BBox2.fromPoints(clip);
    return [for (final c in all) if (c.bbox.intersects(box)) c];
  }

  /// Selection outline of [e], expanding block references.
  List<Curve2> outlineOf(Entity e, [int depth = 0]) {
    if (e is DimensionEntity) return [for (final s in dimensionParts(e)) if (s is! PointEntity) ...outlineOf(s, depth + 1)];
    if (e is PdfUnderlayEntity) {
      final size = underlaySize?.call(e.definition);
      return size == null ? const [] : [Polyline2.fromPoints(e.worldClip() ?? e.cornersFor(size), closed: true)];
    }
    if (e is! InsertEntity) return e.outline;
    if (depth > 16) return const [];
    return [for (final s in renderParts(e)) ...outlineOf(s, depth + 1)];
  }

  BBox2 bboxOf(Entity e, [int depth = 0]) {
    if (e is PdfUnderlayEntity) {
      final size = underlaySize?.call(e.definition);
      return size == null ? e.bbox : BBox2.fromPoints(e.cornersFor(size));
    }
    if (e is DimensionEntity) {
      final box = dimensionParts(e).where((s) => s is! PointEntity).fold(BBox2.empty, (b, s) => b.union(bboxOf(s, depth + 1)));
      return box.isEmpty ? e.bbox : box;
    }
    if (e is! InsertEntity) return e.bbox;
    if (depth > 16) return e.bbox;
    final clip = worldClip(e);
    if (clip != null) return BBox2.fromPoints(clip);
    final box = renderParts(e).fold(BBox2.empty, (b, s) => b.union(bboxOf(s, depth + 1)));
    return box.isEmpty ? e.bbox : box;
  }

  // ------------------------------------------------------- bulk loading API

  /// Adds an entity without undo (used by file readers).
  void loadEntity(Entity e) {
    handles.reserve(e.handle);
    if (e is InsertEntity) {
      handles.reserve(e.seqend);
      for (final a in e.attributes) {
        handles.reserve(a.handle);
      }
    }
    _put(e, -1);
  }

  /// Removes an entity without undo (used by file readers).
  void removeLoaded(Handle h) => _remove(h);

  void loadBlock(BlockDef b) {
    handles.reserve(b.beginHandle);
    handles.reserve(b.endHandle);
    _blocks[b.key] = b;
  }

  void loadRecord(TableRecord r) {
    handles.reserve(r.handle);
    table(r.type).put(r);
  }

  /// Rebuilds the spatial index (e.g. after block definitions change).
  void reindex() {
    _indexes.clear();
    for (final e in _entities.values) {
      final b = bboxOf(e);
      if (!b.isEmpty) _indexFor(e.owner).insert(e.handle, b);
    }
  }

  // ----------------------------------------------------------- transactions

  bool get inTransaction => _tx != null;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  String? get undoName => _undo.lastOrNull?.name;
  String? get redoName => _redo.lastOrNull?.name;

  /// Runs [body] as one undoable step. Nested calls join the outer
  /// transaction. If [body] throws, all its changes are rolled back.
  T transaction<T>(T Function(Transaction tx) body, {String name = 'Edit'}) {
    if (_tx != null) return body(_tx!);
    final tx = Transaction._(this, name);
    _tx = tx;
    try {
      final r = body(tx);
      for (final hook in List.of(transactionHooks)) {
        hook(tx);
      }
      _tx = null;
      _commit(tx);
      return r;
    } catch (_) {
      _tx = null;
      _revert(tx._ops);
      rethrow;
    }
  }

  _UndoRecord? _group;
  String? _groupName;
  int _groupDepth = 0;

  /// Starts an undo group: transactions until [endUndoGroup] undo as one step.
  void beginUndoGroup(String name) {
    if (_groupDepth++ == 0) {
      _groupName = name;
      _group = null;
    }
  }

  void endUndoGroup() {
    if (_groupDepth == 0) return;
    if (--_groupDepth == 0) {
      _group = null;
      _groupName = null;
    }
  }

  bool get inUndoGroup => _groupDepth > 0;

  void _commit(Transaction tx) {
    if (tx._ops.isEmpty) return;
    if (_groupDepth > 0) {
      if (_group != null && identical(_undo.lastOrNull, _group)) {
        _group!.ops.addAll(tx._ops);
        _redo.clear();
        _emit(tx._ops, tx.name);
        return;
      }
      _group = _UndoRecord(_groupName ?? tx.name, List.of(tx._ops));
      _undo.add(_group!);
      if (_undo.length > maxUndo) _undo.removeAt(0);
      _redo.clear();
      _emit(tx._ops, tx.name);
      return;
    }
    _undo.add(_UndoRecord(tx.name, tx._ops));
    if (_undo.length > maxUndo) _undo.removeAt(0);
    _redo.clear();
    _emit(tx._ops, tx.name);
  }

  bool undo() {
    _group = null;
    final r = _undo.isEmpty ? null : _undo.removeLast();
    if (r == null) return false;
    _revert(r.ops);
    _redo.add(r);
    _emit(r.ops, r.name, forward: false);
    return true;
  }

  bool redo() {
    final r = _redo.isEmpty ? null : _redo.removeLast();
    if (r == null) return false;
    for (final op in r.ops) {
      _apply(op, forward: true);
    }
    _undo.add(r);
    _emit(r.ops, r.name);
    return true;
  }

  void clearUndo() {
    _undo.clear();
    _redo.clear();
  }

  void _revert(List<_Op> ops) {
    for (final op in ops.reversed) {
      _apply(op, forward: false);
    }
  }

  void _apply(_Op op, {required bool forward}) {
    switch (op) {
      case _EntityOp(:final handle, :final before, :final after, :final index):
        final target = forward ? after : before;
        if (target == null) {
          _remove(handle);
        } else {
          _put(target, index);
        }
      case _RecordOp(:final table, :final key, :final before, :final after):
        final target = forward ? after : before;
        if (target == null) {
          this.table(table).removeKey(key);
        } else {
          this.table(table).put(target);
        }
      case _HeaderOp(:final name, :final before, :final after):
        final target = forward ? after : before;
        if (target == null) {
          header.remove(name);
        } else {
          header[name] = target;
        }
      case _BlockOp(:final key, :final before, :final after):
        final target = forward ? after : before;
        if (target == null) {
          _blocks.remove(key);
        } else {
          _blocks[key] = target;
        }
      case _AppDataOp(:final key, :final before, :final after):
        final target = forward ? after : before;
        if (target == null) {
          appData.remove(key);
        } else {
          appData[key] = target;
        }
      case _ObjectOp(:final handle, :final before, :final after, :final index):
        _materialsCache = null;
        final target = forward ? after : before;
        final i = objects.indexWhere((o) => o.handle == handle);
        if (target == null) {
          if (i >= 0) objects.removeAt(i);
        } else if (i >= 0) {
          objects[i] = target;
        } else {
          objects.insert(index.clamp(0, objects.length), target);
        }
    }
  }

  void _emit(List<_Op> ops, String name, {bool forward = true}) {
    final added = <Handle>{}, modified = <Handle>{}, erased = <Handle>{};
    var tables = false, hdr = false, blocks = false, blockContent = false;
    final appKeys = <String>{};
    final initial = <Handle, bool>{};
    final spaces = layoutSpaces;
    for (final op in forward ? ops : ops.reversed) {
      switch (op) {
        case _AppDataOp(:final key):
          appKeys.add(key);
        case _EntityOp(:final handle, :final before, :final after):
          initial.putIfAbsent(handle, () => (forward ? before : after) != null);
          final owner = (after ?? before)!.owner;
          if (!spaces.contains(owner)) blockContent = true;
        case _RecordOp():
          tables = true;
        case _HeaderOp():
          hdr = true;
        case _BlockOp():
          blocks = true;
        case _ObjectOp():
          tables = true;
      }
    }
    initial.forEach((h, existed) {
      final exists = _entities.containsKey(h);
      if (existed && exists) {
        modified.add(h);
      } else if (exists) {
        added.add(h);
      } else if (existed) {
        erased.add(h);
      }
    });
    if (blocks || blockContent) reindex();
    if (_changes.hasListener) {
      _changes.add(DrawingChange(
          added: added, modified: modified, erased: erased,
          tablesChanged: tables || blocks, headerChanged: hdr,
          blockContentChanged: blockContent || blocks, appDataChanged: appKeys, undoName: name));
    }
  }

  int _put(Entity e, int index) {
    final old = _entities[e.handle];
    _entities[e.handle] = e;
    final order = _order.putIfAbsent(e.owner, () => []);
    var at = -1;
    if (old == null || old.owner != e.owner) {
      if (old != null) _order[old.owner]?.remove(old.handle);
      at = index >= 0 && index <= order.length ? index : order.length;
      order.insert(at, e.handle);
    } else {
      at = order.indexOf(e.handle);
    }
    if (old != null && old.owner != e.owner) _indexes[old.owner]?.remove(e.handle);
    final b = bboxOf(e);
    if (b.isEmpty) {
      _indexes[e.owner]?.remove(e.handle);
    } else {
      _indexFor(e.owner).insert(e.handle, b);
    }
    return at;
  }

  int _remove(Handle h) {
    final e = _entities.remove(h);
    if (e == null) return -1;
    final order = _order[e.owner];
    final i = order?.indexOf(h) ?? -1;
    if (i >= 0) order!.removeAt(i);
    _indexes[e.owner]?.remove(h);
    return i;
  }

  void dispose() => _changes.close();
}

/// Mutation API available inside [Drawing.transaction].
class Transaction {
  final Drawing drawing;
  final String name;
  final List<_Op> _ops = [];
  Transaction._(this.drawing, this.name);

  /// Adds [e] to model space (or its owner), assigning a handle if needed.
  /// Returns the stored entity.
  T add<T extends Entity>(T e, {Handle? owner}) {
    var c = e.common;
    final fresh = c.handle.isNone;
    if (fresh) c = c.copyWith(handle: drawing.handles.next());
    if (owner != null || c.owner.isNone) c = c.copyWith(owner: owner ?? drawing.modelSpace);
    var stored = e.withCommon(c) as T;
    if (stored is InsertEntity) stored = stored.ownAttributes(drawing.handles.next, fresh: fresh) as T;
    if (stored is DimensionEntity) stored = _regenDimension(stored, newBlock: true) as T;
    if (drawing._entities.containsKey(stored.handle)) {
      throw StateError('Handle ${stored.handle.hex} already exists');
    }
    final at = drawing._put(stored, -1);
    _ops.add(_EntityOp(stored.handle, null, stored, at));
    return stored;
  }

  /// Replaces an existing entity (matched by handle).
  void replace(Entity e) {
    if (e is InsertEntity) e = e.ownAttributes(drawing.handles.next);
    if (e is DimensionEntity && dxfSource[e] == null) e = _regenDimension(e, newBlock: false);
    final before = drawing._entities[e.handle];
    if (before == null) throw StateError('No entity with handle ${e.handle.hex}');
    final at = drawing._put(e, -1);
    _ops.add(_EntityOp(e.handle, before, e, at));
  }

  void erase(Handle h) {
    final before = drawing._entities[h];
    if (before == null) return;
    final at = drawing._remove(h);
    _ops.add(_EntityOp(h, before, null, at));
  }

  /// Creates or updates a table record, assigning a handle if needed.
  T putRecord<T extends TableRecord>(T r) {
    final table = drawing.table(r.type);
    final before = table[r.name];
    var stored = r;
    if (r.handle.isNone) {
      stored = r.withIds(before?.handle ?? drawing.handles.next(),
          before?.owner ?? table.handle) as T;
    }
    if (before != null && before.key != stored.key) table.removeKey(before.key);
    table.put(stored);
    _ops.add(_RecordOp(r.type, stored.key, before, stored));
    return stored;
  }

  void removeRecord(TableType type, String name) {
    final before = drawing.table(type)[name];
    if (before == null) return;
    drawing.table(type).removeKey(name);
    _ops.add(_RecordOp(type, before.key, before, null));
  }

  /// Renames a layer and moves its entities.
  void renameLayer(String from, String to) {
    final l = drawing.layer(from);
    if (l == null) return;
    removeRecord(TableType.layer, from);
    putRecord(l.copyWith(name: to));
    for (final e in drawing.allEntities.where((e) => e.layer.toUpperCase() == from.toUpperCase()).toList()) {
      replace(e.withCommon(e.common.copyWith(layer: to)));
    }
  }

  /// Rebuilds the anonymous block holding [dim]'s graphics.
  DimensionEntity _regenDimension(DimensionEntity dim, {required bool newBlock}) {
    final d = drawing;
    if (d.layer('Defpoints') == null) putRecord(const LayerRecord(name: 'Defpoints', plot: false));
    var name = dim.blockName;
    final existing = name.isEmpty ? null : d.block(name);
    if (newBlock || existing == null || !name.startsWith('*D')) {
      var n = 1;
      for (final b in d.blocks) {
        final m = RegExp(r'^\*D(\d+)$', caseSensitive: false).firstMatch(b.name);
        if (m != null) n = math.max(n, int.parse(m[1]!) + 1);
      }
      name = '*D$n';
    }
    final block = d.block(name);
    final rec = (d.table(TableType.blockRecord)[name] as BlockRecord?) ?? putRecord(BlockRecord(name: name, flags: 1));
    d.purgeableBlocks.add(name.toUpperCase());
    if (block == null) {
      putBlock(BlockDef(name: name, recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next(), flags: 1));
    } else {
      for (final e in d.blockEntities(block).toList()) {
        erase(e.handle);
      }
    }
    final updated = dim.copyWith(blockName: name, measurement: dim.measure());
    for (final e in buildDimensionGeometry(updated, d.dimStyle(dim.style))) {
      add(e, owner: rec.handle);
    }
    return updated;
  }

  void setHeader(String name, List<RawTag> tags) {
    final before = drawing.header[name];
    drawing.header[name] = tags;
    _ops.add(_HeaderOp(name, before, tags));
  }

  void putBlock(BlockDef b) {
    final before = drawing._blocks[b.key];
    drawing._blocks[b.key] = b;
    _ops.add(_BlockOp(b.key, before, b));
  }

  /// Sets (or with `null`, removes) an application data entry.
  void setAppData(String key, String? value) {
    final before = drawing.appData[key];
    if (before == value) return;
    if (value == null) {
      drawing.appData.remove(key);
    } else {
      drawing.appData[key] = value;
    }
    _ops.add(_AppDataOp(key, before, value));
  }

  /// The entity as it was when this transaction first touched it (`null` if
  /// it was added in this transaction, or not touched).
  Entity? originalOf(Handle h) {
    for (final op in _ops) {
      if (op is _EntityOp && op.handle == h) return op.before;
    }
    return drawing[h];
  }

  /// Handles of entities added, modified, or erased so far in this
  /// transaction.
  Set<Handle> get touched => {for (final op in _ops) if (op is _EntityOp) op.handle};

  void removeBlock(String name) {
    final key = name.toUpperCase();
    final before = drawing._blocks.remove(key);
    if (before != null) _ops.add(_BlockOp(key, before, null));
  }

  /// Adds or replaces a raw object (matched by handle).
  void putObject(RawObject o) {
    final objs = drawing.objects;
    final i = objs.indexWhere((x) => x.handle == o.handle);
    final before = i >= 0 ? objs[i] : null;
    if (i >= 0) {
      objs[i] = o;
    } else {
      objs.add(o);
    }
    drawing.handles.reserve(o.handle);
    drawing._materialsCache = null;
    _ops.add(_ObjectOp(o.handle, before, o, i >= 0 ? i : objs.length - 1));
  }

  void removeObject(Handle h) {
    final objs = drawing.objects;
    final i = objs.indexWhere((x) => x.handle == h);
    if (i < 0) return;
    final before = objs.removeAt(i);
    drawing._materialsCache = null;
    _ops.add(_ObjectOp(h, before, null, i));
  }
}
