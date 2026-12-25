import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

/// Unit cube [0,1]^3 with outward-facing triangles (same as space3d_test).
Mesh3 cube() {
  final v = [
    for (final z in [0.0, 1.0])
      for (final y in [0.0, 1.0])
        for (final x in [0.0, 1.0]) Vec3(x, y, z)
  ];
  const quads = [
    [0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5],
  ];
  return Mesh3.fromTriangles(v, [for (final q in quads) ...[q[0], q[1], q[2], q[0], q[2], q[3]]]);
}

/// Box-with-box: outer box [0,3]^3 minus inner box [1,2]^3 → a shell with a
/// square hole through it when cut at z=1.5.
Mesh3 shell() {
  final out = cube().transform(Matrix4.scaling(3));
  final inner = cube().transform(Matrix4.translation(const Vec3(1, 1, 1)) *
      Matrix4.scaling(1));
  return Mesh3.fromTriangles(
    [for (var i = 0; i < out.vertexCount; i++) out.vertex(i),
     for (var i = 0; i < inner.vertexCount; i++) inner.vertex(i)],
    [for (var t = 0; t < out.triangleCount; t++) ...[out.indices[t * 3], out.indices[t * 3 + 1], out.indices[t * 3 + 2]],
     // Inner box flipped: it bounds removed material, normals point inward.
     for (var t = 0; t < inner.triangleCount; t++) ...[out.vertexCount + inner.indices[t * 3],
       out.vertexCount + inner.indices[t * 3 + 2], out.vertexCount + inner.indices[t * 3 + 1]]],
  );
}

void main() {
  test('clipMesh keeps the half and emits one cap loop', () {
    final r = clipMesh(cube(), (origin: const Vec3(0.5, 0, 0), normal: Vec3.unitX));
    expect(r.mesh.triangleCount, greaterThan(0));
    expect(r.mesh.bbox.min.x, closeTo(0.5, 1e-9));
    expect(r.mesh.bbox.max.x, closeTo(1, 1e-9));
    expect(r.capLoops, hasLength(1));
    expect(r.capLoops.single, hasLength(4)); // square cut
    for (final p in r.capLoops.single) {
      expect(p.x, closeTo(0.5, 1e-9));
    }
  });

  test('clipMesh opposite normal keeps the other half', () {
    final r = clipMesh(cube(), (origin: const Vec3(0.5, 0, 0), normal: const Vec3(-1, 0, 0)));
    expect(r.mesh.bbox.max.x, closeTo(0.5, 1e-9));
    expect(r.mesh.bbox.min.x, closeTo(0, 1e-9));
  });

  test('plane off the mesh keeps everything / drops everything', () {
    final keep = clipMesh(cube(), (origin: const Vec3(-5, 0, 0), normal: Vec3.unitX));
    expect(keep.mesh.triangleCount, 12);
    expect(keep.capLoops, isEmpty);
    final drop = clipMesh(cube(), (origin: const Vec3(5, 0, 0), normal: Vec3.unitX));
    expect(drop.mesh.triangleCount, 0);
    expect(drop.capLoops, isEmpty);
  });

  test('cap mesh covers the cut square', () {
    final pl = (origin: const Vec3(0.5, 0, 0), normal: Vec3.unitX);
    final r = clipMesh(cube(), pl);
    final cap = sectionCapMesh(r.capLoops, pl)!;
    expect(cap.area, closeTo(1, 1e-9));
    final (a, b, c) = cap.triangle(0);
    expect((b - a).cross(c - a).normalized.x, closeTo(-1, 1e-9),
        reason: 'cap normal faces the removed side (-x)');
  });

  test('cap of a hollow section has the hole cut out', () {
    final pl = (origin: const Vec3(0, 0, 1.5), normal: Vec3.unitZ);
    final r = clipMesh(shell(), pl);
    // Two loops: outer square + inner square hole.
    expect(r.capLoops, hasLength(2));
    final cap = sectionCapMesh(r.capLoops, pl)!;
    expect(cap.area, closeTo(9 - 1, 1e-6), reason: 'outer 9 minus hole 1');
  });

  test('clipPolylines splits a crossing line', () {
    final pieces = clipPolylines(
        [const Vec3(-1, 0, 0), const Vec3(1, 0, 0)], [(origin: Vec3.zero, normal: Vec3.unitX)]);
    expect(pieces, hasLength(1));
    expect(pieces.single.first.x, closeTo(0, 1e-12));
    expect(pieces.single.last.x, closeTo(1, 1e-12));
    expect(clipPolylines([const Vec3(-2, 0, 0), const Vec3(-1, 0, 0)],
        [(origin: Vec3.zero, normal: Vec3.unitX)]), isEmpty);
  });

  test('earcut triangulates a square with a hole', () {
    final tris = earcut(
      [const Vec2(0, 0), const Vec2(4, 0), const Vec2(4, 4), const Vec2(0, 4)],
      [
        [const Vec2(1, 1), const Vec2(1, 3), const Vec2(3, 3), const Vec2(3, 1)],
      ],
    );
    var area = 0.0;
    for (final (a, b, c) in tris) {
      area += ((b - a).cross(c - a) / 2).abs();
    }
    expect(area, closeTo(16 - 4, 1e-9));
    for (final (a, b, c) in tris) {
      expect((b - a).cross(c - a), greaterThan(0), reason: 'all triangles CCW');
    }
  });

  test('earcut triangulates a concave polygon', () {
    // L-shape
    final tris = earcut([
      const Vec2(0, 0), const Vec2(4, 0), const Vec2(4, 2), const Vec2(2, 2),
      const Vec2(2, 4), const Vec2(0, 4),
    ]);
    var area = 0.0;
    for (final (a, b, c) in tris) {
      area += ((b - a).cross(c - a) / 2).abs();
    }
    expect(area, closeTo(12, 1e-9));
    expect(tris, hasLength(4));
  });
}
