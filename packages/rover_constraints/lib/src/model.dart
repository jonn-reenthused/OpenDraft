import 'dart:convert';

import 'package:rover_document/rover_document.dart';

/// A reference to part of an entity: `start`, `end`, `mid`, `center`,
/// `point`, `vertex:i`, `seg:i` (polyline segment), or `curve` (the whole
/// line/circle/arc).
class Ref {
  final Handle handle;
  final String part;
  const Ref(this.handle, this.part);

  bool get isPoint => part != 'curve' && !part.startsWith('seg:');

  Map<String, Object> toJson() => {'h': handle.hex, 'p': part};
  static Ref fromJson(Map<String, Object?> j) => Ref(Handle.parse(j['h']! as String), j['p']! as String);

  @override
  bool operator ==(Object other) => other is Ref && other.handle == handle && other.part == part;
  @override
  int get hashCode => Object.hash(handle, part);
  @override
  String toString() => '${handle.hex}:$part';
}

enum ConstraintType {
  coincident('Coincident'),
  pointOnCurve('Coincident'),
  horizontal('Horizontal'),
  vertical('Vertical'),
  parallel('Parallel'),
  perpendicular('Perpendicular'),
  collinear('Collinear'),
  tangent('Tangent'),
  concentric('Concentric'),
  equal('Equal'),
  fix('Fix'),
  symmetric('Symmetric'),
  dimHorizontal('Horizontal distance'),
  dimVertical('Vertical distance'),
  dimAligned('Aligned distance'),
  dimRadius('Radius'),
  dimDiameter('Diameter'),
  dimAngular('Angle');

  final String label;
  const ConstraintType(this.label);
  bool get isDimensional => index >= dimHorizontal.index;
}

/// One constraint. Dimensional constraints have a [name] and an
/// expression [expr] (angles in degrees).
class Constraint {
  final int id;
  final ConstraintType type;
  final List<Ref> refs;
  final String? name;
  final String? expr;

  /// Type-specific data: `sense` (direction of a distance or angle),
  /// `internal` (tangent circles), fixed target values, label offset.
  final Map<String, Object> data;

  const Constraint(this.id, this.type, this.refs, {this.name, this.expr, this.data = const {}});

  Constraint copyWith({String? expr, Map<String, Object>? data}) =>
      Constraint(id, type, refs, name: name, expr: expr ?? this.expr, data: data ?? this.data);

  Map<String, Object?> toJson() => {
        'id': id,
        't': type.name,
        'r': [for (final r in refs) r.toJson()],
        'name': ?name,
        'expr': ?expr,
        if (data.isNotEmpty) 'd': data,
      };

  static Constraint fromJson(Map<String, Object?> j) => Constraint(
        j['id']! as int,
        ConstraintType.values.byName(j['t']! as String),
        [for (final r in j['r']! as List) Ref.fromJson(r as Map<String, Object?>)],
        name: j['name'] as String?,
        expr: j['expr'] as String?,
        data: Map<String, Object>.from((j['d'] as Map?) ?? const {}),
      );
}

const constraintsKey = 'constraints';

/// All constraints and user parameters of a drawing.
class ConstraintSet {
  final List<Constraint> constraints;

  /// User parameters (name → expression).
  final Map<String, String> userParams;
  const ConstraintSet({this.constraints = const [], this.userParams = const {}});

  bool get isEmpty => constraints.isEmpty && userParams.isEmpty;

  int get nextId => constraints.fold(0, (m, c) => c.id > m ? c.id : m) + 1;

  /// A free name like `d3` with [prefix].
  String nextName(String prefix) {
    final used = {...userParams.keys.map((k) => k.toLowerCase()), for (final c in constraints) ?c.name?.toLowerCase()};
    var n = 1;
    while (used.contains('$prefix$n')) {
      n++;
    }
    return '$prefix$n';
  }

  Set<Handle> get handles => {for (final c in constraints) for (final r in c.refs) r.handle};

  /// Parameters: user parameters plus dimensional constraint expressions.
  ParameterSet get parameters => ParameterSet({
        ...userParams,
        for (final c in constraints)
          if (c.name != null && c.expr != null) c.name!: c.expr!,
      });

  ConstraintSet copyWith({List<Constraint>? constraints, Map<String, String>? userParams}) =>
      ConstraintSet(constraints: constraints ?? this.constraints, userParams: userParams ?? this.userParams);

  ConstraintSet add(Constraint c) => copyWith(constraints: [...constraints, c]);

  ConstraintSet without(bool Function(Constraint) test) => copyWith(constraints: [for (final c in constraints) if (!test(c)) c]);

  String encode() => jsonEncode({
        'version': 1,
        'constraints': [for (final c in constraints) c.toJson()],
        'params': userParams,
      });

  static ConstraintSet decode(String? s) {
    if (s == null || s.isEmpty) return const ConstraintSet();
    final j = jsonDecode(s) as Map<String, Object?>;
    return ConstraintSet(
      constraints: [for (final c in (j['constraints'] as List?) ?? const []) Constraint.fromJson(c as Map<String, Object?>)],
      userParams: Map<String, String>.from((j['params'] as Map?) ?? const {}),
    );
  }
}

extension DrawingConstraints on Drawing {
  ConstraintSet get constraintSet => ConstraintSet.decode(appData[constraintsKey]);
}

extension TransactionConstraints on Transaction {
  void setConstraints(ConstraintSet s) => setAppData(constraintsKey, s.isEmpty ? null : s.encode());
}
