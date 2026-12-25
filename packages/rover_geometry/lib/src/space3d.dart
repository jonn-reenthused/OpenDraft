import 'dart:math' as math;
import 'dart:typed_data';

import 'matrix.dart';
import 'vec.dart';

/// Axis-aligned 3D bounding box.
class BBox3 {
  final Vec3 min;
  final Vec3 max;
  const BBox3(this.min, this.max);

  static const empty = BBox3(Vec3(double.infinity, double.infinity, double.infinity),
      Vec3(double.negativeInfinity, double.negativeInfinity, double.negativeInfinity));

  bool get isEmpty => min.x > max.x;
  Vec3 get center => min.midpoint(max);
  Vec3 get size => isEmpty ? Vec3.zero : max - min;
  double get diagonal => isEmpty ? 0 : size.length;

  BBox3 include(Vec3 p) => isEmpty
      ? BBox3(p, p)
      : BBox3(Vec3(math.min(min.x, p.x), math.min(min.y, p.y), math.min(min.z, p.z)),
          Vec3(math.max(max.x, p.x), math.max(max.y, p.y), math.max(max.z, p.z)));

  BBox3 union(BBox3 o) => o.isEmpty ? this : isEmpty ? o : include(o.min).include(o.max);

  static BBox3 fromPoints(Iterable<Vec3> pts) => pts.fold(empty, (b, p) => b.include(p));

  List<Vec3> get corners => [
        for (final x in [min.x, max.x])
          for (final y in [min.y, max.y])
            for (final z in [min.z, max.z]) Vec3(x, y, z)
      ];

  BBox3 transform(Matrix4 m) => isEmpty ? this : fromPoints(corners.map(m.transform));

  @override
  String toString() => 'BBox3($min, $max)';
}

/// An indexed triangle mesh with optional per-triangle face ids and edge
/// polylines (B-rep edges for display).
class Mesh3 {
  /// xyz triples.
  final Float64List positions;

  /// Three vertex indices per triangle (counter-clockwise = outward).
  final Uint32List indices;

  /// Per-triangle source face id (or empty).
  final Uint32List faceIds;

  /// Feature edges as polylines.
  final List<List<Vec3>> edges;

  Mesh3(this.positions, this.indices, {Uint32List? faceIds, this.edges = const []}) : faceIds = faceIds ?? Uint32List(0);

  factory Mesh3.fromTriangles(List<Vec3> vertices, List<int> triangles, {List<List<Vec3>> edges = const []}) => Mesh3(
        Float64List.fromList([for (final v in vertices) ...[v.x, v.y, v.z]]),
        Uint32List.fromList(triangles),
        edges: edges,
      );

  int get vertexCount => positions.length ~/ 3;
  int get triangleCount => indices.length ~/ 3;
  bool get isEmpty => indices.isEmpty;

  Vec3 vertex(int i) => Vec3(positions[i * 3], positions[i * 3 + 1], positions[i * 3 + 2]);

  (Vec3, Vec3, Vec3) triangle(int t) => (vertex(indices[t * 3]), vertex(indices[t * 3 + 1]), vertex(indices[t * 3 + 2]));

  Vec3 normal(int t) {
    final (a, b, c) = triangle(t);
    return (b - a).cross(c - a).normalized;
  }

  BBox3 get bbox {
    var b = BBox3.empty;
    for (var i = 0; i < vertexCount; i++) {
      b = b.include(vertex(i));
    }
    return b;
  }

  /// Total surface area.
  double get area {
    var s = 0.0;
    for (var t = 0; t < triangleCount; t++) {
      final (a, b, c) = triangle(t);
      s += (b - a).cross(c - a).length / 2;
    }
    return s;
  }

  /// Signed enclosed volume (positive for closed, outward-facing meshes).
  double get volume {
    var v = 0.0;
    for (var t = 0; t < triangleCount; t++) {
      final (a, b, c) = triangle(t);
      v += a.dot(b.cross(c)) / 6;
    }
    return v;
  }

  /// Whether every edge is shared by exactly two triangles.
  bool get isClosed {
    final count = <int, int>{};
    final n = vertexCount;
    for (var t = 0; t < triangleCount; t++) {
      for (var k = 0; k < 3; k++) {
        final a = indices[t * 3 + k], b = indices[t * 3 + (k + 1) % 3];
        final key = a < b ? a * n + b : b * n + a;
        count[key] = (count[key] ?? 0) + 1;
      }
    }
    return count.values.every((c) => c == 2);
  }

  Mesh3 transform(Matrix4 m) {
    final p = Float64List(positions.length);
    for (var i = 0; i < vertexCount; i++) {
      final v = m.transform(vertex(i));
      p[i * 3] = v.x;
      p[i * 3 + 1] = v.y;
      p[i * 3 + 2] = v.z;
    }
    // Mirroring flips winding.
    final det = m.at(0, 0) * (m.at(1, 1) * m.at(2, 2) - m.at(1, 2) * m.at(2, 1)) -
        m.at(0, 1) * (m.at(1, 0) * m.at(2, 2) - m.at(1, 2) * m.at(2, 0)) +
        m.at(0, 2) * (m.at(1, 0) * m.at(2, 1) - m.at(1, 1) * m.at(2, 0));
    var idx = indices;
    if (det < 0) {
      idx = Uint32List.fromList(indices);
      for (var t = 0; t < triangleCount; t++) {
        final tmp = idx[t * 3 + 1];
        idx[t * 3 + 1] = idx[t * 3 + 2];
        idx[t * 3 + 2] = tmp;
      }
    }
    return Mesh3(p, idx, faceIds: faceIds, edges: [for (final e in edges) [for (final v in e) m.transform(v)]]);
  }

  /// Merges vertices closer than [tolerance] (for STL import).
  Mesh3 welded([double tolerance = 1e-9]) {
    final map = <String, int>{};
    final out = <double>[];
    final idx = Uint32List(indices.length);
    final q = tolerance <= 0 ? 1e-12 : tolerance;
    for (var i = 0; i < indices.length; i++) {
      final v = vertex(indices[i]);
      final key = '${(v.x / q).round()},${(v.y / q).round()},${(v.z / q).round()}';
      idx[i] = map.putIfAbsent(key, () {
        out.addAll([v.x, v.y, v.z]);
        return out.length ~/ 3 - 1;
      });
    }
    return Mesh3(Float64List.fromList(out), idx, faceIds: faceIds, edges: edges);
  }

  /// Edges where adjacent triangle normals differ by more than [angle]
  /// radians, plus open boundary edges.
  List<List<Vec3>> featureEdges([double angle = 0.5]) {
    final n = vertexCount;
    final first = <int, int>{};
    final out = <List<Vec3>>[];
    final cos = math.cos(angle);
    final pairs = <int, (int, int)>{};
    for (var t = 0; t < triangleCount; t++) {
      for (var k = 0; k < 3; k++) {
        final a = indices[t * 3 + k], b = indices[t * 3 + (k + 1) % 3];
        final key = a < b ? a * n + b : b * n + a;
        final other = first[key];
        if (other == null) {
          first[key] = t;
          pairs[key] = (a, b);
        } else {
          pairs.remove(key);
          if (normal(t).dot(normal(other)) < cos) out.add([vertex(a), vertex(b)]);
        }
      }
    }
    for (final (a, b) in pairs.values) {
      out.add([vertex(a), vertex(b)]);
    }
    return out;
  }
}

/// A right-handed coordinate frame (UCS, OCS, or work plane).
class Frame3 {
  final Vec3 origin;
  final Vec3 xAxis;
  final Vec3 yAxis;
  Frame3(this.origin, Vec3 x, Vec3 y)
      : xAxis = x.normalized,
        yAxis = (y - x.normalized * y.dot(x.normalized)).normalized;

  static final world = Frame3(Vec3.zero, Vec3.unitX, Vec3.unitY);

  Vec3 get zAxis => xAxis.cross(yAxis);

  /// Frame whose Z is [normal] using the DXF arbitrary axis algorithm.
  factory Frame3.fromNormal(Vec3 normal, [Vec3 origin = Vec3.zero]) {
    final n = normal.normalized;
    final ax = (n.x.abs() < 1 / 64 && n.y.abs() < 1 / 64) ? Vec3.unitY.cross(n) : Vec3.unitZ.cross(n);
    final x = ax.normalized;
    return Frame3(origin, x, n.cross(x));
  }

  bool get isWorld => origin.equals(Vec3.zero) && xAxis.equals(Vec3.unitX) && yAxis.equals(Vec3.unitY);

  bool equals(Frame3 o, [double tol = 1e-9]) =>
      origin.equals(o.origin, tol) && xAxis.equals(o.xAxis, tol) && yAxis.equals(o.yAxis, tol);

  Matrix4 get toWorldMatrix => Matrix4.frame(origin, xAxis, yAxis, zAxis);
  Matrix4 get toLocalMatrix => toWorldMatrix.inverted();

  Vec3 toWorld(Vec3 local) => origin + xAxis * local.x + yAxis * local.y + zAxis * local.z;
  Vec3 toLocal(Vec3 world) {
    final d = world - origin;
    return Vec3(d.dot(xAxis), d.dot(yAxis), d.dot(zAxis));
  }

  Frame3 transform(Matrix4 m) => Frame3(m.transform(origin), m.transformVector(xAxis), m.transformVector(yAxis));
}

/// A ray for picking.
class Ray3 {
  final Vec3 origin;
  final Vec3 direction;
  Ray3(this.origin, Vec3 direction) : direction = direction.normalized;

  Vec3 at(double t) => origin + direction * t;

  /// Distance along the ray to triangle (a, b, c), or `null` (Möller–Trumbore).
  double? hitTriangle(Vec3 a, Vec3 b, Vec3 c) {
    final e1 = b - a, e2 = c - a;
    final p = direction.cross(e2);
    final det = e1.dot(p);
    if (det.abs() < 1e-14) return null;
    final inv = 1 / det;
    final s = origin - a;
    // Tolerance on the barycentric bounds so a ray through a shared edge is
    // not missed by both triangles.
    const eps = 1e-9;
    final u = s.dot(p) * inv;
    if (u < -eps || u > 1 + eps) return null;
    final q = s.cross(e1);
    final v = direction.dot(q) * inv;
    if (v < -eps || u + v > 1 + eps) return null;
    final t = e2.dot(q) * inv;
    return t >= 0 ? t : null;
  }

  /// Nearest hit on [mesh], or `null`.
  double? hitMesh(Mesh3 mesh) {
    if (!hitBox(mesh.bbox)) return null;
    double? best;
    for (var t = 0; t < mesh.triangleCount; t++) {
      final (a, b, c) = mesh.triangle(t);
      final d = hitTriangle(a, b, c);
      if (d != null && (best == null || d < best)) best = d;
    }
    return best;
  }

  bool hitBox(BBox3 b) {
    if (b.isEmpty) return false;
    var tmin = double.negativeInfinity, tmax = double.infinity;
    for (final (o, d, lo, hi) in [
      (origin.x, direction.x, b.min.x, b.max.x),
      (origin.y, direction.y, b.min.y, b.max.y),
      (origin.z, direction.z, b.min.z, b.max.z),
    ]) {
      if (d.abs() < 1e-15) {
        if (o < lo || o > hi) return false;
        continue;
      }
      var t1 = (lo - o) / d, t2 = (hi - o) / d;
      if (t1 > t2) (t1, t2) = (t2, t1);
      tmin = math.max(tmin, t1);
      tmax = math.min(tmax, t2);
      if (tmin > tmax) return false;
    }
    return tmax >= 0;
  }

  /// The point on segment [a]–[b] closest to this ray.
  Vec3 closestPointOnSegment(Vec3 a, Vec3 b) {
    Vec3 toRay(Vec3 p) => origin + direction * math.max(0, (p - origin).dot(direction));
    final v = b - a;
    final cc = v.dot(v);
    if (cc < 1e-24) return a;
    final bb = direction.dot(v);
    final den = cc - bb * bb;
    if (den < 1e-12 * cc) {
      // Parallel: nearest endpoint or projection of the ray origin.
      final pa = toRay(a).distanceTo(a), pb = toRay(b).distanceTo(b);
      final t0 = (origin - a).dot(v) / cc;
      final tp = a + v * t0.clamp(0, 1).toDouble();
      final pp = tp.distanceTo(origin);
      if (pp <= pa && pp <= pb) return tp;
      return pa <= pb ? a : b;
    }
    final w = origin - a;
    var tc = ((v.dot(w)) - bb * direction.dot(w)) / den;
    tc = tc.clamp(0, 1).toDouble();
    final sc = math.max(0.0, (a + v * tc - origin).dot(direction));
    tc = ((origin + direction * sc - a).dot(v) / cc).clamp(0, 1).toDouble();
    return a + v * tc;
  }

  /// Closest distance between this ray and segment [a]–[b].
  double distanceToSegment(Vec3 a, Vec3 b) {
    final p = closestPointOnSegment(a, b);
    final t = math.max(0.0, (p - origin).dot(direction));
    return (origin + direction * t).distanceTo(p);
  }
}

/// Standard view directions (from the target toward the eye).
enum NamedView {
  top('Top', Vec3(0, 0, 1)),
  bottom('Bottom', Vec3(0, 0, -1)),
  front('Front', Vec3(0, -1, 0)),
  back('Back', Vec3(0, 1, 0)),
  left('Left', Vec3(-1, 0, 0)),
  right('Right', Vec3(1, 0, 0)),
  swIso('SW Isometric', Vec3(-1, -1, 1)),
  seIso('SE Isometric', Vec3(1, -1, 1)),
  neIso('NE Isometric', Vec3(1, 1, 1)),
  nwIso('NW Isometric', Vec3(-1, 1, 1));

  final String label;
  final Vec3 direction;
  const NamedView(this.label, this.direction);
}

/// A 3D camera: orthographic or perspective, orbiting a target.
class Camera3 {
  final Vec3 target;

  /// Unit vector from the target toward the eye.
  final Vec3 direction;

  /// World-space up hint.
  final Vec3 up;

  /// World units visible vertically (orthographic) or the eye distance
  /// factor for perspective.
  final double height;
  final bool perspective;

  /// Lens length in mm (35 mm film equivalent), perspective only.
  final double lens;

  Camera3({
    this.target = Vec3.zero,
    Vec3 direction = Vec3.unitZ,
    Vec3? up,
    this.height = 100,
    this.perspective = false,
    this.lens = 50,
  })  : direction = direction.normalized,
        up = up ?? _defaultUp(direction.normalized);

  static Vec3 _defaultUp(Vec3 d) {
    if (d.z.abs() > 0.999) return d.z > 0 ? Vec3.unitY : -Vec3.unitY;
    return Vec3.unitZ;
  }

  factory Camera3.named(NamedView v, {Vec3 target = Vec3.zero, double height = 100}) =>
      Camera3(target: target, direction: v.direction, height: height);

  bool get isPlan => direction.equals(Vec3.unitZ, 1e-9) && up.equals(Vec3.unitY, 1e-9);

  /// Vertical field of view for [lens] on a 24 mm-high frame.
  double get fovY => 2 * math.atan(12 / lens);

  /// Eye distance so that [height] world units fill the view vertically.
  double get distance => perspective ? height / 2 / math.tan(fovY / 2) : height * 10;

  Vec3 get eye => target + direction * distance;

  Matrix4 get viewMatrix => Matrix4.lookAt(eye, target, up);

  /// Projection to clip space for an [aspect] (width / height) viewport.
  Matrix4 projection(double aspect, BBox3 scene) {
    final d = distance;
    final r = math.max(scene.diagonal, height);
    final far = d + r * 2 + 1;
    if (perspective) return Matrix4.perspective(fovY, aspect, math.max(d * 0.001, d - r * 2), far);
    final h = height / 2, w = h * aspect;
    return Matrix4.orthographic(-w, w, -h, h, math.max(1e-6, d - r * 2 - 1), far);
  }

  Camera3 copyWith({Vec3? target, Vec3? direction, Vec3? up, double? height, bool? perspective, double? lens}) => Camera3(
        target: target ?? this.target,
        direction: direction ?? this.direction,
        up: up ?? (direction != null ? null : this.up),
        height: height ?? this.height,
        perspective: perspective ?? this.perspective,
        lens: lens ?? this.lens,
      );

  /// Orbits about the target: [yaw] around world Z, [pitch] around the
  /// camera's right axis (radians). Keeps Z up and avoids flipping over.
  Camera3 orbit(double yaw, double pitch) {
    var d = Matrix4.rotation(Vec3.unitZ, yaw).transformVector(direction);
    final right = up.cross(d).normalized;
    final pitched = Matrix4.rotation(right.length < 1e-9 ? Vec3.unitX : right, pitch).transformVector(d);
    if (pitched.z.abs() < 0.9995) d = pitched;
    return Camera3(target: target, direction: d, up: Vec3.unitZ, height: height, perspective: perspective, lens: lens);
  }

  /// Screen-space camera axes (right, up) in world coordinates.
  (Vec3, Vec3) get screenAxes {
    final r = up.cross(direction).normalized;
    return (r, direction.cross(r).normalized);
  }

  /// Pans by a world-space offset in screen axes.
  Camera3 pan(double dx, double dy) {
    final (r, u) = screenAxes;
    return copyWith(target: target + r * dx + u * dy);
  }

  /// Fits [box] in a viewport with [aspect].
  Camera3 fit(BBox3 box, double aspect, {double margin = 1.1}) {
    if (box.isEmpty) return this;
    final (r, u) = screenAxes;
    var w = 0.0, h = 0.0;
    final c = box.center;
    for (final p in box.corners) {
      w = math.max(w, (p - c).dot(r).abs() * 2);
      h = math.max(h, (p - c).dot(u).abs() * 2);
    }
    return copyWith(target: c, height: math.max(h, w / aspect) * margin + 1e-9);
  }
}

/// What kind of geometry an [AlignFeature] came from.
enum AlignFeatureKind { point, line, face }

/// A geometric feature picked for [alignTransform]: an anchor point and,
/// for lines and faces, a direction (tangent or outward normal).
class AlignFeature {
  final Vec3 point;
  final Vec3? direction;
  final AlignFeatureKind kind;
  const AlignFeature({required this.point, this.direction, this.kind = AlignFeatureKind.point});
}

/// The rigid transform that snaps feature [s] onto feature [t].
///
/// The anchor points coincide afterwards. When both features carry a
/// direction they are aligned too: two faces mate (normals oppose, the
/// usual CAD mate), a face and a line align the line to the face normal,
/// and two lines align to the nearer of the two parallel orientations.
/// [flip] reverses the direction matching (e.g. coplanar faces instead
/// of a face-to-face mate).
Matrix4 alignTransform(AlignFeature s, AlignFeature t, {bool flip = false}) {
  final ds = s.direction, dt = t.direction;
  if (ds == null || dt == null || ds.lengthSquared < 1e-18 || dt.lengthSquared < 1e-18) {
    return Matrix4.translation(t.point - s.point);
  }
  final a = ds.normalized;
  var b = dt.normalized;
  if (flip) b = -b;
  final faceMate = s.kind == AlignFeatureKind.face && t.kind == AlignFeatureKind.face;
  if (faceMate) b = -b;
  // For line-to-line alignment the direction sign is irrelevant; pick
  // whichever needs the smaller rotation.
  if (!faceMate && s.kind != AlignFeatureKind.face && t.kind != AlignFeatureKind.face && a.dot(b) < 0) b = -b;
  final axis = a.cross(b);
  final angle = math.acos(a.dot(b).clamp(-1.0, 1.0));
  final r = axis.lengthSquared < 1e-18
      ? (angle > math.pi / 2 ? Matrix4.rotation(_perpAxis(a), math.pi) : Matrix4.identity())
      : Matrix4.rotation(axis.normalized, angle);
  final ps = r.transform(s.point);
  return Matrix4.translation(t.point - ps) * r;
}

/// A unit vector perpendicular to [v] (for 180° rotations).
Vec3 _perpAxis(Vec3 v) {
  final seed = v.x.abs() < v.y.abs() ? Vec3.unitX : Vec3.unitY;
  final axis = v.cross(seed);
  return axis.lengthSquared < 1e-18 ? Vec3.unitZ : axis.normalized;
}
