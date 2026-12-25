import 'dart:convert';
import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

import 'drawing.dart';
import 'entities.dart';
import 'entity.dart';
import 'handle.dart';
import 'stretch.dart';
import 'tables.dart';
import 'text_entities.dart';
import 'xdata.dart';

List<double> _v(Vec2 p) => [p.x, p.y];
Vec2 _p(Object? o) {
  final l = o! as List;
  return Vec2((l[0] as num).toDouble(), (l[1] as num).toDouble());
}

/// Allowed values for a linear or rotation parameter.
class ValueSet {
  final double? increment;
  final double? min;
  final double? max;
  final List<double> list;
  const ValueSet({this.increment, this.min, this.max, this.list = const []});

  bool get isEmpty => increment == null && min == null && max == null && list.isEmpty;

  /// The allowed value nearest to [v].
  double snap(double v) {
    if (list.isNotEmpty) return list.reduce((a, b) => (a - v).abs() <= (b - v).abs() ? a : b);
    var x = v;
    if (increment != null && increment! > 0) {
      final origin = min ?? 0;
      x = origin + ((x - origin) / increment!).roundToDouble() * increment!;
    }
    if (min != null) x = math.max(x, min!);
    if (max != null) x = math.min(x, max!);
    return x;
  }

  Map<String, Object?> toJson() => {'inc': increment, 'min': min, 'max': max, if (list.isNotEmpty) 'list': list};
  static ValueSet fromJson(Object? j) {
    if (j is! Map) return const ValueSet();
    double? d(Object? o) => (o as num?)?.toDouble();
    return ValueSet(
      increment: d(j['inc']),
      min: d(j['min']),
      max: d(j['max']),
      list: [for (final x in (j['list'] as List?) ?? const []) (x as num).toDouble()],
    );
  }
}

/// A dynamic block parameter.
sealed class DynParam {
  final String name;
  const DynParam(this.name);

  Object get defaultValue;
  Map<String, Object?> toJson();

  static DynParam fromJson(Map<String, Object?> j) {
    final name = j['name']! as String;
    return switch (j['type']) {
      'linear' => LinearParam(name, _p(j['p1']), _p(j['p2']), values: ValueSet.fromJson(j['values'])),
      'rotation' => RotationParam(name, _p(j['base']), (j['radius']! as num).toDouble(), (j['angle']! as num).toDouble(),
          values: ValueSet.fromJson(j['values'])),
      'flip' => FlipParam(name, _p(j['p1']), _p(j['p2'])),
      'visibility' => VisibilityParam(name, _p(j['at']),
          states: [for (final s in j['states']! as List) s as String],
          hidden: {
            for (final e in ((j['hidden'] as Map?) ?? const {}).entries)
              e.key as String: {for (final h in e.value as List) h as String}
          }),
      'lookup' => LookupParam(name, _p(j['at']), rows: [
          for (final r in (j['rows'] as List?) ?? const [])
            LookupRow((r as Map)['label']! as String, Map<String, Object>.from(r['values']! as Map)),
        ]),
      _ => throw FormatException('Unknown dynamic parameter type ${j['type']}'),
    };
  }
}

/// A distance between [p1] and [p2]; changing it moves [p2].
class LinearParam extends DynParam {
  final Vec2 p1, p2;
  final ValueSet values;
  const LinearParam(super.name, this.p1, this.p2, {this.values = const ValueSet()});
  double get base => p1.distanceTo(p2);
  Vec2 get dir => (p2 - p1).normalized;
  @override
  double get defaultValue => base;
  @override
  Map<String, Object?> toJson() => {'type': 'linear', 'name': name, 'p1': _v(p1), 'p2': _v(p2), 'values': values.toJson()};
}

/// An angle about [base]; [angle] is the default (radians).
class RotationParam extends DynParam {
  final Vec2 base;
  final double radius;
  final double angle;
  final ValueSet values;
  const RotationParam(super.name, this.base, this.radius, this.angle, {this.values = const ValueSet()});
  @override
  double get defaultValue => angle;
  @override
  Map<String, Object?> toJson() =>
      {'type': 'rotation', 'name': name, 'base': _v(base), 'radius': radius, 'angle': angle, 'values': values.toJson()};
}

/// A mirror toggle across the line [p1]–[p2].
class FlipParam extends DynParam {
  final Vec2 p1, p2;
  const FlipParam(super.name, this.p1, this.p2);
  @override
  bool get defaultValue => false;
  @override
  Map<String, Object?> toJson() => {'type': 'flip', 'name': name, 'p1': _v(p1), 'p2': _v(p2)};
}

/// Named visibility states; [hidden] lists entity handles hidden per state.
class VisibilityParam extends DynParam {
  final Vec2 at;
  final List<String> states;
  final Map<String, Set<String>> hidden;
  const VisibilityParam(super.name, this.at, {this.states = const ['VisibilityState0'], this.hidden = const {}});
  @override
  String get defaultValue => states.first;

  VisibilityParam copyWith({List<String>? states, Map<String, Set<String>>? hidden}) =>
      VisibilityParam(name, at, states: states ?? this.states, hidden: hidden ?? this.hidden);

  @override
  Map<String, Object?> toJson() => {
        'type': 'visibility',
        'name': name,
        'at': _v(at),
        'states': states,
        'hidden': {for (final e in hidden.entries) e.key: e.value.toList()..sort()},
      };
}

class LookupRow {
  final String label;
  final Map<String, Object> values;
  const LookupRow(this.label, this.values);
}

/// Named presets that set several parameters at once.
class LookupParam extends DynParam {
  final Vec2 at;
  final List<LookupRow> rows;
  const LookupParam(super.name, this.at, {this.rows = const []});
  /// No row is applied by default ("custom").
  @override
  String get defaultValue => '';
  LookupParam withRows(List<LookupRow> rows) => LookupParam(name, at, rows: rows);
  @override
  Map<String, Object?> toJson() => {
        'type': 'lookup',
        'name': name,
        'at': _v(at),
        'rows': [for (final r in rows) {'label': r.label, 'values': r.values}],
      };
}

enum DynActionType { stretch, move, scale, array, rotate, flip }

/// An action applied to [selection] (block entity handles) when [param]
/// changes.
class DynAction {
  final DynActionType type;
  final String param;
  final Set<String> selection;

  /// Stretch frame (block coordinates).
  final BBox2? frame;

  /// Array column offset.
  final double offset;
  const DynAction(this.type, this.param, this.selection, {this.frame, this.offset = 0});

  Map<String, Object?> toJson() => {
        'type': type.name,
        'param': param,
        'sel': selection.toList()..sort(),
        if (frame != null) 'frame': [frame!.minX, frame!.minY, frame!.maxX, frame!.maxY],
        if (offset != 0) 'offset': offset,
      };

  static DynAction fromJson(Map<String, Object?> j) {
    final f = j['frame'] as List?;
    return DynAction(
      DynActionType.values.byName(j['type']! as String),
      j['param']! as String,
      {for (final h in j['sel']! as List) h as String},
      frame: f == null ? null : BBox2((f[0] as num).toDouble(), (f[1] as num).toDouble(), (f[2] as num).toDouble(), (f[3] as num).toDouble()),
      offset: ((j['offset'] as num?) ?? 0).toDouble(),
    );
  }
}

/// A grip on a dynamic block reference.
class DynGrip {
  final DynParam param;

  /// Position in block coordinates.
  final Vec2 position;
  const DynGrip(this.param, this.position);
}

/// Result of evaluating a dynamic block for a set of values.
class DynEvaluation {
  final List<Entity> entities;
  final List<DynGrip> grips;
  final Map<String, Object> values;
  const DynEvaluation(this.entities, this.grips, this.values);
}

/// The parameters and actions of a dynamic block definition.
class DynamicBlockDef {
  final List<DynParam> params;
  final List<DynAction> actions;

  /// Visibility state shown while editing in the block editor.
  final String? editingState;
  const DynamicBlockDef({this.params = const [], this.actions = const [], this.editingState});

  bool get isEmpty => params.isEmpty;

  DynParam? param(String name) {
    for (final p in params) {
      if (p.name.toUpperCase() == name.toUpperCase()) return p;
    }
    return null;
  }

  VisibilityParam? get visibility => params.whereType<VisibilityParam>().firstOrNull;
  LookupParam? get lookup => params.whereType<LookupParam>().firstOrNull;

  DynamicBlockDef copyWith({List<DynParam>? params, List<DynAction>? actions, String? Function()? editingState}) => DynamicBlockDef(
      params: params ?? this.params, actions: actions ?? this.actions, editingState: editingState != null ? editingState() : this.editingState);

  /// Replaces the parameter with [p]'s name (or appends it).
  DynamicBlockDef withParam(DynParam p) {
    final i = params.indexWhere((x) => x.name.toUpperCase() == p.name.toUpperCase());
    final list = List.of(params);
    if (i >= 0) {
      list[i] = p;
    } else {
      list.add(p);
    }
    return copyWith(params: list);
  }

  Map<String, Object> get defaults => {for (final p in params) p.name: p.defaultValue};

  /// Normalizes [values]: defaults, lookup rows, value sets.
  Map<String, Object> resolve(Map<String, Object> values) {
    final out = Map<String, Object>.from(defaults);
    for (final e in values.entries) {
      final p = param(e.key);
      if (p != null) out[p.name] = e.value;
    }
    final lk = lookup;
    if (lk != null) {
      final row = lk.rows.where((r) => r.label == out[lk.name]).firstOrNull;
      if (row != null) {
        for (final e in row.values.entries) {
          final p = param(e.key);
          if (p != null) out[p.name] = e.value;
        }
      }
    }
    for (final p in params) {
      final v = out[p.name];
      switch (p) {
        case LinearParam(:final values):
          final d = v is num ? v.toDouble() : p.base;
          out[p.name] = values.isEmpty ? d : values.snap(d);
        case RotationParam(:final values):
          final d = v is num ? v.toDouble() : p.angle;
          out[p.name] = values.isEmpty ? d : values.snap(d);
        case FlipParam():
          out[p.name] = v == true;
        case VisibilityParam(:final states):
          out[p.name] = v is String && states.contains(v) ? v : states.first;
        case LookupParam():
          out[p.name] = v is String ? v : p.defaultValue;
      }
    }
    return out;
  }

  /// Evaluates the block geometry (in block coordinates) for [values].
  DynEvaluation evaluate(List<Entity> blockEntities, Map<String, Object> values) {
    final vals = resolve(values);
    final ents = <String, Entity>{for (final e in blockEntities) e.handle.hex: e};
    final vis = visibility;
    if (vis != null) {
      for (final h in vis.hidden[vals[vis.name]] ?? const <String>{}) {
        ents.remove(h);
      }
    }
    final extra = <Entity>[];
    final gripPos = <String, Vec2>{};
    for (final p in params) {
      gripPos[p.name] = switch (p) {
        LinearParam() => p.p1 + p.dir * (vals[p.name]! as double),
        RotationParam() => p.base + Vec2.polar(p.radius, vals[p.name]! as double),
        FlipParam() => p.p1.midpoint(p.p2),
        VisibilityParam(:final at) || LookupParam(:final at) => at,
      };
    }
    for (final a in actions) {
      final p = param(a.param);
      if (p == null) continue;
      Matrix3? m;
      switch ((a.type, p)) {
        case (DynActionType.stretch, final LinearParam lp):
          final delta = lp.dir * ((vals[lp.name]! as double) - lp.base);
          final frame = a.frame;
          if (frame == null || delta.length < 1e-15) continue;
          for (final h in a.selection) {
            final e = ents[h];
            if (e == null) continue;
            final moved = frame.containsBox(e.bbox) ? e.transform(Matrix3.translation(delta)) : stretchEntity(e, frame.containsPoint, delta);
            if (moved != null) ents[h] = moved;
          }
          // Grips of other parameters inside the frame follow the stretch.
          for (final q in params) {
            if (q.name != lp.name && frame.containsPoint(gripPos[q.name]!)) gripPos[q.name] = gripPos[q.name]! + delta;
          }
          continue;
        case (DynActionType.move, final LinearParam lp):
          m = Matrix3.translation(lp.dir * ((vals[lp.name]! as double) - lp.base));
        case (DynActionType.scale, final LinearParam lp):
          final f = lp.base <= 0 ? 1.0 : (vals[lp.name]! as double) / lp.base;
          if (f <= 0) continue;
          m = Matrix3.scalingAbout(lp.p1, f);
        case (DynActionType.array, final LinearParam lp):
          if (a.offset <= 0) continue;
          final n = math.max(1, ((vals[lp.name]! as double) / a.offset + 1e-9).floor());
          for (var k = 1; k < n && k < 1000; k++) {
            final t = Matrix3.translation(lp.dir * (a.offset * k));
            for (final h in a.selection) {
              final e = ents[h]?.transform(t);
              if (e != null) extra.add(e.withCommon(e.common.copyWith(handle: Handle.none)));
            }
          }
          continue;
        case (DynActionType.rotate, final RotationParam rp):
          m = Matrix3.rotationAbout(rp.base, (vals[rp.name]! as double) - rp.angle);
        case (DynActionType.flip, final FlipParam fp):
          if (vals[fp.name] != true) continue;
          m = Matrix3.mirror(fp.p1, fp.p2);
        default:
          continue;
      }
      for (final h in a.selection) {
        final e = ents[h]?.transform(m);
        if (e != null) ents[h] = e;
      }
    }
    return DynEvaluation(
      [...ents.values, ...extra],
      [for (final p in params) DynGrip(p, gripPos[p.name]!)],
      vals,
    );
  }

  String encode() => jsonEncode({
        'version': 1,
        'params': [for (final p in params) p.toJson()],
        'actions': [for (final a in actions) a.toJson()],
        'editingState': ?editingState,
      });

  static DynamicBlockDef decode(String s) {
    final j = jsonDecode(s) as Map<String, Object?>;
    return DynamicBlockDef(
      params: [for (final p in (j['params'] as List?) ?? const []) DynParam.fromJson(p as Map<String, Object?>)],
      actions: [for (final a in (j['actions'] as List?) ?? const []) DynAction.fromJson(a as Map<String, Object?>)],
      editingState: j['editingState'] as String?,
    );
  }
}

String _defKey(Handle record) => 'dynblock:${record.hex}';

extension DrawingDynamicBlocks on Drawing {
  /// The dynamic definition of block [b], or `null`.
  DynamicBlockDef? dynamicDef(BlockDef b) {
    final s = appData[_defKey(b.recordHandle)];
    if (s == null) return null;
    try {
      final d = DynamicBlockDef.decode(s);
      return d.isEmpty ? null : d;
    } on FormatException {
      return null;
    }
  }

  /// The dynamic block that [ins] is an instance of, or `null`.
  BlockDef? dynamicBase(InsertEntity ins) {
    final x = roverXdata(ins.common);
    final base = x['dynbase'];
    if (base != null) {
      final h = Handle.tryParse(base);
      for (final b in blocks) {
        if (b.recordHandle == h) return dynamicDef(b) == null ? null : b;
      }
      return null;
    }
    final b = block(ins.blockName);
    return b != null && dynamicDef(b) != null ? b : null;
  }

  bool isDynamic(InsertEntity ins) => dynamicBase(ins) != null;

  /// Parameter values of a dynamic block reference (defaults applied).
  Map<String, Object> dynamicValues(InsertEntity ins) {
    final b = dynamicBase(ins);
    if (b == null) return const {};
    final def = dynamicDef(b)!;
    final raw = roverXdata(ins.common)['dynvals'];
    var stored = <String, Object>{};
    if (raw != null) {
      try {
        stored = Map<String, Object>.from(jsonDecode(raw) as Map);
      } on FormatException {
        stored = {};
      }
    }
    return def.resolve(stored);
  }

  /// Evaluates [ins] (block coordinates), or `null` if it is not dynamic.
  DynEvaluation? evaluateDynamic(InsertEntity ins, [Map<String, Object>? values]) {
    final b = dynamicBase(ins);
    if (b == null) return null;
    return dynamicDef(b)!.evaluate(blockEntities(b).toList(), values ?? dynamicValues(ins));
  }

  /// Insert-to-world matrix using the dynamic base block's base point.
  Matrix3 dynamicMatrix(InsertEntity ins) {
    final base = dynamicBase(ins)?.basePoint ?? block(ins.blockName)?.basePoint ?? Vec3.zero;
    return ins.matrix * Matrix3.translation(-base.xy);
  }
}

extension DynamicBlockEditing on Transaction {
  void setDynamicDef(BlockDef b, DynamicBlockDef def) => setAppData(_defKey(b.recordHandle), def.isEmpty && def.actions.isEmpty ? null : def.encode());

  /// Applies [values] to the dynamic reference [ins], generating an
  /// anonymous `*U` block when they differ from the defaults.
  InsertEntity updateDynamic(InsertEntity ins, Map<String, Object> values) {
    final d = drawing;
    final base = d.dynamicBase(ins);
    if (base == null) throw StateError('Not a dynamic block reference');
    final def = d.dynamicDef(base)!;
    final resolved = def.resolve(values);
    final isDefault = _sameValues(resolved, def.resolve(const {}));
    String name;
    DynEvaluation eval;
    if (isDefault) {
      name = base.name;
      eval = def.evaluate(d.blockEntities(base).toList(), resolved);
    } else {
      eval = def.evaluate(d.blockEntities(base).toList(), resolved);
      var n = 1;
      for (final b in d.blocks) {
        final m = RegExp(r'^\*U(\d+)$', caseSensitive: false).firstMatch(b.name);
        if (m != null) n = math.max(n, int.parse(m[1]!) + 1);
      }
      name = '*U$n';
      final rec = putRecord(BlockRecord(name: name, flags: 1));
      putBlock(BlockDef(
          name: name, recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next(),
          basePoint: base.basePoint, flags: 1));
      d.purgeableBlocks.add(name.toUpperCase());
      for (final e in eval.entities) {
        add(e.withCommon(e.common.copyWith(handle: Handle.none, owner: Handle.none)), owner: rec.handle);
      }
    }
    // Attributes follow their (possibly moved) definitions.
    final defsByTag = {for (final e in eval.entities) if (e is AttDefEntity) e.tag.toUpperCase(): e};
    final placed = ins.copyWith();
    final m = ins.matrix * Matrix3.translation(-base.basePoint.xy);
    final attrs = [
      for (final a in ins.attributes)
        if (defsByTag[a.tag.toUpperCase()] case final def?)
          a.withProps(def.props.transform(m).copyWith(value: a.props.value))
        else
          a,
    ];
    final x = Map<String, String>.from(roverXdata(ins.common))
      ..['dynbase'] = base.recordHandle.hex
      ..['dynvals'] = jsonEncode(resolved);
    final updated = InsertEntity(name, placed.insertion,
        scale: ins.scale, rotation: ins.rotation, attributes: attrs, seqend: ins.seqend, common: withRoverXdata(ins.common, x));
    replace(updated);
    return updated;
  }
}

bool _sameValues(Map<String, Object> a, Map<String, Object> b) {
  if (a.length != b.length) return false;
  for (final e in a.entries) {
    final o = b[e.key];
    if (o is num && e.value is num) {
      if ((o - (e.value as num)).abs() > 1e-9) return false;
    } else if (o != e.value) {
      return false;
    }
  }
  return true;
}
