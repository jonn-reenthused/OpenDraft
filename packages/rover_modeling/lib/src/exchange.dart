import 'dart:io';

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_occt/rover_occt.dart';

import 'convert.dart';
import 'f3d.dart';
import 'scad.dart';
import 'three_mf.dart';

/// World meshes of solids and mesh entities, merged.
Mesh3 combinedMesh(Iterable<Entity> entities) {
  final pos = <double>[];
  final idx = <int>[];
  for (final e in entities) {
    final m = switch (e) { Solid3dEntity() => e.mesh, MeshEntity() => e.mesh, _ => null };
    if (m == null) continue;
    final base = pos.length ~/ 3;
    pos.addAll(m.positions);
    idx.addAll([for (final i in m.indices) i + base]);
  }
  return Mesh3.fromTriangles([for (var i = 0; i < pos.length; i += 3) Vec3(pos[i], pos[i + 1], pos[i + 2])], idx);
}

/// Writes [entities] to STL; returns the triangle count. Solids are
/// re-tessellated finely when the kernel is available.
Future<int> exportStl(List<Entity> entities, String path, {bool binary = true}) async {
  final mesh = combinedMesh([for (final m in exportMeshes(entities)) MeshEntity(m)]);
  if (binary) {
    await File(path).writeAsBytes(encodeStlBinary(mesh), flush: true);
  } else {
    await File(path).writeAsString(encodeStlAscii(mesh), flush: true);
  }
  return mesh.triangleCount;
}

String _ext(String path) => path.split('.').last.toLowerCase();

ExchangeFormat? _format(String ext) => switch (ext) {
      'step' || 'stp' => ExchangeFormat.step,
      'iges' || 'igs' => ExchangeFormat.iges,
      _ => null,
    };

/// Exports to STEP, IGES (solids, via the kernel), STL, 3MF, or OpenSCAD
/// (.scad/.csg) by extension. Pass [drawing] so solid feature recipes can
/// be resolved into readable CSG.
Future<void> exportFile(List<Entity> entities, String path, {Units units = Units.millimeters, Drawing? drawing}) async {
  final ext = _ext(path);
  if (ext == 'stl') {
    await exportStl(entities, path);
    return;
  }
  if (ext == '3mf') {
    await File(path).writeAsBytes(encode3mf(exportMeshes(entities), unit: units), flush: true);
    return;
  }
  if (ext == 'scad' || ext == 'csg') {
    await File(path).writeAsString(encodeScad(entities, drawing: drawing), flush: true);
    return;
  }
  final format = _format(ext) ?? (throw UnsupportedError('Unsupported 3D format ".$ext"'));
  final shapes = [for (final e in entities.whereType<Solid3dEntity>()) shapeOf(e)];
  if (shapes.isEmpty) throw UnsupportedError('STEP and IGES export needs solids');
  OcctShape.export(shapes, path, format);
}

/// Imports STEP/IGES (one solid entity per solid), STL, 3MF, SAT/SMT (ACIS /
/// Shape Manager text, via the analytic subset), F3D/F3Z (Fusion: real
/// B-rep bodies from the ASM `Breps.BlobParts` blobs, falling back to the
/// cached display tessellation for bodies outside the subset), or
/// SCAD/CSG (OpenSCAD, via the openscad CLI's flattened CSG tree — real
/// B-reps for the analytic subset, STL fallback for the rest). Watertight
/// meshes are upgraded to solids when the kernel is available.
Future<List<Entity>> importFile(String path, {EntityCommon common = const EntityCommon(), Units units = Units.unitless}) async {
  final ext = _ext(path);
  if (ext == 'stl') return [meshOrSolid(decodeStl(await File(path).readAsBytes()), common)];
  if (ext == '3mf') {
    return [for (final m in decode3mf(await File(path).readAsBytes(), units: units)) meshOrSolid(m, common)];
  }
  if (ext == 'scad' || ext == 'csg') {
    return importScadFile(path, common: common, units: units);
  }
  if (ext == 'sat' || ext == 'smt') {
    if (!OcctKernel.available) throw UnsupportedError('SAT/SMT import needs the geometry kernel');
    // One solid per body; bodies outside the analytic subset are skipped
    // rather than failing the whole file.
    final bodies = SatFile.parse(await File(path).readAsString()).bodies();
    final out = <Solid3dEntity>[];
    for (final (_, body) in bodies) {
      try {
        out.add(solidFromShape(OcctShape.fromSatFile(body), common: common));
      } on Exception {
        continue;
      }
    }
    if (out.isEmpty) {
      throw UnsupportedError('No supported bodies in this file (${bodies.length} skipped) — export STEP instead.');
    }
    return out;
  }
  if (ext == 'f3d' || ext == 'f3z') {
    final result = decodeF3dBodies(await File(path).readAsBytes(), common: common, units: units);
    if (result.solids.isEmpty && result.meshes.isEmpty) {
      throw UnsupportedError(result.lost > 0
          ? 'No supported bodies in this file (${result.lost} skipped) — export STEP or SAT from Fusion instead.'
          : 'No cached display meshes in this file — export it again from Fusion.');
    }
    return [
      ...result.solids,
      for (final m in result.meshes) meshOrSolid(m, common),
    ];
  }
  final format = _format(ext) ?? (throw UnsupportedError('Unsupported 3D format ".$ext"'));
  final shape = OcctShape.import(path, format);
  final n = shape.solidCount;
  if (n == 0) return [solidFromShape(shape, common: common)];
  return [for (var i = 1; i <= n; i++) solidFromShape(shape.solid(i), common: common)];
}
