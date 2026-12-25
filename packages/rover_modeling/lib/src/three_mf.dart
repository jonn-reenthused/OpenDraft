import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:xml/xml.dart';

double _mmPerUnit(String u) => switch (u) {
      'micron' => 0.001,
      'millimeter' => 1,
      'centimeter' => 10,
      'inch' => 25.4,
      'foot' => 304.8,
      'meter' => 1000,
      _ => 1,
    };

double _mmPerUnits(Units u) => switch (u) {
      Units.inches => 25.4,
      Units.feet => 304.8,
      Units.millimeters => 1,
      Units.centimeters => 10,
      Units.meters => 1000,
      Units.unitless => 1,
    };

String _unitName(Units u) => switch (u) {
      Units.inches => 'inch',
      Units.feet => 'foot',
      Units.millimeters => 'millimeter',
      Units.centimeters => 'centimeter',
      Units.meters => 'meter',
      Units.unitless => 'millimeter',
    };

String _local(XmlElement e) => e.name.local;

double _attr(XmlElement e, String name, {double or = 0}) =>
    double.tryParse(e.getAttribute(name) ?? '') ?? or;

/// Local-name attribute lookup (slicers use namespaced attrs like `p:path`).
String? _attrL(XmlElement e, String local) {
  for (final a in e.attributes) {
    if (a.name.local == local) return a.value;
  }
  return null;
}

/// Resolves a `p:path` reference against the containing part's directory.
String _resolvePath(String base, String ref) {
  if (ref.startsWith('/')) return ref.substring(1);
  final dir = base.substring(0, base.lastIndexOf('/') + 1);
  final full = '$dir$ref';
  final parts = <String>[];
  for (final p in full.split('/')) {
    if (p == '..' && parts.isNotEmpty) {
      parts.removeLast();
    } else if (p != '.' && p.isNotEmpty) {
      parts.add(p);
    }
  }
  return parts.join('/');
}

/// Reads a 3MF (3D Manufacturing Format) package: one [Mesh3] per build item
/// (or per object when the build section is empty), converted from the model's
/// declared unit to [units] (1:1 when [units] is unitless). Handles both plain
/// mesh objects and `components` objects that reference meshes in other
/// package parts (slicer-style 3MFs).
List<Mesh3> decode3mf(Uint8List bytes, {Units units = Units.unitless}) {
  final zip = ZipDecoder().decodeBytes(bytes);
  final parts = <String, XmlElement>{};
  for (final f in zip.files) {
    if (f.isFile && f.name.toLowerCase().endsWith('.model')) {
      parts[f.name] = XmlDocument.parse(utf8.decode(f.content as List<int>)).rootElement;
    }
  }
  if (parts.isEmpty) throw const FormatException('No 3D model part found in 3MF package.');
  // The root part holds the build section.
  final rootName = parts.keys.firstWhere(
      (n) => parts[n]!.descendants.whereType<XmlElement>().any((e) => _local(e) == 'build'),
      orElse: () => parts.keys.first);
  final root = parts[rootName]!;

  double scaleFor(XmlElement model) =>
      _mmPerUnit(model.getAttribute('unit') ?? 'millimeter') / _mmPerUnits(units);

  Mesh3? resolve(String partPath, String objectId, {int depth = 0}) {
    if (depth > 8) throw const FormatException('Component references too deeply nested.');
    final part = parts[partPath];
    if (part == null) return null;
    final obj = part.descendants
        .whereType<XmlElement>()
        .where((e) => _local(e) == 'object' && e.getAttribute('id') == objectId)
        .firstOrNull;
    if (obj == null) return null;
    final mesh = obj.children.whereType<XmlElement>().where((e) => _local(e) == 'mesh').firstOrNull;
    if (mesh != null) {
      final s = scaleFor(part);
      final verts = <Vec3>[];
      for (final v in mesh.descendants.whereType<XmlElement>().where((e) => _local(e) == 'vertex')) {
        verts.add(Vec3(_attr(v, 'x') * s, _attr(v, 'y') * s, _attr(v, 'z') * s));
      }
      final tris = <int>[];
      for (final t in mesh.descendants.whereType<XmlElement>().where((e) => _local(e) == 'triangle')) {
        for (final k in ['v1', 'v2', 'v3']) {
          final i = int.tryParse(t.getAttribute(k) ?? '');
          if (i == null || i < 0 || i >= verts.length) {
            throw FormatException('Bad triangle index "$i" in object $objectId.');
          }
          tris.add(i);
        }
      }
      return verts.isEmpty || tris.isEmpty ? null : Mesh3.fromTriangles(verts, tris);
    }
    // Components: merge referenced objects, each with its own transform.
    final pos = <double>[];
    final idx = <int>[];
    for (final c in obj.descendants.whereType<XmlElement>().where((e) => _local(e) == 'component')) {
      final cid = c.getAttribute('objectid');
      if (cid == null) continue;
      final ref = _attrL(c, 'path');
      final m = resolve(ref != null ? _resolvePath(partPath, ref) : partPath, cid, depth: depth + 1);
      if (m == null) continue;
      final base = pos.length ~/ 3;
      final tm = _transformMesh(m, _scaledTransform(c.getAttribute('transform'), scaleFor(part)));
      pos.addAll(tm.positions);
      idx.addAll([for (final i in tm.indices) i + base]);
    }
    return pos.isEmpty ? null : Mesh3.fromTriangles(
        [for (var i = 0; i < pos.length; i += 3) Vec3(pos[i], pos[i + 1], pos[i + 2])], idx);
  }

  final items = root.descendants.whereType<XmlElement>().where((e) => _local(e) == 'item').toList();
  final out = <Mesh3>[];
  for (final item in items) {
    final id = item.getAttribute('objectid');
    if (id == null) continue;
    final m = resolve(rootName, id);
    if (m != null) out.add(_transformMesh(m, _scaledTransform(item.getAttribute('transform'), scaleFor(root))));
  }
  if (out.isEmpty) {
    // No resolvable build items: emit every plain mesh object in the package.
    for (final n in parts.keys) {
      final part = parts[n]!;
      for (final obj in part.descendants
          .whereType<XmlElement>()
          .where((e) => _local(e) == 'object' && e.children.whereType<XmlElement>().any((c) => _local(c) == 'mesh'))) {
        final m = resolve(n, obj.getAttribute('id') ?? '');
        if (m != null) out.add(m);
      }
    }
  }
  if (out.isEmpty) throw const FormatException('3MF package contains no mesh objects.');
  return out;
}

/// 3MF item/component transforms are a row-major 3x4 matrix (last row =
/// translation); the translation is scaled by [unitScale] to match meshes
/// already converted to the target units.
Matrix4? _scaledTransform(String? s, double unitScale) {
  final t = _itemTransform(s);
  if (t == null || (unitScale - 1).abs() < 1e-12) return t;
  final v = t.m.toList();
  v[12] *= unitScale;
  v[13] *= unitScale;
  v[14] *= unitScale;
  return Matrix4(v);
}

/// 3MF item transforms are a row-major 3x4 matrix (last row = translation).
Matrix4? _itemTransform(String? s) {
  if (s == null) return null;
  final v = [for (final p in s.trim().split(RegExp(r'\s+'))) double.tryParse(p)];
  if (v.length != 12 || v.any((x) => x == null)) return null;
  return Matrix4([
    v[0]!, v[3]!, v[6]!, 0, v[1]!, v[4]!, v[7]!, 0, v[2]!, v[5]!, v[8]!, 0,
    v[9]!, v[10]!, v[11]!, 1,
  ]);
}

Mesh3 _transformMesh(Mesh3 m, Matrix4? xform) {
  if (xform == null) return m;
  return Mesh3.fromTriangles(
      [for (var i = 0; i < m.positions.length; i += 3) xform.transform(Vec3(m.positions[i], m.positions[i + 1], m.positions[i + 2]))],
      m.indices.toList());
}

/// Writes [meshes] as a 3MF package (one mesh object per entry) with the
/// declared [unit]. Returns the zipped package bytes.
Uint8List encode3mf(List<Mesh3> meshes, {Units unit = Units.millimeters}) {
  String n(double v) => v.toStringAsFixed(6).replaceFirst(RegExp(r'\.?0+$'), '');
  final b = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<model unit="${_unitName(unit)}" xml:lang="en-US" '
        'xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">')
    ..writeln(' <resources>');
  for (var o = 0; o < meshes.length; o++) {
    final m = meshes[o];
    b
      ..writeln('  <object id="${o + 1}" type="model">')
      ..writeln('   <mesh>')
      ..writeln('    <vertices>');
    for (var i = 0; i < m.positions.length; i += 3) {
      b.writeln('     <vertex x="${n(m.positions[i])}" y="${n(m.positions[i + 1])}" z="${n(m.positions[i + 2])}"/>');
    }
    b
      ..writeln('    </vertices>')
      ..writeln('    <triangles>');
    for (var i = 0; i < m.indices.length; i += 3) {
      b.writeln('     <triangle v1="${m.indices[i]}" v2="${m.indices[i + 1]}" v3="${m.indices[i + 2]}"/>');
    }
    b
      ..writeln('    </triangles>')
      ..writeln('   </mesh>')
      ..writeln('  </object>');
  }
  b
    ..writeln(' </resources>')
    ..writeln(' <build>');
  for (var o = 0; o < meshes.length; o++) {
    b.writeln('  <item objectid="${o + 1}"/>');
  }
  b
    ..writeln(' </build>')
    ..writeln('</model>');

  const contentTypes = '<?xml version="1.0" encoding="UTF-8"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>'
      '</Types>';
  const rels = '<?xml version="1.0" encoding="UTF-8"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Target="/3D/3dmodel.model" Id="rel0" '
      'Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>'
      '</Relationships>';

  final archive = Archive()
    ..addFile(ArchiveFile('[Content_Types].xml', contentTypes.length, utf8.encode(contentTypes)))
    ..addFile(ArchiveFile('_rels/.rels', rels.length, utf8.encode(rels)))
    ..addFile(ArchiveFile('3D/3dmodel.model', b.length, utf8.encode(b.toString())));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}
