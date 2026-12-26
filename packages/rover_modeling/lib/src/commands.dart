import 'dart:math' as math;

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_occt/rover_occt.dart';

import 'convert.dart';
import 'features.dart';
import 'exchange.dart';

void registerModelingCommands(CommandRegistry r) {
  for (final (name, body, desc) in [
    ('REGION', region, 'Converts closed objects to regions'),
    ('BOX', box, 'Creates a 3D solid box'),
    ('CYLINDER', cylinder, 'Creates a 3D solid cylinder'),
    ('CONE', cone, 'Creates a 3D solid cone'),
    ('SPHERE', sphere, 'Creates a 3D solid sphere'),
    ('TORUS', torus, 'Creates a 3D solid torus'),
    ('WEDGE', wedge, 'Creates a 3D solid wedge'),
    ('EXTRUDE', extrude, 'Extrudes closed profiles into solids'),
    ('REVOLVE', revolve, 'Revolves closed profiles about an axis into solids'),
    ('SWEEP', sweep, 'Sweeps a closed profile along a path curve'),
    ('LOFT', loft, 'Lofts a solid through cross sections'),
    ('SHELL', shell, 'Hollows a solid or closed 2D profile, leaving walls of a given thickness'),
    ('SLICE', slice, 'Cuts solids with a plane'),
    ('SPLITBODY', splitBody, 'Splits solids along a face or 2D profile'),
    ('SPLITFACE', splitFace, 'Splits a solid face along a curve'),
    ('SECTION', section, 'Creates a region where a plane cuts solids'),
    ('SECTIONPLANE', sectionPlane, 'Adds a live clip plane to 3D views'),
    ('FLATSHOT', flatshot, 'Projects solids to a flat 2D block in the current view'),
    ('UNION', (CommandContext c) => booleanCommand(c, BooleanOp.union), 'Combines solids or regions'),
    ('SUBTRACT', (CommandContext c) => booleanCommand(c, BooleanOp.subtract), 'Subtracts solids or regions'),
    ('INTERSECT', (CommandContext c) => booleanCommand(c, BooleanOp.intersect), 'Keeps the overlap of solids or regions'),
    ('MOVEFACE', moveFace, 'Moves faces of a solid along their normals'),
    ('DRAFTFACE', draftFace, 'Tapers faces of a solid about a neutral plane'),
    ('MITRE', mitre, 'Chop-saw cut: snap to a corner or edge, nudge, set the angle'),
    ('DRILLPRESS', drillPress, 'Drill a bit- or thread-sized hole into a face'),
    ('ROUTER', router, 'Route a flat-bottom channel across a face'),
    ('JOINFACES', joinFaces, 'Joins coplanar faces of a solid into one face'),
    ('EDITFEATURE', editFeature, 'Edits the parameters of a feature-based solid'),
    ('FILLETEDGE', (CommandContext c) => edgeCommand(c, chamfer: false), 'Rounds solid edges'),
    ('CHAMFEREDGE', (CommandContext c) => edgeCommand(c, chamfer: true), 'Bevels solid edges'),
    ('MASSPROP', massprop, 'Reports mass properties of solids and regions'),
    ('STLOUT', stlout, 'Exports solids and meshes to STL'),
    ('EXPORT3D', export3d, 'Exports solids to STEP, IGES, STL, 3MF, or OpenSCAD'),
    ('IMPORT3D', import3d, 'Imports STEP, IGES, STL, 3MF, SAT, F3D, or SCAD files'),
    ('ALIGN', align, 'Moves and rotates objects to mate a face, edge, or point to another object'),
    ('ARRAY', array, 'Creates a rectangular, polar, or path array'),
  ]) {
    r.register(CommandDef(name, body, description: desc, group: '3D'));
  }
  r
    ..alias('AL', 'ALIGN')
    ..alias('REG', 'REGION')
    ..alias('EXT', 'EXTRUDE')
    ..alias('REV', 'REVOLVE')
    ..alias('UNI', 'UNION')
    ..alias('SU', 'SUBTRACT')
    ..alias('IN', 'INTERSECT')
    ..alias('CYL', 'CYLINDER')
    ..alias('TOR', 'TORUS')
    ..alias('WE', 'WEDGE')
    ..alias('F3D', 'FILLETEDGE')
    ..alias('SL', 'SLICE')
    ..alias('SEC', 'SECTION')
    ..alias('SPLANE', 'SECTIONPLANE')
    ..alias('AR', 'ARRAY')
    ..alias('DFT', 'DRAFTFACE')
    ..alias('DP', 'DRILLPRESS')
    ..alias('MIT', 'MITRE')
    ..alias('RTR', 'ROUTER')
    ..alias('STEPOUT', 'EXPORT3D');
}

void _requireKernel() {
  if (!OcctKernel.available) throw const CommandError('The 3D kernel (OpenCascade) is not available in this build.');
}

T _kernel<T>(T Function() f) {
  _requireKernel();
  try {
    return f();
  } on OcctException catch (e) {
    throw CommandError(e.message);
  }
}

void _addSolid(CommandContext ctx, OcctShape shape, {FeatureRecipe? recipe, Matrix4? placement}) =>
    ctx.add(solidFromShape(shape, common: withFeatureRecipe(ctx.newCommon(), recipe)).copyWith(placement: placement ?? Matrix4.identity()));

/// The closed loops a 2D object contributes to a region/2D boolean, or null
/// when the object has no closed outline.
List<Polyline2>? _regionLoops(Entity e) => switch (e) {
      RegionEntity(:final loops) => loops,
      CircleEntity(:final center, :final radius) =>
        [Polyline2([PolyVertex(center.xy + Vec2(radius, 0), 1), PolyVertex(center.xy - Vec2(radius, 0), 1)], closed: true)],
      LwPolylineEntity() when e.closed && e.vertices.length >= 3 => [e.polyline],
      EllipseEntity(:final ellipse) when ellipse.isFull =>
        [Polyline2.fromPoints(ellipse.tessellate(ellipse.majorAxis.length * 1e-3)..removeLast(), closed: true)],
      SplineEntity() when e.curves.isNotEmpty && e.curves.first.isClosed => [
          Polyline2.fromPoints(e.curves.first.tessellate((e.bbox.width + e.bbox.height) * 1e-3)..removeLast(), closed: true)
        ],
      _ => null,
    };

/// The drawing plane an entity's loops live in.
Frame3 _regionFrame(Entity e) => e is RegionEntity ? e.frame : Frame3.world;

Future<void> region(CommandContext ctx) async {
  final sel = await ctx.getSelection();
  final made = <Entity>[];
  final used = <Entity>[];
  for (final e in sel) {
    final loops = e is RegionEntity ? null : _regionLoops(e);
    if (loops == null) continue;
    final l = loops.single;
    made.add(RegionEntity([l.signedArea < 0 ? l.reversed() : l], common: e.common.copyWith(handle: Handle.none, owner: Handle.none)));
    used.add(e);
  }
  if (made.isEmpty) throw const CommandError('No closed objects selected (circles, closed polylines, ellipses, splines).');
  ctx.transaction((tx) {
    for (final e in used) {
      tx.erase(e.handle);
    }
    for (final r in made) {
      tx.add(r, owner: ctx.session.space);
    }
  });
  ctx.message('${made.length} region(s) created.');
}

Future<double> _height(CommandContext ctx, Vec3 base, String prompt, {double? defaultValue}) async {
  final h = await ctx.getDistance(prompt, base: base, defaultValue: defaultValue == null ? null : '$defaultValue');
  if (h == null) throw const CommandCancelled();
  if (h == 0) throw const CommandError('Height must not be zero.');
  return h;
}

Future<void> box(CommandContext ctx) async {
  _requireKernel();
  final a = await ctx.point('Specify first corner');
  if (a == null) return;
  final ua = ctx.uv(a);
  final r = await ctx.getPoint('Specify other corner or [Cube/Length]', keywords: ['Cube', 'Length'],
      preview: (c) => ctx.previewFromUcs([Polyline2.fromPoints([ua, Vec2(ctx.uv(c).x, ua.y), ctx.uv(c), Vec2(ua.x, ctx.uv(c).y)], closed: true)]));
  late Vec2 b;
  double? h;
  switch (r) {
    case PointResult(:final point):
      b = ctx.uv(point);
    case KeywordResult(keyword: 'Cube'):
      final len = await ctx.getDistance('Specify length', base: a);
      if (len == null) return;
      b = ua + Vec2(len, len);
      h = len;
    case KeywordResult():
      final len = await ctx.getDistance('Specify length', base: a);
      if (len == null || len == 0) return;
      final wid = await ctx.getDistance('Specify width', base: a);
      if (wid == null || wid == 0) return;
      b = ua + Vec2(len, wid);
    default:
      return;
  }
  if ((b.x - ua.x).abs() < 1e-12 || (b.y - ua.y).abs() < 1e-12) throw const CommandError('Box needs a width and depth.');
  h ??= await _height(ctx, a, 'Specify height');
  final lo = Vec3(math.min(ua.x, b.x), math.min(ua.y, b.y), ctx.toUcs(a).z + math.min(0, h));
  final dx = (b.x - ua.x).abs(), dy = (b.y - ua.y).abs(), dz = h.abs();
  FeatureUpdater.of(ctx.drawing);
  _addSolid(ctx, _kernel(() => OcctShape.box(Vec3.zero, dx, dy, dz)),
      recipe: FeatureRecipe('box', const [], [dx, dy, dz]),
      placement: Frame3(ctx.ucs.toWorld(lo), ctx.ucs.xAxis, ctx.ucs.yAxis).toWorldMatrix);
}

Future<void> cylinder(CommandContext ctx) async {
  _requireKernel();
  final c = await ctx.point('Specify center point of base');
  if (c == null) return;
  final uc = ctx.uv(c);
  final r = await ctx.getDistance('Specify base radius',
      base: c, preview: (p) => ctx.previewFromUcs([Circle2(uc, ctx.uv(p).distanceTo(uc))]));
  if (r == null || r <= 0) return;
  final h = await _height(ctx, c, 'Specify height');
  FeatureUpdater.of(ctx.drawing);
  _addSolid(ctx, _kernel(() => OcctShape.cylinder(Vec3.zero, r, h.abs())),
      recipe: FeatureRecipe('cylinder', const [], [r, h.abs()]),
      placement: Frame3.fromNormal(ctx.ucs.zAxis, c + ctx.ucs.zAxis * math.min(0, h)).toWorldMatrix);
}

Future<void> cone(CommandContext ctx) async {
  _requireKernel();
  final c = await ctx.point('Specify center point of base');
  if (c == null) return;
  final uc = ctx.uv(c);
  final r = await ctx.getDistance('Specify base radius',
      base: c, preview: (p) => ctx.previewFromUcs([Circle2(uc, ctx.uv(p).distanceTo(uc))]));
  if (r == null || r <= 0) return;
  var top = 0.0;
  final k = await ctx.getKeyword('Specify height or [Top radius]', ['Height', 'Top'], defaultKeyword: 'Height');
  if (k == 'Top') top = await ctx.getDistance('Specify top radius', defaultValue: '0') ?? 0;
  final h = await _height(ctx, c, 'Specify height');
  final z = ctx.ucs.zAxis;
  final r1 = h > 0 ? r : top, r2 = h > 0 ? top : r;
  FeatureUpdater.of(ctx.drawing);
  _addSolid(ctx, _kernel(() => OcctShape.cone(Vec3.zero, r1, r2, h.abs())),
      recipe: FeatureRecipe('cone', const [], [r1, r2, h.abs()]),
      placement: Frame3.fromNormal(z, c + z * math.min(0, h)).toWorldMatrix);
}

Future<void> sphere(CommandContext ctx) async {
  _requireKernel();
  final c = await ctx.point('Specify center point');
  if (c == null) return;
  final uc = ctx.uv(c);
  final r = await ctx.getDistance('Specify radius',
      base: c, preview: (p) => ctx.previewFromUcs([Circle2(uc, ctx.uv(p).distanceTo(uc))]));
  if (r == null || r <= 0) return;
  FeatureUpdater.of(ctx.drawing);
  _addSolid(ctx, _kernel(() => OcctShape.sphere(Vec3.zero, r)),
      recipe: FeatureRecipe('sphere', const [], [r]), placement: Matrix4.translation(c));
}

Future<void> torus(CommandContext ctx) async {
  _requireKernel();
  final c = await ctx.point('Specify center point');
  if (c == null) return;
  final uc = ctx.uv(c);
  final r = await ctx.getDistance('Specify radius',
      base: c, preview: (p) => ctx.previewFromUcs([Circle2(uc, ctx.uv(p).distanceTo(uc))]));
  if (r == null || r <= 0) return;
  final t = await ctx.getDistance('Specify tube radius');
  if (t == null || t <= 0) return;
  if (t >= r) throw const CommandError('Tube radius must be smaller than the torus radius.');
  FeatureUpdater.of(ctx.drawing);
  _addSolid(ctx, _kernel(() => OcctShape.torus(Vec3.zero, r, t)),
      recipe: FeatureRecipe('torus', const [], [r, t]),
      placement: Frame3.fromNormal(ctx.ucs.zAxis, c).toWorldMatrix);
}

Future<void> wedge(CommandContext ctx) async {
  _requireKernel();
  final a = await ctx.point('Specify first corner');
  if (a == null) return;
  final ua = ctx.uv(a);
  final b = await ctx.point('Specify other corner',
      preview: (c) => ctx.previewFromUcs([Polyline2.fromPoints([ua, Vec2(ctx.uv(c).x, ua.y), ctx.uv(c), Vec2(ua.x, ctx.uv(c).y)], closed: true)]));
  if (b == null) return;
  final ub = ctx.uv(b);
  final h = await _height(ctx, a, 'Specify height');
  final lo = Vec3(math.min(ua.x, ub.x), math.min(ua.y, ub.y), ctx.toUcs(a).z + math.min(0, h));
  final dx = (ub.x - ua.x).abs(), dy = (ub.y - ua.y).abs(), dz = h.abs();
  FeatureUpdater.of(ctx.drawing);
  _addSolid(ctx, _kernel(() => OcctShape.wedge(Vec3.zero, dx, dy, dz)),
      recipe: FeatureRecipe('wedge', const [], [dx, dy, dz]),
      placement: Frame3(ctx.ucs.toWorld(lo), ctx.ucs.xAxis, ctx.ucs.yAxis).toWorldMatrix);
}

Future<List<Entity>> _profiles(CommandContext ctx, String message) async {
  final consumed = featureSources(ctx.drawing);
  final sel = [
    for (final e in await ctx.getSelection(message: message))
      if (profileLoops(ctx.drawing, e) != null && !consumed.contains(e.handle)) e
  ];
  if (sel.isEmpty) throw const CommandError('Select closed profiles (circles, closed polylines, ellipses, splines, regions, text).');
  return sel;
}

Future<void> extrude(CommandContext ctx) async {
  _requireKernel();
  final profiles = await _profiles(ctx, 'Select objects to extrude');
  var taper = 0.0;
  Vec3? direction;
  while (true) {
    final r = await ctx.getDistanceOrKeyword('Specify height of extrusion or [Direction/Taper angle]',
        keywords: ['Direction', 'Taper'], base: profiles.first.bbox.center.toVec3());
    switch (r) {
      case ValueResult(:final value):
        direction = ctx.ucs.zAxis * value;
      case KeywordResult(keyword: 'Taper'):
        taper = degToRad(await ctx.getNumber('Specify angle of taper', defaultValue: '0') ?? 0);
        continue;
      case KeywordResult(keyword: 'Direction'):
        final a = await ctx.point('Specify start point of direction');
        if (a == null) return;
        final b = await ctx.point('Specify end point of direction', base: a);
        if (b == null) return;
        direction = b - a;
      default:
        return;
    }
    break;
  }
  if (direction.length < 1e-12) throw const CommandError('Extrusion height must not be zero.');
  FeatureUpdater.of(ctx.drawing);
  final params = [direction.x, direction.y, direction.z, taper];
  final solids = _kernel(() => [
        for (final p in profiles)
          solidFromShape(faceOf(ctx.drawing, p).extrude(direction!, taper: taper),
              common: withFeatureRecipe(p.common.copyWith(handle: Handle.none, owner: Handle.none), FeatureRecipe('extrude', [p.handle], params)))
      ]);
  ctx.transaction((tx) {
    for (final s in solids) {
      tx.add(s, owner: ctx.session.space);
    }
  });
  ctx.message('${solids.length} solid(s) created.');
}

Future<void> revolve(CommandContext ctx) async {
  _requireKernel();
  final profiles = await _profiles(ctx, 'Select objects to revolve');
  final a = await ctx.point('Specify axis start point');
  if (a == null) return;
  final b = await ctx.point('Specify axis endpoint', base: a, preview: (c) => [Line2(a.xy, c.xy)]);
  if (b == null || b.equals(a)) return;
  final angle = await ctx.getAngle('Specify angle of revolution', defaultValue: '360') ?? 2 * math.pi;
  final sweep = angle.abs() < 1e-9 ? 2 * math.pi : angle;
  FeatureUpdater.of(ctx.drawing);
  final d = b - a;
  final solids = _kernel(() => [
        for (final p in profiles)
          solidFromShape(faceOf(ctx.drawing, p).revolve(a, d, sweep),
              common: withFeatureRecipe(p.common.copyWith(handle: Handle.none, owner: Handle.none), FeatureRecipe('revolve', [p.handle], [a.x, a.y, a.z, d.x, d.y, d.z, sweep])))
      ]);
  ctx.transaction((tx) {
    for (final s in solids) {
      tx.add(s, owner: ctx.session.space);
    }
  });
}

RegionOp _regionOp(BooleanOp op) => switch (op) { BooleanOp.union => RegionOp.union, BooleanOp.subtract => RegionOp.subtract, BooleanOp.intersect => RegionOp.intersect };

bool _sameFrame(Frame3 a, Frame3 b) => a.origin.equals(b.origin, 1e-9) && a.xAxis.equals(b.xAxis, 1e-9) && a.yAxis.equals(b.yAxis, 1e-9);

/// Records a consuming solid feature: flags [src] consumed (hidden) and adds
/// the result entity carrying [recipe]. [placement] should be the source's
/// when [shape] is in brep-local space, or identity for world-space shapes.
void _commitFeature(CommandContext ctx, Transaction tx, Solid3dEntity src, OcctShape shape,
    FeatureRecipe recipe, {Matrix4? placement}) {
  tx.replace(src.withCommon(withFeatureConsumed(src.common, true)));
  tx.add(
      solidFromShape(shape,
              common: withFeatureRecipe(src.common, recipe)
                  .copyWith(handle: Handle.none, owner: Handle.none, invisible: false))
          .copyWith(placement: placement ?? Matrix4.identity()),
      owner: ctx.session.space);
}

Future<void> booleanCommand(CommandContext ctx, BooleanOp op) async {
  final List<Entity> first;
  List<Entity> second;
  if (op == BooleanOp.subtract) {
    first = await ctx.getSelection(message: 'Select objects to subtract from');
    if (first.isEmpty) return;
    second = await ctx.getSelection(
        message: 'Select objects to subtract', usePickfirst: false, exclude: {for (final e in first) e.handle});
    second = second.where((e) => !first.contains(e)).toList();
    if (second.isEmpty) {
      ctx.message('Nothing selected to subtract.');
      return;
    }
  } else {
    first = await ctx.getSelection(message: 'Select objects');
    second = const [];
  }
  final all = [...first, ...second];
  final solids = all.whereType<Solid3dEntity>().toList();
  final regions = all.where((e) => _regionLoops(e) != null).toList();
  if (solids.length + regions.length != all.length || all.isEmpty) {
    throw const CommandError('Only solids, regions, or closed objects can be combined.');
  }
  if (solids.isNotEmpty && regions.isNotEmpty) throw const CommandError('Solids and 2D objects cannot be combined with each other.');
  if (op != BooleanOp.subtract && all.length < 2) throw const CommandError('Select at least two objects.');

  Entity? result;
  if (regions.isNotEmpty) {
    final frame = _regionFrame(regions.first);
    if (!regions.every((r) => _sameFrame(_regionFrame(r), frame))) throw const CommandError('Objects must lie in the same plane.');
    List<Polyline2> loopsOf(Iterable<Entity> es) => [for (final e in es) ..._regionLoops(e)!];
    List<Polyline2> acc;
    if (op == BooleanOp.subtract) {
      acc = regionBoolean(loopsOf(first), loopsOf(second), RegionOp.subtract);
    } else {
      acc = loopsOf(first.take(1));
      for (final e in first.skip(1)) {
        acc = regionBoolean(acc, _regionLoops(e)!, _regionOp(op));
      }
    }
    if (acc.isEmpty) {
      ctx.transaction((tx) {
        for (final e in all) {
          tx.erase(e.handle);
        }
      });
      ctx.message('Result is empty; objects deleted.');
      return;
    }
    result = RegionEntity(acc, frame: frame, common: first.first.common);
  } else {
    final combined = _kernel(() {
      var shape = shapeOf(first.first as Solid3dEntity);
      final others = op == BooleanOp.subtract ? second : first.skip(1);
      if (op == BooleanOp.subtract) {
        for (final s in first.skip(1).cast<Solid3dEntity>()) {
          shape = shape.union(shapeOf(s));
        }
      }
      for (final s in others.cast<Solid3dEntity>()) {
        shape = shape.boolean(shapeOf(s), op);
      }
      return shape.solidCount == 0 ? null : shape;
    });
    if (combined == null) {
      ctx.transaction((tx) {
        for (final e in all) {
          tx.erase(e.handle);
        }
      });
      ctx.message('Result is empty; objects deleted.');
      return;
    }
    // The result is a new feature entity; the source solids stay in the
    // drawing flagged consumed (hidden) so the feature can regenerate.
    final recipe = FeatureRecipe(
        switch (op) {
          BooleanOp.union => 'union',
          BooleanOp.intersect => 'intersect',
          BooleanOp.subtract => 'subtract',
        },
        [for (final e in all) e.handle],
        op == BooleanOp.subtract ? [first.length.toDouble()] : const []);
    ctx.transaction((tx) {
      for (final e in all) {
        tx.replace(e.withCommon(withFeatureConsumed(e.common, true)));
      }
      tx.add(
          solidFromShape(combined,
              common: withFeatureRecipe(first.first.common, recipe)
                  .copyWith(handle: Handle.none, owner: Handle.none, invisible: false)),
          owner: ctx.session.space);
    });
    return;
  }
  ctx.transaction((tx) {
    for (final e in all.skip(1)) {
      tx.erase(e.handle);
    }
    tx.replace(result!);
  });
}

/// ALIGN: snap the selected objects onto another object by mating a
/// picked face, edge, or point to a target face, edge, or point.
Future<void> align(CommandContext ctx) async {
  final objs = await ctx.getSelection(message: 'Select objects to align');
  if (objs.isEmpty) return;
  final set = {for (final e in objs) e.handle};
  double tol() => ctx.settings.pickboxPixels * ctx.session.pixelSize;
  (Entity, AlignFeature)? src;
  while (src == null) {
    final r = await ctx.getPoint('Select a face, edge or point on the objects to move');
    if (r is! PointResult) return;
    src = ctx.session.featureAt(r.point.xy, tol());
    if (src == null) {
      ctx.message('No feature found.');
    } else if (!set.contains(src.$1.handle)) {
      src = null;
      ctx.message('Pick a feature on the objects to move.');
    }
  }
  var flip = false;
  AlignFeature? dst;
  while (dst == null) {
    final r = await ctx.getPoint('Select the target face, edge or point', keywords: const ['Flip']);
    switch (r) {
      case KeywordResult(keyword: 'Flip'):
        flip = !flip;
        ctx.message(flip ? 'Alignment flipped (use again to undo).' : 'Alignment unflipped.');
      case PointResult(:final point):
        dst = ctx.session.featureAt(point.xy, tol())?.$2 ?? AlignFeature(point: point);
      default:
        return;
    }
  }
  final m = alignTransform(src.$2, dst, flip: flip);
  ctx.transaction((tx) {
    for (final e in objs) {
      final t = e.transform3(m);
      if (t != null) tx.replace(t);
    }
  });
}

/// The solid and 1-based B-rep edge index of the edge nearest [p].
(Solid3dEntity, int)? pickSolidEdge(Drawing d, Vec2 p, double tolerance, {Handle? space}) {
  (Solid3dEntity, int)? best;
  var bd = tolerance;
  for (final e in d.query(BBox2.around(p, tolerance), space: space)) {
    if (e is! Solid3dEntity || e.edgeIds.isEmpty) continue;
    final curves = e.curves;
    for (var i = 0; i < curves.length && i < e.edgeIds.length; i++) {
      final dist = curves[i].distanceTo(p);
      if (dist <= bd) {
        bd = dist;
        best = (e, e.edgeIds[i]);
      }
    }
  }
  return best;
}

/// The solid, 1-based B-rep face index, hit point and normal of the face
/// under [p], cast down the -Z axis (top view), or `null`.
(Solid3dEntity, int, Vec3, Vec3)? pickSolidFace(Drawing d, Vec2 p, double tolerance, {Handle? space}) {
  (Solid3dEntity, int, Vec3, Vec3)? best;
  var bt = double.infinity;
  for (final e in d.query(BBox2.around(p, tolerance), space: space)) {
    if (e is! Solid3dEntity || !isSelectable(d, e)) continue;
    final mesh = e.mesh;
    if (mesh.faceIds.isEmpty) continue;
    final ray = Ray3(Vec3(p.x, p.y, mesh.bbox.max.z + 1), const Vec3(0, 0, -1));
    for (var t = 0; t < mesh.triangleCount; t++) {
      final (a, b, c) = mesh.triangle(t);
      final hit = ray.hitTriangle(a, b, c);
      if (hit != null && hit < bt) {
        bt = hit;
        best = (e, mesh.faceIds[t], ray.at(hit), (b - a).cross(c - a).normalized);
      }
    }
  }
  return best;
}

/// Picks faces of one solid until Enter: the solid and its 1-based B-rep
/// face ids, or null when nothing was picked.
Future<(Solid3dEntity, List<int>)?> _pickFaces(CommandContext ctx, String first, String more) async {
  double tol() => ctx.settings.pickboxPixels * ctx.session.pixelSize;
  Solid3dEntity? solid;
  final faces = <int>{};
  while (true) {
    final r = await ctx.getPoint(faces.isEmpty ? first : more);
    if (r is! PointResult) break;
    final hit = ctx.session.facePicker?.call(r.point.xy, tol()) ??
        pickSolidFace(ctx.drawing, r.point.xy, tol(), space: ctx.session.space);
    if (hit == null) {
      ctx.message('No solid face found.');
      continue;
    }
    if (solid != null && hit.$1.handle != solid.handle) {
      ctx.message('Faces must belong to the same solid.');
      continue;
    }
    solid = hit.$1;
    faces.add(hit.$2);
    ctx.message('${faces.length} face(s) selected.');
  }
  return solid == null || faces.isEmpty ? null : (solid, faces.toList());
}

/// MOVEFACE: moves picked faces of a solid along their normals, like the
/// push/pull direct edit.
Future<void> moveFace(CommandContext ctx) async {
  _requireKernel();
  final pick = await _pickFaces(ctx, 'Select a face', 'Select a face <done>');
  if (pick == null) return;
  final (s, faceList) = pick;
  final faces = faceList.toSet();
  final base = await ctx.point('Specify base point');
  if (base == null) return;
  final p2 = await ctx.point('Specify second point', base: base);
  if (p2 == null) return;
  final shape = _kernel(() => OcctShape.fromBrep(s.brep).moveFaces(faces.toList(), p2 - base));
  final v = p2 - base;
  final recipe = FeatureRecipe('moveface', [s.handle],
      [v.x, v.y, v.z, faces.length.toDouble(), for (final f in faces) ...FaceProbe.of(s.localMesh, f).encode()]);
  ctx.transaction((tx) => _commitFeature(ctx, tx, s, shape, recipe, placement: s.placement));
  ctx.message('${faces.length} face(s) moved.');
}

/// JOINFACES: merges picked coplanar faces of a solid into a single face,
/// like the face-merge tools in other modelers. Useful after importing
/// mesh-derived solids whose surfaces arrive split into fragments.
Future<void> joinFaces(CommandContext ctx) async {
  _requireKernel();
  final pick = await _pickFaces(ctx, 'Select a face to join', 'Select another face <done>');
  final solid = pick?.$1;
  final faces = pick?.$2.toSet() ?? {};
  if (solid == null || faces.length < 2) {
    if (faces.isNotEmpty) ctx.message('Select at least two faces to join.');
    return;
  }
  final s = solid;
  final coplanarity = s.mesh.bbox.diagonal * 1e-5;
  final shape = _kernel(() => OcctShape.fromBrep(s.brep).joinFaces(faces.toList(), tolerance: coplanarity));
  final recipe = FeatureRecipe('joinfaces', [s.handle],
      [coplanarity, faces.length.toDouble(), for (final f in faces) ...FaceProbe.of(s.localMesh, f).encode()]);
  ctx.transaction((tx) => _commitFeature(ctx, tx, s, shape, recipe, placement: s.placement));
  ctx.message('${faces.length} face(s) joined.');
}

/// DRAFTFACE: tapers picked faces by an angle about a neutral plane
/// perpendicular to a pull direction — the mold-draft edit. The face keeps
/// its trace where it crosses the neutral plane and narrows along the pull.
Future<void> draftFace(CommandContext ctx) async {
  _requireKernel();
  final pick = await _pickFaces(ctx, 'Select a face to draft', 'Select another face <done>');
  if (pick == null) return;
  final (s, ids) = pick;
  final r = await ctx.getPoint('Specify pull direction [Xaxis/Yaxis/Zaxis/2points] <Zaxis>',
      keywords: ['Xaxis', 'Yaxis', 'Zaxis', '2points']);
  Vec3? dir;
  switch (r) {
    case NoneResult():
      dir = ctx.ucs.zAxis;
    case KeywordResult(keyword: 'Xaxis'):
      dir = ctx.ucs.xAxis;
    case KeywordResult(keyword: 'Yaxis'):
      dir = ctx.ucs.yAxis;
    case KeywordResult(keyword: 'Zaxis'):
      dir = ctx.ucs.zAxis;
    case KeywordResult(keyword: '2points'):
      final p1 = await ctx.point('Specify first point of pull direction');
      if (p1 == null) return;
      dir = await _dirTo(ctx, p1);
    case PointResult(:final point):
      dir = await _dirTo(ctx, point);
    default:
      return;
  }
  if (dir == null) return;
  if (dir.length < 1e-12) throw const CommandError('Those points do not define a pull direction.');
  dir = dir.normalized;
  // The neutral plane anchors at a point on the first picked face by default;
  // the recipe stores its signed distance along the pull direction so the
  // plane tracks the face across upstream edits.
  final facePt = FaceProbe.of(s.mesh, ids[0]).point;
  final np = await ctx.getPoint('Specify point on neutral plane <face point>',
      defaultValue: '${facePt.x},${facePt.y},${facePt.z}');
  final neutral = np is PointResult ? np.point : facePt;
  final angle = await ctx.getAngle('Specify draft angle', defaultValue: '10');
  if (angle == null || angle.abs() < 1e-9) return;
  final d = (neutral - facePt).dot(dir);
  final shape = _kernel(() => shapeOf(s).draftFaces(ids, dir!, angle, neutral));
  final recipe = FeatureRecipe('draft', [s.handle], [
    angle, dir.x, dir.y, dir.z, d, ids.length.toDouble(),
    for (final f in ids) ...FaceProbe.of(s.localMesh, f).encode(),
  ]);
  ctx.transaction((tx) => _commitFeature(ctx, tx, s, shape, recipe));
  ctx.message('${ids.length} face(s) drafted.');
}

Future<Vec3?> _dirTo(CommandContext ctx, Vec3 p1) async {
  final p2 = await ctx.point('Specify second point of pull direction', base: p1);
  return p2 == null ? null : p2 - p1;
}

/// The closest point to [p] on [poly] (measured in XY), snapped to an end
/// vertex when within [tol], plus the segment's 3D tangent there.
(Vec3 pos, Vec3 tangent) _snapToPolyline(List<Vec3> poly, Vec2 p, double tol) {
  var pos = poly.first;
  var tan = poly.length > 1 ? poly[1] - poly[0] : Vec3.unitX;
  var best = (pos.xy - p).length;
  for (var i = 0; i + 1 < poly.length; i++) {
    final a = poly[i], b = poly[i + 1];
    final ab = b.xy - a.xy;
    final t = ab.length < 1e-12 ? 0.0 : ((p - a.xy).dot(ab) / ab.dot(ab)).clamp(0.0, 1.0);
    final q = a + (b - a) * t;
    final d = (q.xy - p).length;
    if (d < best) {
      best = d;
      pos = q;
      tan = b - a;
    }
  }
  if ((poly.first.xy - p).length <= tol) pos = poly.first;
  if ((poly.last.xy - p).length <= tol) pos = poly.last;
  return (pos, tan);
}

/// MITRE: a virtual chop saw. Pick the work face, snap the blade to a
/// corner or edge of it, nudge it into place, set the cut angle — the saw
/// cuts straight through and the offcut drops away.
Future<void> mitre(CommandContext ctx) async {
  _requireKernel();
  double tol() => ctx.settings.pickboxPixels * ctx.session.pixelSize;
  final fr = await ctx.getPoint('Select a face to mitre', directDistance: false);
  if (fr is! PointResult) return;
  final face = ctx.session.facePicker?.call(fr.point.xy, tol()) ??
      pickSolidFace(ctx.drawing, fr.point.xy, tol(), space: ctx.session.space);
  if (face == null) {
    ctx.message('No solid face found.');
    return;
  }
  final (s, fi, _, n) = face;
  final er = await ctx.getPoint('Select a corner or edge', directDistance: false);
  if (er is! PointResult) return;
  final eh = ctx.session.edgePicker?.call(er.point.xy, tol()) ??
      pickSolidEdge(ctx.drawing, er.point.xy, tol(), space: ctx.session.space);
  if (eh == null || eh.$1.handle != s.handle) throw const CommandError('Pick an edge of the same solid.');
  final ei = s.edgeIds.indexOf(eh.$2);
  if (ei < 0 || ei >= s.mesh.edges.length) return;
  var (pos, tan) = _snapToPolyline(s.mesh.edges[ei], er.point.xy, tol());
  // The angle is measured against the edge's direction as seen on the face.
  tan = tan - n * tan.dot(n);
  if (tan.length < 1e-12) throw const CommandError('That edge is normal to the face.');
  tan = tan.normalized;
  // Install the mitre-saw tool: the viewport shows the yellow cut
  // footprint and the position/angle handles while this prompt runs.
  final tool = MitreTool(
      pos: pos,
      normal: n,
      edge: tan,
      bbox: s.mesh.bbox,
      centroid: shapeOf(s).mass.centroid,
      solid: s.handle,
      face: fi);
  ctx.session.tool = tool;
  try {
    cut:
    while (true) {
      final r = await ctx.getPoint(
          'Drag the handles, click a new spot, or [Angle/Flip/Cut] <Cut>',
          keywords: ['Angle', 'Flip', 'Cut'],
          directDistance: false);
      switch (r) {
        case PointResult(:final point):
          tool.moveTo(point);
        case ValueResult(:final value):
          tool.angle = degToRad(value);
        case KeywordResult(keyword: 'Angle'):
          final a = await ctx.getAngle('Specify cut angle', defaultValue: '${radToDeg(tool.angle)}');
          if (a == null) return;
          tool.angle = a;
        case KeywordResult(keyword: 'Flip'):
          tool.flipSide = !tool.flipSide;
        case NoneResult() || KeywordResult(keyword: 'Cut'):
          break cut;
        default:
          return;
      }
    }
  } finally {
    ctx.session.tool = null;
  }
  // The blade plane is vertical (contains the face normal) and crosses the
  // face at [angle] to the edge; the offcut is the side away from the
  // solid's centroid (or toward it when flipped).
  pos = tool.pos;
  final blade = tool.blade;
  final side = tool.side.toDouble();
  final shape = _kernel(() => shapeOf(s).slice(pos, blade * side, positiveSide: true));
  final recipe = FeatureRecipe('mitre', [s.handle],
      [pos.x, pos.y, pos.z, blade.x, blade.y, blade.z, side, radToDeg(tool.angle)]);
  ctx.transaction((tx) => _commitFeature(ctx, tx, s, shape, recipe));
  ctx.message('Mitre cut at ${radToDeg(tool.angle).toStringAsFixed(2)}°.');
}

/// Metric coarse threads: name → (major diameter, pitch, tap drill).
const Map<String, (double, double, double)> _metricThreads = {
  'M3': (3, 0.5, 2.5),
  'M4': (4, 0.7, 3.3),
  'M5': (5, 0.8, 4.2),
  'M6': (6, 1.0, 5.0),
  'M8': (8, 1.25, 6.8),
  'M10': (10, 1.5, 8.5),
  'M12': (12, 1.75, 10.2),
};

/// DRILLPRESS: a virtual drill press. Pick a spot on a face, nudge it into
/// place, choose a metric bit — or a thread size, which sets the matching
/// tap drill — and drill to a depth or through. Threaded holes get a
/// cosmetic thread circle at the major diameter.
Future<void> drillPress(CommandContext ctx) async {
  _requireKernel();
  double tol() => ctx.settings.pickboxPixels * ctx.session.pixelSize;
  final fr = await ctx.getPoint('Select a face to drill', directDistance: false);
  if (fr is! PointResult) return;
  final hit = ctx.session.facePicker?.call(fr.point.xy, tol()) ??
      pickSolidFace(ctx.drawing, fr.point.xy, tol(), space: ctx.session.space);
  if (hit == null) {
    ctx.message('No solid face found.');
    return;
  }
  final (s, fi, pf, n) = hit;
  // Install the drill-press tool: the viewport shows the ghost hole and
  // its position/tilt/diameter/depth handles while this prompt runs.
  final tool = DrillTool(pos: pf, normal: n, bbox: s.mesh.bbox, solid: s.handle, face: fi);
  ctx.session.tool = tool;
  try {
    adjust:
    while (true) {
      final r = await ctx.getPoint(
          'Drag the handles, click a new spot, or [Bit/Thread/Depth/Through/Tilt/Drill] <Drill>',
          keywords: ['Bit', 'Thread', 'Depth', 'Through', 'Tilt', 'Drill'],
          directDistance: false);
      switch (r) {
        case PointResult(:final point):
          tool.moveTo(point);
        case ValueResult(:final value):
          if (value <= 0) throw const CommandError('Requires a positive bit size.');
          tool.dia = value;
          tool.thread = null;
        case KeywordResult(keyword: 'Bit'):
          final v = await ctx.getDistance('Specify bit size', defaultValue: '${tool.dia}');
          if (v == null) return;
          if (v <= 0) throw const CommandError('Requires a positive bit size.');
          tool.dia = v;
          tool.thread = null;
        case KeywordResult(keyword: 'Thread'):
          final t = await ctx.getKeyword('Thread size', _metricThreads.keys.toList(), defaultKeyword: 'M6');
          final spec = _metricThreads[t ?? 'M6']!;
          tool.thread = (spec.$1, spec.$2);
          tool.dia = spec.$3;
          ctx.message('${t ?? 'M6'} ×${spec.$2} thread: Ø${tool.dia} tap drill.');
        case KeywordResult(keyword: 'Depth'):
          final v = await ctx.getDistance('Specify drill depth (0 = through)', defaultValue: '${tool.depth}');
          if (v == null) return;
          if (v < 0) throw const CommandError('Requires a positive depth.');
          tool.depth = v;
        case KeywordResult(keyword: 'Through'):
          tool.depth = 0;
        case KeywordResult(keyword: 'Tilt'):
          final a = await ctx.getAngle('Specify tilt angle off the face normal', defaultValue: '0');
          if (a == null) return;
          if (a.abs() < 1e-9) {
            tool.axis = -n.normalized;
            break;
          }
          final p = await ctx.point('Tilt toward');
          if (p == null) return;
          final off = p - tool.pos;
          final ip = off - n * off.dot(n);
          if (ip.length < 1e-9) throw const CommandError('Pick a direction on the face.');
          tool.axis =
              (-n + ip.normalized * math.tan(a.clamp(-80 * math.pi / 180, 80 * math.pi / 180))).normalized;
        case NoneResult() || KeywordResult(keyword: 'Drill'):
          break adjust;
        default:
          return;
      }
    }
  } finally {
    ctx.session.tool = null;
  }
  final pos = tool.pos, axis = tool.axis, dia = tool.dia, depth = tool.depth;
  final thread = tool.thread;
  final shape = _kernel(() {
    final body = shapeOf(s);
    final len = depth > 0 ? depth : s.mesh.bbox.diagonal;
    final out = body.subtract(OcctShape.cylinder(pos - axis * (len * 0.01), dia / 2, len * 1.01, axis: axis));
    if (body.mass.volume - out.mass.volume < 1e-7) {
      throw const CommandError('The hole misses the solid.');
    }
    return out;
  });
  // A FaceProbe anchors the hole to the face across upstream edits; the
  // offset from its point carries the picked position, and the recipe
  // stores the drill axis so tilted holes regenerate.
  final probePt = FaceProbe.of(s.mesh, fi).point;
  final off = pos - probePt;
  final recipe = FeatureRecipe('drill', [s.handle], [
    dia, depth, thread?.$1 ?? 0, thread?.$2 ?? 0,
    axis.x, axis.y, axis.z,
    off.x, off.y, off.z, ...FaceProbe.of(s.localMesh, fi).encode(),
  ]);
  ctx.transaction((tx) {
    _commitFeature(ctx, tx, s, shape, recipe);
    if (thread != null && axis.z.abs() > 0.99) {
      // Cosmetic thread: a thin circle at the major diameter.
      tx.add(CircleEntity(pos, thread.$1 / 2, const EntityCommon(color: AcColor(4))));
    }
  });
  ctx.message(
      'Hole Ø$dia ${depth > 0 ? '×$depth' : 'through'}${thread != null ? ', M${thread.$1}×${thread.$2}' : ''}.');
}

/// ROUTER: a virtual router. Pick a face, mark the channel's start and
/// end, set the bit size and depth — a flat-bottom slot is cut along the
/// straight path.
Future<void> router(CommandContext ctx) async {
  _requireKernel();
  double tol() => ctx.settings.pickboxPixels * ctx.session.pixelSize;
  final fr = await ctx.getPoint('Select a face to route', directDistance: false);
  if (fr is! PointResult) return;
  final hit = ctx.session.facePicker?.call(fr.point.xy, tol()) ??
      pickSolidFace(ctx.drawing, fr.point.xy, tol(), space: ctx.session.space);
  if (hit == null) {
    ctx.message('No solid face found.');
    return;
  }
  final (s, fi, pf, n) = hit;
  // Install the router tool with a default channel: from the pick point a
  // quarter-diagonal toward the face-projected centroid.
  var dir = shapeOf(s).mass.centroid - pf;
  dir = dir - n * dir.dot(n);
  if (dir.length < 1e-9) dir = n.cross(Vec3.unitZ);
  if (dir.length < 1e-9) dir = n.cross(Vec3.unitX);
  final tool = RouterTool(
      a: pf,
      b: pf + dir.normalized * (s.mesh.bbox.diagonal / 4),
      normal: n,
      bbox: s.mesh.bbox,
      solid: s.handle,
      face: fi);
  ctx.session.tool = tool;
  try {
    route:
    while (true) {
      final r = await ctx.getPoint(
          'Drag the handles, click to move the channel, or [Bit/Depth/Start/End/Route] <Route>',
          keywords: ['Bit', 'Depth', 'Start', 'End', 'Route'],
          directDistance: false);
      switch (r) {
        case PointResult(:final point):
          tool.moveTo(point);
        case ValueResult(:final value):
          if (value <= 0) throw const CommandError('Requires a positive bit size.');
          tool.dia = value;
        case KeywordResult(keyword: 'Bit'):
          final v = await ctx.getDistance('Specify bit size', defaultValue: '${tool.dia}');
          if (v == null) return;
          if (v <= 0) throw const CommandError('Requires a positive bit size.');
          tool.dia = v;
        case KeywordResult(keyword: 'Depth'):
          final v = await ctx.getDistance('Specify channel depth', defaultValue: '${tool.depth}');
          if (v == null) return;
          if (v <= 0) throw const CommandError('Requires a positive depth.');
          tool.depth = v;
        case KeywordResult(keyword: 'Start'):
          final p = await ctx.point('Specify channel start');
          if (p == null) return;
          tool.startTo(p);
        case KeywordResult(keyword: 'End'):
          final p = await ctx.point('Specify channel end');
          if (p == null) return;
          tool.endTo(p);
        case NoneResult() || KeywordResult(keyword: 'Route'):
          break route;
        default:
          return;
      }
    }
  } finally {
    ctx.session.tool = null;
  }
  final a = tool.a, b = tool.b, dia = tool.dia, depth = tool.depth;
  final len = (b - a).length;
  if (len < 1e-9) throw const CommandError('The channel needs a nonzero length.');
  final u = (b - a) / len;
  // The cutter removes a bit-wide, depth-deep rectangle swept along the
  // path — a flat-bottom dado with square ends.
  final v = n.cross(u).normalized;
  final up = n * (depth * 0.01 + 1e-6), r = dia / 2;
  final profile = OcctShape.face([
    [
      LineSegment3(a + v * r + up, a - v * r + up),
      LineSegment3(a - v * r + up, a - v * r - n * depth),
      LineSegment3(a - v * r - n * depth, a + v * r - n * depth),
      LineSegment3(a + v * r - n * depth, a + v * r + up),
    ]
  ]);
  final shape = _kernel(() => shapeOf(s).subtract(profile.extrude(u * len)));
  final probePt = FaceProbe.of(s.mesh, fi).point;
  final oa = a - probePt, ob = b - probePt;
  final recipe = FeatureRecipe('route', [s.handle], [
    dia, depth, ...FaceProbe.of(s.localMesh, fi).encode(),
    oa.x, oa.y, oa.z, ob.x, ob.y, ob.z,
  ]);
  ctx.transaction((tx) => _commitFeature(ctx, tx, s, shape, recipe));
  ctx.message('Routed Ø$dia ×$depth slot.');
}

Future<void> edgeCommand(CommandContext ctx, {required bool chamfer}) async {
  _requireKernel();
  final word = chamfer ? 'Distance' : 'Radius';
  var size = chamfer ? 1.0 : 1.0;
  Solid3dEntity? solid;
  final edges = <int>{};
  while (true) {
    final r = await ctx.getPoint(edges.isEmpty ? 'Select an edge or [$word]' : 'Select an edge or [$word] <done>',
        keywords: [word], directDistance: false);
    switch (r) {
      case ValueResult(:final value):
        if (value <= 0) {
          ctx.message('Requires a positive ${word.toLowerCase()}.');
          continue;
        }
        size = value;
        ctx.message('$word: $size');
      case PointResult(:final point):
        final tol = ctx.settings.pickboxPixels * ctx.session.pixelSize * 2;
        final hit = ctx.session.edgePicker?.call(point.xy, tol) ??
            pickSolidEdge(ctx.drawing, point.xy, tol, space: ctx.session.space);
        if (hit == null) {
          ctx.message('No solid edge found.');
          continue;
        }
        if (solid != null && hit.$1.handle != solid.handle) {
          ctx.message('Edges must belong to the same solid.');
          continue;
        }
        solid = hit.$1;
        edges.add(hit.$2);
        ctx.message('${edges.length} edge(s) selected.');
      case KeywordResult():
        final v = await ctx.getDistance('Enter ${word.toLowerCase()}', defaultValue: '$size');
        if (v != null && v > 0) size = v;
      default:
        if (solid == null || edges.isEmpty) return;
        final s = solid;
        final shape = _kernel(() {
          final local = OcctShape.fromBrep(s.brep);
          return chamfer ? local.chamfer(edges.toList(), size) : local.fillet(edges.toList(), size);
        });
        final params = [
          size,
          edges.length.toDouble(),
          for (final id in edges)
            ...EdgeProbe.of(s.localMesh.edges[s.edgeIds.indexOf(id)]).encode()
        ];
        final recipe = FeatureRecipe(chamfer ? 'chamfer' : 'fillet', [s.handle], params);
        ctx.transaction((tx) => _commitFeature(ctx, tx, s, shape, recipe, placement: s.placement));
        ctx.message('${edges.length} edge(s) ${chamfer ? 'chamfered' : 'filleted'}.');
        return;
    }
  }
}

Future<void> massprop(CommandContext ctx) async {
  final sel = await ctx.getSelection();
  String f(double v) => v.toStringAsFixed(4);
  String p(Vec3 v) => '${f(v.x)}, ${f(v.y)}, ${f(v.z)}';
  for (final e in sel) {
    switch (e) {
      case Solid3dEntity():
        final m = _kernel(() => shapeOf(e).mass);
        ctx
          ..message('---------------- SOLIDS ----------------')
          ..message('Volume:            ${f(m.volume)}')
          ..message('Surface area:      ${f(m.area)}')
          ..message('Bounding box:      ${p(m.bbox.min)}  to  ${p(m.bbox.max)}')
          ..message('Centroid:          ${p(m.centroid)}')
          ..message('Moments (Ixx, Iyy, Izz) about centroid: ${m.inertia.take(3).map(f).join(', ')}');
      case RegionEntity():
        final c = e.centroid;
        final b = e.bbox;
        ctx
          ..message('---------------- REGIONS ----------------')
          ..message('Area:              ${f(e.area)}')
          ..message('Perimeter:         ${f(e.perimeter)}')
          ..message('Bounding box:      ${f(b.minX)}, ${f(b.minY)}  to  ${f(b.maxX)}, ${f(b.maxY)}')
          ..message('Centroid:          ${f(c.x)}, ${f(c.y)}');
      default:
        break;
    }
  }
}

Future<void> stlout(CommandContext ctx) async {
  final sel = (await ctx.getSelection(message: 'Select solids or meshes')).where((e) => e is Solid3dEntity || e is MeshEntity).toList();
  if (sel.isEmpty) throw const CommandError('Select solids or meshes.');
  final binary = await ctx.getKeyword('Create a binary STL file?', ['Yes', 'No'], defaultKeyword: 'Yes');
  if (binary == null) return;
  final path = await ctx.getString('Enter STL file path');
  if (path == null || path.isEmpty) return;
  final n = await exportStl(sel, path, binary: binary == 'Yes');
  ctx.message('Wrote $n triangles to $path.');
}

Future<void> export3d(CommandContext ctx) async {
  final sel = (await ctx.getSelection(message: 'Select solids or meshes')).where((e) => e is Solid3dEntity || e is MeshEntity).toList();
  if (sel.isEmpty) throw const CommandError('Select solids or meshes.');
  final path = await ctx.getString('Enter file path (.step, .stp, .iges, .igs, .stl, .3mf, or .scad)');
  if (path == null || path.isEmpty) return;
  try {
    await exportFile(sel, path, units: ctx.drawing.header.units, drawing: ctx.drawing);
  } on OcctException catch (e) {
    throw CommandError(e.message);
  } on UnsupportedError catch (e) {
    throw CommandError(e.message ?? 'Unsupported format');
  }
  ctx.message('Exported ${sel.length} object(s) to $path.');
}

Future<void> import3d(CommandContext ctx) async {
  final path = await ctx.getString('Enter file path (.step, .stp, .iges, .igs, .stl, .3mf, .sat, .smt, .f3d, .f3z, .scad, or .csg)');
  if (path == null || path.isEmpty) return;
  List<Entity> made;
  try {
    made = await importFile(path, common: ctx.newCommon(), units: ctx.drawing.header.units);
  } on OcctException catch (e) {
    throw CommandError(e.message);
  } on FormatException catch (e) {
    throw CommandError(e.message);
  } on UnsupportedError catch (e) {
    throw CommandError(e.message ?? 'Unsupported format');
  }
  ctx.addAll(made);
  ctx.message('Imported ${made.length} object(s).');
}


/// Sweeps a closed profile along a path curve.
Future<void> sweep(CommandContext ctx) async {
  _requireKernel();
  final p = await ctx.getEntity('Select object to sweep');
  if (p == null) return;
  final profile = p.$1;
  final face = _kernel(() => faceOf(ctx.drawing, profile));
  final q = await ctx.getEntity('Select sweep path');
  if (q == null) return;
  final path = pathSegments(ctx.drawing, q.$1);
  if (path == null) throw const CommandError('Select a sweep path (line, arc, polyline, spline, ellipse, or circle).');
  FeatureUpdater.of(ctx.drawing);
  final solid = _kernel(() => solidFromShape(face.sweep(path),
      common: withFeatureRecipe(profile.common.copyWith(handle: Handle.none, owner: Handle.none), FeatureRecipe('sweep', [profile.handle, q.$1.handle], const []))));
  ctx.transaction((tx) {
    tx.add(solid, owner: ctx.session.space);
  });
  ctx.message('1 solid created.');
}

/// Lofts a solid through two or more cross sections, in pick order.
Future<void> loft(CommandContext ctx) async {
  _requireKernel();
  final consumed = featureSources(ctx.drawing);
  final sel = await ctx.getSelection(message: 'Select cross sections in lofting order');
  final sections = [for (final e in sel) if (profileLoops(ctx.drawing, e) != null && !consumed.contains(e.handle)) e];
  if (sections.length < 2) throw const CommandError('Select at least two cross sections.');
  final k = await ctx.getKeyword('Enter an option', ['Cross sections only', 'Ruled'], defaultKeyword: 'Cross sections only');
  if (k == null) return;
  final wires = [for (final e in sections) loftWire(ctx.drawing, e)];
  FeatureUpdater.of(ctx.drawing);
  final solid = _kernel(() => solidFromShape(OcctShape.loft(wires, ruled: k == 'Ruled'),
      common: withFeatureRecipe(ctx.newCommon(), FeatureRecipe('loft', [for (final e in sections) e.handle], [k == 'Ruled' ? 1 : 0]))));
  ctx.transaction((tx) {
    tx.add(solid, owner: ctx.session.space);
  });
  ctx.message('1 solid created.');
}

/// Hollows a solid or closed 2D profile, leaving walls of the given
/// thickness. On solids the top and bottom caps can be set separately; a 0
/// cap cuts through that end.
Future<void> shell(CommandContext ctx) async {
  final pick = await ctx.getEntity('Select a solid or closed 2D profile');
  if (pick == null) return;
  final e = pick.$1;
  final w = await ctx.getDistance('Enter wall thickness');
  if (w == null || w.abs() < 1e-12) return;
  if (e is Solid3dEntity) {
    _requireKernel();
    final top = await ctx.getDistance('Enter top layer thickness', defaultValue: '${w.abs()}');
    if (top == null) return;
    final bottom = await ctx.getDistance('Enter bottom layer thickness', defaultValue: '${w.abs()}');
    if (bottom == null) return;
    final shape = _kernel(() => shapeOf(e).shellLayers(-w.abs(), top.abs(), bottom.abs()));
    final recipe = FeatureRecipe('shell', [e.handle], [w.abs(), top.abs(), bottom.abs()]);
    ctx.transaction((tx) => _commitFeature(ctx, tx, e, shape, recipe));
    ctx.message('1 solid modified.');
    return;
  }
  final profile = _shellProfile(e);
  if (profile == null) throw const CommandError('Select a solid or a closed 2D profile.');
  final (loops, frame) = profile;
  final out = <Polyline2>[];
  for (final l in loops) {
    final inner = offsetPolyline(l, l.signedArea > 0 ? w.abs() : -w.abs());
    if (l.signedArea > 0) {
      if (inner == null) throw const CommandError('Wall thickness is too large.');
      out.addAll([l, inner.reversed()]);
    } else if (inner != null) {
      // An island wall inside the hole: inset boundary + original hole.
      out.addAll([inner.reversed(), l]);
    } else {
      out.add(l);
    }
  }
  ctx.transaction((tx) {
    if (e is RegionEntity) {
      tx.replace(e.copyWith(loops: out));
    } else {
      tx.erase(e.handle);
      tx.add(RegionEntity(out, frame: frame, common: ctx.newCommon()), owner: ctx.session.space);
    }
  });
  ctx.message('1 region modified.');
}

/// Planar loops of a closed 2D profile entity in its own plane, or `null`.
(List<Polyline2>, Frame3)? _shellProfile(Entity e) => switch (e) {
      RegionEntity(:final loops, :final frame) => (loops, frame),
      CircleEntity(:final center, :final radius) => (
          [
            Polyline2([PolyVertex(center.xy + Vec2(radius, 0), 1), PolyVertex(center.xy - Vec2(radius, 0), 1)], closed: true)
          ],
          Frame3(Vec3(0, 0, center.z), Vec3.unitX, Vec3.unitY)
        ),
      LwPolylineEntity() when e.closed && e.vertices.length >= 3 =>
        ([e.polyline], Frame3(Vec3(0, 0, e.elevation), Vec3.unitX, Vec3.unitY)),
      EllipseEntity(:final ellipse) when ellipse.isFull => (
          [Polyline2.fromPoints(ellipse.tessellate(ellipse.majorAxis.length * 1e-3)..removeLast(), closed: true)],
          Frame3(Vec3(0, 0, e.center.z), Vec3.unitX, Vec3.unitY)
        ),
      SplineEntity() when e.curves.isNotEmpty && e.curves.first.isClosed => (
          [Polyline2.fromPoints(e.curves.first.tessellate((e.bbox.width + e.bbox.height) * 1e-3)..removeLast(), closed: true)],
          Frame3.world
        ),
      _ => null,
    };

/// Prompts for a cutting plane (SLICE/SECTION/EDITFEATURE), or `null` if cancelled.
Future<(Vec3 origin, Vec3 normal)?> cutPlane(CommandContext ctx) async {
  final r = await ctx.getPoint('Specify a point on the cutting plane or [Object/Zaxis/View/XY/YZ/ZX/3points]',
      keywords: ['Object', 'Zaxis', 'View', 'XY', 'YZ', 'ZX', '3points']);
  return cutPlaneResult(ctx, r);
}

/// Resolves a prompt result from [cutPlane]'s option list into a plane;
/// [extraKeywords] lets callers add options handled before this runs.
Future<(Vec3 origin, Vec3 normal)?> cutPlaneResult(CommandContext ctx, PromptResult? r) async {
  switch (r) {
    case PointResult(:final point):
      final first = point;
      final p2 = await ctx.point('Specify second point on the plane', base: first);
      if (p2 == null) return null;
      final p3 = await ctx.point('Specify third point on the plane', base: p2);
      if (p3 == null) return null;
      final n = (p2 - first).cross(p3 - first);
      if (n.length < 1e-12) throw const CommandError('Those points do not define a plane.');
      return (first, n.normalized);
    case KeywordResult(keyword: '3points'):
      final first = await ctx.point('Specify first point on the plane');
      if (first == null) return null;
      final p2 = await ctx.point('Specify second point on the plane', base: first);
      if (p2 == null) return null;
      final p3 = await ctx.point('Specify third point on the plane', base: p2);
      if (p3 == null) return null;
      final n = (p2 - first).cross(p3 - first);
      if (n.length < 1e-12) throw const CommandError('Those points do not define a plane.');
      return (first, n.normalized);
    case KeywordResult(keyword: final kw) when kw == 'XY' || kw == 'YZ' || kw == 'ZX':
      final p = await ctx.point('Specify a point on the $kw plane');
      if (p == null) return null;
      return (p, switch (kw) { 'XY' => ctx.ucs.zAxis, 'YZ' => ctx.ucs.xAxis, _ => ctx.ucs.yAxis });
    case KeywordResult(keyword: 'Zaxis'):
      final p = await ctx.point('Specify a point on the plane');
      if (p == null) return null;
      final p2 = await ctx.point('Specify a point on the Z-axis (normal) of the plane', base: p);
      if (p2 == null) return null;
      final n = p2 - p;
      if (n.length < 1e-12) throw const CommandError('Those points do not define a normal.');
      return (p, n.normalized);
    case KeywordResult(keyword: 'View'):
      final p = await ctx.point('Specify a point on the view plane');
      if (p == null) return null;
      final host = ctx.session.services[view3dServiceKey] as View3DHost?;
      return (p, (host?.viewFrame ?? ctx.ucs).zAxis);
    case KeywordResult(keyword: 'Object'):
      final pick = await ctx.getEntity('Select a circle, ellipse, arc, polyline, or region');
      if (pick == null) return null;
      return switch (pick.$1) {
        RegionEntity(:final frame) => (frame.origin, frame.zAxis),
        LwPolylineEntity(:final vertices, :final elevation) =>
          (Vec3(vertices.first.point.x, vertices.first.point.y, elevation), Vec3.unitZ),
        CircleEntity(:final center) => (center, Vec3.unitZ),
        ArcEntity(:final center) => (center, Vec3.unitZ),
        EllipseEntity(:final center) => (center, Vec3.unitZ),
        _ => throw const CommandError('Select a circle, ellipse, arc, polyline, or region.'),
      };
    default:
      return null;
  }
}

/// Cuts solids with a plane; keeps both halves or the centroid's side.
Future<void> slice(CommandContext ctx) async {
  _requireKernel();
  final sel = (await ctx.getSelection(message: 'Select objects to slice')).whereType<Solid3dEntity>().toList();
  if (sel.isEmpty) throw const CommandError('Select solids to slice.');
  var box = BBox3.empty;
  for (final s in sel) {
    box = box.union(s.bbox3);
  }
  // Default a cross-section through the middle, across the longest axis.
  final e = box.max - box.min;
  final normal =
      e.x >= e.y && e.x >= e.z ? Vec3.unitX : (e.y >= e.z ? Vec3.unitY : Vec3.unitZ);
  final tool =
      PlaneTool(pos: box.center, normal: normal, bbox: box, centroid: box.center);
  ctx.session.tool = tool;
  try {
    cut:
    while (true) {
      final r = await ctx.getPoint(
          'Drag handles, click a face, or [Object/Zaxis/View/XY/YZ/ZX/3points/Flip/Both/Cut] <Cut>',
          keywords: const [
            'Object', 'Zaxis', 'View', 'XY', 'YZ', 'ZX', '3points', 'Flip', 'Both', 'Cut'
          ],
          directDistance: false);
      switch (r) {
        case PointResult(:final point):
          tool.pos = point;
        case ValueResult(:final value):
          tool.slideBy(value);
        case KeywordResult(keyword: 'Flip'):
          tool.flipSide = !tool.flipSide;
        case KeywordResult(keyword: 'Both'):
          tool.both = !tool.both;
        case KeywordResult(keyword: 'Cut') || NoneResult():
          break cut;
        case KeywordResult():
          // Plane keywords run their own pick prompts — hand the pointer
          // back to the session while they're active.
          ctx.session.tool = null;
          final plane = await cutPlaneResult(ctx, r);
          ctx.session.tool = tool;
          if (plane == null) return;
          tool.pos = plane.$1;
          tool.normal = plane.$2;
          tool.flipSide = false;
        default:
          return;
      }
    }
  } finally {
    ctx.session.tool = null;
  }
  final o = tool.pos, n = tool.normal;
  final both = tool.both;
  final positive = tool.side > 0;
  var made = 0;
  ctx.transaction((tx) {
    for (final s in sel) {
      final halves = <(OcctShape, bool)>[];
      final shape = shapeOf(s);
      for (final side in both ? const [true, false] : [positive]) {
        try {
          halves.add((_kernel(() => shape.slice(o, n, positiveSide: side)), side));
        } on CommandError {
          // Empty half: the plane missed the solid on that side.
        }
      }
      if (halves.isEmpty) continue;
      for (final (half, side) in halves) {
        final recipe = FeatureRecipe(
            'slice', [s.handle], [o.x, o.y, o.z, n.x, n.y, n.z, side ? 1.0 : -1.0]);
        _commitFeature(ctx, tx, s, half, recipe);
        made++;
      }
    }
  });
  if (made == 0) {
    ctx.message('The plane does not intersect the selected solids.');
  } else {
    ctx.message('$made solid(s) created.');
  }
}

/// A splitting tool built from a non-solid entity: its closed profile face,
/// or for an open curve a curtain swept along ±Z through the solids' bounds.
/// Returns the tool shape and the recipe params for it.
(OcctShape, List<double>) _splitTool(CommandContext ctx, Entity e, List<Solid3dEntity> sel) {
  try {
    return (_kernel(() => faceOf(ctx.drawing, e)), const [0.0]);
  } on CommandError {
    final segs = pathSegments(ctx.drawing, e);
    if (segs == null) rethrow;
    return (_kernel(() {
      var diag = 0.0;
      for (final s in sel) {
        final b = shapeOf(s).mass.bbox;
        diag = math.max(diag, (b.max - b.min).length);
      }
      final wire = OcctShape.wire(segs);
      return OcctShape.compound([wire.extrude(Vec3.unitZ * diag), wire.extrude(-Vec3.unitZ * diag)]);
    }), const [3.0]);
  }
}

/// SPLITBODY: splits solids along a face of another solid or a planar 2D
/// profile. Each part becomes a feature entity; the tool is not consumed.
Future<void> splitBody(CommandContext ctx) async {
  _requireKernel();
  final sel = (await ctx.getSelection(message: 'Select objects to split')).whereType<Solid3dEntity>().toList();
  if (sel.isEmpty) throw const CommandError('Select solids to split.');
  double tol() => ctx.settings.pickboxPixels * ctx.session.pixelSize;
  final r = await ctx.getPoint('Select splitting tool [Face/Object]', keywords: ['Face', 'Object']);
  OcctShape? tool;
  Handle? toolHandle;
  List<double> toolParams = const [];
  if (r is KeywordResult && r.keyword == 'Face') {
    while (true) {
      final p = await ctx.getPoint('Select a face on the tool solid');
      if (p is! PointResult) return;
      final hit = ctx.session.facePicker?.call(p.point.xy, tol()) ??
          pickSolidFace(ctx.drawing, p.point.xy, tol(), space: ctx.session.space);
      if (hit == null || sel.any((s) => s.handle == hit.$1.handle)) {
        ctx.message('No solid face found.');
        continue;
      }
      tool = _kernel(() => shapeOf(hit.$1).faceAt(hit.$2));
      toolHandle = hit.$1.handle;
      toolParams = [1.0, ...FaceProbe.of(hit.$1.localMesh, hit.$2).encode()];
      break;
    }
  } else if (r is KeywordResult && r.keyword == 'Object') {
    final pick = await ctx.getEntity('Select a planar profile or curve');
    if (pick == null) return;
    final e = pick.$1;
    if (e is Solid3dEntity) {
      if (sel.any((s) => s.handle == e.handle)) {
        throw const CommandError('The tool cannot be one of the solids to split.');
      }
      tool = _kernel(() => shapeOf(e));
      toolParams = const [2.0];
    } else {
      (tool, toolParams) = _splitTool(ctx, e, sel);
    }
    toolHandle = e.handle;
  } else if (r is PointResult) {
    // A direct click: a solid is the whole-solid tool; another entity is a
    // planar profile tool.
    final e = pickEntity(ctx.drawing, r.point.xy, tol(), space: ctx.session.space);
    if (e == null) return;
    if (sel.any((s) => s.handle == e.handle)) {
      throw const CommandError('The tool cannot be one of the solids to split.');
    }
    if (e is Solid3dEntity) {
      tool = _kernel(() => shapeOf(e));
      toolParams = const [2.0];
    } else {
      (tool, toolParams) = _splitTool(ctx, e, sel);
    }
    toolHandle = e.handle;
  } else {
    return;
  }
  var made = 0;
  ctx.transaction((tx) {
    for (final s in sel) {
      OcctShape parts;
      try {
        parts = _kernel(() => shapeOf(s).split(tool!));
      } on CommandError {
        ctx.message('Solid ${s.handle.hex}: the tool does not split it.');
        continue;
      }
      for (var i = 1; i <= parts.solidCount; i++) {
        final recipe = FeatureRecipe(
            'splitbody', [s.handle, toolHandle!], [toolParams[0], i.toDouble(), ...toolParams.skip(1)]);
        _commitFeature(ctx, tx, s, parts.solid(i), recipe);
        made++;
      }
    }
  });
  ctx.message('$made solid(s) created.');
}

/// SPLITFACE: splits a solid face along a curve entity lying on (or crossing
/// over) it — the wire is projected onto the face along its normal.
Future<void> splitFace(CommandContext ctx) async {
  _requireKernel();
  double tol() => ctx.settings.pickboxPixels * ctx.session.pixelSize;
  final r = await ctx.getPoint('Select a face to split');
  if (r is! PointResult) return;
  final hit = ctx.session.facePicker?.call(r.point.xy, tol()) ??
      pickSolidFace(ctx.drawing, r.point.xy, tol(), space: ctx.session.space);
  if (hit == null) throw const CommandError('No solid face found.');
  final (s, face, _, normal) = hit;
  final pick = await ctx.getEntity('Select a curve crossing the face');
  if (pick == null) return;
  final loop = pathSegments(ctx.drawing, pick.$1);
  if (loop == null) throw const CommandError('Select a curve (line, arc, or polyline).');
  final shape = _kernel(() => shapeOf(s).splitFace(face, OcctShape.wire(loop), normal));
  final recipe = FeatureRecipe('splitface', [s.handle, pick.$1.handle],
      [...FaceProbe.of(s.localMesh, face).encode(), normal.x, normal.y, normal.z]);
  ctx.transaction((tx) => _commitFeature(ctx, tx, s, shape, recipe));
  ctx.message('1 face split.');
}

/// ARRAY: rectangular, polar, or path copies. Sources are consumed like
/// other feature inputs; each member is a feature entity that regenerates
/// when its source (or the path) changes. All members of one array share
/// an id at params[2] so EDITFEATURE can rebuild the whole group.
Future<void> array(CommandContext ctx) async {
  FeatureUpdater.of(ctx.drawing);
  final sel = (await ctx.getSelection(message: 'Select objects'))
      .where((e) => e.transform3(Matrix4.identity()) != null)
      .toList();
  if (sel.isEmpty) throw const CommandError('Select objects to array.');
  final r = await ctx.getPoint('Enter array type [Rectangular/PAth/POlar] <Rectangular>',
      keywords: ['Rectangular', 'PAth', 'POlar'], defaultValue: 'Rectangular');
  if (r is! KeywordResult) return;
  final type = switch (r.keyword) { 'PAth' => 2, 'POlar' => 1, _ => 0 };
  final extra = <Handle>[];
  final List<double> tp;
  final int count;
  switch (type) {
    case 1:
      final c = await ctx.point('Specify center point of array');
      if (c == null) return;
      final n = await ctx.getNumber('Enter number of items', defaultValue: '4');
      if (n == null || n.round() < 1) return;
      count = n.round();
      final f = await ctx.getNumber('Specify the angle to fill (+=ccw, -=cw)', defaultValue: '360');
      if (f == null || f == 0) return;
      tp = [count.toDouble(), c.x, c.y, c.z, f];
    case 2:
      final pick = await ctx.getEntity('Select path curve');
      if (pick == null) return;
      final poly = pathPolyline(ctx.drawing, pick.$1);
      if (poly == null) throw const CommandError('Select a curve for the path.');
      if (pathLength(poly) < 1e-9) throw const CommandError('The path has no length.');
      final n = await ctx.getNumber('Enter number of items along path', defaultValue: '4');
      if (n == null || n.round() < 1) return;
      count = n.round();
      final a = await ctx.getKeyword('Align items to the path direction? [Yes/No]', ['Yes', 'No'],
          defaultKeyword: 'Yes');
      if (a == null) return;
      final a0 = pathStation(poly, 0).$2;
      tp = [count.toDouble(), a == 'No' ? 0.0 : 1.0, poly.first.x, poly.first.y, poly.first.z,
          math.atan2(a0.y, a0.x)];
      extra.add(pick.$1.handle);
    default:
      final cols = await ctx.getNumber('Enter number of columns', defaultValue: '2');
      if (cols == null || cols.round() < 1) return;
      final rows = await ctx.getNumber('Enter number of rows', defaultValue: '1');
      if (rows == null || rows.round() < 1) return;
      final lvls = await ctx.getNumber('Enter number of levels', defaultValue: '1');
      if (lvls == null || lvls.round() < 1) return;
      final a = await ctx.point('Specify first corner of the spacing cell (or type dx,dy)');
      if (a == null) return;
      final b = await ctx.point('Specify opposite corner <use first point as spacing>', base: a);
      final dx = b == null ? a.x : b.x - a.x;
      final dy = b == null ? a.y : b.y - a.y;
      var dz = 0.0;
      if (lvls.round() > 1) {
        final z = await ctx.getNumber('Specify distance between levels', defaultValue: '1');
        if (z == null || z == 0) return;
        dz = z;
      }
      count = cols.round() * rows.round() * lvls.round();
      tp = [cols, rows, lvls, dx, dy, dz];
  }
  if (count < 2) {
    ctx.message('Nothing to array.');
    return;
  }
  final d = ctx.drawing;
  final arrayId = d.handles.next().value.toDouble();
  var made = 0, skipped = 0;
  ctx.transaction((tx) {
    for (final s in sel) {
      for (var j = 0; j < count; j++) {
        final recipe =
            FeatureRecipe('array', [s.handle, ...extra], [type.toDouble(), j.toDouble(), arrayId, ...tp]);
        final m = s.transform3(arrayMemberTransform(d, recipe));
        if (m == null) {
          skipped++;
          continue;
        }
        tx.add(
            m.withCommon(withFeatureRecipe(
                withFeatureConsumed(m.common, false)
                    .copyWith(handle: Handle.none, owner: Handle.none, invisible: false),
                recipe)),
            owner: ctx.session.space);
        made++;
      }
      tx.replace(s.withCommon(withFeatureConsumed(s.common, true)));
    }
  });
  ctx.message('$made item(s) arrayed.${skipped > 0 ? ' $skipped source(s) cannot be arrayed.' : ''}');
}

/// Joins 2D edge chains into closed loops where they share endpoints.
List<Polyline2> _joinLoops(List<List<Vec2>> chains, double tol) {
  final open = chains.where((c) => c.length > 1).toList();
  final out = <Polyline2>[];
  while (open.isNotEmpty) {
    var c = open.removeLast();
    var grew = true;
    while (grew) {
      grew = false;
      for (var i = 0; i < open.length; i++) {
        final o = open[i];
        if (c.last.distanceTo(o.first) < tol) {
          c = [...c, ...o.sublist(1)];
        } else if (c.last.distanceTo(o.last) < tol) {
          c = [...c, ...o.reversed.skip(1)];
        } else if (c.first.distanceTo(o.last) < tol) {
          c = [...o, ...c.sublist(1)];
        } else if (c.first.distanceTo(o.first) < tol) {
          c = [...o.reversed, ...c.sublist(1)];
        } else {
          continue;
        }
        open.removeAt(i);
        grew = true;
        break;
      }
    }
    final closed = c.first.distanceTo(c.last) < tol;
    if (closed) c.removeLast();
    out.add(Polyline2.fromPoints(c, closed: closed));
  }
  return out;
}

/// Creates a region of the cross-section where a plane cuts the solids.
Future<void> section(CommandContext ctx) async {
  _requireKernel();
  final sel = (await ctx.getSelection(message: 'Select objects')).whereType<Solid3dEntity>().toList();
  if (sel.isEmpty) throw const CommandError('Select solids to section.');
  final plane = await cutPlane(ctx);
  if (plane == null) return;
  final (o, n) = plane;
  final frame = Frame3.fromNormal(n, o);
  final made = <Entity>[];
  for (final s in sel) {
    OcctShape sec;
    try {
      sec = _kernel(() => shapeOf(s).section(o, n));
    } on CommandError {
      continue;
    }
    final t = sec.tessellate(linear: 1e-3, angular: 0.2);
    final chains = [for (final e in t.mesh.edges) [for (final p in e) frame.toLocal(p).xy]];
    final loops = [
      for (final l in _joinLoops(chains, 1e-6))
        if (l.closed && l.signedArea < 0) l.reversed() else l,
    ];
    final closed = loops.where((l) => l.closed).toList();
    if (closed.isNotEmpty) made.add(RegionEntity(closed, frame: frame, common: ctx.newCommon()));
    for (final l in loops) {
      if (!l.closed) {
        for (var i = 0; i + 1 < l.vertices.length; i++) {
          final a = l.vertices[i].point, b = l.vertices[i + 1].point;
          made.add(LineEntity(frame.toWorld(a.toVec3()), frame.toWorld(b.toVec3()), ctx.newCommon()));
        }
      }
    }
  }
  if (made.isEmpty) throw const CommandError('The plane does not intersect the selected solids.');
  ctx.addAll(made);
  ctx.message('${made.length} object(s) created.');
}

/// Creates a live section plane: 3D views clip scene geometry to the
/// +normal side (Flip swaps) and cap the cut faces. A preview entity is
/// installed up front so the clip updates while the gadget drags the plane;
/// the plane is an entity — MOVE or rotate it, or hide/erase it to turn the
/// section off; `[On]`/`[Off]` toggle all existing planes.
Future<void> sectionPlane(CommandContext ctx) async {
  final existing = ctx.drawing.modelSpaceEntities.whereType<SectionPlaneEntity>().toList();
  // Scene box sizes the indicator and defaults the plane.
  var b = BBox3.empty;
  for (final e in ctx.drawing.modelSpaceEntities) {
    if (e is! SectionPlaneEntity && ctx.drawing.isVisible(e)) b = b.union(e.bbox3);
  }
  final center0 = b.isEmpty ? Vec3.zero : b.center;
  final e3 = b.isEmpty ? const Vec3(1, 1, 1) : b.max - b.min;
  final n0 =
      e3.x >= e3.y && e3.x >= e3.z ? Vec3.unitX : (e3.y >= e3.z ? Vec3.unitY : Vec3.unitZ);
  final half = b.isEmpty ? 10.0 : b.diagonal * 0.55;
  final tool = PlaneTool(
      pos: center0, normal: n0, bbox: b, centroid: center0, sectionMode: true);
  // Indicator frame from the current tool state.
  Frame3 toolFrame() {
    final n = tool.normal * tool.side.toDouble();
    final c = b.isEmpty ? tool.pos : center0 - (n * (center0 - tool.pos).dot(n));
    return Frame3.fromNormal(n, c);
  }

  final prevLast = ctx.session.lastCreated;
  final preview = ctx.add(SectionPlaneEntity(
          frame: toolFrame(), halfSize: Vec2(half, half), common: ctx.newCommon()))
      as SectionPlaneEntity;
  void sync() =>
      ctx.transaction((tx) => tx.replace(preview.copyWith(frame: toolFrame())));
  tool.onChanged = sync;
  ctx.session.tool = tool;
  var committed = false;
  try {
    done:
    while (true) {
      final r = await ctx.getPoint(
          'Drag handles, click a face, or [Object/Zaxis/View/XY/YZ/ZX/3points/Flip'
          '${existing.isEmpty ? '' : '/On/Off'}/Plane] <Plane>',
          keywords: [
            'Object', 'Zaxis', 'View', 'XY', 'YZ', 'ZX', '3points', 'Flip',
            if (existing.isNotEmpty) ...['On', 'Off'],
            'Plane'
          ],
          directDistance: false);
      switch (r) {
        case PointResult(:final point):
          tool.pos = point;
          sync();
        case ValueResult(:final value):
          tool.slideBy(value);
          sync();
        case KeywordResult(keyword: 'Flip'):
          tool.flipSide = !tool.flipSide;
          sync();
        case KeywordResult(keyword: 'On') || KeywordResult(keyword: 'Off'):
          final off = r.keyword == 'Off';
          ctx.transaction((tx) {
            tx.erase(preview.handle);
            for (final p in existing) {
              if (p.common.invisible != off) {
                tx.replace(p.withCommon(p.common.copyWith(invisible: off)));
              }
            }
          });
          ctx.session.lastCreated = prevLast;
          ctx.message(off ? 'Live sectioning off.' : 'Live sectioning on.');
          return;
        case KeywordResult(keyword: 'Plane') || NoneResult():
          committed = true;
          break done;
        case KeywordResult():
          ctx.session.tool = null;
          final plane = await cutPlaneResult(ctx, r);
          ctx.session.tool = tool;
          if (plane == null) return;
          tool.adoptFace(plane.$1, plane.$2);
          sync();
        default:
          return;
      }
    }
  } finally {
    ctx.session.tool = null;
    if (!committed) {
      ctx.session.lastCreated = prevLast;
      ctx.transaction((tx) => tx.erase(preview.handle));
    }
  }
  ctx.message('Live section plane created. Move it to reposition the cut.');
}

/// Projects the selected solids along the view direction into a flat block:
/// visible edges as continuous polylines, hidden edges on the HIDDEN
/// linetype. In a 3D view the projection follows the screen; in plan view it
/// looks down -Z (x = screen right).
Future<void> flatshot(CommandContext ctx) async {
  _requireKernel();
  final sel = (await ctx.getSelection(message: 'Select solids to project')).whereType<Solid3dEntity>().toList();
  if (sel.isEmpty) throw const CommandError('Select solids to project.');
  final host = ctx.session.services[view3dServiceKey] as View3DHost?;
  final f = host?.viewFrame;
  final xDir = f?.xAxis ?? Vec3.unitX;
  final viewDir = f?.zAxis ?? Vec3.unitZ;
  final name = (await ctx.getString('Enter name for flat shot block', defaultValue: 'FLATSHOT'))?.trim();
  if (name == null || name.isEmpty) return;
  var unique = name;
  for (var i = 1; ctx.drawing.block(unique) != null; i++) {
    unique = '$name$i';
  }
  final p = await ctx.point('Specify insertion point') ?? Vec3.zero;

  final ents = <Entity>[];
  var hidden = 0;
  for (final s in sel) {
    final (vis, hid) = _kernel(() => shapeOf(s).hlr(Vec3.zero, xDir, viewDir));
    for (final l in _joinLoops([for (final e in vis.tessellate().mesh.edges) [for (final p in e) p.xy]], 1e-6)) {
      ents.add(LwPolylineEntity([for (final v in l.vertices) LwVertex(v.point)], closed: l.closed, common: ctx.newCommon()));
    }
    if (hid != null) {
      for (final l in _joinLoops([for (final e in hid.tessellate().mesh.edges) [for (final p in e) p.xy]], 1e-6)) {
        hidden++;
        ents.add(LwPolylineEntity([for (final v in l.vertices) LwVertex(v.point)],
            closed: l.closed, common: ctx.newCommon().copyWith(linetype: 'HIDDEN')));
      }
    }
  }
  if (ents.isEmpty) throw const CommandError('The view produced no projected edges.');
  ctx.transaction((tx) {
    defineBlock(tx, unique, Vec3.zero, ents);
    tx.add(InsertEntity(unique, p, common: ctx.newCommon()));
  });
  ctx.message('Block "$unique" inserted: ${ents.length - hidden} visible, $hidden hidden edge(s).');
}
