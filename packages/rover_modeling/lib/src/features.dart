import 'dart:math' as math;

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_constraints/rover_constraints.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_occt/rover_occt.dart';

import 'commands.dart' show cutPlane;
import 'convert.dart';

export 'package:rover_document/rover_document.dart' show FeatureRecipe, featureRecipe, withFeatureRecipe;

/// Re-runs [recipe] against the current geometry of its source entities.
/// Primitive ops rebuild a local shape; the entity's placement positions it.
OcctShape regenerate(Drawing d, FeatureRecipe recipe) {
  List<Entity> srcs() => [for (final h in recipe.sources) d[h] ?? (throw const CommandError('Feature source was deleted.'))];
  final p = recipe.params;
  return switch (recipe.op) {
    'extrude' => faceOf(d, srcs()[0]).extrude(Vec3(p[0], p[1], p[2]), taper: p[3]),
    'revolve' => faceOf(d, srcs()[0]).revolve(Vec3(p[0], p[1], p[2]), Vec3(p[3], p[4], p[5]), p[6]),
    'sweep' => faceOf(d, srcs()[0]).sweep(pathSegments(d, srcs()[1])!),
    'loft' => OcctShape.loft([for (final s in srcs()) loftWire(d, s)], ruled: p.isNotEmpty && p[0] != 0),
    'box' => OcctShape.box(Vec3.zero, p[0], p[1], p[2]),
    'wedge' => OcctShape.wedge(Vec3.zero, p[0], p[1], p[2]),
    'cylinder' => OcctShape.cylinder(Vec3.zero, p[0], p[1]),
    'cone' => OcctShape.cone(Vec3.zero, p[0], p[1], p[2]),
    'sphere' => OcctShape.sphere(Vec3.zero, p[0]),
    'torus' => OcctShape.torus(Vec3.zero, p[0], p[1]),
    'union' || 'intersect' => () {
        var shape = shapeOf(srcs()[0] as Solid3dEntity);
        for (final e in srcs().skip(1).cast<Solid3dEntity>()) {
          shape = shape.boolean(shapeOf(e), switch (recipe.op) { 'union' => BooleanOp.union, _ => BooleanOp.intersect });
        }
        return shape;
      }(),
    'subtract' => () {
        final keep = srcs();
        final nKeep = p[0].round();
        var shape = shapeOf(keep[0] as Solid3dEntity);
        for (final e in keep.sublist(1, nKeep).cast<Solid3dEntity>()) {
          shape = shape.union(shapeOf(e));
        }
        for (final e in keep.sublist(nKeep).cast<Solid3dEntity>()) {
          shape = shape.boolean(shapeOf(e), BooleanOp.subtract);
        }
        return shape;
      }(),
    'shell' => shapeOf(srcs()[0] as Solid3dEntity).shellLayers(-p[0], p[1], p[2]),
    'slice' => shapeOf(srcs()[0] as Solid3dEntity)
        .slice(Vec3(p[0], p[1], p[2]), Vec3(p[3], p[4], p[5]), positiveSide: p[6] > 0),
    // Face/edge ops resolve geometric probes on the source's current
    // tessellation — indices shift across regenerations, geometry doesn't.
    'moveface' => () {
        final src = srcs()[0] as Solid3dEntity;
        final n = p[3].round();
        final ids = [
          for (var i = 0; i < n; i++)
            FaceProbe.decode(p, 4 + i * FaceProbe.size).resolve(src.localMesh) ??
                (throw const CommandError('A moved face could not be re-located.'))
        ];
        return OcctShape.fromBrep(src.brep).moveFaces(ids, Vec3(p[0], p[1], p[2]));
      }(),
    'joinfaces' => () {
        final src = srcs()[0] as Solid3dEntity;
        final n = p[1].round();
        final ids = [
          for (var i = 0; i < n; i++)
            FaceProbe.decode(p, 2 + i * FaceProbe.size).resolve(src.localMesh) ??
                (throw const CommandError('A joined face could not be re-located.'))
        ];
        return OcctShape.fromBrep(src.brep).joinFaces(ids, tolerance: p[0]);
      }(),
    // Probes are local-space; the draft itself runs on the world-space shape
    // so the pull direction and neutral plane stay world axes.
    'draft' => () {
        final src = srcs()[0] as Solid3dEntity;
        final n = p[5].round();
        final ids = [
          for (var i = 0; i < n; i++)
            FaceProbe.decode(p, 6 + i * FaceProbe.size).resolve(src.localMesh) ??
                (throw const CommandError('A drafted face could not be re-located.'))
        ];
        final dir = Vec3(p[1], p[2], p[3]);
        final neutral = FaceProbe.of(src.mesh, ids[0]).point + dir * p[4];
        return shapeOf(src).draftFaces(ids, dir, p[0], neutral);
      }(),
    'fillet' || 'chamfer' => () {
        final src = srcs()[0] as Solid3dEntity;
        final n = p[1].round();
        final ids = [
          for (var i = 0; i < n; i++)
            EdgeProbe.decode(p, 2 + i * EdgeProbe.size).resolve(src.localMesh.edges, src.edgeIds) ??
                (throw const CommandError('An edge could not be re-located.'))
        ];
        final local = OcctShape.fromBrep(src.brep);
        return recipe.op == 'fillet' ? local.fillet(ids, p[0]) : local.chamfer(ids, p[0]);
      }(),
    // The virtual tools: mitre stores an absolute blade plane (like slice);
    // drill and route anchor to the face via a probe + world offsets.
    'mitre' => shapeOf(srcs()[0] as Solid3dEntity)
        .slice(Vec3(p[0], p[1], p[2]), Vec3(p[3], p[4], p[5]), positiveSide: p[6] > 0),
    'drill' => () {
        final src = srcs()[0] as Solid3dEntity;
        final fi = FaceProbe.decode(p, 10).resolve(src.localMesh) ??
            (throw const CommandError('The drilled face could not be re-located.'));
        final wprobe = FaceProbe.of(src.mesh, fi);
        final pos = wprobe.point + Vec3(p[7], p[8], p[9]);
        final axis = Vec3(p[4], p[5], p[6]);
        final len = p[1] > 0 ? p[1] : src.mesh.bbox.diagonal;
        final body = shapeOf(src);
        final out = body
            .subtract(OcctShape.cylinder(pos - axis * (len * 0.01), p[0] / 2, len * 1.01, axis: axis));
        if (body.mass.volume - out.mass.volume < 1e-7) {
          throw const CommandError('The hole misses the solid.');
        }
        return out;
      }(),
    'route' => () {
        final src = srcs()[0] as Solid3dEntity;
        final fi = FaceProbe.decode(p, 2).resolve(src.localMesh) ??
            (throw const CommandError('The routed face could not be re-located.'));
        final wprobe = FaceProbe.of(src.mesh, fi);
        final n = wprobe.normal;
        final a = wprobe.point + Vec3(p[9], p[10], p[11]);
        final b = wprobe.point + Vec3(p[12], p[13], p[14]);
        final len = (b - a).length;
        if (len < 1e-9) throw const CommandError('The channel collapsed to a point.');
        final u = (b - a) / len;
        final v = n.cross(u).normalized, r = p[0] / 2;
        final up = n * (p[1] * 0.01 + 1e-6);
        final profile = OcctShape.face([
          [
            LineSegment3(a + v * r + up, a - v * r + up),
            LineSegment3(a - v * r + up, a - v * r - n * p[1]),
            LineSegment3(a - v * r - n * p[1], a + v * r - n * p[1]),
            LineSegment3(a + v * r - n * p[1], a + v * r + up),
          ]
        ]);
        return shapeOf(src).subtract(profile.extrude(u * len));
      }(),
    'splitbody' => () {
        final ss = srcs();
        final OcctShape tool;
        if (p[0] == 0) {
          tool = faceOf(d, ss[1]);
        } else if (p[0] == 2) {
          tool = shapeOf(ss[1] as Solid3dEntity);
        } else if (p[0] == 3) {
          final segs = pathSegments(d, ss[1]);
          if (segs == null) throw const CommandError('The splitting curve is gone.');
          final b = shapeOf(ss[0] as Solid3dEntity).mass.bbox;
          final diag = (b.max - b.min).length;
          final wire = OcctShape.wire(segs);
          tool = OcctShape.compound(
              [wire.extrude(Vec3.unitZ * diag), wire.extrude(-Vec3.unitZ * diag)]);
        } else {
          final tsrc = ss[1] as Solid3dEntity;
          final fi = FaceProbe.decode(p, 2).resolve(tsrc.localMesh) ??
              (throw const CommandError('The splitting face could not be re-located.'));
          tool = shapeOf(tsrc).faceAt(fi);
        }
        final parts = shapeOf(ss[0] as Solid3dEntity).split(tool);
        final idx = p[1].round();
        if (idx < 1 || idx > parts.solidCount) {
          throw const CommandError('Split produced fewer parts than before.');
        }
        return parts.solid(idx);
      }(),
    'splitface' => () {
        final ss = srcs();
        final src = ss[0] as Solid3dEntity;
        final fi = FaceProbe.decode(p, 0).resolve(src.localMesh) ??
            (throw const CommandError('The split face could not be re-located.'));
        final loop = pathSegments(d, ss[1]);
        if (loop == null) throw const CommandError('The splitting curve is gone.');
        return shapeOf(src).splitFace(fi, OcctShape.wire(loop), Vec3(p[7], p[8], p[9]));
      }(),
    _ => throw CommandError('Unknown feature "${recipe.op}".'),
  };
}

/// Total member count of an array recipe (params include type, index, id).
int arrayCount(List<double> p) => switch (p[0].round()) {
      0 => (p[3] * p[4] * p[5]).round(),
      _ => p[3].round(),
    };

/// The transform placing array member `params[1]` relative to its source —
/// always relative to the source's own position so member 0 is the identity.
Matrix4 arrayMemberTransform(Drawing d, FeatureRecipe recipe) {
  final p = recipe.params;
  final idx = p[1].round();
  switch (p[0].round()) {
    case 0: // rect: cols rows lvls dx dy dz
      final cols = p[3].round(), rows = p[4].round();
      final col = idx % cols, rem = idx ~/ cols, row = rem % rows, lvl = rem ~/ rows;
      return Matrix4.translation(Vec3(col * p[6], row * p[7], lvl * p[8]));
    case 1: // polar: count cx cy cz fillDeg
      final count = p[3].round(), fill = p[7];
      final c = Vec3(p[4], p[5], p[6]);
      final step = fill.abs() >= 360 ? fill / count : (count > 1 ? fill / (count - 1) : 0.0);
      return Matrix4.rotationAbout(c, Vec3.unitZ, step * idx * math.pi / 180);
    default: // path: count align ax ay az a0 — stations along the path,
      // relative to the anchor (path start at creation) so the array follows
      // the path when it moves; Divide respaces on path edits.
      final path = d[recipe.sources[1]];
      final poly = path == null ? null : pathPolyline(d, path);
      if (poly == null) throw const CommandError('The array path is gone.');
      final count = p[3].round(), align = p[4] != 0;
      final anchor = Vec3(p[5], p[6], p[7]);
      final dist = count > 1 ? pathLength(poly) * idx / (count - 1) : 0.0;
      final (st, tan) = pathStation(poly, dist);
      var t = Matrix4.translation(st - anchor);
      if (align) {
        final da = math.atan2(tan.y, tan.x) - p[8];
        if (da.abs() > 1e-12) {
          t = Matrix4.translation(st - anchor) * Matrix4.rotationAbout(anchor, Vec3.unitZ, da);
        }
      }
      return t;
  }
}

/// The handles of every entity consumed by a feature recipe — these act like
/// Fusion's auto-hidden sketches: still editable directly, but not offered as
/// inputs to new features.
Set<Handle> featureSources(Drawing d) => {
      for (final e in d.allEntities)
        for (final h in featureRecipe(e)?.sources ?? const <Handle>[]) h
    };

final Expando<FeatureUpdater> _updaters = Expando('featureUpdater');

/// Regenerates feature solids when their driving profiles change: after any
/// transaction that touches a recipe's source entities, the solid is rebuilt
/// inside the same undo step. Runs after [ConstraintEnforcer] so
/// constraint-driven profile edits take effect first.
class FeatureUpdater {
  final Drawing drawing;
  bool _busy = false;

  FeatureUpdater._(this.drawing) {
    ConstraintEnforcer.of(drawing); // ensures its hook precedes ours
    drawing.transactionHooks.add(_hook);
  }

  /// The updater for [d], created (and hooked in) on first use.
  static FeatureUpdater of(Drawing d) => _updaters[d] ??= FeatureUpdater._(d);

  void _hook(Transaction tx) {
    if (_busy || !OcctKernel.available) return;
    _busy = true;
    try {
      final featured = [
        for (final e in drawing.allEntities)
          if (e is Solid3dEntity ? featureRecipe(e) != null : featureRecipe(e)?.op == 'array') e
      ]..sort((a, b) => a.handle.value.compareTo(b.handle.value));
      for (final e in featured) {
        final recipe = featureRecipe(e)!;
        // Added in this transaction: it was just built from the recipe.
        if (tx.originalOf(e.handle) == null) continue;
        // tx.touched grows as features regenerate, so dependents chain: a
        // boolean result re-runs when the (hidden) source feature rebuilds.
        if (!recipe.sources.any(tx.touched.contains)) continue;
        if (recipe.sources.any((h) => drawing[h] == null)) continue;
        try {
          if (recipe.op == 'array') {
            // A stale member beyond the (edited) item count removes itself.
            if (recipe.params[1].round() >= arrayCount(recipe.params)) {
              tx.erase(e.handle);
              continue;
            }
            final src = drawing[recipe.sources[0]]!;
            final m = src.transform3(arrayMemberTransform(drawing, recipe)) ??
                (throw CommandError('${src.dxfType} cannot be arrayed.'));
            tx.replace(m.withCommon(withFeatureError(e.common, null)));
            continue;
          }
          tx.replace(
              solidFromShape(regenerate(drawing, recipe), common: withFeatureError(e.common, null))
                  .copyWith(placement: (e as Solid3dEntity).placement));
        } on CommandError catch (err) {
          // Keep the last good solid and mark the feature failed.
          tx.replace(e.withCommon(withFeatureError(e.common, err.message)));
        } on OcctException catch (err) {
          tx.replace(e.withCommon(withFeatureError(e.common, err.message)));
        }
      }
      _syncConsumption(tx);
    } finally {
      _busy = false;
    }
  }

  /// Keeps consumed entities' hidden flag in sync with live recipes: an
  /// entity flagged `feat.used` that is no longer referenced by any feature
  /// is unhidden (e.g. after its consumer is deleted).
  void _syncConsumption(Transaction tx) {
    final used = featureSources(drawing);
    for (final e in List.of(drawing.allEntities)) {
      if (isFeatureConsumed(e) && !used.contains(e.handle)) {
        tx.replace(e.withCommon(withFeatureConsumed(e.common, false)));
      }
    }
  }
}

/// EDITFEATURE: edits the parameters of a feature-based solid and rebuilds it.
Future<void> editFeature(CommandContext ctx) async {
  Entity? e;
  while (e == null) {
    String? kw;
    final pick = await ctx.getEntity('Select a solid feature or [List/Handle]',
        keywords: ['List', 'Handle'], onKeyword: (k) => kw = k);
    if (kw == 'List') {
      var n = 0;
      for (final f in ctx.drawing.allEntities) {
        final r = featureRecipe(f);
        if (r == null) continue;
        // One line per array: later members share the group's params.
        if (r.op == 'array' && r.params.length > 1 && r.params[1] != 0) continue;
        ctx.message('${f.handle.hex}  ${r.op}'
            '${r.op == 'array' ? ' ×${arrayCount(r.params)}' : ''}'
            '${isFeatureConsumed(f) ? '  (consumed)' : ''}'
            '${featureError(f) != null ? '  FAILED: ${featureError(f)}' : ''}');
        n++;
      }
      if (n == 0) ctx.message('No features in the drawing.');
      continue;
    }
    if (kw == 'Handle') {
      final s = await ctx.getString('Enter feature handle');
      if (s == null) return;
      try {
        final f = ctx.drawing[Handle.parse(s)];
        final r = f == null ? null : featureRecipe(f);
        if (r != null && (f is Solid3dEntity || r.op == 'array')) {
          e = f;
        } else {
          ctx.message('No feature with that handle.');
        }
      } on FormatException {
        ctx.message('Invalid handle.');
      }
      continue;
    }
    if (pick == null) return;
    e = pick.$1;
  }
  final recipe = featureRecipe(e);
  if (recipe == null) {
    ctx.message('That entity has no editable feature.');
    return;
  }
  if (recipe.op == 'array') {
    await _editArray(ctx, e, recipe);
    return;
  }
  final solid = e;
  if (solid is! Solid3dEntity) {
    ctx.message('That entity has no editable feature.');
    return;
  }
  List<double> params;
  switch (recipe.op) {
    case 'box' || 'wedge':
      final x = await ctx.getDistance('Specify length', defaultValue: '${recipe.params[0]}');
      if (x == null || x == 0) return;
      final y = await ctx.getDistance('Specify width', defaultValue: '${recipe.params[1]}');
      if (y == null || y == 0) return;
      final z = await ctx.getDistance('Specify height', defaultValue: '${recipe.params[2]}');
      if (z == null || z == 0) return;
      params = [x.abs(), y.abs(), z.abs()];
    case 'cylinder':
      final r = await ctx.getDistance('Specify base radius', defaultValue: '${recipe.params[0]}');
      if (r == null || r <= 0) return;
      final h = await ctx.getDistance('Specify height', defaultValue: '${recipe.params[1]}');
      if (h == null || h == 0) return;
      params = [r, h.abs()];
    case 'cone':
      final r1 = await ctx.getDistance('Specify base radius', defaultValue: '${recipe.params[0]}');
      if (r1 == null || r1 <= 0) return;
      final r2 = await ctx.getDistance('Specify top radius', defaultValue: '${recipe.params[1]}');
      if (r2 == null || r2 < 0) return;
      final h = await ctx.getDistance('Specify height', defaultValue: '${recipe.params[2]}');
      if (h == null || h == 0) return;
      params = [r1, r2, h.abs()];
    case 'sphere':
      final r = await ctx.getDistance('Specify radius', defaultValue: '${recipe.params[0]}');
      if (r == null || r <= 0) return;
      params = [r];
    case 'torus':
      final r = await ctx.getDistance('Specify radius', defaultValue: '${recipe.params[0]}');
      if (r == null || r <= 0) return;
      final t = await ctx.getDistance('Specify tube radius', defaultValue: '${recipe.params[1]}');
      if (t == null || t <= 0 || t >= r) return;
      params = [r, t];
    case 'extrude':
      final dir = Vec3(recipe.params[0], recipe.params[1], recipe.params[2]);
      final h = await ctx.getDistance('Specify height of extrusion', defaultValue: '${dir.length}');
      if (h == null) return;
      if (h.abs() < 1e-12) throw const CommandError('Extrusion height must not be zero.');
      final taper = await ctx.getNumber('Specify angle of taper', defaultValue: '${radToDeg(recipe.params[3])}');
      if (taper == null) return;
      final d = dir.normalized * h;
      params = [d.x, d.y, d.z, degToRad(taper)];
    case 'revolve':
      final a = await ctx.getAngle('Specify angle of revolution', defaultValue: '${radToDeg(recipe.params[6])}');
      if (a == null || a.abs() < 1e-12) return;
      params = [...recipe.params.take(6), a];
    case 'fillet' || 'chamfer':
      final v = await ctx.getDistance(
          'Enter ${recipe.op == 'fillet' ? 'radius' : 'distance'}',
          defaultValue: '${recipe.params[0]}');
      if (v == null || v <= 0) return;
      params = [v, ...recipe.params.skip(1)];
    case 'moveface':
      final base = await ctx.point('Specify base point');
      if (base == null) return;
      final p2 = await ctx.point('Specify second point', base: base);
      if (p2 == null) return;
      final v = p2 - base;
      params = [v.x, v.y, v.z, ...recipe.params.skip(3)];
    case 'draft':
      final a = await ctx.getAngle('Specify draft angle', defaultValue: '${radToDeg(recipe.params[0])}');
      if (a == null || a.abs() < 1e-9) return;
      params = [a, ...recipe.params.skip(1)];
    case 'drill':
      final p = recipe.params;
      final dia = await ctx.getDistance('Specify bit size', defaultValue: '${p[0]}');
      if (dia == null || dia <= 0) return;
      final depth = await ctx.getDistance('Specify drill depth (0 = through)', defaultValue: '${p[1]}');
      if (depth == null || depth < 0) return;
      params = [dia, depth, ...p.skip(2)];
    case 'route':
      final p = recipe.params;
      final dia = await ctx.getDistance('Specify bit size', defaultValue: '${p[0]}');
      if (dia == null || dia <= 0) return;
      final depth = await ctx.getDistance('Specify channel depth', defaultValue: '${p[1]}');
      if (depth == null || depth <= 0) return;
      params = [dia, depth, ...p.skip(2)];
    case 'shell':
      final w = await ctx.getDistance('Enter wall thickness', defaultValue: '${recipe.params[0]}');
      if (w == null || w.abs() < 1e-12) return;
      final top = await ctx.getDistance('Enter top layer thickness', defaultValue: '${recipe.params[1]}');
      if (top == null) return;
      final bottom = await ctx.getDistance('Enter bottom layer thickness', defaultValue: '${recipe.params[2]}');
      if (bottom == null) return;
      params = [w.abs(), top.abs(), bottom.abs()];
    case 'slice':
      final plane = await cutPlane(ctx);
      if (plane == null) return;
      params = [plane.$1.x, plane.$1.y, plane.$1.z, plane.$2.x, plane.$2.y, plane.$2.z, recipe.params[6]];
    default:
      ctx.message('This feature has no editable parameters.');
      return;
  }
  final next = recipe.copyWith(params: params);
  final common = withFeatureRecipe(solid.common, next);
  final shape = _kernel(() => regenerate(ctx.drawing, next));
  ctx.transaction((tx) => tx.replace(solidFromShape(shape, common: common).copyWith(placement: solid.placement)));
  ctx.message('Feature updated.');
}

/// EDITFEATURE for `array` members: re-prompts the shared parameters and
/// rebuilds the whole member group (params live on every member — the array
/// id at params[2] ties them together).
Future<void> _editArray(CommandContext ctx, Entity e, FeatureRecipe recipe) async {
  final p = recipe.params;
  final type = p[0].round();
  final List<double> tp;
  final int count;
  switch (type) {
    case 1: // polar: count cx cy cz fillDeg
      final n = await ctx.getNumber('Enter number of items', defaultValue: '${p[3].round()}');
      if (n == null || n.round() < 1) return;
      final c = await ctx.getPoint('Specify center point of array',
          defaultValue: '${p[4]},${p[5]},${p[6]}');
      final center = c is PointResult ? c.point : Vec3(p[4], p[5], p[6]);
      final f = await ctx.getNumber('Specify the angle to fill (+=ccw, -=cw)', defaultValue: '${p[7]}');
      if (f == null) return;
      count = n.round();
      tp = [count.toDouble(), center.x, center.y, center.z, f];
    case 2: // path: count align ax ay az a0
      final n = await ctx.getNumber('Enter number of items along path', defaultValue: '${p[3].round()}');
      if (n == null || n.round() < 1) return;
      count = n.round();
      tp = [count.toDouble(), ...p.skip(4)];
    default: // rect: cols rows lvls dx dy dz
      final cols = await ctx.getNumber('Enter number of columns', defaultValue: '${p[3].round()}');
      if (cols == null || cols.round() < 1) return;
      final rows = await ctx.getNumber('Enter number of rows', defaultValue: '${p[4].round()}');
      if (rows == null || rows.round() < 1) return;
      final lvls = await ctx.getNumber('Enter number of levels', defaultValue: '${p[5].round()}');
      if (lvls == null || lvls.round() < 1) return;
      final dx = await ctx.getNumber('Specify column spacing', defaultValue: '${p[6]}');
      if (dx == null) return;
      final dy = await ctx.getNumber('Specify row spacing', defaultValue: '${p[7]}');
      if (dy == null) return;
      final dz = await ctx.getNumber('Specify level spacing', defaultValue: '${p[8]}');
      if (dz == null) return;
      count = cols.round() * rows.round() * lvls.round();
      tp = [cols, rows, lvls, dx, dy, dz];
  }
  final d = ctx.drawing;
  final members = [
    for (final f in d.allEntities)
      if (featureRecipe(f)?.op == 'array' &&
          featureRecipe(f)!.params.length > 2 &&
          featureRecipe(f)!.params[2] == p[2])
        f
  ];
  final byIdx = <int, List<Entity>>{};
  for (final m in members) {
    byIdx.putIfAbsent(featureRecipe(m)!.params[1].round(), () => []).add(m);
  }
  final oldCount = byIdx.isEmpty ? 0 : byIdx.keys.reduce(math.max) + 1;
  ctx.transaction((tx) {
    for (var j = 0; j < count; j++) {
      final covered = <Handle>{};
      for (final m in byIdx[j] ?? const <Entity>[]) {
        final r = featureRecipe(m)!;
        final next = r.copyWith(params: [r.params[0], r.params[1], r.params[2], ...tp]);
        covered.add(r.sources[0]);
        final built = d[r.sources[0]]?.transform3(arrayMemberTransform(d, next));
        tx.replace(built == null
            ? m.withCommon(withFeatureRecipe(m.common, next))
            : built.withCommon(withFeatureError(withFeatureRecipe(m.common, next), null)));
      }
      // Spawn members for sources that had none at this station (grown count).
      for (final sh in {for (final m in members) featureRecipe(m)!.sources[0]}) {
        if (covered.contains(sh)) continue;
        final src = d[sh];
        if (src == null) continue;
        final nr = FeatureRecipe(
            'array', [sh, ...recipe.sources.skip(1)], [type.toDouble(), j.toDouble(), p[2], ...tp]);
        final built = src.transform3(arrayMemberTransform(d, nr));
        if (built == null) continue;
        tx.add(
            built.withCommon(withFeatureRecipe(
                withFeatureConsumed(built.common, false)
                    .copyWith(handle: Handle.none, owner: Handle.none, invisible: false),
                nr)),
            owner: e.owner);
      }
    }
    for (var j = count; j < oldCount; j++) {
      for (final m in byIdx[j] ?? const <Entity>[]) {
        tx.erase(m.handle);
      }
    }
  });
  ctx.message('Feature updated.');
}

T _kernel<T>(T Function() body) {
  if (!OcctKernel.available) throw const CommandError('OpenCascade kernel is not available on this platform.');
  try {
    return body();
  } catch (e) {
    throw CommandError('$e');
  }
}
