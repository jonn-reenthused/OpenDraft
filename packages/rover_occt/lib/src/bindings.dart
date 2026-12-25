// Hand-written FFI bindings for src/rover_occt.h.
// ignore_for_file: non_constant_identifier_names
import 'dart:ffi';

import 'package:ffi/ffi.dart';

final class RvShape extends Opaque {}

@Native<Pointer<Utf8> Function()>()
external Pointer<Utf8> rv_last_error();
@Native<Pointer<Utf8> Function()>()
external Pointer<Utf8> rv_version();
@Native<Void Function(Pointer<RvShape>)>()
external void rv_free(Pointer<RvShape> s);
@Native<Void Function(Pointer<Void>)>()
external void rv_free_buffer(Pointer<Void> p);

/// Finalizer entry point (frees the native shape).
final Pointer<NativeFinalizerFunction> rvFreePtr = Native.addressOf<NativeFunction<Void Function(Pointer<RvShape>)>>(rv_free).cast();

@Native<Pointer<RvShape> Function(Pointer<Utf8>, Int64)>()
external Pointer<RvShape> rv_from_brep(Pointer<Utf8> data, int len);
@Native<Pointer<Utf8> Function(Pointer<RvShape>, Pointer<Int64>)>()
external Pointer<Utf8> rv_to_brep(Pointer<RvShape> s, Pointer<Int64> len);

@Native<Pointer<RvShape> Function(Double, Double, Double, Double, Double, Double)>()
external Pointer<RvShape> rv_box(double x, double y, double z, double dx, double dy, double dz);
@Native<Pointer<RvShape> Function(Pointer<Double>, Double, Double)>()
external Pointer<RvShape> rv_cylinder(Pointer<Double> ax, double r, double h);
@Native<Pointer<RvShape> Function(Pointer<Double>, Double, Double, Double)>()
external Pointer<RvShape> rv_cone(Pointer<Double> ax, double r1, double r2, double h);
@Native<Pointer<RvShape> Function(Double, Double, Double, Double)>()
external Pointer<RvShape> rv_sphere(double cx, double cy, double cz, double r);
@Native<Pointer<RvShape> Function(Pointer<Double>, Double, Double)>()
external Pointer<RvShape> rv_torus(Pointer<Double> ax, double major, double minor);
@Native<Pointer<RvShape> Function(Double, Double, Double, Double, Double, Double)>()
external Pointer<RvShape> rv_wedge(double x, double y, double z, double dx, double dy, double dz);
@Native<Pointer<RvShape> Function(Pointer<Double>, Int64)>()
external Pointer<RvShape> rv_face(Pointer<Double> data, int len);

@Native<Pointer<RvShape> Function(Pointer<RvShape>, Double, Double, Double, Double)>()
external Pointer<RvShape> rv_extrude(Pointer<RvShape> p, double dx, double dy, double dz, double taper);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<Double>, Double)>()
external Pointer<RvShape> rv_revolve(Pointer<RvShape> p, Pointer<Double> ax, double angle);
@Native<Pointer<RvShape> Function(Pointer<Double>, Int64, Int32)>()
external Pointer<RvShape> rv_loft(Pointer<Double> data, int len, int ruled);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<Double>, Int64)>()
external Pointer<RvShape> rv_sweep(Pointer<RvShape> profile, Pointer<Double> data, int len);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Double)>()
external Pointer<RvShape> rv_shell(Pointer<RvShape> s, double thickness);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Double, Double, Double)>()
external Pointer<RvShape> rv_shell_layers(Pointer<RvShape> s, double wall, double top, double bottom);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<Double>, Int32)>()
external Pointer<RvShape> rv_slice(Pointer<RvShape> s, Pointer<Double> p6, int keep);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<RvShape>)>()
external Pointer<RvShape> rv_split(Pointer<RvShape> s, Pointer<RvShape> tool);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Int32)>()
external Pointer<RvShape> rv_face_shape(Pointer<RvShape> s, int face);
@Native<Pointer<RvShape> Function(Pointer<Double>, Int64)>()
external Pointer<RvShape> rv_wire(Pointer<Double> data, int len);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Int32, Pointer<RvShape>, Pointer<Double>)>()
external Pointer<RvShape> rv_split_face(Pointer<RvShape> s, int face, Pointer<RvShape> wire, Pointer<Double> d3);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<Double>)>()
external Pointer<RvShape> rv_section(Pointer<RvShape> s, Pointer<Double> p6);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<Double>, Pointer<Pointer<RvShape>>)>()
external Pointer<RvShape> rv_hlr(Pointer<RvShape> s, Pointer<Double> p9, Pointer<Pointer<RvShape>> hiddenOut);
@Native<Pointer<RvShape> Function(Pointer<Utf8>)>()
external Pointer<RvShape> rv_sat(Pointer<Utf8> ir);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<RvShape>, Int32)>()
external Pointer<RvShape> rv_boolean(Pointer<RvShape> a, Pointer<RvShape> b, int op);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<Int32>, Int32, Pointer<Double>)>()
external Pointer<RvShape> rv_move_face(Pointer<RvShape> s, Pointer<Int32> faces, int n, Pointer<Double> v3);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<Int32>, Int32, Pointer<Double>, Double, Pointer<Double>)>()
external Pointer<RvShape> rv_draft(
    Pointer<RvShape> s, Pointer<Int32> faces, int n, Pointer<Double> d3, double angle, Pointer<Double> np3);
@Native<Pointer<RvShape> Function(Pointer<Double>, Int64, Pointer<Int32>, Int64, Double)>()
external Pointer<RvShape> rv_mesh_solid(Pointer<Double> pos, int nv, Pointer<Int32> idx, int ni, double tol);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<Int32>, Int32, Double)>()
external Pointer<RvShape> rv_join_faces(Pointer<RvShape> s, Pointer<Int32> faces, int n, double tol);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<Int32>, Int32, Double)>()
external Pointer<RvShape> rv_fillet(Pointer<RvShape> s, Pointer<Int32> edges, int n, double r);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<Int32>, Int32, Double)>()
external Pointer<RvShape> rv_chamfer(Pointer<RvShape> s, Pointer<Int32> edges, int n, double d);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Pointer<Double>)>()
external Pointer<RvShape> rv_transform(Pointer<RvShape> s, Pointer<Double> m12);
@Native<Pointer<RvShape> Function(Pointer<Pointer<RvShape>>, Int32)>()
external Pointer<RvShape> rv_compound(Pointer<Pointer<RvShape>> shapes, int n);

@Native<Int32 Function(Pointer<RvShape>, Int32)>()
external int rv_count(Pointer<RvShape> s, int kind);
@Native<Int32 Function(Pointer<RvShape>)>()
external int rv_is_valid(Pointer<RvShape> s);
@Native<Pointer<RvShape> Function(Pointer<RvShape>, Int32)>()
external Pointer<RvShape> rv_sub_solid(Pointer<RvShape> s, int index);
@Native<Int32 Function(Pointer<RvShape>, Pointer<Double>)>()
external int rv_mass(Pointer<RvShape> s, Pointer<Double> out);

@Native<
    Int32 Function(Pointer<RvShape>, Double, Double, Pointer<Pointer<Double>>, Pointer<Int32>, Pointer<Pointer<Uint32>>,
        Pointer<Int32>, Pointer<Pointer<Uint32>>, Pointer<Pointer<Double>>, Pointer<Pointer<Int32>>, Pointer<Pointer<Int32>>, Pointer<Int32>)>()
external int rv_mesh(
    Pointer<RvShape> s,
    double linear,
    double angular,
    Pointer<Pointer<Double>> positions,
    Pointer<Int32> vertexCount,
    Pointer<Pointer<Uint32>> indices,
    Pointer<Int32> triangleCount,
    Pointer<Pointer<Uint32>> faces,
    Pointer<Pointer<Double>> edgePoints,
    Pointer<Pointer<Int32>> edgeCounts,
    Pointer<Pointer<Int32>> edgeIds,
    Pointer<Int32> edgeCount);

@Native<Int32 Function(Pointer<Pointer<RvShape>>, Int32, Pointer<Utf8>, Int32)>()
external int rv_export(Pointer<Pointer<RvShape>> shapes, int n, Pointer<Utf8> path, int format);
@Native<Pointer<RvShape> Function(Pointer<Utf8>, Int32)>()
external Pointer<RvShape> rv_import(Pointer<Utf8> path, int format);
