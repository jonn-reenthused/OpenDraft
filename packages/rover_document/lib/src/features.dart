import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

import 'entity.dart';
import 'handle.dart';
import 'xdata.dart';

/// The parametric recipe that created a solid: which entities drive it and
/// the parameters of the operation. Recorded in the entity's rover XDATA, so
/// it survives DXF round-trips.
///
/// Params per op (solid-producing ops build a local shape; the entity's
/// placement carries the position/orientation):
/// - `extrude`: dx dy dz taper — the extrusion vector and taper in radians.
/// - `revolve`: ax ay az dx dy dz angle — axis point, axis direction, angle.
/// - `sweep`:   (no params — sources are profile then path).
/// - `loft`:    ruled — 1.0 for ruled, 0.0 for smooth.
/// - `box`/`wedge`: dx dy dz — local size.
/// - `cylinder`: r h; `cone`: r1 r2 h; `sphere`: r; `torus`: r tube.
/// - `union`/`intersect`: (no params — sources are the operands).
/// - `subtract`: nKeep — the first nKeep sources are the keep set
///   (unioned when more than one), the rest are the cutting tools.
/// - `shell`: wall top bottom — one source.
/// - `slice`: ox oy oz nx ny nz side — plane + kept half (1 or -1).
/// - `moveface`: dx dy dz n — displacement + n FaceProbes (7 doubles each).
/// - `joinfaces`: tol n — coplanarity tolerance + n FaceProbes.
/// - `fillet`/`chamfer`: size n — radius/distance + n EdgeProbes (12 each).
/// - `splitbody`: kind part — sources are body then tool (kind 0: profile
///   entity; kind 1: solid face + FaceProbe at params[2..8]; kind 2: whole
///   solid; kind 3: open curve swept along ±Z into a curtain face); part is
///   the 1-based sub-solid index this entity represents.
/// - `array`: type idx arrayId … — one member of an array; the member is a
///   copy of sources[0] under the transform the params describe (sources[1]
///   is the path entity for path arrays, not consumed). arrayId groups the
///   members of one array. type 0 rectangular: cols rows lvls dx dy dz;
///   type 1 polar: count cx cy cz fillDeg; type 2 path: count align ax ay az
///   a0 — evenly spaced along the path, anchored at its start point.
/// - `splitface`: FaceProbe (7) + nx ny nz — sources are solid then the
///   splitting-curve entity.
/// - `draft`: angle dx dy dz d n — draft angle (radians), pull direction,
///   the neutral plane's signed distance along it from the first face's
///   probe point (so the plane tracks the face), + n FaceProbes.
/// - `mitre`: px py pz nx ny nz side angleDeg — the blade plane + kept side
///   (absolute, like `slice`); angleDeg is display-only.
/// - `drill`: dia depth major pitch ax ay az ox oy oz FaceProbe — bit
///   diameter, depth (0 = through), thread spec (0 = untapped), the drill
///   axis (tilted off the face normal for angled holes), the hole point as
///   an offset from the probe point, + FaceProbe anchoring the face.
/// - `route`: dia depth FaceProbe a1 a2 a3 b1 b2 b3 — bit diameter, depth,
///   the FaceProbe anchoring the face, + channel end offsets from its point.
class FeatureRecipe {
  final String op;
  final List<Handle> sources;
  final List<double> params;
  const FeatureRecipe(this.op, this.sources, this.params);

  FeatureRecipe copyWith({List<double>? params}) => FeatureRecipe(op, sources, params ?? this.params);
}

/// XDATA flag set on entities consumed by a feature (hidden like consumed
/// sketches/bodies in parametric modelers).
const featureConsumedKey = 'feat.used';

/// The recipe stored on [e]'s common, or `null`.
FeatureRecipe? featureRecipe(Entity e) {
  final x = roverXdata(e.common);
  final op = x['feat'];
  if (op == null) return null;
  final sources = [
    for (final s in (x['feat.src'] ?? '').split(',')) if (s.isNotEmpty) Handle.parse(s)
  ];
  final params = [
    for (final s in (x['feat.p'] ?? '').split(',')) if (s.isNotEmpty) double.parse(s)
  ];
  return FeatureRecipe(op, sources, params);
}

/// [c] with [recipe] recorded (removes it when `null`).
EntityCommon withFeatureRecipe(EntityCommon c, FeatureRecipe? recipe) {
  final x = Map<String, String>.from(roverXdata(c));
  if (recipe == null) {
    x.remove('feat');
    x.remove('feat.src');
    x.remove('feat.p');
  } else {
    x['feat'] = recipe.op;
    x['feat.src'] = recipe.sources.map((h) => h.value.toRadixString(16)).join(',');
    x['feat.p'] = recipe.params.map((v) => '$v').join(',');
  }
  return withRoverXdata(c, x);
}

/// Whether [e] is flagged as consumed by a feature.
bool isFeatureConsumed(Entity e) => roverXdata(e.common)[featureConsumedKey] == '1';

/// [c] with the consumed flag set or cleared.
EntityCommon withFeatureConsumed(EntityCommon c, bool consumed) {
  final x = Map<String, String>.from(roverXdata(c));
  if (consumed) {
    x[featureConsumedKey] = '1';
  } else {
    x.remove(featureConsumedKey);
  }
  return withRoverXdata(c, x).copyWith(invisible: consumed);
}

/// XDATA field holding the last regeneration error of a feature, cleared on
/// success.
const featureErrorKey = 'feat.err';

/// The last regeneration error recorded on [e], or `null`.
String? featureError(Entity e) => roverXdata(e.common)[featureErrorKey];

/// [c] with the feature error set or cleared.
EntityCommon withFeatureError(EntityCommon c, String? error) {
  final x = Map<String, String>.from(roverXdata(c));
  if (error == null) {
    x.remove(featureErrorKey);
  } else {
    x[featureErrorKey] = error;
  }
  return withRoverXdata(c, x);
}

/// A geometric signature for re-resolving a B-rep face across regenerations
/// where face indices shift: an on-face point, the face normal, and its
/// area. Encoded as 7 doubles inside recipe params.
class FaceProbe {
  /// A point on the face (the centroid of its largest display triangle).
  final Vec3 point;

  /// The face normal at [point].
  final Vec3 normal;

  /// The face's display area.
  final double area;
  const FaceProbe(this.point, this.normal, this.area);

  static const size = 7;

  List<double> encode() => [point.x, point.y, point.z, normal.x, normal.y, normal.z, area];

  static FaceProbe decode(List<double> p, int o) =>
      FaceProbe(Vec3(p[o], p[o + 1], p[o + 2]), Vec3(p[o + 3], p[o + 4], p[o + 5]), p[o + 6]);

  /// A probe for the 1-based [faceId] of [mesh] (mesh.faceIds per triangle).
  static FaceProbe of(Mesh3 mesh, int faceId) {
    var best = -1;
    var bestArea = 0.0;
    var area = 0.0;
    for (var t = 0; t < mesh.triangleCount; t++) {
      if (mesh.faceIds[t] != faceId) continue;
      final (a, b, c) = mesh.triangle(t);
      final at = (b - a).cross(c - a).length / 2;
      area += at;
      if (at > bestArea) {
        bestArea = at;
        best = t;
      }
    }
    if (best < 0) throw ArgumentError('No face with id $faceId.');
    final (a, b, c) = mesh.triangle(best);
    return FaceProbe((a + b + c) / 3, (b - a).cross(c - a).normalized, area);
  }

  /// The 1-based face id on [mesh] best matching this probe, or `null` when
  /// no face has a roughly parallel normal or the closest one is too far.
  int? resolve(Mesh3 mesh, {double? tolerance}) {
    final tol = tolerance ?? mesh.bbox.diagonal * 0.5;
    int? best;
    var bs = double.infinity, bd = double.infinity;
    final byFace = <int, List<int>>{};
    for (var t = 0; t < mesh.triangleCount; t++) {
      (byFace[mesh.faceIds[t]] ??= []).add(t);
    }
    // A face whose normal points the same way as the probe's is the match;
    // anti-parallel faces are a fallback only (e.g. flipped tessellation).
    // Candidates are ranked by nearest-triangle distance, penalized by area
    // mismatch so a small lookalike face (e.g. a hole floor) can't steal a
    // moved face's probe; the raw distance still gates the match.
    for (final signed in const [true, false]) {
      for (final MapEntry(key: face, value: tris) in byFace.entries) {
        var parallel = false;
        var dmin = double.infinity;
        var faceArea = 0.0;
        for (final t in tris) {
          final (a, b, c) = mesh.triangle(t);
          final n = (b - a).cross(c - a);
          faceArea += n.length / 2;
          final dot = n.length > 1e-12 ? n.normalized.dot(normal) : 0.0;
          if (signed ? dot > 0.9 : dot.abs() > 0.9) parallel = true;
          final d = ((a + b + c) / 3 - point).length;
          if (d < dmin) dmin = d;
        }
        if (!parallel) continue;
        final score = dmin * (1 + (faceArea - area).abs() / math.max(faceArea, area));
        if (score < bs) {
          bs = score;
          bd = dmin;
          best = face;
        }
      }
      if (best != null) break;
    }
    return bd <= tol ? best : null;
  }
}

/// A geometric signature for re-resolving a B-rep edge across regenerations:
/// endpoints, the arc-length midpoint, and the tangent there. Encoded as 12
/// doubles inside recipe params.
class EdgeProbe {
  final Vec3 a, b, mid, tangent;
  const EdgeProbe(this.a, this.b, this.mid, this.tangent);

  static const size = 12;

  List<double> encode() =>
      [a.x, a.y, a.z, b.x, b.y, b.z, mid.x, mid.y, mid.z, tangent.x, tangent.y, tangent.z];

  static EdgeProbe decode(List<double> p, int o) => EdgeProbe(
      Vec3(p[o], p[o + 1], p[o + 2]), Vec3(p[o + 3], p[o + 4], p[o + 5]),
      Vec3(p[o + 6], p[o + 7], p[o + 8]), Vec3(p[o + 9], p[o + 10], p[o + 11]));

  /// A probe for the edge polyline [pts].
  static EdgeProbe of(List<Vec3> pts) {
    var total = 0.0;
    for (var i = 0; i + 1 < pts.length; i++) {
      total += pts[i].distanceTo(pts[i + 1]);
    }
    var half = total / 2;
    var mid = pts.first, tan = Vec3.unitX;
    for (var i = 0; i + 1 < pts.length; i++) {
      final seg = pts[i].distanceTo(pts[i + 1]);
      if (half <= seg && seg > 1e-12) {
        final f = half / seg;
        mid = pts[i] + (pts[i + 1] - pts[i]) * f;
        tan = (pts[i + 1] - pts[i]).normalized;
        break;
      }
      half -= seg;
      mid = pts[i + 1];
    }
    return EdgeProbe(pts.first, pts.last, mid, tan);
  }

  /// The 1-based B-rep edge id on [edges] (parallel to [edgeIds]) best
  /// matching this probe, or `null` when the closest edge is too far.
  int? resolve(List<List<Vec3>> edges, List<int> edgeIds, {double? tolerance}) {
    final tol = tolerance ?? BBox3.fromPoints(edges.expand((e) => e)).diagonal * 0.5;
    int? best;
    var bs = double.infinity;
    for (var i = 0; i < edges.length && i < edgeIds.length; i++) {
      final q = EdgeProbe.of(edges[i]);
      final d = a.distanceTo(q.a) + b.distanceTo(q.b) + mid.distanceTo(q.mid);
      final ds = a.distanceTo(q.b) + b.distanceTo(q.a) + mid.distanceTo(q.mid);
      final score = d < ds ? d : ds;
      if (score < bs) {
        bs = score;
        best = edgeIds[i];
      }
    }
    return bs <= tol * 3 ? best : null;
  }
}
