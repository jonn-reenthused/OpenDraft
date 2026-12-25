import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'bindings.dart' as b;
import 'sat.dart';

/// Thrown when an OpenCascade operation fails or the kernel is unavailable.
class OcctException implements Exception {
  final String message;
  const OcctException(this.message);
  @override
  String toString() => message;
}

/// Kernel availability (the native library is optional at build time).
abstract final class OcctKernel {
  static bool? _available;
  static String? _version;

  /// Whether the OpenCascade shim library is present.
  static bool get available {
    if (_available != null) return _available!;
    try {
      _version = b.rv_version().toDartString();
      _available = true;
    } on Object {
      _available = false;
    }
    return _available!;
  }

  static String? get version => available ? _version : null;

  static void require() {
    if (!available) throw const OcctException('The 3D kernel (OpenCascade) is not available in this build.');
  }
}

/// A segment of a planar profile for [OcctShape.face].
sealed class ProfileSegment {
  const ProfileSegment();
}

final class LineSegment3 extends ProfileSegment {
  final Vec3 a, b;
  const LineSegment3(this.a, this.b);
}

/// A circular arc through three points.
final class ArcSegment3 extends ProfileSegment {
  final Vec3 start, mid, end;
  const ArcSegment3(this.start, this.mid, this.end);
}

final class CircleSegment3 extends ProfileSegment {
  final Vec3 center, normal;
  final double radius;
  const CircleSegment3(this.center, this.normal, this.radius);
}

enum BooleanOp { union, subtract, intersect }

enum ExchangeFormat { step, iges }

/// Mass properties of a shape.
class MassProperties {
  final double volume;
  final double area;
  final Vec3 centroid;

  /// Ixx, Iyy, Izz, Ixy, Ixz, Iyz about the centroid (unit density).
  final List<double> inertia;
  final BBox3 bbox;
  const MassProperties(this.volume, this.area, this.centroid, this.inertia, this.bbox);
}

/// A B-rep shape owned by OpenCascade; freed automatically.
final class OcctShape implements Finalizable {
  static final _finalizer = NativeFinalizer(b.rvFreePtr);
  final Pointer<b.RvShape> _ptr;

  OcctShape._(this._ptr) {
    _finalizer.attach(this, _ptr.cast(), detach: this);
  }

  static OcctShape _check(Pointer<b.RvShape> p) {
    if (p == nullptr) throw OcctException(b.rv_last_error().toDartString());
    return OcctShape._(p);
  }

  static T _withDoubles<T>(List<double> v, T Function(Pointer<Double>) f) {
    final p = calloc<Double>(v.isEmpty ? 1 : v.length);
    try {
      for (var i = 0; i < v.length; i++) {
        p[i] = v[i];
      }
      return f(p);
    } finally {
      calloc.free(p);
    }
  }

  static List<double> _axis(Vec3 o, Vec3 d) => [o.x, o.y, o.z, d.x, d.y, d.z];

  /// A solid sewn from a triangle soup (e.g. an imported STL/3MF/F3D mesh).
  /// Throws [OcctException] when the mesh is not closed.
  static OcctShape fromMesh(Mesh3 mesh, {double tolerance = 1e-6}) {
    OcctKernel.require();
    final pos = calloc<Double>(mesh.positions.isEmpty ? 1 : mesh.positions.length);
    final idx = calloc<Int32>(mesh.indices.isEmpty ? 1 : mesh.indices.length);
    try {
      pos.asTypedList(mesh.positions.length).setAll(0, mesh.positions);
      idx.asTypedList(mesh.indices.length).setAll(0, mesh.indices);
      return _check(b.rv_mesh_solid(pos, mesh.positions.length ~/ 3, idx, mesh.indices.length, tolerance));
    } finally {
      calloc.free(pos);
      calloc.free(idx);
    }
  }

  // --- Construction -------------------------------------------------------

  static OcctShape fromBrep(String brep) {
    OcctKernel.require();
    final bytes = utf8.encode(brep);
    final p = calloc<Uint8>(bytes.length + 1);
    try {
      p.asTypedList(bytes.length).setAll(0, bytes);
      return _check(b.rv_from_brep(p.cast(), bytes.length));
    } finally {
      calloc.free(p);
    }
  }

  static OcctShape box(Vec3 corner, double dx, double dy, double dz) {
    OcctKernel.require();
    return _check(b.rv_box(corner.x, corner.y, corner.z, dx, dy, dz));
  }

  static OcctShape cylinder(Vec3 base, double radius, double height, {Vec3 axis = Vec3.unitZ}) {
    OcctKernel.require();
    return _withDoubles(_axis(base, axis), (ax) => _check(b.rv_cylinder(ax, radius, height)));
  }

  static OcctShape cone(Vec3 base, double baseRadius, double topRadius, double height, {Vec3 axis = Vec3.unitZ}) {
    OcctKernel.require();
    return _withDoubles(_axis(base, axis), (ax) => _check(b.rv_cone(ax, baseRadius, topRadius, height)));
  }

  static OcctShape sphere(Vec3 center, double radius) {
    OcctKernel.require();
    return _check(b.rv_sphere(center.x, center.y, center.z, radius));
  }

  static OcctShape torus(Vec3 center, double major, double minor, {Vec3 axis = Vec3.unitZ}) {
    OcctKernel.require();
    return _withDoubles(_axis(center, axis), (ax) => _check(b.rv_torus(ax, major, minor)));
  }

  static OcctShape wedge(Vec3 corner, double dx, double dy, double dz) {
    OcctKernel.require();
    return _check(b.rv_wedge(corner.x, corner.y, corner.z, dx, dy, dz));
  }

  static List<double> _encodeLoop(List<ProfileSegment> loop) => [
        loop.length.toDouble(),
        for (final s in loop)
          ...switch (s) {
            LineSegment3(:final a, :final b) => [0.0, a.x, a.y, a.z, b.x, b.y, b.z],
            ArcSegment3(:final start, :final mid, :final end) =>
              [1.0, start.x, start.y, start.z, mid.x, mid.y, mid.z, end.x, end.y, end.z],
            CircleSegment3(:final center, :final normal, :final radius) =>
              [2.0, center.x, center.y, center.z, normal.x, normal.y, normal.z, radius],
          }
      ];

  /// A planar face from closed loops (the first is the outer boundary).
  static OcctShape face(List<List<ProfileSegment>> loops) {
    OcctKernel.require();
    final data = [loops.length.toDouble(), for (final l in loops) ..._encodeLoop(l)];
    return _withDoubles(data, (p) => _check(b.rv_face(p, data.length)));
  }

  /// A solid lofted through cross-section wires, in order. [ruled] gives
  /// straight transitions instead of smooth ones.
  static OcctShape loft(List<List<ProfileSegment>> sections, {bool ruled = false}) {
    OcctKernel.require();
    final data = [sections.length.toDouble(), for (final s in sections) ..._encodeLoop(s)];
    return _withDoubles(data, (p) => _check(b.rv_loft(p, data.length, ruled ? 1 : 0)));
  }

  /// Sweeps this face along [path]. The profile's center moves to the path
  /// start and stays perpendicular to it.
  OcctShape sweep(List<ProfileSegment> path) {
    final data = _encodeLoop(path);
    return _withDoubles(data, (p) => _check(b.rv_sweep(_ptr, p, data.length)));
  }

  /// A hollowed copy with walls of [thickness] (negative offsets inward).
  OcctShape shell(double thickness) => _check(b.rv_shell(_ptr, thickness));

  /// A hollowed copy with side walls [wall] thick and top/bottom caps of
  /// [top]/[bottom] thickness along world Z; a 0 cap opens that end.
  OcctShape shellLayers(double wall, double top, double bottom) => _check(b.rv_shell_layers(_ptr, wall, top, bottom));

  /// The half of this shape on the `positiveSide` of the plane through
  /// [origin] with [normal].
  OcctShape slice(Vec3 origin, Vec3 normal, {bool positiveSide = true}) => _withDoubles(
      [origin.x, origin.y, origin.z, normal.x, normal.y, normal.z],
      (p) => _check(b.rv_slice(_ptr, p, positiveSide ? 1 : -1)));

  /// The edges where the plane through [origin] with [normal] crosses this
  /// shape. Tessellate the result for the section polylines.
  OcctShape section(Vec3 origin, Vec3 normal) => _withDoubles(
      [origin.x, origin.y, origin.z, normal.x, normal.y, normal.z], (p) => _check(b.rv_section(_ptr, p)));

  /// This solid split along [tool] (a face or solid), as a compound — read
  /// the parts with [solidCount]/[solid].
  OcctShape split(OcctShape tool) => _check(b.rv_split(_ptr, tool._ptr));

  /// The 1-based face of this shape as a standalone shape.
  OcctShape faceAt(int index) => _check(b.rv_face_shape(_ptr, index));

  /// An open or closed wire from [loop] segments (same encoding as [face]).
  static OcctShape wire(List<ProfileSegment> loop) {
    OcctKernel.require();
    final data = _encodeLoop(loop);
    return _withDoubles(data, (p) => _check(b.rv_wire(p, data.length)));
  }

  /// Splits the 1-based [face] of this solid along [wire] projected onto it
  /// along [dir].
  OcctShape splitFace(int face, OcctShape wire, Vec3 dir) => _withDoubles(
      [dir.x, dir.y, dir.z], (p) => _check(b.rv_split_face(_ptr, face, wire._ptr, p)));

  /// Hidden-line projection onto the plane through [origin] with screen-right
  /// [xDir] and view direction [viewDir]. Returns the visible edge shape and
  /// the hidden edge shape (null when nothing is hidden), both displaced onto
  /// world XY — tessellate each for the projected polylines.
  (OcctShape, OcctShape?) hlr(Vec3 origin, Vec3 xDir, Vec3 viewDir) {
    OcctKernel.require();
    final p = calloc<Double>(9);
    final hid = calloc<Pointer<b.RvShape>>();
    try {
      var i = 0;
      for (final v in [origin, xDir, viewDir]) {
        p[i++] = v.x;
        p[i++] = v.y;
        p[i++] = v.z;
      }
      final vis = _check(b.rv_hlr(_ptr, p, hid));
      final h = hid.value;
      return (vis, h == nullptr ? null : OcctShape._(h));
    } finally {
      calloc
        ..free(p)
        ..free(hid);
    }
  }

  static OcctShape compound(List<OcctShape> shapes) {
    OcctKernel.require();
    final arr = calloc<Pointer<b.RvShape>>(shapes.isEmpty ? 1 : shapes.length);
    try {
      for (var i = 0; i < shapes.length; i++) {
        arr[i] = shapes[i]._ptr;
      }
      return _check(b.rv_compound(arr, shapes.length));
    } finally {
      calloc.free(arr);
    }
  }

  /// Builds a shape from ACIS SAT text (analytic subset: planes, circular
  /// cones/cylinders, spheres, tori; straight and ellipse edges). Throws
  /// [SatException] for anything outside the subset and [OcctException] when
  /// the build fails.
  static OcctShape fromSat(String sat) => fromSatFile(SatFile.parse(sat));

  /// Builds a shape from an already-parsed [SatFile] (e.g. one decoded from
  /// an ASM binary stream). Same failures as [fromSat].
  static OcctShape fromSatFile(SatFile f) {
    OcctKernel.require();
    final ir = f.toShapeIr().toNativeUtf8();
    try {
      return _check(b.rv_sat(ir));
    } finally {
      calloc.free(ir);
    }
  }

  static OcctShape import(String path, ExchangeFormat format) {
    OcctKernel.require();
    final p = path.toNativeUtf8();
    try {
      return _check(b.rv_import(p, format.index));
    } finally {
      calloc.free(p);
    }
  }

  static void export(List<OcctShape> shapes, String path, ExchangeFormat format) {
    OcctKernel.require();
    final arr = calloc<Pointer<b.RvShape>>(shapes.isEmpty ? 1 : shapes.length);
    final p = path.toNativeUtf8();
    try {
      for (var i = 0; i < shapes.length; i++) {
        arr[i] = shapes[i]._ptr;
      }
      if (b.rv_export(arr, shapes.length, p, format.index) == 0) throw OcctException(b.rv_last_error().toDartString());
    } finally {
      calloc
        ..free(arr)
        ..free(p);
    }
  }

  // --- Operations ----------------------------------------------------------

  OcctShape extrude(Vec3 direction, {double taper = 0}) => _check(b.rv_extrude(_ptr, direction.x, direction.y, direction.z, taper));

  OcctShape revolve(Vec3 origin, Vec3 axis, double angle) =>
      _withDoubles(_axis(origin, axis), (ax) => _check(b.rv_revolve(_ptr, ax, angle)));

  OcctShape boolean(OcctShape other, BooleanOp op) => _check(b.rv_boolean(_ptr, other._ptr, op.index));
  OcctShape union(OcctShape other) => boolean(other, BooleanOp.union);
  OcctShape subtract(OcctShape other) => boolean(other, BooleanOp.subtract);
  OcctShape intersect(OcctShape other) => boolean(other, BooleanOp.intersect);

  OcctShape _edgeOp(List<int> edges, Pointer<b.RvShape> Function(Pointer<Int32>) f) {
    final p = calloc<Int32>(edges.isEmpty ? 1 : edges.length);
    try {
      for (var i = 0; i < edges.length; i++) {
        p[i] = edges[i];
      }
      return _check(f(p));
    } finally {
      calloc.free(p);
    }
  }

  /// Moves [faces] (1-based face indices, as in `Mesh3.faceIds`) along
  /// their outward normals by the displacement [v] projected on each
  /// normal. Faces parallel to [v] are skipped; planar faces only.
  OcctShape moveFaces(List<int> faces, Vec3 v) => _edgeOp(
      faces, (p) => _withDoubles([v.x, v.y, v.z], (vp) => b.rv_move_face(_ptr, p, faces.length, vp)));

  /// Tapers [faces] (1-based face indices) by [angle] radians about the
  /// neutral plane through [neutralPoint] perpendicular to [pullDir] — the
  /// classic mold draft: each face keeps its trace on the neutral plane and
  /// tapers toward the pull direction.
  OcctShape draftFaces(List<int> faces, Vec3 pullDir, double angle, Vec3 neutralPoint) => _edgeOp(
      faces,
      (p) => _withDoubles(
          [pullDir.x, pullDir.y, pullDir.z],
          (dp) => _withDoubles([neutralPoint.x, neutralPoint.y, neutralPoint.z],
              (np) => b.rv_draft(_ptr, p, faces.length, dp, angle, np))));

  /// Joins the planar faces [faces] (1-based face indices) into one.
  OcctShape joinFaces(List<int> faces, {double tolerance = 1e-6}) =>
      _edgeOp(faces, (p) => b.rv_join_faces(_ptr, p, faces.length, tolerance));

  /// Rounds [edges] (1-based edge indices, as in [Tessellation.edgeIds]).
  OcctShape fillet(List<int> edges, double radius) => _edgeOp(edges, (p) => b.rv_fillet(_ptr, p, edges.length, radius));
  OcctShape chamfer(List<int> edges, double distance) => _edgeOp(edges, (p) => b.rv_chamfer(_ptr, p, edges.length, distance));

  OcctShape transform(Matrix4 m) => _withDoubles([
        m.at(0, 0), m.at(0, 1), m.at(0, 2), m.at(0, 3),
        m.at(1, 0), m.at(1, 1), m.at(1, 2), m.at(1, 3),
        m.at(2, 0), m.at(2, 1), m.at(2, 2), m.at(2, 3),
      ], (p) => _check(b.rv_transform(_ptr, p)));

  // --- Queries ------------------------------------------------------------

  int get solidCount => b.rv_count(_ptr, 0);
  int get faceCount => b.rv_count(_ptr, 1);
  int get edgeCount => b.rv_count(_ptr, 2);
  int get vertexCount => b.rv_count(_ptr, 3);
  bool get isValid => b.rv_is_valid(_ptr) == 1;

  /// The [index]th solid (1-based).
  OcctShape solid(int index) => _check(b.rv_sub_solid(_ptr, index));

  MassProperties get mass {
    final out = calloc<Double>(17);
    try {
      if (b.rv_mass(_ptr, out) == 0) throw OcctException(b.rv_last_error().toDartString());
      final v = out.asTypedList(17);
      return MassProperties(v[0], v[1], Vec3(v[2], v[3], v[4]), List.of(v.sublist(5, 11)),
          BBox3(Vec3(v[11], v[12], v[13]), Vec3(v[14], v[15], v[16])));
    } finally {
      calloc.free(out);
    }
  }

  String toBrep() {
    final len = calloc<Int64>();
    try {
      final p = b.rv_to_brep(_ptr, len);
      if (p == nullptr) throw OcctException(b.rv_last_error().toDartString());
      final s = utf8.decode(p.cast<Uint8>().asTypedList(len.value));
      b.rv_free_buffer(p.cast());
      return s;
    } finally {
      calloc.free(len);
    }
  }

  /// Triangulates faces and samples edges. [linear] is the maximum chord
  /// deviation in world units; [angular] the maximum angle in radians.
  Tessellation tessellate({double linear = 0.1, double angular = 0.35}) {
    final pos = calloc<Pointer<Double>>(), idx = calloc<Pointer<Uint32>>(), faces = calloc<Pointer<Uint32>>();
    final ep = calloc<Pointer<Double>>(), ec = calloc<Pointer<Int32>>(), eid = calloc<Pointer<Int32>>();
    final nv = calloc<Int32>(), nt = calloc<Int32>(), ne = calloc<Int32>();
    try {
      if (b.rv_mesh(_ptr, linear, angular, pos, nv, idx, nt, faces, ep, ec, eid, ne) == 0) {
        throw OcctException(b.rv_last_error().toDartString());
      }
      final positions = Float64List.fromList(pos.value.asTypedList(nv.value * 3));
      final indices = Uint32List.fromList(idx.value.asTypedList(nt.value * 3));
      final faceIds = Uint32List.fromList(faces.value.asTypedList(nt.value));
      final counts = ec.value.asTypedList(ne.value);
      final ids = Int32List.fromList(eid.value.asTypedList(ne.value));
      final total = counts.fold(0, (a, c) => a + c);
      final pts = ep.value.asTypedList(total * 3);
      final edges = <List<Vec3>>[];
      var o = 0;
      for (final c in counts) {
        edges.add([for (var k = 0; k < c; k++) Vec3(pts[(o + k) * 3], pts[(o + k) * 3 + 1], pts[(o + k) * 3 + 2])]);
        o += c;
      }
      for (final p in [pos.value.cast<Void>(), idx.value.cast<Void>(), faces.value.cast<Void>(), ep.value.cast<Void>(), ec.value.cast<Void>(), eid.value.cast<Void>()]) {
        b.rv_free_buffer(p);
      }
      return Tessellation(Mesh3(positions, indices, faceIds: faceIds, edges: edges), ids);
    } finally {
      for (final p in [pos, idx, faces, ep, ec, eid, nv, nt, ne]) {
        calloc.free(p);
      }
    }
  }
}

/// A shape's triangulation with B-rep edge polylines and their edge ids.
class Tessellation {
  final Mesh3 mesh;

  /// 1-based B-rep edge index for each of `mesh.edges`.
  final Int32List edgeIds;
  const Tessellation(this.mesh, this.edgeIds);
}
