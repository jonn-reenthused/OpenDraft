import 'dart:math' as math;
import 'dart:typed_data';

import 'curves.dart';
import 'space3d.dart';
import 'vec.dart';

/// A clipping half-space: geometry where `dot(p - origin, normal) >= 0` is
/// kept. `normal` points toward the kept side.
typedef ClipPlane = ({Vec3 origin, Vec3 normal});

double _side(Vec3 p, ClipPlane plane) => (p - plane.origin).dot(plane.normal);

/// Whether [p] is on the kept side of every plane.
bool keptByPlanes(Vec3 p, List<ClipPlane> planes, [double eps = 1e-9]) {
  for (final pl in planes) {
    if (_side(p, pl) < -eps) return false;
  }
  return true;
}

/// The kept part of segment [a]–[b], or `null` if entirely clipped away.
(Vec3, Vec3)? clipSegment(Vec3 a, Vec3 b, ClipPlane plane) {
  final sa = _side(a, plane), sb = _side(b, plane);
  if (sa >= 0 && sb >= 0) return (a, b);
  if (sa < 0 && sb < 0) return null;
  final t = sa / (sa - sb);
  final x = a + (b - a) * t;
  return sa >= 0 ? (a, x) : (x, b);
}

/// The kept pieces of an open polyline, clipped against every plane.
List<List<Vec3>> clipPolylines(List<Vec3> pts, List<ClipPlane> planes) {
  var pieces = <List<Vec3>>[pts];
  for (final plane in planes) {
    final next = <List<Vec3>>[];
    for (final poly in pieces) {
      List<Vec3>? cur;
      for (var i = 1; i < poly.length; i++) {
        final s = clipSegment(poly[i - 1], poly[i], plane);
        if (s == null) {
          if (cur != null) next.add(cur);
          cur = null;
        } else if (cur == null) {
          cur = [s.$1, s.$2];
        } else {
          cur
            ..add(s.$1)
            ..add(s.$2);
        }
      }
      if (cur != null) next.add(cur);
    }
    pieces = next;
    if (pieces.isEmpty) break;
  }
  // Merge collinear duplicate joints produced by clipped segments.
  return [
    for (final p in pieces)
      [
        p.first,
        for (var i = 1; i + 1 < p.length; i++)
          if (!p[i].equals(p[i - 1], 1e-9) || !p[i + 1].equals(p[i], 1e-9)) p[i],
        if (p.length > 1) p.last,
      ],
  ];
}

/// The result of clipping a mesh: the kept triangles and the boundary loops
/// the cut creates on the plane (suitable for a cap face).
class MeshClip {
  final Mesh3 mesh;
  final List<List<Vec3>> capLoops;
  const MeshClip(this.mesh, this.capLoops);
}

/// Clips [mesh] against the half-space, returning kept triangles and closed
/// boundary loops lying on the plane. Open remnants of non-manifold input are
/// dropped.
MeshClip clipMesh(Mesh3 mesh, ClipPlane plane, {double eps = 1e-9}) {
  final verts = <Vec3>[];
  final tris = <int>[];
  final cuts = <(Vec3, Vec3)>[];
  for (var t = 0; t < mesh.triangleCount; t++) {
    final (a, b, c) = mesh.triangle(t);
    final poly = _clipTri([a, b, c], plane, cuts);
    if (poly == null) continue;
    final base = verts.length;
    verts.addAll(poly);
    for (var i = 1; i + 1 < poly.length; i++) {
      tris.addAll([base, base + i, base + i + 1]);
    }
  }
  return MeshClip(Mesh3.fromTriangles(verts, tris), _chainLoops(cuts, eps));
}

/// Sutherland–Hodgman clip of one triangle; emits cut segments into [cuts].
List<Vec3>? _clipTri(List<Vec3> tri, ClipPlane plane, List<(Vec3, Vec3)> cuts) {
  final poly = <Vec3>[];
  final cut = <Vec3>[];
  for (var i = 0; i < 3; i++) {
    final a = tri[i], b = tri[(i + 1) % 3];
    final sa = _side(a, plane), sb = _side(b, plane);
    if (sa >= -1e-12) poly.add(a);
    if ((sa < 0) != (sb < 0)) {
      final x = a + (b - a) * (sa / (sa - sb));
      poly.add(x);
      cut.add(x);
    }
  }
  if (poly.length < 3) return null;
  if (cut.length == 2 && !cut[0].equals(cut[1], 1e-12)) cuts.add((cut[0], cut[1]));
  return poly;
}

/// Chains cut segments into closed loops, welding near-coincident endpoints.
List<List<Vec3>> _chainLoops(List<(Vec3, Vec3)> segs, double eps) {
  if (segs.isEmpty) return const [];
  final q = math.max(eps * 1e3, 1e-9);
  String key(Vec3 p) =>
      '${(p.x / q).round()},${(p.y / q).round()},${(p.z / q).round()}';
  // key -> (welded point, segment indices touching it)
  final weld = <String, Vec3>{};
  final adj = <String, List<int>>{};
  for (var i = 0; i < segs.length; i++) {
    for (final p in [segs[i].$1, segs[i].$2]) {
      final k = key(p);
      weld.putIfAbsent(k, () => p);
      (adj[k] ??= []).add(i);
    }
  }
  final used = List.filled(segs.length, false);
  final loops = <List<Vec3>>[];
  for (var start = 0; start < segs.length; start++) {
    if (used[start]) continue;
    used[start] = true;
    final loop = <Vec3>[weld[key(segs[start].$1)]!, weld[key(segs[start].$2)]!];
    // Extend the tail until it returns to the head or dead-ends.
    while (key(loop.last) != key(loop.first)) {
      final k = key(loop.last);
      var advanced = false;
      for (final si in adj[k] ?? const <int>[]) {
        if (used[si]) continue;
        used[si] = true;
        final (a, b) = segs[si];
        loop.add(key(a) == k ? weld[key(b)]! : weld[key(a)]!);
        advanced = true;
        break;
      }
      if (!advanced) break;
    }
    if (loop.length >= 4 && key(loop.last) == key(loop.first)) {
      final open = loop.sublist(0, loop.length - 1);
      // Drop vertices where the direction doesn't change.
      final simple = <Vec3>[];
      for (var i = 0; i < open.length; i++) {
        final a = open[(i + open.length - 1) % open.length], b = open[i], c = open[(i + 1) % open.length];
        final d = (b - a).cross(c - b);
        if (d.length > q * q) simple.add(b);
      }
      if (simple.length >= 3) loops.add(simple);
    }
  }
  return loops;
}

/// Builds the cap face for [capLoops] on the plane, with its outward normal
/// facing the removed side (opposing [plane]'s normal — the exposed face of
/// the kept material). Returns `null` when nothing triangulates.
Mesh3? sectionCapMesh(List<List<Vec3>> capLoops, ClipPlane plane) {
  if (capLoops.isEmpty) return null;
  final frame = Frame3.fromNormal(plane.normal, plane.origin);
  final loops2d = <List<Vec2>>[
    for (final l in capLoops) [for (final p in l) frame.toLocal(p).xy],
  ];
  // Classify loops by containment depth: even depth is an outer boundary,
  // odd a hole (a hole inside a hole nests a new outer).
  final depth = List.filled(loops2d.length, 0);
  for (var i = 0; i < loops2d.length; i++) {
    final p = loops2d[i].first;
    for (var j = 0; j < loops2d.length; j++) {
      if (i != j && curveContains(Polyline2.fromPoints(loops2d[j], closed: true), p)) depth[i]++;
    }
  }
  final outers = <int>[], holes = <int>[];
  for (var i = 0; i < loops2d.length; i++) {
    (depth[i].isEven ? outers : holes).add(i);
  }
  final verts = <Vec3>[];
  final tris = <int>[];
  for (final oi in outers) {
    final myHoles = <List<Vec2>>[];
    for (final hi in holes) {
      final p = loops2d[hi].first;
      var host = -1;
      double? hostArea;
      for (final oj in outers) {
        if (depth[oj] != depth[hi] - 1) continue; // must be one level up
        if (curveContains(Polyline2.fromPoints(loops2d[oj], closed: true), p)) {
          final a = _polyArea(loops2d[oj]).abs();
          if (hostArea == null || a < hostArea) {
            host = oj;
            hostArea = a;
          }
        }
      }
      if (host == oi) myHoles.add(loops2d[hi]);
    }
    for (final tri in earcut(loops2d[oi], myHoles)) {
      final base = verts.length;
      for (final p in [tri.$1, tri.$2, tri.$3]) {
        verts.add(frame.toWorld(Vec3(p.x, p.y, 0)));
      }
      tris.addAll([base, base + 1, base + 2]);
    }
  }
  if (tris.isEmpty) return null;
  final cap = Mesh3.fromTriangles(verts, tris);
  final (a, b, c) = cap.triangle(0);
  if ((b - a).cross(c - a).dot(plane.normal) > 0) {
    final idx = Uint32List(cap.indices.length);
    for (var i = 0; i < idx.length; i += 3) {
      idx[i] = cap.indices[i];
      idx[i + 1] = cap.indices[i + 2];
      idx[i + 2] = cap.indices[i + 1];
    }
    return Mesh3(cap.positions, idx);
  }
  return cap;
}

// ---------------------------------------------------------------------------
// Ear-clipping triangulation (port of the earcut bridging + clipping scheme).

/// Ear-clipping triangulation of a polygon: [outer] is the boundary and
/// [holes] are loops inside it. Orientations are normalized internally.
/// Returns triangles as vertex triples.
List<(Vec2, Vec2, Vec2)> earcut(List<Vec2> outer, [List<List<Vec2>> holes = const []]) {
  var poly = _stripClosed(outer);
  if (poly.length < 3) return const [];
  if (_polyArea(poly) < 0) poly = poly.reversed.toList();
  final hs = <List<Vec2>>[
    for (final h in holes)
      if (h.length >= 3) _stripClosed(h),
  ];
  hs.sort((a, b) {
    final la = a.reduce((m, p) => p.x < m.x ? p : m);
    final lb = b.reduce((m, p) => p.x < m.x ? p : m);
    return la.x == lb.x ? la.y.compareTo(lb.y) : la.x.compareTo(lb.x);
  });
  for (final h in hs) {
    poly = _bridgeHole(poly, h);
  }
  return _clipEars(poly);
}

List<Vec2> _stripClosed(List<Vec2> l) {
  final out = List.of(l);
  while (out.length > 1 && out.first.equals(out.last)) {
    out.removeLast();
  }
  return out;
}

double _polyArea(List<Vec2> l) {
  var a = 0.0;
  for (var i = 0; i < l.length; i++) {
    a += l[i].x * l[(i + 1) % l.length].y - l[(i + 1) % l.length].x * l[i].y;
  }
  return a / 2;
}

/// Splices [hole] into the [poly] ring at a visible bridge vertex, following
/// earcut's heuristics: leftmost hole vertex, ray cast left, nearest crossing
/// edge, then refinement by minimum tangent angle at the hole vertex.
List<Vec2> _bridgeHole(List<Vec2> poly, List<Vec2> hole) {
  var h = List.of(hole);
  if (_polyArea(h) > 0) h = h.reversed.toList(); // holes run clockwise
  var hi = 0;
  for (var i = 1; i < h.length; i++) {
    if (h[i].x < h[hi].x || (h[i].x == h[hi].x && h[i].y < h[hi].y)) hi = i;
  }
  final m = h[hi];
  // Nearest outer edge crossing the leftward ray from m.
  var qx = double.negativeInfinity;
  int? mi;
  for (var i = 0; i < poly.length; i++) {
    final a = poly[i], b = poly[(i + 1) % poly.length];
    if (a.y == b.y || m.y > math.max(a.y, b.y) || m.y < math.min(a.y, b.y)) continue;
    final x = a.x + (m.y - a.y) * (b.x - a.x) / (b.y - a.y);
    if (x <= m.x && x > qx) {
      qx = x;
      mi = a.x < b.x ? i : (i + 1) % poly.length;
      if (x == m.x) break;
    }
  }
  if (mi == null) return poly;
  var best = mi;
  // Refine: a vertex strictly inside the triangle (qx,m.y)-(poly[mi])-(m)
  // makes a closer bridge; prefer the minimum tangent angle at m.
  var tanMin = double.infinity;
  final tA = Vec2(qx, m.y), tB = poly[mi], tC = m;
  for (var i = 0; i < poly.length; i++) {
    final p = poly[i];
    if (p.x >= m.x || p.x <= poly[mi].x || !_inTri(tA, tB, tC, p)) continue;
    final tan = (p.y - m.y).abs() / (m.x - p.x);
    if (tan < tanMin || (tan == tanMin && p.x > poly[best].x)) {
      best = i;
      tanMin = tan;
    }
  }
  final b = poly[best];
  final out = <Vec2>[...poly.sublist(0, best + 1)];
  for (var i = 0; i <= h.length; i++) {
    out.add(h[(hi + i) % h.length]);
  }
  out.add(b);
  out.addAll(poly.sublist(best + 1));
  return out;
}

bool _inTri(Vec2 a, Vec2 b, Vec2 c, Vec2 p) {
  double cr(Vec2 u, Vec2 v, Vec2 w) => (v - u).cross(w - u);
  final s = cr(a, b, c);
  if (s.abs() < 1e-18) return false;
  final d1 = cr(a, b, p), d2 = cr(b, c, p), d3 = cr(c, a, p);
  return s > 0 ? (d1 > 0 && d2 > 0 && d3 > 0) : (d1 < 0 && d2 < 0 && d3 < 0);
}

/// Whether [p] lies on segment [a]–[b] (not counting its endpoints).
bool _onSeg(Vec2 a, Vec2 b, Vec2 p) {
  if ((b - a).cross(p - a).abs() > 1e-10) return false;
  final d = (p - a).dot(b - a);
  return d > 1e-12 && d < (b - a).dot(b - a) - 1e-12;
}

/// Whether open segment [a]–[b] properly crosses [c]–[d] (touching at shared
/// endpoints doesn't count).
bool _crosses(Vec2 a, Vec2 b, Vec2 c, Vec2 d) {
  double cr(Vec2 o, Vec2 u, Vec2 v) => (u - o).cross(v - o);
  final s1 = cr(a, b, c), s2 = cr(a, b, d), s3 = cr(c, d, a), s4 = cr(c, d, b);
  return ((s1 > 1e-12 && s2 < -1e-12) || (s1 < -1e-12 && s2 > 1e-12)) &&
      ((s3 > 1e-12 && s4 < -1e-12) || (s3 < -1e-12 && s4 > 1e-12));
}

List<(Vec2, Vec2, Vec2)> _clipEars(List<Vec2> poly) {
  final out = <(Vec2, Vec2, Vec2)>[];
  final idx = List.generate(poly.length, (i) => i);
  final n0 = poly.length;
  var guard = n0 * n0;
  while (idx.length > 3 && guard-- > 0) {
    var clipped = false;
    for (var i = 0; i < idx.length; i++) {
      final ia = idx[(i + idx.length - 1) % idx.length], ib = idx[i], ic = idx[(i + 1) % idx.length];
      final a = poly[ia], b = poly[ib], c = poly[ic];
      if ((b - a).cross(c - b) <= 1e-15) continue; // reflex or degenerate
      var blocked = false;
      for (var j = 0; j < idx.length; j++) {
        final jv = idx[j];
        if (jv == ia || jv == ib || jv == ic) continue;
        final p = poly[jv];
        if (_inTri(a, b, c, p) || _onSeg(a, c, p) || _onSeg(a, b, p) || _onSeg(b, c, p)) {
          blocked = true;
          break;
        }
      }
      if (!blocked) {
        // The ear's diagonal (a,c) must stay inside: it can't cross an edge
        // that shares neither endpoint.
        for (var j = 0; j < idx.length; j++) {
          final ju = idx[j], jv = idx[(j + 1) % idx.length];
          if (ju == ia || ju == ib || ju == ic || jv == ia || jv == ib || jv == ic) continue;
          if (_crosses(a, c, poly[ju], poly[jv])) {
            blocked = true;
            break;
          }
        }
      }
      if (blocked) continue;
      out.add((a, b, c));
      idx.removeAt(i);
      clipped = true;
      break;
    }
    if (!clipped) break; // degenerate input — leave the remainder alone
  }
  if (idx.length == 3) {
    final a = poly[idx[0]], b = poly[idx[1]], c = poly[idx[2]];
    if ((b - a).cross(c - a) > 1e-15) out.add((a, b, c));
  }
  return out;
}
