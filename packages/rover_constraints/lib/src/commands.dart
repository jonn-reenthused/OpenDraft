import 'dart:math' as math;

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'binding.dart';
import 'enforcer.dart';
import 'model.dart';

void registerConstraintCommands(CommandRegistry r) {
  r.register(const CommandDef('GEOMCONSTRAINT', geomConstraint, description: 'Applies a geometric constraint', group: 'Parametric'));
  r.register(const CommandDef('DIMCONSTRAINT', dimConstraint, description: 'Applies a dimensional constraint', group: 'Parametric'));
  r.register(const CommandDef('PARAMETERS', parameters, description: 'Manages parameters and constraint expressions', group: 'Parametric'));
  r.register(const CommandDef('DELCONSTRAINT', delConstraint, description: 'Removes constraints from objects', group: 'Parametric'));
  r.register(const CommandDef('AUTOCONSTRAIN', autoConstrain, description: 'Infers constraints for selected objects', group: 'Parametric'));
  r.register(const CommandDef('CONSTRAINTBAR', constraintBar, description: 'Shows or hides constraint glyphs', group: 'Parametric'));
  for (final (cmd, t) in [
    ('GCHORIZONTAL', 'Horizontal'), ('GCVERTICAL', 'Vertical'), ('GCPERPENDICULAR', 'Perpendicular'),
    ('GCPARALLEL', 'PArallel'), ('GCTANGENT', 'Tangent'), ('GCCOINCIDENT', 'Coincident'),
    ('GCCONCENTRIC', 'CONcentric'), ('GCCOLLINEAR', 'COLlinear'), ('GCEQUAL', 'Equal'), ('GCFIX', 'Fix'),
    ('GCSYMMETRIC', 'Symmetric'),
  ]) {
    r.register(CommandDef(cmd, (ctx) => _geom(ctx, t), description: '$t constraint', group: 'Parametric'));
  }
  for (final (cmd, t) in [
    ('DCLINEAR', 'Linear'), ('DCHORIZONTAL', 'Horizontal'), ('DCVERTICAL', 'Vertical'), ('DCALIGNED', 'Aligned'),
    ('DCANGULAR', 'ANgular'), ('DCRADIUS', 'Radius'), ('DCDIAMETER', 'Diameter'),
  ]) {
    r.register(CommandDef(cmd, (ctx) => _dim(ctx, t), description: '$t dimensional constraint', group: 'Parametric'));
  }
  for (final (a, c) in [
    ('GCON', 'GEOMCONSTRAINT'), ('DCON', 'DIMCONSTRAINT'), ('PAR', 'PARAMETERS'), ('DELCON', 'DELCONSTRAINT'),
    ('AUTOC', 'AUTOCONSTRAIN'), ('CBAR', 'CONSTRAINTBAR'), ('GCH', 'GCHORIZONTAL'), ('GCV', 'GCVERTICAL'),
    ('GCPE', 'GCPERPENDICULAR'), ('GCPA', 'GCPARALLEL'), ('GCT', 'GCTANGENT'), ('GCCO', 'GCCOINCIDENT'),
    ('GCCN', 'GCCONCENTRIC'), ('GCCL', 'GCCOLLINEAR'), ('GCE', 'GCEQUAL'), ('GCF', 'GCFIX'), ('GCSY', 'GCSYMMETRIC'),
    ('DLI2', 'DCLINEAR'), ('DCA', 'DCALIGNED'), ('DCR', 'DCRADIUS'), ('DCD', 'DCDIAMETER'), ('DCAN', 'DCANGULAR'),
  ]) {
    r.alias(a, c);
  }
}

/// Characteristic points of an entity that constraints can reference.
List<(Ref, Vec2)> pointRefs(Entity e) {
  final h = e.handle;
  return switch (e) {
    LineEntity(:final start, :final end) => [
        (Ref(h, 'start'), start.xy),
        (Ref(h, 'end'), end.xy),
        (Ref(h, 'mid'), start.xy.midpoint(end.xy)),
      ],
    CircleEntity(:final center) => [(Ref(h, 'center'), center.xy)],
    ArcEntity(:final arc) => [
        (Ref(h, 'start'), arc.start),
        (Ref(h, 'end'), arc.end),
        (Ref(h, 'center'), arc.center),
        (Ref(h, 'mid'), arc.midpoint),
      ],
    PointEntity(:final location) => [(Ref(h, 'point'), location.xy)],
    LwPolylineEntity(:final vertices) => [for (var i = 0; i < vertices.length; i++) (Ref(h, 'vertex:$i'), vertices[i].point)],
    _ => const [],
  };
}

(Ref, Vec2)? nearestPointRef(Entity e, Vec2 pick) {
  (Ref, Vec2)? best;
  var bd = double.infinity;
  for (final c in pointRefs(e)) {
    final dd = c.$2.distanceTo(pick);
    if (dd < bd) {
      bd = dd;
      best = c;
    }
  }
  return best;
}

/// The line/segment or circle/arc of [e] nearest [pick].
Ref? curveRef(Entity e, Vec2 pick) {
  switch (e) {
    case LineEntity() || CircleEntity() || ArcEntity():
      return Ref(e.handle, 'curve');
    case LwPolylineEntity():
      final segs = e.polyline.segments;
      var best = -1;
      var bd = double.infinity;
      for (var i = 0; i < segs.length; i++) {
        if (segs[i].isArc) continue;
        final dd = Line2(segs[i].start, segs[i].end).distanceTo(pick);
        if (dd < bd) {
          bd = dd;
          best = i;
        }
      }
      return best < 0 ? null : Ref(e.handle, 'seg:$best');
    default:
      return null;
  }
}

Geometry _geometryFor(Drawing d, Iterable<Handle> hs) {
  final ents = <Handle, Entity>{};
  final offs = <Handle, int>{};
  final x = <double>[];
  for (final h in hs) {
    final e = d[h];
    final dofs = e == null ? null : entityDofs(e);
    if (dofs == null) continue;
    ents[h] = e!;
    offs[h] = x.length;
    x.addAll(dofs);
  }
  return Geometry(ents, offs, x);
}

/// Adds [c] and solves; rolled back with an error if unsatisfiable.
void addConstraint(CommandContext ctx, Constraint c, {Handle? mobile}) {
  final enf = ConstraintEnforcer.of(ctx.drawing);
  ctx.transaction((tx) {
    tx.setConstraints(ctx.drawing.constraintSet.add(c));
    enf
      ..nextMobile = {?mobile}
      ..requestSolve();
  });
  ctx.message('${c.type.label} constraint applied${c.name != null ? ': ${c.name} = ${c.expr}' : ''}.');
}

Future<(Entity, Vec2)> _pick(CommandContext ctx, String msg) async =>
    await ctx.getEntity(msg) ?? (throw const CommandCancelled());

Future<Ref> _pickCurve(CommandContext ctx, String msg, {bool circles = true, bool lines = true}) async {
  while (true) {
    final (e, p) = await _pick(ctx, msg);
    final r = curveRef(e, p);
    final ok = r != null &&
        ((lines && (e is LineEntity || e is LwPolylineEntity)) || (circles && (e is CircleEntity || e is ArcEntity)));
    if (ok) return r;
    ctx.message('Select a ${lines && circles ? 'line, arc, or circle' : lines ? 'line or polyline segment' : 'circle or arc'}.');
  }
}

Future<Ref> _pickPoint(CommandContext ctx, String msg) async {
  while (true) {
    final (e, p) = await _pick(ctx, msg);
    final r = nearestPointRef(e, p);
    if (r != null) return r.$1;
    ctx.message('That object has no constrainable points.');
  }
}

const _geomTypes = ['Horizontal', 'Vertical', 'Perpendicular', 'PArallel', 'Tangent', 'Coincident', 'CONcentric', 'COLlinear', 'Symmetric', 'Equal', 'Fix'];

Future<void> geomConstraint(CommandContext ctx) async {
  final k = await ctx.getKeyword('Enter constraint type', _geomTypes, defaultKeyword: 'Coincident');
  if (k != null) await _geom(ctx, k);
}

Future<void> _geom(CommandContext ctx, String kind) async {
  final d = ctx.drawing;
  final set = d.constraintSet;
  final id = set.nextId;
  switch (kind) {
    case 'Horizontal' || 'Vertical':
      final t = kind == 'Horizontal' ? ConstraintType.horizontal : ConstraintType.vertical;
      final r = await ctx.getEntity('Select an object or [2Points]', keywords: ['2Points'], onKeyword: (_) {});
      if (r == null) {
        final a = await _pickPoint(ctx, 'Select first point');
        final b = await _pickPoint(ctx, 'Select second point');
        addConstraint(ctx, Constraint(id, t, [a, b]), mobile: b.handle);
        return;
      }
      final ref = curveRef(r.$1, r.$2);
      if (ref == null || r.$1 is CircleEntity || r.$1 is ArcEntity) throw const CommandError('Select a line or polyline segment.');
      addConstraint(ctx, Constraint(id, t, [ref]));
    case 'Perpendicular' || 'PArallel' || 'COLlinear':
      final a = await _pickCurve(ctx, 'Select first object', circles: false);
      final b = await _pickCurve(ctx, 'Select second object', circles: false);
      final t = switch (kind) { 'Perpendicular' => ConstraintType.perpendicular, 'PArallel' => ConstraintType.parallel, _ => ConstraintType.collinear };
      addConstraint(ctx, Constraint(id, t, [a, b]), mobile: b.handle);
    case 'Equal':
      final a = await _pickCurve(ctx, 'Select first object');
      final b = await _pickCurve(ctx, 'Select second object');
      addConstraint(ctx, Constraint(id, ConstraintType.equal, [a, b]), mobile: b.handle);
    case 'Tangent':
      final a = await _pickCurve(ctx, 'Select first object');
      final b = await _pickCurve(ctx, 'Select second object');
      final g = _geometryFor(d, [a.handle, b.handle]);
      var data = const <String, Object>{};
      final c1 = g.circle(a), c2 = g.circle(b);
      if (c1 != null && c2 != null) {
        final dist = c1.$1.distanceTo(c2.$1);
        data = {'internal': (dist - (c1.$2 - c2.$2).abs()).abs() < (dist - (c1.$2 + c2.$2)).abs()};
      } else if (c1 == null && c2 == null) {
        throw const CommandError('Tangent needs at least one arc or circle.');
      }
      addConstraint(ctx, Constraint(id, ConstraintType.tangent, [a, b], data: data), mobile: b.handle);
    case 'Coincident':
      final a = await _pickPoint(ctx, 'Select first point');
      Ref? onObject;
      final r = await ctx.getEntity('Select second point or [Object]', keywords: ['Object'], onKeyword: (_) {});
      if (r == null) {
        onObject = await _pickCurve(ctx, 'Select object');
        addConstraint(ctx, Constraint(id, ConstraintType.pointOnCurve, [a, onObject]), mobile: a.handle);
        return;
      }
      final b = nearestPointRef(r.$1, r.$2);
      if (b == null) throw const CommandError('That object has no constrainable points.');
      addConstraint(ctx, Constraint(id, ConstraintType.coincident, [a, b.$1]), mobile: b.$1.handle);
    case 'CONcentric':
      final a = await _pickCurve(ctx, 'Select first circle or arc', lines: false);
      final b = await _pickCurve(ctx, 'Select second circle or arc', lines: false);
      addConstraint(ctx, Constraint(id, ConstraintType.concentric, [a, b]), mobile: b.handle);
    case 'Symmetric':
      final a = await _pickPoint(ctx, 'Select first point');
      final b = await _pickPoint(ctx, 'Select second point');
      final l = await _pickCurve(ctx, 'Select symmetry line', circles: false);
      addConstraint(ctx, Constraint(id, ConstraintType.symmetric, [a, b, l]), mobile: b.handle);
    case 'Fix':
      final (e, p) = await _pick(ctx, 'Select point or object');
      final near = nearestPointRef(e, p);
      final tol = ctx.settings.aperturePixels * ctx.session.pixelSize;
      if (near != null && near.$2.distanceTo(p) <= tol) {
        addConstraint(ctx, Constraint(id, ConstraintType.fix, [near.$1], data: {'at': [near.$2.x, near.$2.y]}));
      } else {
        final dofs = entityDofs(e);
        if (dofs == null) throw const CommandError('That object cannot be constrained.');
        addConstraint(ctx, Constraint(id, ConstraintType.fix, [Ref(e.handle, 'curve')], data: {'at': dofs}));
      }
    default:
      return;
  }
}

Future<void> dimConstraint(CommandContext ctx) async {
  final k = await ctx.getKeyword('Enter constraint type', ['Linear', 'Horizontal', 'Vertical', 'Aligned', 'ANgular', 'Radius', 'Diameter'],
      defaultKeyword: 'Aligned');
  if (k != null) await _dim(ctx, k);
}

/// Validates [expr] for [name] against the current parameters.
String _checkExpr(ConstraintSet set, String name, String expr) {
  final p = set.parameters..set(name, expr);
  try {
    p.evaluate();
  } on ExpressionError catch (e) {
    throw CommandError(e.message);
  }
  return expr;
}

Future<String> _askValue(CommandContext ctx, ConstraintSet set, String name, double measured) async {
  final def = measured.toStringAsFixed(4).replaceFirst(RegExp(r'\.?0+$'), '');
  final s = await ctx.getString('Dimension text <$name>', defaultValue: def) ?? def;
  final expr = s.contains('=') ? s.substring(s.indexOf('=') + 1).trim() : s.trim();
  return _checkExpr(set, name, expr.isEmpty ? def : expr);
}

Future<void> _dim(CommandContext ctx, String kind) async {
  final d = ctx.drawing;
  final set = d.constraintSet;
  final id = set.nextId;
  switch (kind) {
    case 'Linear' || 'Horizontal' || 'Vertical' || 'Aligned':
      List<Ref> refs;
      final r = await ctx.getEntity('Specify first constraint point or [Object]', keywords: ['Object'], onKeyword: (_) {});
      if (r == null) {
        refs = [await _pickCurve(ctx, 'Select object', circles: false)];
      } else {
        final a = nearestPointRef(r.$1, r.$2) ?? (throw const CommandError('That object has no constrainable points.'));
        final b = await _pickPoint(ctx, 'Specify second constraint point');
        refs = [a.$1, b];
      }
      final g = _geometryFor(d, refs.map((x) => x.handle));
      final pts = refs.length == 2 ? [g.point(refs[0])!, g.point(refs[1])!] : g.points(refs[0])!;
      final delta = pts[1] - pts[0];
      var t = switch (kind) {
        'Horizontal' => ConstraintType.dimHorizontal,
        'Vertical' => ConstraintType.dimVertical,
        'Aligned' => ConstraintType.dimAligned,
        _ => delta.x.abs() >= delta.y.abs() ? ConstraintType.dimHorizontal : ConstraintType.dimVertical,
      };
      final loc = await ctx.point('Specify dimension line location', preview: (c) => [Line2(pts[0], c.xy), Line2(pts[1], c.xy)]);
      if (loc == null) return;
      final sense = t == ConstraintType.dimVertical ? (delta.y >= 0 ? 1.0 : -1.0) : (delta.x >= 0 ? 1.0 : -1.0);
      final measured = switch (t) {
        ConstraintType.dimHorizontal => delta.x.abs(),
        ConstraintType.dimVertical => delta.y.abs(),
        _ => delta.length,
      };
      if (measured < 1e-12 && t != ConstraintType.dimAligned) t = ConstraintType.dimAligned;
      final name = set.nextName('d');
      final expr = await _askValue(ctx, set, name, measured);
      addConstraint(ctx, Constraint(id, t, refs, name: name, expr: expr, data: {'sense': sense, 'loc': [loc.x, loc.y]}),
          mobile: refs.last.handle);
    case 'Radius' || 'Diameter':
      final ref = await _pickCurve(ctx, 'Select arc or circle', lines: false);
      final c = _geometryFor(d, [ref.handle]).circle(ref)!;
      final loc = await ctx.point('Specify dimension line location', preview: (p) => [Line2(c.$1, p.xy)]);
      if (loc == null) return;
      final dia = kind == 'Diameter';
      final name = set.nextName(dia ? 'dia' : 'rad');
      final expr = await _askValue(ctx, set, name, dia ? 2 * c.$2 : c.$2);
      addConstraint(ctx,
          Constraint(id, dia ? ConstraintType.dimDiameter : ConstraintType.dimRadius, [ref], name: name, expr: expr, data: {'loc': [loc.x, loc.y]}));
    case 'ANgular':
      final a = await _pickCurve(ctx, 'Select first line', circles: false);
      final b = await _pickCurve(ctx, 'Select second line', circles: false);
      final g = _geometryFor(d, [a.handle, b.handle]);
      final l1 = g.line(a)!, l2 = g.line(b)!;
      final signed = math.atan2((l1.$2 - l1.$1).cross(l2.$2 - l2.$1), (l1.$2 - l1.$1).dot(l2.$2 - l2.$1));
      final loc = await ctx.point('Specify dimension line location');
      if (loc == null) return;
      final name = set.nextName('ang');
      final expr = await _askValue(ctx, set, name, signed.abs() * 180 / math.pi);
      addConstraint(
          ctx,
          Constraint(id, ConstraintType.dimAngular, [a, b],
              name: name, expr: expr, data: {'sense': signed >= 0 ? 1.0 : -1.0, 'loc': [loc.x, loc.y]}),
          mobile: b.handle);
    default:
      return;
  }
}

Future<void> parameters(CommandContext ctx) async {
  final d = ctx.drawing;
  final enf = ConstraintEnforcer.of(d);
  final k = await ctx.getKeyword('Enter an option', ['New', 'Edit', 'Delete', 'List'], defaultKeyword: 'List');
  var set = d.constraintSet;
  switch (k) {
    case 'List':
      Map<String, double> values;
      try {
        values = set.parameters.evaluate();
      } on ExpressionError catch (e) {
        throw CommandError(e.message);
      }
      final p = set.parameters;
      for (final n in p.names) {
        ctx.message('$n = ${p.expression(n)}  (${values[n]?.toStringAsFixed(4)})');
      }
      if (p.names.isEmpty) ctx.message('No parameters.');
    case 'New':
      final name = (await ctx.getString('Enter parameter name', defaultValue: set.nextName('user')))?.trim();
      if (name == null || !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) throw const CommandError('Invalid parameter name.');
      if (set.parameters.contains(name)) throw CommandError('"$name" already exists.');
      final expr = await ctx.getString('Enter expression for $name', defaultValue: '1');
      if (expr == null) return;
      _checkExpr(set, name, expr);
      ctx.transaction((tx) => tx.setConstraints(set.copyWith(userParams: {...set.userParams, name: expr})));
    case 'Edit':
      final name = (await ctx.getString('Enter parameter name'))?.trim();
      if (name == null || !set.parameters.contains(name)) throw CommandError('Parameter "$name" not found.');
      final expr = await ctx.getString('Enter expression for $name', defaultValue: set.parameters.expression(name));
      if (expr == null) return;
      _checkExpr(set, name, expr);
      final user = set.userParams.keys.where((n) => n.toLowerCase() == name.toLowerCase()).firstOrNull;
      set = user != null
          ? set.copyWith(userParams: {...set.userParams, user: expr})
          : set.copyWith(constraints: [
              for (final c in set.constraints) c.name?.toLowerCase() == name.toLowerCase() ? c.copyWith(expr: expr) : c
            ]);
      ctx.transaction((tx) {
        tx.setConstraints(set);
        enf.requestSolve();
      });
    case 'Delete':
      final name = (await ctx.getString('Enter user parameter to delete'))?.trim();
      final user = set.userParams.keys.where((n) => n.toLowerCase() == name?.toLowerCase()).firstOrNull;
      if (user == null) throw CommandError('User parameter "$name" not found (use DELCONSTRAINT for constraints).');
      final next = set.copyWith(userParams: {...set.userParams}..remove(user));
      try {
        next.parameters.evaluate();
      } on ExpressionError {
        throw CommandError('"$user" is used by other expressions.');
      }
      ctx.transaction((tx) => tx.setConstraints(next));
    default:
      return;
  }
}

Future<void> delConstraint(CommandContext ctx) async {
  final sel = await ctx.getSelection();
  final hs = {for (final e in sel) e.handle};
  final set = ctx.drawing.constraintSet;
  final next = set.without((c) => c.refs.any((r) => hs.contains(r.handle)));
  final n = set.constraints.length - next.constraints.length;
  if (n > 0) ctx.transaction((tx) => tx.setConstraints(next));
  ctx.message('$n constraint(s) removed.');
}

Future<void> constraintBar(CommandContext ctx) async {
  final k = await ctx.getKeyword('Constraint glyphs', ['Show', 'Hide'], defaultKeyword: ctx.settings.showConstraints ? 'Hide' : 'Show');
  if (k != null) ctx.settings.showConstraints = k == 'Show';
}

/// Infers coincident, horizontal, vertical, parallel, perpendicular, and
/// tangent constraints among [entities].
List<Constraint> inferConstraints(Drawing d, List<Entity> entities, ConstraintSet set, {double angleTol = 1.0}) {
  final out = <Constraint>[];
  var id = set.nextId;
  final ext = entities.fold(BBox2.empty, (b, e) => b.union(e.bbox));
  final tol = math.max(ext.width, ext.height) * 1e-6 + 1e-9;
  final aTol = angleTol * math.pi / 180;
  bool exists(ConstraintType t, Ref a, [Ref? b]) =>
      [...set.constraints, ...out].any((c) => c.type == t && c.refs.contains(a) && (b == null || c.refs.contains(b)));
  // Endpoints and lines.
  final ends = <(Ref, Vec2)>[];
  final lines = <(Ref, Vec2, Vec2)>[];
  for (final e in entities) {
    switch (e) {
      case LineEntity(:final start, :final end):
        ends.addAll([(Ref(e.handle, 'start'), start.xy), (Ref(e.handle, 'end'), end.xy)]);
        lines.add((Ref(e.handle, 'curve'), start.xy, end.xy));
      case ArcEntity(:final arc):
        ends.addAll([(Ref(e.handle, 'start'), arc.start), (Ref(e.handle, 'end'), arc.end)]);
      case LwPolylineEntity():
        final n = e.vertices.length;
        if (!e.closed && n > 1) ends.addAll([(Ref(e.handle, 'vertex:0'), e.vertices.first.point), (Ref(e.handle, 'vertex:${n - 1}'), e.vertices.last.point)]);
        final segs = e.polyline.segments;
        for (var i = 0; i < segs.length; i++) {
          if (!segs[i].isArc) lines.add((Ref(e.handle, 'seg:$i'), segs[i].start, segs[i].end));
        }
      default:
        break;
    }
  }
  final joined = <Ref, Set<Ref>>{};
  for (var i = 0; i < ends.length; i++) {
    for (var j = i + 1; j < ends.length; j++) {
      final (a, pa) = ends[i];
      final (b, pb) = ends[j];
      if (a.handle == b.handle || pa.distanceTo(pb) > tol) continue;
      joined.putIfAbsent(a, () => {}).add(b);
      if (!exists(ConstraintType.coincident, a, b)) out.add(Constraint(id++, ConstraintType.coincident, [a, b]));
    }
  }
  final hv = <Ref>{};
  for (final (r, a, b) in lines) {
    final ang = normalizeAngle((b - a).angle) % math.pi;
    if (ang < aTol || math.pi - ang < aTol) {
      hv.add(r);
      if (!exists(ConstraintType.horizontal, r)) out.add(Constraint(id++, ConstraintType.horizontal, [r]));
    } else if ((ang - math.pi / 2).abs() < aTol) {
      hv.add(r);
      if (!exists(ConstraintType.vertical, r)) out.add(Constraint(id++, ConstraintType.vertical, [r]));
    }
  }
  // Parallel / perpendicular between connected, non-axis lines.
  bool connected(Ref a, Ref b) {
    Set<Ref> endsOf(Ref r) => {
          for (final e in ends)
            if (e.$1.handle == r.handle) e.$1
        };
    if (a.handle == b.handle && a.part.startsWith('seg:') && b.part.startsWith('seg:')) return true;
    for (final x in endsOf(a)) {
      for (final y in endsOf(b)) {
        if ((joined[x]?.contains(y) ?? false) || (joined[y]?.contains(x) ?? false)) return true;
      }
    }
    return false;
  }

  for (var i = 0; i < lines.length; i++) {
    for (var j = i + 1; j < lines.length; j++) {
      final (r1, a1, b1) = lines[i];
      final (r2, a2, b2) = lines[j];
      if (hv.contains(r1) && hv.contains(r2)) continue;
      if (!connected(r1, r2)) continue;
      final u1 = (b1 - a1).normalized, u2 = (b2 - a2).normalized;
      if (u1.dot(u2).abs() < math.sin(aTol)) {
        if (!exists(ConstraintType.perpendicular, r1, r2)) out.add(Constraint(id++, ConstraintType.perpendicular, [r1, r2]));
      } else if (u1.cross(u2).abs() < math.sin(aTol)) {
        if (!exists(ConstraintType.parallel, r1, r2)) out.add(Constraint(id++, ConstraintType.parallel, [r1, r2]));
      }
    }
  }
  // Tangent line-arc at shared endpoints.
  for (final e in entities.whereType<ArcEntity>()) {
    for (final (r, a, b) in lines) {
      final circ = Circle2(e.center.xy, e.radius);
      final l = Line2(a, b);
      final dist = l.perpendicularFoot(circ.center).distanceTo(circ.center);
      final shares = [e.arc.start, e.arc.end].any((p) => p.distanceTo(a) <= tol || p.distanceTo(b) <= tol);
      if (shares && (dist - e.radius).abs() < tol * 10 + e.radius * math.sin(aTol) * 0.1) {
        final ar = Ref(e.handle, 'curve');
        if (!exists(ConstraintType.tangent, r, ar)) out.add(Constraint(id++, ConstraintType.tangent, [r, ar]));
      }
    }
  }
  return out;
}

Future<void> autoConstrain(CommandContext ctx) async {
  final sel = await ctx.getSelection();
  if (sel.isEmpty) return;
  final set = ctx.drawing.constraintSet;
  final found = inferConstraints(ctx.drawing, sel, set);
  if (found.isEmpty) {
    ctx.message('No constraints inferred.');
    return;
  }
  final enf = ConstraintEnforcer.of(ctx.drawing);
  ctx.transaction((tx) {
    tx.setConstraints(set.copyWith(constraints: [...set.constraints, ...found]));
    enf.requestSolve();
  });
  ctx.message('${found.length} constraint(s) applied.');
}

/// A glyph to draw for a constraint (world coordinates).
class ConstraintGlyph {
  final Constraint constraint;
  final Vec2 anchor;
  final String label;

  /// For dimensional constraints: the measured points.
  final List<Vec2> points;
  const ConstraintGlyph(this.constraint, this.anchor, this.label, [this.points = const []]);
}

const _symbols = {
  ConstraintType.coincident: '•',
  ConstraintType.pointOnCurve: '•',
  ConstraintType.horizontal: 'H',
  ConstraintType.vertical: 'V',
  ConstraintType.parallel: '∥',
  ConstraintType.perpendicular: '⊥',
  ConstraintType.collinear: 'Y',
  ConstraintType.tangent: 'T',
  ConstraintType.concentric: '◎',
  ConstraintType.equal: '=',
  ConstraintType.fix: '🔒',
  ConstraintType.symmetric: '[]',
};

/// Glyphs for the constraints on entities owned by [space].
List<ConstraintGlyph> constraintGlyphs(Drawing d, Handle space) {
  final set = d.constraintSet;
  if (set.constraints.isEmpty) return const [];
  final g = _geometryFor(d, set.handles.where((h) => d[h]?.owner == space));
  Map<String, double> values;
  try {
    values = set.parameters.evaluate();
  } on ExpressionError {
    values = const {};
  }
  final out = <ConstraintGlyph>[];
  for (final c in set.constraints) {
    if (!c.refs.every((r) => g.entities.containsKey(r.handle))) continue;
    if (c.type.isDimensional) {
      final loc = (c.data['loc'] as List?)?.map((v) => (v as num).toDouble()).toList();
      final pts = <Vec2>[];
      for (final r in c.refs) {
        final circ = g.circle(r);
        pts.addAll(g.points(r) ?? [?circ?.$1]);
      }
      final anchor = loc != null ? Vec2(loc[0], loc[1]) : (pts.isEmpty ? Vec2.zero : pts.first);
      final v = values[c.name];
      final shown = c.expr != null && double.tryParse(c.expr!) == null
          ? '${c.name}=${c.expr}'
          : '${c.name}=${v?.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '') ?? c.expr}';
      out.add(ConstraintGlyph(c, anchor, shown, pts));
      continue;
    }
    final r = c.refs.last;
    Vec2? at = g.point(r);
    final l = g.line(r);
    final ci = g.circle(r);
    if (at == null && l != null) at = l.$1.midpoint(l.$2);
    if (at == null && ci != null) at = ci.$1 + Vec2(ci.$2, 0);
    if (at == null) continue;
    out.add(ConstraintGlyph(c, at, _symbols[c.type] ?? '?'));
  }
  return out;
}
