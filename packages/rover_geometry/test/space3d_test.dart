import 'dart:convert';
import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

/// Unit cube [0,1]^3 with outward-facing triangles.
Mesh3 cube() {
  final v = [
    for (final z in [0.0, 1.0])
      for (final y in [0.0, 1.0])
        for (final x in [0.0, 1.0]) Vec3(x, y, z)
  ];
  // Quads (counter-clockwise from outside) split into triangles.
  const quads = [
    [0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5],
  ];
  return Mesh3.fromTriangles(v, [for (final q in quads) ...[q[0], q[1], q[2], q[0], q[2], q[3]]]);
}

void main() {
  test('matrix inverse, rotation, lookAt', () {
    final m = Matrix4.translation(const Vec3(1, 2, 3)) * Matrix4.rotation(const Vec3(1, 1, 0), 0.7) * Matrix4.scaling(2);
    final p = const Vec3(0.3, -4, 9);
    expect(m.inverted().transform(m.transform(p)).equals(p, 1e-9), isTrue);
    expect(Matrix4.rotation(Vec3.unitZ, math.pi / 2).transform(Vec3.unitX).equals(Vec3.unitY, 1e-12), isTrue);
    final v = Matrix4.lookAt(const Vec3(0, 0, 10), Vec3.zero, Vec3.unitY);
    expect(v.transform(Vec3.zero).equals(const Vec3(0, 0, -10), 1e-12), isTrue);
    expect(m.uniformScale, closeTo(2, 1e-9));
  });

  test('mesh measures, closed check, feature edges, transform, STL round trip', () {
    final c = cube();
    expect(c.volume, closeTo(1, 1e-12));
    expect(c.area, closeTo(6, 1e-12));
    expect(c.isClosed, isTrue);
    expect(c.featureEdges(), hasLength(12));
    final mirrored = c.transform(Matrix4.scaling(-1, 1, 1));
    expect(mirrored.volume, closeTo(1, 1e-12), reason: 'winding flipped for mirror');
    final bin = decodeStl(encodeStlBinary(c));
    expect(bin.vertexCount, 8);
    expect(bin.volume, closeTo(1, 1e-6));
    final asc = decodeStl(utf8.encode(encodeStlAscii(c)));
    expect(asc.triangleCount, 12);
    expect(asc.isClosed, isTrue);
    expect(() => decodeStl(utf8.encode('hello')), throwsFormatException);
  });

  test('frames: UCS transforms and the DXF arbitrary axis algorithm', () {
    final f = Frame3(const Vec3(10, 0, 0), Vec3.unitY, Vec3.unitZ);
    expect(f.zAxis.equals(Vec3.unitX, 1e-12), isTrue);
    final p = const Vec3(1, 2, 3);
    expect(f.toLocal(f.toWorld(p)).equals(p, 1e-12), isTrue);
    expect(f.toWorldMatrix.transform(p).equals(f.toWorld(p), 1e-12), isTrue);
    final ocs = Frame3.fromNormal(const Vec3(0, 0, -1));
    expect(ocs.xAxis.equals(const Vec3(-1, 0, 0), 1e-12), isTrue);
  });

  test('camera: named views, orbit keeps Z up, fit, projection', () {
    final iso = Camera3.named(NamedView.swIso);
    expect(iso.direction.equals(const Vec3(-1, -1, 1).normalized, 1e-12), isTrue);
    final (r, u) = iso.screenAxes;
    expect(r.z, closeTo(0, 1e-12));
    expect(u.z, greaterThan(0));
    final top = Camera3.named(NamedView.top);
    expect(top.isPlan, isTrue);
    final o = top.orbit(0, -0.5);
    expect(o.direction.z, lessThan(1));
    expect(o.up, Vec3.unitZ);
    final fitted = Camera3.named(NamedView.front).fit(const BBox3(Vec3.zero, Vec3(10, 2, 4)), 2);
    expect(fitted.target.equals(const Vec3(5, 1, 2), 1e-12), isTrue);
    expect(fitted.height, closeTo(5 * 1.1, 1e-6), reason: 'width 10 at aspect 2 dominates height 4');
    final clip = (fitted.projection(2, const BBox3(Vec3.zero, Vec3(10, 2, 4))) * fitted.viewMatrix).transform(const Vec3(10, 1, 2));
    expect(clip.x, closeTo(1 / 1.1, 1e-6));
    final persp = fitted.copyWith(perspective: true);
    expect(persp.distance, lessThan(fitted.distance));
  });

  test('rays hit triangles, boxes, and meshes', () {
    final ray = Ray3(const Vec3(0.5, 0.5, 5), const Vec3(0, 0, -1));
    expect(ray.hitMesh(cube()), closeTo(4, 1e-12));
    expect(Ray3(const Vec3(5, 5, 5), const Vec3(0, 0, -1)).hitMesh(cube()), isNull);
    expect(ray.distanceToSegment(const Vec3(2, 0.5, 0), const Vec3(2, 0.5, 1)), closeTo(1.5, 1e-12));
    expect(ray.closestPointOnSegment(const Vec3(0, 0.5, 0), const Vec3(2, 0.5, 0)).equals(const Vec3(0.5, 0.5, 0), 1e-12), isTrue);
  });

  test('alignTransform: point, line, and face features', () {
    // Point to point translates.
    final m1 = alignTransform(const AlignFeature(point: Vec3(1, 2, 3)), const AlignFeature(point: Vec3(10, 0, 0)));
    expect(m1.transform(const Vec3(1, 2, 3)).equals(const Vec3(10, 0, 0), 1e-12), isTrue);
    // Line to line: +X edge onto a +Y edge, anchors coincident.
    final m2 = alignTransform(
        const AlignFeature(point: Vec3(5, 0, 0), direction: Vec3.unitX, kind: AlignFeatureKind.line),
        const AlignFeature(point: Vec3(20, 30, 0), direction: Vec3.unitY, kind: AlignFeatureKind.line));
    expect(m2.transform(const Vec3(5, 0, 0)).equals(const Vec3(20, 30, 0), 1e-12), isTrue);
    expect(m2.transformVector(Vec3.unitX).equals(Vec3.unitY, 1e-9), isTrue);
    // Face mate: two upward normals become anti-parallel.
    final m3 = alignTransform(
        const AlignFeature(point: Vec3(0, 0, 10), direction: Vec3.unitZ, kind: AlignFeatureKind.face),
        const AlignFeature(point: Vec3(0, 0, 4), direction: Vec3.unitZ, kind: AlignFeatureKind.face));
    expect(m3.transformVector(Vec3.unitZ).equals(-Vec3.unitZ, 1e-9), isTrue);
    expect(m3.transform(const Vec3(0, 0, 10)).equals(const Vec3(0, 0, 4), 1e-9), isTrue);
    // Flip makes it coplanar-same-normal instead.
    final m4 = alignTransform(
        const AlignFeature(point: Vec3(0, 0, 10), direction: Vec3.unitZ, kind: AlignFeatureKind.face),
        const AlignFeature(point: Vec3(0, 0, 4), direction: Vec3.unitZ, kind: AlignFeatureKind.face),
        flip: true);
    expect(m4.transformVector(Vec3.unitZ).equals(Vec3.unitZ, 1e-9), isTrue);
    // Anti-parallel line picks the nearer orientation.
    final m5 = alignTransform(
        const AlignFeature(point: Vec3.zero, direction: Vec3.unitX, kind: AlignFeatureKind.line),
        const AlignFeature(point: Vec3(3, 0, 0), direction: Vec3(-1, 0, 0), kind: AlignFeatureKind.line));
    expect(m5.transformVector(Vec3.unitX).equals(Vec3.unitX, 1e-9), isTrue);
  });
}
