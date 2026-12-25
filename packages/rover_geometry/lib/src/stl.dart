import 'dart:convert';
import 'dart:typed_data';

import 'space3d.dart';
import 'vec.dart';

/// Encodes [mesh] as binary STL (with facet normals).
Uint8List encodeStlBinary(Mesh3 mesh, {String header = 'OpenDraft STL'}) {
  final n = mesh.triangleCount;
  final b = ByteData(84 + n * 50);
  final h = ascii.encode(header.padRight(80).substring(0, 80));
  for (var i = 0; i < 80; i++) {
    b.setUint8(i, h[i]);
  }
  b.setUint32(80, n, Endian.little);
  var o = 84;
  void put(Vec3 v) {
    b
      ..setFloat32(o, v.x, Endian.little)
      ..setFloat32(o + 4, v.y, Endian.little)
      ..setFloat32(o + 8, v.z, Endian.little);
    o += 12;
  }

  for (var t = 0; t < n; t++) {
    final (a, bb, c) = mesh.triangle(t);
    put(mesh.normal(t));
    put(a);
    put(bb);
    put(c);
    b.setUint16(o, 0, Endian.little);
    o += 2;
  }
  return b.buffer.asUint8List();
}

/// Encodes [mesh] as ASCII STL.
String encodeStlAscii(Mesh3 mesh, {String name = 'opendraft'}) {
  final s = StringBuffer('solid $name\n');
  String f(Vec3 v) => '${v.x} ${v.y} ${v.z}';
  for (var t = 0; t < mesh.triangleCount; t++) {
    final (a, b, c) = mesh.triangle(t);
    s
      ..writeln('  facet normal ${f(mesh.normal(t))}')
      ..writeln('    outer loop')
      ..writeln('      vertex ${f(a)}')
      ..writeln('      vertex ${f(b)}')
      ..writeln('      vertex ${f(c)}')
      ..writeln('    endloop')
      ..writeln('  endfacet');
  }
  s.writeln('endsolid $name');
  return s.toString();
}

/// Decodes binary or ASCII STL into a welded mesh.
Mesh3 decodeStl(Uint8List bytes) {
  final isBinary = bytes.length >= 84 &&
      84 + ByteData.sublistView(bytes).getUint32(80, Endian.little) * 50 == bytes.length;
  final pts = <double>[];
  if (isBinary) {
    final b = ByteData.sublistView(bytes);
    final n = b.getUint32(80, Endian.little);
    for (var t = 0; t < n; t++) {
      final o = 84 + t * 50 + 12;
      for (var k = 0; k < 9; k++) {
        pts.add(b.getFloat32(o + k * 4, Endian.little));
      }
    }
  } else {
    final text = latin1.decode(bytes, allowInvalid: true);
    if (!text.trimLeft().toLowerCase().startsWith('solid')) throw const FormatException('Not an STL file');
    final num = r'([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)';
    for (final m in RegExp('vertex\\s+$num\\s+$num\\s+$num').allMatches(text)) {
      pts.addAll([double.parse(m[1]!), double.parse(m[2]!), double.parse(m[3]!)]);
    }
    if (pts.length % 9 != 0) throw const FormatException('Malformed ASCII STL');
  }
  final mesh = Mesh3(Float64List.fromList(pts), Uint32List.fromList(List.generate(pts.length ~/ 3, (i) => i)));
  final box = mesh.bbox;
  return mesh.welded(box.isEmpty ? 1e-9 : box.diagonal * 1e-7);
}
