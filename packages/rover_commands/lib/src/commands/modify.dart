import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../entity_utils.dart';
import '../selection.dart';
import '../registry.dart';
import '../session.dart';

void registerModifyCommands(CommandRegistry r) {
  for (final (name, body, desc) in [
    ('ERASE', erase, 'Removes objects'),
    ('MOVE', move, 'Moves objects a specified distance'),
    ('COPY', copy, 'Copies objects'),
    ('ROTATE', rotate, 'Rotates objects around a base point'),
    ('SCALE', scale, 'Scales objects relative to a base point'),
    ('MIRROR', mirror, 'Creates a mirrored copy of objects'),
    ('OFFSET', offset, 'Creates concentric circles, parallel lines, and parallel curves'),
    ('TRIM', trim, 'Trims objects to meet the edges of other objects'),
    ('EXTEND', extend, 'Extends objects to meet the edges of other objects'),
    ('FILLET', fillet, 'Rounds and fillets the edges of objects'),
    ('EXPLODE', explode, 'Breaks a compound object into its components'),
    ('STRETCH', stretch, 'Stretches objects crossed by a selection window'),
  ]) {
    r.register(CommandDef(name, body, description: desc, group: 'Modify'));
  }
}

/// Applies [m] to [entities] in 3D, replacing them or adding transformed copies.
int _transformAll3(CommandContext ctx, List<Entity> entities, Matrix4 m, {bool copy = false}) {
  var skipped = 0;
  ctx.transaction((tx) {
    for (final e in entities) {
      final t = e.transform3(m);
      if (t == null) {
        skipped++;
        continue;
      }
      if (copy) {
        ctx.session.lastCreated = tx.add(t.withCommon(freshCommon(t.common)), owner: e.owner).handle;
      } else {
        tx.replace(t);
      }
    }
  });
  if (skipped > 0) ctx.message('$skipped object(s) could not be transformed.');
  return entities.length - skipped;
}

Future<List<Entity>> _select(CommandContext ctx) async {
  final sel = await ctx.getSelection();
  if (sel.isEmpty) ctx.message('Nothing selected.');
  return sel;
}

Future<void> erase(CommandContext ctx) async {
  final sel = await _select(ctx);
  if (sel.isEmpty) return;
  ctx.transaction((tx) {
    for (final e in sel) {
      tx.erase(e.handle);
    }
  });
  ctx.message('${sel.length} object(s) erased.');
}

Future<(Vec3, Vec3)?> _baseAndSecond(CommandContext ctx, List<Entity> sel, String verb) async {
  final r = await ctx.getPoint('Specify base point', keywords: ['Displacement']);
  Vec3 base;
  switch (r) {
    case PointResult(:final point):
      base = point;
    case KeywordResult():
      final d = await ctx.point('Specify displacement');
      return d == null ? null : (Vec3.zero, d);
    default:
      return null;
  }
  final second = await ctx.getPoint('Specify second point or <use first point as displacement>',
      base: base, preview: (p) => ctx.previewTransformed3(sel, Matrix4.translation(p - base)));
  return switch (second) {
    PointResult(:final point) => (base, point),
    NoneResult() => (Vec3.zero, base),
    _ => null,
  };
}

Future<void> move(CommandContext ctx) async {
  final sel = await _select(ctx);
  if (sel.isEmpty) return;
  final pts = await _baseAndSecond(ctx, sel, 'move');
  if (pts == null) return;
  _transformAll3(ctx, sel, Matrix4.translation(pts.$2 - pts.$1));
}

Future<void> copy(CommandContext ctx) async {
  final sel = await _select(ctx);
  if (sel.isEmpty) return;
  final r = await ctx.getPoint('Specify base point', keywords: ['Displacement']);
  Vec3 base;
  switch (r) {
    case PointResult(:final point):
      base = point;
    case KeywordResult():
      final d = await ctx.point('Specify displacement');
      if (d != null) _transformAll3(ctx, sel, Matrix4.translation(d), copy: true);
      return;
    default:
      return;
  }
  while (true) {
    final p = await ctx.point('Specify second point',
        base: base, preview: (p) => ctx.previewTransformed3(sel, Matrix4.translation(p - base)));
    if (p == null) return;
    _transformAll3(ctx, sel, Matrix4.translation(p - base), copy: true);
  }
}

Future<void> rotate(CommandContext ctx) async {
  final sel = await _select(ctx);
  if (sel.isEmpty) return;
  final base = await ctx.point('Specify base point');
  if (base == null) return;
  final ub = ctx.uv(base);
  Matrix4 rot(double a) => Matrix4.rotationAbout(base, ctx.ucs.zAxis, a);
  final angle = await ctx.getAngle('Specify rotation angle',
      base: base,
      preview: (p) => ctx.previewTransformed3(sel, rot((ctx.uv(p) - ub).angle)));
  if (angle == null) return;
  _transformAll3(ctx, sel, rot(angle));
}

Future<void> scale(CommandContext ctx) async {
  final sel = await _select(ctx);
  if (sel.isEmpty) return;
  final base = await ctx.point('Specify base point');
  if (base == null) return;
  final r = await ctx.getDistanceOrKeyword('Specify scale factor or [Reference]',
      base: base, keywords: ['Reference'], preview: (p) {
    final s = p.distanceTo(base);
    return s > 1e-12 ? ctx.previewTransformed3(sel, _scale3(base, s)) : const [];
  });
  double? f;
  switch (r) {
    case ValueResult(:final value):
      f = value;
    case KeywordResult(keyword: 'Reference'):
      final ref = await ctx.getDistance('Specify reference length', defaultValue: '1');
      if (ref == null) return;
      if (ref <= 0) throw const CommandError('Value must be positive and nonzero.');
      f = await ctx.getDistance('Specify new length');
      if (f == null) return;
      f /= ref;
    default:
      return;
  }
  if (f <= 0) throw const CommandError('Value must be positive and nonzero.');
  _transformAll3(ctx, sel, _scale3(base, f));
}

Matrix4 _scale3(Vec3 base, double s) =>
    Matrix4.translation(base) * Matrix4.scaling(s) * Matrix4.translation(-base);

Future<void> mirror(CommandContext ctx) async {
  final sel = await _select(ctx);
  if (sel.isEmpty) return;
  final a = await ctx.point('Specify first point of mirror line');
  if (a == null) return;
  final ua = ctx.uv(a);
  final b = await ctx.point('Specify second point of mirror line',
      base: a, preview: (p) => ctx.uv(p).equals(ua) ? const [] : ctx.previewTransformed3(sel, _mirror3(ctx, a, p)));
  if (b == null || ctx.uv(b).equals(ua)) return;
  final erase = await ctx.getKeyword('Erase source objects?', ['Yes', 'No'], defaultKeyword: 'No');
  _transformAll3(ctx, sel, _mirror3(ctx, a, b), copy: erase != 'Yes');
}

/// Reflection across the plane containing the UCS line through [a] and [b]
/// and the UCS Z axis.
Matrix4 _mirror3(CommandContext ctx, Vec3 a, Vec3 b) {
  final dir = (ctx.ucs.toWorld(ctx.uv(b).toVec3()) - a).normalized;
  final normal = ctx.ucs.zAxis.cross(dir).normalized;
  return Matrix4.reflection(a, normal);
}

double? _lastOffset;

Future<void> offset(CommandContext ctx) async {
  final r = await ctx.getDistanceOrKeyword('Specify offset distance',
      keywords: ['Through'], defaultValue: _lastOffset?.toString() ?? 'Through');
  double? dist;
  switch (r) {
    case ValueResult(:final value):
      if (value <= 0) throw const CommandError('Value must be positive and nonzero.');
      dist = _lastOffset = value;
    case KeywordResult():
      dist = null;
    default:
      return;
  }
  while (true) {
    final picked = await ctx.getEntity('Select object to offset');
    if (picked == null) return;
    final curve = primaryCurve(picked.$1);
    if (curve == null) {
      ctx.message('Cannot offset that object.');
      continue;
    }
    final side = await ctx.point(dist == null ? 'Specify through point' : 'Specify point on side to offset',
        preview: (p) => [?offsetCurve(curve, dist ?? curve.distanceTo(ctx.uv(p)), ctx.uv(p))]);
    if (side == null) return;
    final off = offsetCurve(curve, dist ?? curve.distanceTo(ctx.uv(side)), ctx.uv(side));
    if (off == null) {
      ctx.message('Cannot offset that object by that distance.');
      continue;
    }
    ctx.add(entityFromCurve(off, freshCommon(picked.$1.common)));
  }
}

Future<void> trim(CommandContext ctx) async {
  ctx.message('Current settings: Mode=Quick. All objects are cutting edges.');
  while (true) {
    final picked = await ctx.getEntity('Select object to trim');
    if (picked == null) return;
    final (e, pick) = picked;
    final curve = primaryCurve(e);
    if (curve == null) {
      ctx.message('Cannot trim that object.');
      continue;
    }
    final cutters = boundaryCurves(ctx.drawing, curve.bbox.inflate(1e-6), exclude: e.handle, space: ctx.session.space);
    final pieces = trimCurve(curve, pick, cutters);
    if (pieces == null) {
      ctx.message('Object does not intersect a cutting edge.');
      continue;
    }
    ctx.transaction((tx) {
      if (pieces.isEmpty) {
        tx.erase(e.handle);
        return;
      }
      tx.replace(entityFromCurve(pieces.first, e.common));
      for (final p in pieces.skip(1)) {
        tx.add(entityFromCurve(p, freshCommon(e.common)), owner: e.owner);
      }
    });
  }
}

Future<void> extend(CommandContext ctx) async {
  ctx.message('Current settings: Mode=Quick. All objects are boundary edges.');
  while (true) {
    final picked = await ctx.getEntity('Select object to extend');
    if (picked == null) return;
    final (e, pick) = picked;
    final curve = primaryCurve(e);
    if (curve == null) {
      ctx.message('Cannot extend that object.');
      continue;
    }
    final ext = ctx.drawing.extentsOf(ctx.session.space);
    final boundaries = boundaryCurves(ctx.drawing, ext, exclude: e.handle, space: ctx.session.space);
    final result = extendCurve(curve, pick, boundaries);
    if (result == null) {
      ctx.message('Object does not intersect an edge.');
      continue;
    }
    ctx.transaction((tx) => tx.replace(entityFromCurve(result, e.common)));
  }
}

double _filletRadius = 0;

Future<void> fillet(CommandContext ctx) async {
  ctx.message('Current settings: Mode = TRIM, Radius = ${_filletRadius.toStringAsFixed(4)}');
  (Entity, Vec2)? first;
  while (first == null) {
    var radiusRequested = false;
    first = await ctx.getEntity('Select first object', keywords: ['Radius'], onKeyword: (_) => radiusRequested = true);
    if (radiusRequested && first == null) {
      final r = await ctx.getDistance('Specify fillet radius', defaultValue: '$_filletRadius');
      if (r != null && r >= 0) _filletRadius = r;
      continue;
    }
    if (first == null) return;
  }
  final second = await ctx.getEntity('Select second object');
  if (second == null) return;
  final (e1, p1) = first;
  final (e2, p2) = second;
  if (e1 is! LineEntity || e2 is! LineEntity) {
    throw const CommandError('FILLET currently supports two lines.');
  }
  final f = filletLines(e1.line, p1, e2.line, p2, _filletRadius);
  if (f == null) throw const CommandError('Lines are parallel or radius is too large.');
  ctx.transaction((tx) {
    tx.replace(LineEntity(f.line1.a.toVec3(e1.start.z), f.line1.b.toVec3(e1.start.z), e1.common));
    tx.replace(LineEntity(f.line2.a.toVec3(e2.start.z), f.line2.b.toVec3(e2.start.z), e2.common));
    if (f.arc != null) tx.add(ArcEntity.fromArc(f.arc!, freshCommon(e1.common)), owner: e1.owner);
  });
}

Future<void> explode(CommandContext ctx) async {
  final sel = await _select(ctx);
  if (sel.isEmpty) return;
  var count = 0;
  ctx.transaction((tx) {
    for (final e in sel) {
      // Array members are standalone entities already; exploding the array
      // strips the recipe from the whole group so members stop tracking.
      final r = featureRecipe(e);
      if (r?.op == 'array') {
        for (final m in ctx.drawing.allEntities) {
          final rm = featureRecipe(m);
          if (rm?.op == 'array' && rm!.params.length > 2 && rm.params[2] == r!.params[2]) {
            tx.replace(m.withCommon(withFeatureRecipe(m.common, null)));
          }
        }
        count++;
        continue;
      }
      final List<Entity> parts;
      switch (e) {
        case LwPolylineEntity() when e.vertices.length >= 2:
          parts = [for (final s in e.polyline.segments) entityFromCurve(s.toCurve(), freshCommon(e.common))];
        case InsertEntity():
          parts = [for (final p in ctx.drawing.explodeInsert(e)) p.withCommon(freshCommon(p.common))];
        default:
          continue;
      }
      tx.erase(e.handle);
      for (final p in parts) {
        tx.add(p, owner: e.owner);
      }
      count++;
    }
  });
  ctx.message(count == 0 ? 'Nothing to explode.' : '$count object(s) exploded.');
}

Future<void> stretch(CommandContext ctx) async {
  ctx.message('Select objects to stretch by crossing-window.');
  final a = await ctx.point('Specify first corner');
  if (a == null) return;
  final b = await ctx.point('Specify opposite corner',
      preview: (c) => [Polyline2.fromPoints([a.xy, Vec2(c.x, a.y), c.xy, Vec2(a.x, c.y)], closed: true)]);
  if (b == null) return;
  final box = BBox2.fromCorners(a.xy, b.xy);
  final sel = selectCrossing(ctx.drawing, box, space: ctx.session.space);
  if (sel.isEmpty) {
    ctx.message('Nothing selected.');
    return;
  }
  ctx.message('${sel.length} found');
  final base = await ctx.point('Specify base point');
  if (base == null) return;
  List<Entity> apply(Vec2 delta) => [
        for (final e in sel)
          ?(box.containsBox(ctx.drawing.bboxOf(e)) ? e.transform(Matrix3.translation(delta)) : stretchEntity(e, box.containsPoint, delta)),
      ];
  final to = await ctx.point('Specify second point',
      base: base, preview: (p) => [for (final e in apply((p - base).xy)) ...ctx.drawing.curvesOf(e)]);
  if (to == null) return;
  ctx.transaction((tx) {
    for (final e in apply((to - base).xy)) {
      tx.replace(e);
    }
  });
}
