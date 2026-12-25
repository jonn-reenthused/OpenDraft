import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'view_transform.dart';

/// A [ViewTransform] for a 3D camera: world points on the ground plane
/// (Z = 0) map through the camera, so 2D overlays, snaps, and clicks work
/// in 3D views.
class ProjectedViewTransform extends ViewTransform {
  final Camera3 camera;
  final BBox3 scene;
  late final Matrix4 viewProjection = camera.projection(size.width / math.max(size.height, 1), scene) * camera.viewMatrix;
  late final Matrix4 _inverse = viewProjection.inverted();

  ProjectedViewTransform(this.camera, this.scene, Size size)
      : super(center: camera.target.xy, scale: size.height / math.max(camera.height, 1e-12), size: size);

  /// Screen position and NDC depth of a world point.
  (Offset, double) project3(Vec3 p) {
    final m = viewProjection;
    final w = m.at(3, 0) * p.x + m.at(3, 1) * p.y + m.at(3, 2) * p.z + m.at(3, 3);
    final x = (m.at(0, 0) * p.x + m.at(0, 1) * p.y + m.at(0, 2) * p.z + m.at(0, 3)) / w;
    final y = (m.at(1, 0) * p.x + m.at(1, 1) * p.y + m.at(1, 2) * p.z + m.at(1, 3)) / w;
    final z = (m.at(2, 0) * p.x + m.at(2, 1) * p.y + m.at(2, 2) * p.z + m.at(2, 3)) / w;
    return (Offset((x + 1) / 2 * size.width, (1 - y) / 2 * size.height), w <= 0 ? 2 : z);
  }

  Offset project(Vec3 p) => project3(p).$1;

  /// The pick ray through a screen point.
  Ray3 rayAt(Offset o) {
    final nx = o.dx / size.width * 2 - 1, ny = 1 - o.dy / size.height * 2;
    final a = _inverse.transform(Vec3(nx, ny, -1)), b = _inverse.transform(Vec3(nx, ny, 1));
    return Ray3(a, b - a);
  }

  /// Where the ray through [o] meets the plane Z = [z], if it does.
  Vec3? ground(Offset o, [double z = 0]) {
    final r = rayAt(o);
    if (r.direction.z.abs() < 1e-12) return null;
    final t = (z - r.origin.z) / r.direction.z;
    return t < 0 ? null : r.at(t);
  }

  @override
  double get pixelSize => camera.height / math.max(size.height, 1);

  @override
  Offset worldToScreen(Vec2 p) => project(p.toVec3());

  @override
  Offset worldToScreen3(Vec3 p) => project(p);

  /// The world point under [o] lying on the given plane ([origin], [normal]).
  Vec3? planePoint(Offset o, Vec3 origin, Vec3 normal) {
    final r = rayAt(o);
    final d = r.direction.dot(normal);
    if (d.abs() < 1e-12) return null;
    final t = (origin - r.origin).dot(normal) / d;
    return t <= 0 ? null : r.origin + r.direction * t;
  }

  @override
  Vec3 screenToGround(Offset o) => ground(o) ?? camera.target;

  @override
  Vec2 screenToWorld(Offset o) {
    final g = ground(o);
    if (g != null) return g.xy;
    // Looking along the ground: use the plane through the target facing the camera.
    final r = rayAt(o);
    final n = camera.direction;
    final t = (camera.target - r.origin).dot(n) / r.direction.dot(n);
    return r.at(t).xy;
  }

  @override
  BBox2 get visibleWorld {
    final range = camera.height * 50;
    var b = BBox2.empty;
    for (final c in [Offset.zero, Offset(size.width, 0), Offset(size.width, size.height), Offset(0, size.height)]) {
      final g = ground(c);
      final p = g == null || g.xy.distanceTo(camera.target.xy) > range ? camera.target.xy + (screenToWorld(c) - camera.target.xy).normalized * range : g.xy;
      b = b.union(BBox2.fromPoints([p]));
    }
    return b.union(BBox2.around(camera.target.xy, camera.height));
  }
}

/// Software 3D renderer: depth-sorted triangles and edge segments drawn
/// with [Canvas] (painter's algorithm). Used when Flutter GPU is not
/// available and in tests.
class Scene3DRenderer {
  final Drawing drawing;
  Scene3DRenderer(this.drawing);

  static const _highlight = Color(0xFF4FA3FF);

  void paint(Canvas canvas, ProjectedViewTransform view,
      {required VisualStyle style, Handle? space, Set<Handle> highlighted = const {}, Color background = const Color(0xFF212830)}) {
    final prims = <_Prim>[];
    final eye = view.camera.eye;
    final light = (view.camera.direction + Vec3.unitZ * 0.6 + view.camera.screenAxes.$1 * 0.3).normalized;
    final faces = style != VisualStyle.wireframe && style != VisualStyle.wireframe2d;
    final edges = style != VisualStyle.shaded;
    final depthRange = view.scene.diagonal + view.camera.height;
    final bias = 1e-4 * (view.camera.perspective ? 1 : depthRange / math.max(view.camera.distance, 1));
    final planes = sectionPlanes(drawing, space);

    void addSegment(Vec3 a, Vec3 b, Color c, double width) {
      final (pa, za) = view.project3(a);
      final (pb, zb) = view.project3(b);
      if (za > 1 || zb > 1 || za < -1 || zb < -1) return;
      prims.add(_Prim.segment(pa, pb, (za + zb) / 2 - bias, c, width));
    }

    void addPolyline(List<Vec3> pts, Color c, double width) {
      for (var i = 1; i < pts.length; i++) {
        addSegment(pts[i - 1], pts[i], c, width);
      }
    }

    void addMesh(Mesh3 m, List<List<Vec3>> meshEdges, Color base, bool hl, bool cull, double gloss) {
      var cur = m;
      final caps = <(Mesh3, ClipPlane)>[];
      var capLoops = <List<Vec3>>[];
      if (planes.isNotEmpty) {
        for (var i = 0; i < planes.length; i++) {
          final r = clipMesh(cur, planes[i]);
          cur = r.mesh;
          if (r.capLoops.isNotEmpty) {
            var cap = sectionCapMesh(r.capLoops, planes[i]);
            var loops = r.capLoops;
            // Clip the cap and its boundary by the planes applied afterwards.
            for (var j = i + 1; j < planes.length; j++) {
              if (cap != null) cap = clipMesh(cap, planes[j]).mesh;
              loops = [for (final l in loops) ...clipPolylines(l, [planes[j]])];
            }
            capLoops = [...capLoops, ...loops];
            if (cap != null && cap.triangleCount > 0) caps.add((cap, planes[i]));
          }
        }
      }
      void drawFaces(Mesh3 m, Color base, bool cull) {
        final eyeDir = view.camera.direction;
        for (var t = 0; t < m.triangleCount; t++) {
          final (a, b, c) = m.triangle(t);
          final n = (b - a).cross(c - a);
          final len = n.length;
          if (len < 1e-300) continue;
          final nn = n / len;
          final toEye = view.camera.perspective ? (eye - a).normalized : eyeDir;
          final facing = nn.dot(toEye);
          if (cull && facing < 0) continue;
          final (pa, za) = view.project3(a);
          final (pb, zb) = view.project3(b);
          final (pc, zc) = view.project3(c);
          if (za > 1 || zb > 1 || zc > 1) continue;
          final fn = facing < 0 ? -nn : nn;
          final lit = fn.dot(light);
          // Blinn specular from the material's specular gloss.
          final spec = gloss > 0 ? math.pow(math.max(0, fn.dot((light + toEye).normalized)), 4 + 60 * gloss).toDouble() * gloss : 0.0;
          final color = switch (style) {
            VisualStyle.hidden => background,
            VisualStyle.conceptual => _gooch(base, lit, spec),
            _ => _lambert(base, lit, spec),
          };
          prims.add(_Prim.triangle(pa, pb, pc, (za + zb + zc) / 3, hl ? Color.lerp(color, _highlight, 0.35)! : color));
        }
      }

      if (faces) {
        drawFaces(cur, base, cull);
        for (final (cap, _) in caps) {
          drawFaces(cap, base, cull);
        }
      }
      if (edges || hl) {
        final ec = hl ? _highlight : (faces ? const Color(0xFF101010) : base);
        for (final e in meshEdges) {
          for (final piece in clipPolylines(e, planes)) {
            addPolyline(piece, style == VisualStyle.hidden || !faces ? (hl ? _highlight : base) : ec, hl ? 2 : 1);
          }
        }
        // Cut boundaries read as emphasized edges.
        for (final l in capLoops) {
          addPolyline(l, hl ? _highlight : base, 2);
        }
      }
    }

    void addEntity(Entity e, Color? inherited, int depth, [Entity? parent]) {
      if (depth > 8 || !drawing.isVisible(e)) return;
      final hl = highlighted.contains(e.handle);
      final mat = drawing.materialOf(e, parent: parent);
      final rgb = mat?.diffuseRgb ?? drawing.effectiveColor(e).resolvedRgb;
      final opacity = (mat?.opacity ?? 1).clamp(0.0, 1.0);
      final color = inherited ??
          Color.fromARGB((255 * opacity).round(), (rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
      final gloss = (mat?.specularGlossFactor ?? 0).clamp(0.0, 1.0);
      switch (e) {
        case Solid3dEntity():
          final base = rgb == 0xFFFFFF ? color.withRed(0xC8).withGreen(0xCD).withBlue(0xD2) : color;
          addMesh(e.mesh, e.mesh.edges.isNotEmpty ? e.mesh.edges : e.mesh.featureEdges(), base, hl, true, gloss);
        case MeshEntity():
          final base = rgb == 0xFFFFFF ? color.withRed(0xC8).withGreen(0xCD).withBlue(0xD2) : color;
          addMesh(e.mesh, e.displayEdges, base, hl, e.mesh.isClosed, gloss);
        case RegionEntity():
          final m = e.frame.toWorldMatrix;
          for (final l in e.loops) {
            for (final piece in clipPolylines([for (final p in l.tessellate(view.pixelSize)) m.transform(p.toVec3())], planes)) {
              addPolyline(piece, hl ? _highlight : color, hl ? 2 : 1);
            }
          }
        case SectionPlaneEntity():
          // Translucent indicator quad + outline, drawn unclipped.
          final fill = hl ? _highlight.withAlpha(60) : const Color(0x2E4FA3FF);
          for (var t = 0; t < e.quadMesh.triangleCount; t++) {
            final (a, b, c) = e.quadMesh.triangle(t);
            final (pa, za) = view.project3(a);
            final (pb, zb) = view.project3(b);
            final (pc, zc) = view.project3(c);
            prims.add(_Prim.triangle(pa, pb, pc, (za + zb + zc) / 3, fill));
          }
          addPolyline([...e.quadPoints, e.quadPoints.first], hl ? _highlight : const Color(0xFF4FA3FF), 1.5);
        case InsertEntity():
          for (final p in drawing.renderParts(e)) {
            addEntity(p, hl ? _highlight : null, depth + 1, e);
          }
        default:
          final z = switch (e) { LwPolylineEntity(:final elevation) => elevation, CircleEntity(:final center) => center.z, ArcEntity(:final center) => center.z, _ => 0.0 };
          for (final c in drawing.curvesOf(e)) {
            for (final piece in clipPolylines([for (final p in c.tessellate(view.pixelSize * 0.5)) p.toVec3(z)], planes)) {
              addPolyline(piece, hl ? _highlight : color, hl ? 2 : 1);
            }
          }
      }
    }

    for (final e in drawing.entitiesOf(space ?? drawing.modelSpace)) {
      if (e is ViewportEntity) continue;
      addEntity(e, null, 0);
    }
    prims.sort((a, b) => b.depth.compareTo(a.depth));

    final paint = Paint()
      ..isAntiAlias = true
      ..strokeCap = StrokeCap.round;
    final tri = <Offset>[];
    final colors = <Color>[];
    void flush() {
      if (tri.isEmpty) return;
      canvas.drawVertices(Vertices(VertexMode.triangles, List.of(tri), colors: List.of(colors)), BlendMode.dst, Paint());
      tri.clear();
      colors.clear();
    }

    for (final p in prims) {
      if (p.points.length == 3) {
        tri.addAll(p.points);
        colors.addAll([p.color, p.color, p.color]);
      } else {
        flush();
        paint
          ..color = p.color
          ..strokeWidth = p.width;
        canvas.drawLine(p.points[0], p.points[1], paint);
      }
    }
    flush();
  }

  static Color _lambert(Color base, double lit, [double spec = 0]) {
    final k = 0.3 + 0.7 * math.max(0, lit);
    return Color.fromARGB((base.a * 255).round(), (base.r * 255 * k + 255 * spec).round().clamp(0, 255), (base.g * 255 * k + 255 * spec).round().clamp(0, 255), (base.b * 255 * k + 255 * spec).round().clamp(0, 255));
  }

  /// Cool-to-warm shading (as in AutoCAD's Conceptual style).
  static Color _gooch(Color base, double lit, [double spec = 0]) {
    const cool = Color(0xFF2B4C7E);
    final warm = Color.lerp(base, const Color(0xFFFFE8B0), 0.25)!;
    var c = Color.lerp(cool, warm, (lit + 1) / 2)!;
    if (spec > 0) c = Color.lerp(c, const Color(0xFFFFFFFF), spec.clamp(0.0, 1.0))!;
    return c.withAlpha((base.a * 255).round());
  }
}

class _Prim {
  final List<Offset> points;
  final double depth;
  final Color color;
  final double width;
  _Prim.triangle(Offset a, Offset b, Offset c, this.depth, this.color)
      : points = [a, b, c],
        width = 0;
  _Prim.segment(Offset a, Offset b, this.depth, this.color, this.width) : points = [a, b];
}

/// Scene bounds for camera fitting.
BBox3 sceneBounds(Drawing d, Handle space) {
  var b = BBox3.empty;
  for (final e in d.entitiesOf(space)) {
    if (!d.isVisible(e) || e is ViewportEntity) continue;
    if (e is Solid3dEntity || e is MeshEntity || e is RegionEntity) {
      b = b.union(e.bbox3);
    } else if (e is InsertEntity) {
      // Blocks: their solids and meshes in 3D, plus 2D content at Z = 0.
      for (final m in worldMeshes(d, e)) {
        b = b.union(m.bbox);
      }
      final bb = d.bboxOf(e);
      if (!bb.isEmpty) b = b.union(BBox3(Vec3(bb.minX, bb.minY, 0), Vec3(bb.maxX, bb.maxY, 0)));
    } else {
      final bb = d.bboxOf(e);
      if (!bb.isEmpty) b = b.union(BBox3(Vec3(bb.minX, bb.minY, 0), Vec3(bb.maxX, bb.maxY, 0)));
    }
  }
  return b;
}

/// Picks the entity under [screen]: nearest mesh hit along the ray, else
/// the nearest projected curve within [tolerancePx].
Entity? pick3d(Drawing d, ProjectedViewTransform view, Offset screen, {Handle? space, double tolerancePx = 6}) =>
    pickCandidates3d(d, view, screen, space: space, tolerancePx: tolerancePx).firstOrNull;

/// Entities under [screen], nearest first: mesh hits along the ray by
/// distance, then curve hits within [tolerancePx].
List<Entity> pickCandidates3d(Drawing d, ProjectedViewTransform view, Offset screen, {Handle? space, double tolerancePx = 6}) {
  final ray = view.rayAt(screen);
  final planes = sectionPlanes(d, space);
  final meshHits = <(Entity, double)>[];
  final curveHits = <(Entity, double)>[];
  for (final e in d.entitiesOf(space ?? d.modelSpace)) {
    if (!d.isVisible(e) || d.isLayerLocked(e.layer) || e is ViewportEntity) continue;
    final meshes = worldMeshes(d, e);
    if (meshes.isNotEmpty) {
      var bestT = double.infinity;
      for (final mesh in meshes) {
        final t = e is SectionPlaneEntity ? ray.hitMesh(mesh) : hitMeshSectioned(ray, mesh, planes);
        if (t != null && t < bestT) bestT = t;
      }
      if (bestT < double.infinity) meshHits.add((e, bestT));
      // Blocks may also hold 2D geometry; test their outline too.
      if (e is! InsertEntity) continue;
    }
    var bestPx = double.infinity;
    for (final c in d.curvesOf(e)) {
      final pts = c.tessellate(view.pixelSize * 2);
      for (var i = 1; i < pts.length; i++) {
        if (e is! SectionPlaneEntity &&
            planes.isNotEmpty &&
            (!keptByPlanes(pts[i - 1].toVec3(), planes) || !keptByPlanes(pts[i].toVec3(), planes))) {
          continue;
        }
        final a = view.worldToScreen(pts[i - 1]), b = view.worldToScreen(pts[i]);
        final dist = _segDist(screen, a, b);
        if (dist < bestPx) bestPx = dist;
      }
    }
    if (bestPx < tolerancePx) curveHits.add((e, bestPx));
  }
  meshHits.sort((a, b) => a.$2.compareTo(b.$2));
  curveHits.sort((a, b) => a.$2.compareTo(b.$2));
  final seen = <Handle>{};
  final all = [
    for (final h in [...meshHits, ...curveHits])
      if (seen.add(h.$1.handle)) h.$1,
  ];
  // Section planes rank behind geometry — the translucent quad should not
  // occlude picks of the model it cuts.
  return [...all.where((e) => e is! SectionPlaneEntity), ...all.whereType<SectionPlaneEntity>()];
}

/// Resolves the geometric feature under [screen] for ALIGN, treating the
/// scene as opaque: the nearest surface hit sets the pick depth, and
/// vertices or edges behind it are ignored. Priority: vertices/endpoints
/// (point), then edges and 2D curves (line, with tangent), then mesh faces
/// (with normal).
(Entity, AlignFeature)? pickFeature3d(Drawing d, ProjectedViewTransform view, Offset screen, {Handle? space, double tolerancePx = 6}) {
  final ray = view.rayAt(screen);
  final tolW = tolerancePx * view.pixelSize;
  final planes = sectionPlanes(d, space);
  final meshesOf = <Entity, List<Mesh3>>{};
  var tSurface = double.infinity;
  for (final e in d.entitiesOf(space ?? d.modelSpace)) {
    if (!d.isVisible(e) || d.isLayerLocked(e.layer) || e is ViewportEntity || e is SectionPlaneEntity) continue;
    final meshes = worldMeshes(d, e);
    meshesOf[e] = meshes;
    for (final mesh in meshes) {
      final t = hitMeshSectioned(ray, mesh, planes);
      if (t != null && t < tSurface) tSurface = t;
    }
  }
  (Entity, AlignFeature)? best;
  var bestRank = 3, bestD = double.infinity;
  void consider(Entity e, AlignFeature f, int rank, double dist) {
    if (rank < bestRank || (rank == bestRank && dist < bestD)) {
      bestRank = rank;
      bestD = dist;
      best = (e, f);
    }
  }

  bool visible(Vec3 p) => (p - ray.origin).dot(ray.direction) <= tSurface + tolW && keptByPlanes(p, planes);

  bool vertexHit(Entity e, Vec3 v) {
    final d2 = (view.project(v) - screen).distance;
    if (d2 <= tolerancePx && visible(v)) {
      consider(e, AlignFeature(point: v), 0, d2);
      return true;
    }
    return false;
  }

  for (final e in d.entitiesOf(space ?? d.modelSpace)) {
    final meshes = meshesOf[e];
    if (meshes == null) continue;
    for (final mesh in meshes) {
      for (final edge in mesh.edges) {
        for (var i = 0; i < edge.length; i++) {
          vertexHit(e, edge[i]);
          if (i == 0) continue;
          final a = view.project(edge[i - 1]), b = view.project(edge[i]);
          if (_segDist(screen, a, b) >= tolerancePx) continue;
          final cp = ray.closestPointOnSegment(edge[i - 1], edge[i]);
          if (!visible(cp)) continue;
          final dir = (edge[i] - edge[i - 1]).normalized;
          consider(e, AlignFeature(point: cp, direction: dir, kind: AlignFeatureKind.line), 1,
              ray.distanceToSegment(edge[i - 1], edge[i]));
        }
      }
      for (var t = 0; t < mesh.triangleCount; t++) {
        final (a, b, c) = mesh.triangle(t);
        final hit = ray.hitTriangle(a, b, c);
        if (hit != null && keptByPlanes(ray.at(hit), planes)) {
          consider(e, AlignFeature(point: ray.at(hit), direction: (b - a).cross(c - a).normalized, kind: AlignFeatureKind.face), 2, hit);
        }
      }
    }
    if (meshes.isNotEmpty && e is! InsertEntity) continue;
    for (final c in d.curvesOf(e)) {
      final pts = c.tessellate(view.pixelSize * 2);
      if (pts.isNotEmpty) {
        vertexHit(e, pts.first.toVec3());
        vertexHit(e, pts.last.toVec3());
      }
      for (var i = 1; i < pts.length; i++) {
        final a = view.worldToScreen(pts[i - 1]), b = view.worldToScreen(pts[i]);
        final dist = _segDist(screen, a, b);
        if (dist < tolerancePx) {
          final p3 = _nearestOnScreenSeg(screen, a, b, pts[i - 1], pts[i]);
          if (!visible(p3)) continue;
          final dir = (pts[i] - pts[i - 1]).toVec3().normalized;
          consider(e, AlignFeature(point: p3, direction: dir, kind: AlignFeatureKind.line), 1, dist);
        }
      }
    }
  }
  return best;
}

/// The solid and 1-based B-rep edge id under [screen], or `null`. Screen
/// picking honors occlusion: edges hidden behind a nearer surface lose.
(Solid3dEntity, int)? pickSolidEdge3d(Drawing d, ProjectedViewTransform view, Offset screen, {Handle? space, double tolerancePx = 6}) {
  final ray = view.rayAt(screen);
  final tolW = tolerancePx * view.pixelSize;
  final planes = sectionPlanes(d, space);
  var tSurface = double.infinity;
  final solids = <Solid3dEntity>[];
  for (final e in d.entitiesOf(space ?? d.modelSpace)) {
    if (!d.isVisible(e) || d.isLayerLocked(e.layer) || e is ViewportEntity || e is SectionPlaneEntity) continue;
    for (final mesh in worldMeshes(d, e)) {
      final t = hitMeshSectioned(ray, mesh, planes);
      if (t != null && t < tSurface) tSurface = t;
    }
    if (e is Solid3dEntity && e.edgeIds.isNotEmpty) solids.add(e);
  }
  bool visible(Vec3 p) => (p - ray.origin).dot(ray.direction) <= tSurface + tolW && keptByPlanes(p, planes);
  (Solid3dEntity, int)? best;
  var bestD = double.infinity;
  for (final e in solids) {
    final mesh = e.mesh;
    for (var i = 0; i < mesh.edges.length && i < e.edgeIds.length; i++) {
      final poly = mesh.edges[i];
      for (var k = 1; k < poly.length; k++) {
        final a = view.project(poly[k - 1]), b = view.project(poly[k]);
        if (_segDist(screen, a, b) >= tolerancePx) continue;
        final cp = ray.closestPointOnSegment(poly[k - 1], poly[k]);
        if (!visible(cp)) continue;
        final dist = ray.distanceToSegment(poly[k - 1], poly[k]);
        if (dist < bestD) {
          bestD = dist;
          best = (e, e.edgeIds[i]);
        }
      }
    }
  }
  return best;
}

/// The solid, 1-based B-rep face id, hit point and face normal under
/// [screen], or `null`. The nearest triangle hit wins, so picking honors
/// occlusion automatically.
(Solid3dEntity, int, Vec3, Vec3)? pickSolidFace3d(Drawing d, ProjectedViewTransform view, Offset screen,
    {Handle? space, double tolerancePx = 6}) {
  final ray = view.rayAt(screen);
  final planes = sectionPlanes(d, space);
  (Solid3dEntity, int, Vec3, Vec3)? best;
  var bestT = double.infinity;
  for (final e in d.entitiesOf(space ?? d.modelSpace)) {
    if (e is! Solid3dEntity || !d.isVisible(e) || d.isLayerLocked(e.layer)) continue;
    final mesh = e.mesh;
    if (mesh.faceIds.isEmpty || !ray.hitBox(mesh.bbox)) continue;
    for (var t = 0; t < mesh.triangleCount; t++) {
      final (a, b, c) = mesh.triangle(t);
      final hit = ray.hitTriangle(a, b, c);
      if (hit != null && hit < bestT && keptByPlanes(ray.at(hit), planes)) {
        bestT = hit;
        best = (e, mesh.faceIds[t], ray.at(hit), (b - a).cross(c - a).normalized);
      }
    }
  }
  return best;
}

Vec3 _nearestOnScreenSeg(Offset p, Offset a, Offset b, Vec2 wa, Vec2 wb) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  final t = len2 == 0 ? 0.0 : (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2).clamp(0.0, 1.0);
  return (wa + (wb - wa) * t).toVec3();
}

/// World meshes of solids and meshes, including those inside blocks.
/// Section planes contribute their indicator quad so picks can hit them.
List<Mesh3> worldMeshes(Drawing d, Entity e, [int depth = 0]) => switch (e) {
      Solid3dEntity() => [e.mesh],
      MeshEntity() => [e.mesh],
      SectionPlaneEntity() => [e.quadMesh],
      InsertEntity() when depth < 8 => [for (final p in d.renderParts(e)) ...worldMeshes(d, p, depth + 1)],
      _ => const [],
    };

/// The visible section planes' keep half-spaces in [space] (hidden planes
/// are off).
List<ClipPlane> sectionPlanes(Drawing d, Handle? space) => [
      for (final e in d.entitiesOf(space ?? d.modelSpace))
        if (e is SectionPlaneEntity && d.isVisible(e)) e.clipPlane,
    ];

/// Nearest kept hit on [mesh], honoring section planes, or `null`.
double? hitMeshSectioned(Ray3 ray, Mesh3 mesh, List<ClipPlane> planes) {
  if (planes.isEmpty) return ray.hitMesh(mesh);
  if (!ray.hitBox(mesh.bbox)) return null;
  double? best;
  for (var t = 0; t < mesh.triangleCount; t++) {
    final (a, b, c) = mesh.triangle(t);
    final h = ray.hitTriangle(a, b, c);
    if (h != null && (best == null || h < best) && keptByPlanes(ray.at(h), planes)) {
      best = h;
    }
  }
  return best;
}

double _segDist(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 == 0) return (p - a).distance;
  final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2).clamp(0.0, 1.0);
  return (p - (a + ab * t)).distance;
}

/// Exposes Float64List for callers building GPU buffers.
Float64List positionsOf(Mesh3 m) => m.positions;

/// The osnap mode a grip kind snaps as: corners are endpoints, edge
/// centres midpoints, face centres centre points, anything else a node.
OsnapMode grip3Mode(Grip3Kind? k) => switch (k) {
      Grip3Kind.corner => OsnapMode.endpoint,
      Grip3Kind.edge => OsnapMode.midpoint,
      Grip3Kind.face => OsnapMode.center,
      Grip3Kind.point => OsnapMode.node,
      _ => OsnapMode.endpoint,
    };

/// Nearest 3D grip of any entity within [tolerancePx] of the screen point
/// [at]: solid corners, edge centres and face centres (any entity's
/// [Entity.gripPoints3]). Keeps real Z — the 3D-snap side of grip-based
/// alignment. Grips whose mapped [OsnapMode] isn't in [modes] are skipped.
/// The entity under grip-edit ([exclude]) is skipped so a dragged solid
/// doesn't snap to itself.
(Vec3, OsnapMode, Handle)? gripSnap3d(
  Drawing d,
  ProjectedViewTransform view,
  Offset at, {
  Handle? space,
  Handle? exclude,
  Set<OsnapMode>? modes,
  double tolerancePx = 10,
}) {
  Vec3? best;
  OsnapMode? mode;
  Handle? hit;
  var bestD = tolerancePx;
  for (final e in d.entitiesOf(space ?? d.modelSpace)) {
    if (!d.isVisible(e) || e.handle == exclude) continue;
    final gs = e.gripPoints3;
    final ks = e.gripKinds3;
    for (var i = 0; i < gs.length; i++) {
      final m = grip3Mode(ks == null ? null : ks[i]);
      if (modes != null && !modes.contains(m)) continue;
      final dist = (view.worldToScreen3(gs[i]) - at).distance;
      if (dist <= bestD) {
        bestD = dist;
        best = gs[i];
        hit = e.handle;
        mode = m;
      }
    }
  }
  return best == null ? null : (best, mode!, hit!);
}

/// The selected entity's grip under the screen point [at], for starting a
/// 3D grip edit — screen-space hit testing (the click's world point is a
/// UCS-plane projection and can't reach grips above the plane).
(Entity, int)? gripHit3d(
  Drawing d,
  Iterable<Handle> selection,
  ProjectedViewTransform view,
  Offset at, {
  double tolerancePx = 10,
}) {
  (Entity, int)? best;
  var bestD = tolerancePx;
  for (final h in selection) {
    final e = d[h];
    if (e == null) continue;
    final gs = e.gripPoints3;
    for (var i = 0; i < gs.length; i++) {
      final dist = (view.worldToScreen3(gs[i]) - at).distance;
      if (dist <= bestD) {
        bestD = dist;
        best = (e, i);
      }
    }
  }
  return best;
}
