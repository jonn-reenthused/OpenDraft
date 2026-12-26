import 'dart:math' as math;

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_occt/rover_occt.dart';

import 'text_outlines.dart';

final Expando<OcctShape> _shapes = Expando('occtShape');

/// The kernel shape of [s] in world coordinates (cached per entity).
OcctShape shapeOf(Solid3dEntity s) {
  final cached = _shapes[s];
  if (cached != null) return cached;
  var shape = s.brep.startsWith('SAT:') ? OcctShape.fromSat(s.brep.substring(4)) : OcctShape.fromBrep(s.brep);
  if (s.placement != Matrix4.identity()) shape = shape.transform(s.placement);
  return _shapes[s] = shape;
}

/// Tessellation tolerances for a shape of size [diagonal].
(double, double) tolerances(double diagonal) => (math.max(diagonal * 0.002, 1e-4), 0.3);

/// A solid entity for [shape] (stored in world coordinates).
Solid3dEntity solidFromShape(OcctShape shape, {EntityCommon common = const EntityCommon()}) {
  final m = shape.mass;
  final (lin, ang) = tolerances(m.bbox.diagonal);
  final t = shape.tessellate(linear: lin, angular: ang);
  final e = Solid3dEntity(brep: shape.toBrep(), localMesh: t.mesh, edgeIds: t.edgeIds.toList(), common: common);
  _shapes[e] = shape;
  return e;
}

/// Per-entity world meshes; solids re-tessellated finely when the kernel is
/// available. Used by mesh-oriented exports (STL, 3MF, OpenSCAD polyhedra).
List<Mesh3> exportMeshes(List<Entity> entities) => [
      for (final e in entities)
        switch (e) {
          Solid3dEntity() when OcctKernel.available =>
            shapeOf(e).tessellate(linear: tolerances(e.mesh.bbox.diagonal).$1 / 4, angular: 0.15).mesh,
          Solid3dEntity() => e.mesh,
          MeshEntity() => e.mesh,
          _ => null,
        }
    ].nonNulls.toList();

/// A closed mesh becomes a real B-rep solid when the kernel is available;
/// open meshes (and kernel-less platforms) stay mesh entities.
Entity meshOrSolid(Mesh3 m, EntityCommon common) {
  if (OcctKernel.available) {
    try {
      return solidFromShape(OcctShape.fromMesh(m, tolerance: m.bbox.diagonal * 1e-6), common: common);
    } on OcctException {
      // Not watertight — keep the mesh.
    }
  }
  return MeshEntity(m, common: common);
}

/// Re-tessellates solids that lack B-rep edges (e.g. read from a file) so
/// their edges display and can be picked. Not undoable; no-op without the
/// kernel.
int refreshSolids(Drawing d) {
  if (!OcctKernel.available) return 0;
  var n = 0;
  for (final e in d.allEntities.whereType<Solid3dEntity>().toList()) {
    if (e.brep.startsWith('SAT:')) {
      // An ACIS carrier read from a DXF: convert it into a real solid (the
      // SAT text is replaced by the native B-rep). Carriers outside the
      // analytic subset keep their SAT text and stay display-empty.
      try {
        d.loadEntity(solidFromShape(OcctShape.fromSat(e.brep.substring(4)), common: e.common));
        n++;
      } on Exception {
        // Leave it as a verbatim SAT carrier.
      }
      continue;
    }
    if (e.edgeIds.isNotEmpty) continue;
    try {
      final local = OcctShape.fromBrep(e.brep);
      final (lin, ang) = tolerances(e.localMesh.bbox.diagonal);
      final t = local.tessellate(linear: lin, angular: ang);
      d.loadEntity(e.copyWith(localMesh: t.mesh, edgeIds: t.edgeIds.toList()));
      n++;
    } on OcctException {
      // Leave unreadable B-reps as display meshes.
    }
  }
  if (n > 0) d.notifyExternalChange();
  return n;
}

/// Planar loops of a closed profile entity in 3D, or `null` if it is not a
/// closed planar profile. Text entities yield glyph outlines when a usable
/// TrueType font is found.
List<List<ProfileSegment>>? profileLoops(Drawing d, Entity e) {
  List<ProfileSegment> polyline(Polyline2 p, Matrix4 m) => [
        for (final s in p.segments)
          if (s.isArc)
            ArcSegment3(m.transform(s.start.toVec3()), m.transform(s.pointAt(0.5).toVec3()), m.transform(s.end.toVec3()))
          else
            LineSegment3(m.transform(s.start.toVec3()), m.transform(s.end.toVec3()))
      ];
  List<ProfileSegment> points(List<Vec2> pts, double z) => [
        for (var i = 0; i + 1 < pts.length; i++) LineSegment3(pts[i].toVec3(z), pts[i + 1].toVec3(z))
      ];
  switch (e) {
    case CircleEntity(:final center, :final radius):
      return [
        [CircleSegment3(center, Vec3.unitZ, radius)]
      ];
    case LwPolylineEntity():
      if (!e.closed || e.vertices.length < 2) return null;
      return [polyline(e.polyline, Matrix4.translation(Vec3(0, 0, e.elevation)))];
    case EllipseEntity(:final ellipse):
      if (!ellipse.isFull) return null;
      final pts = ellipse.tessellate(ellipse.majorAxis.length * 1e-3);
      if (!pts.first.equals(pts.last)) pts.add(pts.first);
      return [points(pts, e.center.z)];
    case SplineEntity():
      if (e.curves.isEmpty || !e.curves.first.isClosed) return null;
      final pts = e.curves.first.tessellate((e.bbox.width + e.bbox.height) * 1e-3);
      if (!pts.first.equals(pts.last)) pts.add(pts.first);
      return [points(pts, 0)];
    case RegionEntity():
      final m = e.frame.toWorldMatrix;
      return [for (final l in e.loops) polyline(l, m)];
    case TextLikeEntity() || MTextEntity():
      final r = textRegion(d, e);
      return r == null ? null : profileLoops(d, r);
    default:
      return null;
  }
}

/// A sweep or loft path for [e]: 3D segments of an open or closed curve,
/// or `null` if [e] is not a path-like curve.
List<ProfileSegment>? pathSegments(Drawing d, Entity e) {
  List<ProfileSegment> polyline(Polyline2 p, Matrix4 m) => [
        for (final s in p.segments)
          if (s.isArc)
            ArcSegment3(m.transform(s.start.toVec3()), m.transform(s.pointAt(0.5).toVec3()), m.transform(s.end.toVec3()))
          else
            LineSegment3(m.transform(s.start.toVec3()), m.transform(s.end.toVec3()))
      ];
  List<ProfileSegment> points(List<Vec2> pts, double z) => [
        for (var i = 0; i + 1 < pts.length; i++) LineSegment3(pts[i].toVec3(z), pts[i + 1].toVec3(z))
      ];
  switch (e) {
    case LineEntity(:final start, :final end):
      return [LineSegment3(start, end)];
    case ArcEntity(:final arc, :final center):
      return [ArcSegment3(arc.start.toVec3(center.z), arc.pointAt(0.5).toVec3(center.z), arc.end.toVec3(center.z))];
    case CircleEntity(:final center, :final radius):
      return [CircleSegment3(center, Vec3.unitZ, radius)];
    case LwPolylineEntity():
      if (e.vertices.length < 2) return null;
      return polyline(e.polyline, Matrix4.translation(Vec3(0, 0, e.elevation)));
    case EllipseEntity(:final ellipse):
      final pts = ellipse.tessellate(ellipse.majorAxis.length * 1e-3);
      if (ellipse.isFull && !pts.first.equals(pts.last)) pts.add(pts.first);
      return points(pts, e.center.z);
    case SplineEntity():
      if (e.curves.isEmpty) return null;
      final pts = e.curves.first.tessellate((e.bbox.width + e.bbox.height) * 1e-3);
      return points(pts, 0);
    case RegionEntity():
      final m = e.frame.toWorldMatrix;
      return [for (final l in e.loops) ...polyline(l, m)];
    default:
      return null;
  }
}

/// Tessellates the 3D path of [e] (same entities [pathSegments] accepts)
/// into a polyline for station math, or `null` if [e] is not path-like.
List<Vec3>? pathPolyline(Drawing d, Entity e) {
  final segs = pathSegments(d, e);
  if (segs == null) return null;
  final out = tessellateSegments(segs);
  return out.length >= 2 ? out : null;
}

/// Tessellates 3D profile segments into a polyline (arcs are sampled by
/// angle, circles closed).
List<Vec3> tessellateSegments(List<ProfileSegment> segs) {
  final out = <Vec3>[];
  void emit(Vec3 p) {
    if (out.isEmpty || out.last.distanceTo(p) > 1e-9) out.add(p);
  }
  for (final s in segs) {
    switch (s) {
      case LineSegment3(:final a, :final b):
        emit(a);
        emit(b);
      case CircleSegment3(:final center, :final normal, :final radius):
        var u = normal.cross(Vec3.unitX);
        if (u.lengthSquared < 1e-12) u = normal.cross(Vec3.unitY);
        u = u.normalized;
        final v = normal.cross(u);
        for (var i = 0; i <= 72; i++) {
          final a = 2 * math.pi * i / 72;
          emit(center + u * (radius * math.cos(a)) + v * (radius * math.sin(a)));
        }
      case ArcSegment3(:final start, :final mid, :final end):
        final f = _arcFrame(start, mid, end);
        if (f == null) {
          emit(start);
          emit(mid);
          emit(end);
        } else {
          final (o, u, v, r, sweep) = f;
          final n = (sweep.abs() / (math.pi / 18)).ceil().clamp(4, 96);
          for (var i = 0; i <= n; i++) {
            final a = sweep * i / n;
            emit(o + u * (r * math.cos(a)) + v * (r * math.sin(a)));
          }
        }
    }
  }
  return out;
}

/// Circle through [a], [m], [b]: center, in-plane basis (u toward [a]),
/// radius, and signed sweep angle from [a] through [m] to [b]. `null` when
/// the points are collinear.
(Vec3, Vec3, Vec3, double, double)? _arcFrame(Vec3 a, Vec3 m, Vec3 b) {
  final ba = m - a, ca = b - a;
  final n = ba.cross(ca);
  final n2 = n.lengthSquared;
  if (n2 < 1e-18) return null;
  final o = a + (ca.cross(n) * ba.lengthSquared + n.cross(ba) * ca.lengthSquared) / (2 * n2);
  final r = (a - o).length;
  final u = (a - o) / r;
  final v = n.normalized.cross(u);
  double th(Vec3 p) {
    final q = p - o;
    return math.atan2(q.dot(v), q.dot(u));
  }
  final tm = th(m);
  var te = th(b);
  if (tm <= 0) {
    while (te > tm) {
      te -= 2 * math.pi;
    }
  } else {
    while (te < tm) {
      te += 2 * math.pi;
    }
  }
  return (o, u, v, r, te);
}

/// Total length of a polyline.
double pathLength(List<Vec3> poly) {
  var l = 0.0;
  for (var i = 0; i + 1 < poly.length; i++) {
    l += poly[i].distanceTo(poly[i + 1]);
  }
  return l;
}

/// Point and direction at arc length [dist] along [poly] (clamped to ends).
(Vec3, Vec3) pathStation(List<Vec3> poly, double dist) {
  var rem = dist;
  for (var i = 0; i + 1 < poly.length; i++) {
    final seg = poly[i].distanceTo(poly[i + 1]);
    if (seg > 1e-12 && rem <= seg) {
      final dir = (poly[i + 1] - poly[i]) / seg;
      return (poly[i] + dir * rem, dir);
    }
    rem -= seg;
  }
  final dir = poly.length > 1 ? (poly.last - poly[poly.length - 2]).normalized : Vec3.unitX;
  return (poly.last, dir);
}

/// A kernel face for a profile entity; holes of regions are kept.
OcctShape faceOf(Drawing d, Entity e) {
  if (e is TextLikeEntity || e is MTextEntity) {
    final r = textRegion(d, e);
    if (r == null) throw CommandError('No usable TrueType font found for ${e.dxfType} style.');
    return faceOf(d, r);
  }
  final loops = profileLoops(d, e);
  if (loops == null) throw CommandError('${e.dxfType} is not a closed profile.');
  if (e is RegionEntity) {
    // A region may hold several areas; make one face per outer loop.
    final outers = [for (final l in e.loops) if (l.signedArea > 0) l];
    if (outers.length > 1) {
      final faces = <OcctShape>[];
      for (final o in outers) {
        final holes = [for (final l in e.loops) if (l.signedArea < 0 && curveContains(o, l.vertices.first.point)) l];
        faces.add(faceOf(d, e.copyWith(loops: [o, ...holes])));
      }
      return OcctShape.compound(faces);
    }
    // The kernel expects every loop counter-clockwise; it reverses holes.
    final order = [for (final l in e.loops) l.signedArea < 0 ? l.reversed() : l]..sort((a, b) => b.signedArea.compareTo(a.signedArea));
    final m = e.frame.toWorldMatrix;
    final sorted = [
      for (final l in order)
        [
          for (final s in l.segments)
            if (s.isArc)
              ArcSegment3(m.transform(s.start.toVec3()), m.transform(s.pointAt(0.5).toVec3()), m.transform(s.end.toVec3()))
            else
              LineSegment3(m.transform(s.start.toVec3()), m.transform(s.end.toVec3()))
        ]
    ];
    return OcctShape.face(sorted);
  }
  return OcctShape.face(loops);
}

List<ProfileSegment> loftWire(Drawing d, Entity e) {
  final loops = profileLoops(d, e);
  if (loops == null) return throw const CommandError('Cross sections must be closed profiles.');
  if (loops.length == 1) return loops.single;
  // Several loops (region/text): the largest is the outer boundary.
  double area2(List<ProfileSegment> l) {
    var ax = 0.0, ay = 0.0, az = 0.0;
    Vec3? prev;
    for (final s in l) {
      if (s case CircleSegment3(:final radius)) return math.pi * radius * radius;
      for (final p in switch (s) {
        LineSegment3(:final a, :final b) => [a, b],
        ArcSegment3(:final start, :final mid, :final end) => [start, mid, end],
        CircleSegment3() => const <Vec3>[],
      }) {
        if (prev != null) {
          ax += (prev.y - p.y) * (prev.z + p.z);
          ay += (prev.z - p.z) * (prev.x + p.x);
          az += (prev.x - p.x) * (prev.y + p.y);
        }
        prev = p;
      }
    }
    return ax * ax + ay * ay + az * az;
  }

  return loops.reduce((a, b) => area2(a) >= area2(b) ? a : b);
}
