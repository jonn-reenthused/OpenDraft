import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

/// Whether [e] can be selected: visible and on an unlocked layer.
bool isSelectable(Drawing d, Entity e) => d.isVisible(e) && !d.isLayerLocked(e.layer);

/// The selectable entity closest to [p] within [tolerance], or `null`.
Entity? pickEntity(Drawing d, Vec2 p, double tolerance, {Handle? space}) =>
    pickCandidates(d, p, tolerance, space: space).firstOrNull;

/// Selectable entities near [p] within [tolerance], closest first.
List<Entity> pickCandidates(Drawing d, Vec2 p, double tolerance, {Handle? space}) {
  final hits = <(Entity, double)>[];
  for (final e in d.query(BBox2.around(p, tolerance), space: space)) {
    if (!isSelectable(d, e)) continue;
    var dist = double.infinity;
    final curves = d.outlineOf(e);
    // Text is picked anywhere inside its box; geometry near its curves.
    final filled = e is TextLikeEntity || e is MTextEntity;
    // Hatch interiors are picked only when nothing else is closer.
    if (e is HatchEntity && e.contains(p)) dist = tolerance * 0.999;
    // Solids and meshes (also inside blocks) pick inside their plan footprint.
    if (dist > tolerance * 0.999 && _insideFootprint(d, e, p, 0)) dist = tolerance * 0.999;
    // Images and underlays likewise pick inside their frame.
    if ((e is ImageEntity || e is PdfUnderlayEntity) && curves.isNotEmpty && curveContains(curves.first, p)) dist = tolerance * 0.999;
    for (final c in curves) {
      final cd = filled && curveContains(c, p) ? 0.0 : c.distanceTo(p);
      if (cd < dist) dist = cd;
    }
    if (curves.isEmpty) {
      for (final g in e.gripPoints) {
        final gd = g.distanceTo(p);
        if (gd < dist) dist = gd;
      }
    }
    if (dist <= tolerance) hits.add((e, dist));
  }
  hits.sort((a, b) => a.$2.compareTo(b.$2));
  return [for (final h in hits) h.$1];
}

/// Window selection: entities entirely inside [box].
List<Entity> selectWindow(Drawing d, BBox2 box, {Handle? space}) =>
    [for (final e in d.query(box, space: space)) if (isSelectable(d, e) && box.containsBox(d.bboxOf(e))) e];

bool _curveTouchesBox(Curve2 c, BBox2 box) {
  if (box.containsBox(c.bbox)) return true;
  final pts = c.tessellate(0.001 * (box.width + box.height + 1e-9));
  for (final p in pts) {
    if (box.containsPoint(p)) return true;
  }
  final edges = [
    Line2(box.min, Vec2(box.maxX, box.minY)),
    Line2(Vec2(box.maxX, box.minY), box.max),
    Line2(box.max, Vec2(box.minX, box.maxY)),
    Line2(Vec2(box.minX, box.maxY), box.min),
  ];
  for (final e in edges) {
    if (intersectCurves(c, e).isNotEmpty) return true;
  }
  return false;
}

/// Crossing selection: entities inside or crossing [box].
List<Entity> selectCrossing(Drawing d, BBox2 box, {Handle? space}) => [
      for (final e in d.query(box, space: space))
        if (isSelectable(d, e) &&
            (box.containsBox(d.bboxOf(e)) ||
                d.outlineOf(e).any((c) => _curveTouchesBox(c, box)) ||
                (d.outlineOf(e).isEmpty && e.gripPoints.any(box.containsPoint))))
          e
    ];

/// Fence selection: entities crossed by the open polyline [fence].
List<Entity> selectFence(Drawing d, List<Vec2> fence, {Handle? space}) {
  if (fence.length < 2) return const [];
  final path = Polyline2.fromPoints(fence);
  return [
    for (final e in d.query(path.bbox, space: space))
      if (isSelectable(d, e) && d.outlineOf(e).any((c) => intersectCurves(c, path).isNotEmpty)) e
  ];
}

/// Resolves the geometric feature under [p] for ALIGN: the nearest curve
/// as a line feature (anchor plus tangent), else a grip point, else the
/// click itself as a point on a hit entity.
(Entity, AlignFeature)? alignFeatureAt(Drawing d, Vec2 p, double tolerance, {Handle? space}) {
  (Entity, AlignFeature, double)? best;
  void consider(Entity e, AlignFeature f, double dist) {
    if (dist <= tolerance && (best == null || dist < best!.$3)) best = (e, f, dist);
  }

  for (final e in d.query(BBox2.around(p, tolerance), space: space)) {
    if (!isSelectable(d, e)) continue;
    // Curves first: a line feature is strictly more informative than a
    // point (point targets ignore the direction), and clicking exactly on
    // a vertex still anchors at that point.
    for (final c in d.outlineOf(e)) {
      final t = c.paramOf(p);
      final cp = c.pointAt(t);
      consider(e, AlignFeature(point: cp.toVec3(), direction: c.tangentAt(t).toVec3(), kind: AlignFeatureKind.line),
          cp.distanceTo(p));
    }
    for (final g in e.gripPoints) {
      consider(e, AlignFeature(point: g.toVec3()), g.distanceTo(p));
    }
    // Interior hits (solid footprints, image frames): the click is the anchor.
    if (_insideFootprint(d, e, p, 0)) consider(e, AlignFeature(point: p.toVec3()), tolerance * 0.999);
  }
  return best == null ? null : (best!.$1, best!.$2);
}

/// Whether [p] lies inside the XY projection of a solid or mesh in [e].
bool _insideFootprint(Drawing d, Entity e, Vec2 p, int depth) {
  final mesh = switch (e) { Solid3dEntity() => e.mesh, MeshEntity() => e.mesh, _ => null };
  if (mesh != null) {
    final b = mesh.bbox;
    if (b.isEmpty || p.x < b.min.x || p.x > b.max.x || p.y < b.min.y || p.y > b.max.y) return false;
    for (var t = 0; t < mesh.triangleCount; t++) {
      final (a, bb, c) = mesh.triangle(t);
      final d1 = (bb.xy - a.xy).cross(p - a.xy), d2 = (c.xy - bb.xy).cross(p - bb.xy), d3 = (a.xy - c.xy).cross(p - c.xy);
      final neg = d1 < 0 || d2 < 0 || d3 < 0, pos = d1 > 0 || d2 > 0 || d3 > 0;
      if (!(neg && pos)) return true;
    }
    return false;
  }
  if (e is InsertEntity && depth < 8) {
    if (!d.bboxOf(e).containsPoint(p)) return false;
    return d.renderParts(e).any((part) => _insideFootprint(d, part, p, depth + 1));
  }
  return false;
}
