import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

/// Fusion 360 `.f3d` / `.f3z` mesh import via the OGS graphics cache.
///
/// Fusion stores the display mesh it was drawing under
/// `<Asset>/OGS.BlobFolder/OGS/<Scene>/`: a `world` stream (the scene graph)
/// plus `Fusion_mesh_*` vertex blobs. `world` objects are framed by a `0x01`
/// flag byte and a length-prefixed UTF-16LE name; nodes that own geometry
/// carry a fixed descriptor 45 bytes past the name:
///
/// ```
/// +45  u32 flags    0x800 when a buffer follows
/// +49  u32 kind     7 = triangles, 6 = polyline
/// +53  u32 blob     0 in every file seen
/// +57  u32 offset   byte offset into Fusion_mesh_000
/// +61  u32          position floats (3 per vertex)
/// +65  u32          normal floats   (3 per vertex)
/// +69  u32          texture floats  (2 per vertex)   [kind 7]
/// +73  u32          index count     (3 per triangle) [kind 7]
/// +77  u32 n, n x u32                bounding edges  [kind 7]
///      6 x f64                       node bounding box
/// ```
///
/// Face vertices are `P3 N3 T2` float32 (32 bytes each) followed by `u32`
/// indices; edge polylines are `P3 N3` (24 bytes) with no indices. Coordinates
/// are kernel centimetres. Format notes are from the ezf3d project (MIT).
const _descriptorOffset = 45;
const _hasBuffer = 0x800;
const _kindTriangles = 7;
const _kindPolyline = 6;
const _maxName = 256;
const _worldMagic = 'ARenderList';

double _mmPerUnits(Units u) => switch (u) {
      Units.inches => 25.4,
      Units.feet => 304.8,
      Units.millimeters => 1,
      Units.centimeters => 10,
      Units.meters => 1000,
      Units.unitless => 1,
    };

class _Node {
  final String name;
  final int payload;
  final int end;
  const _Node(this.name, this.payload, this.end);
}

class _Buffer {
  final String owner;
  final int kind;
  final int offset;
  final int vertices;
  final int indices;
  const _Buffer(this.owner, this.kind, this.offset, this.vertices, this.indices);

  int get stride => kind == _kindTriangles ? 32 : 24;
  int get size => vertices * stride + indices * 4;
}

/// A `u32` character count then that many printable-ASCII UTF-16LE chars.
(String, int)? _readWstr(Uint8List d, int pos) {
  if (pos + 4 > d.length) return null;
  final r = ByteData.sublistView(d);
  final count = r.getUint32(pos, Endian.little);
  if (count < 1 || count > _maxName) return null;
  final end = pos + 4 + count * 2;
  if (end > d.length) return null;
  final codeUnits = Uint16List(count);
  for (var i = 0; i < count; i++) {
    final c = r.getUint16(pos + 4 + i * 2, Endian.little);
    if (c < 0x20 || c > 0x7E) return null;
    codeUnits[i] = c;
  }
  return (String.fromCharCodes(codeUnits), end);
}

bool _isName(String s) {
  if (s.isEmpty || !_isAlpha(s.codeUnitAt(0))) return false;
  for (final c in s.codeUnits) {
    if (!_isAlpha(c) && !_isDigit(c) && c != 0x5F && c != 0x3C && c != 0x3E) return false;
  }
  return true;
}

bool _isAlpha(int c) => (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

List<_Node> _walk(Uint8List d) {
  final found = <(int, String, int)>[];
  var pos = 0;
  while (pos < d.length) {
    if (d[pos] == 1) {
      final probe = _readWstr(d, pos + 1);
      if (probe != null && _isName(probe.$1)) {
        found.add((pos, probe.$1, probe.$2));
        pos = probe.$2;
        continue;
      }
    }
    pos++;
  }
  return [
    for (var i = 0; i < found.length; i++)
      _Node(found[i].$2, found[i].$3, i + 1 < found.length ? found[i + 1].$1 : d.length)
  ];
}

_Buffer? _descriptor(Uint8List d, _Node node, int blobSize) {
  final r = ByteData.sublistView(d);
  final head = node.payload + _descriptorOffset;
  if (head + 12 > node.end || r.getUint32(head, Endian.little) != _hasBuffer) return null;
  final kind = r.getUint32(head + 4, Endian.little);
  final blob = r.getUint32(head + 8, Endian.little);
  if ((kind != _kindTriangles && kind != _kindPolyline) || blob != 0) return null;

  var tail = head + 12;
  if (tail + 12 > d.length) return null;
  final offset = r.getUint32(tail, Endian.little);
  final position = r.getUint32(tail + 4, Endian.little);
  final normal = r.getUint32(tail + 8, Endian.little);
  if (position != normal || position % 3 != 0) return null;
  final count = position ~/ 3;
  tail += 12;

  var indices = 0;
  if (kind == _kindTriangles) {
    if (tail + 8 > d.length) return null;
    final texture = r.getUint32(tail, Endian.little);
    indices = r.getUint32(tail + 4, Endian.little);
    if (texture != 2 * count || indices % 3 != 0) return null;
    tail += 8;
    final bounded = tail + 4 <= d.length ? r.getUint32(tail, Endian.little) : 0;
    tail += 4 + 4 * bounded;
  }
  final buffer = _Buffer(node.name, kind, offset, count, indices);
  return buffer.offset + buffer.size <= blobSize ? buffer : null;
}

/// Meshes cached in a `.f3d` (or each `.f3d` member of a `.f3z`), scaled from
/// kernel centimetres into [units]. One mesh per `Body` group; feature edges
/// from the cached polylines. Returns an empty list when no OGS cache exists
/// (the cache is optional — old Fusion versions and headless saves omit it).
List<Mesh3> decodeF3d(Uint8List bytes, {Units units = Units.unitless}) {
  final scale = 10 / _mmPerUnits(units); // kernel centimetres → drawing units
  final meshes = <Mesh3>[];
  for (final archive in _archives(bytes)) {
    final files = {for (final f in archive.files.where((f) => f.isFile)) f.name: f.content as List<int>};
    // Scene directories: <prefix>/world + <prefix>/Fusion_mesh_00N
    final scenes = <String, (Uint8List?, Uint8List?)>{};
    for (final name in files.keys) {
      final slash = name.lastIndexOf('/');
      if (slash < 0) continue;
      final dir = name.substring(0, slash + 1);
      final base = name.substring(slash + 1);
      if (!dir.contains('OGS.BlobFolder/OGS/')) continue;
      final cur = scenes[dir] ?? (null, null);
      if (base == 'world') {
        scenes[dir] = (Uint8List.fromList(files[name]!), cur.$2);
      } else if (base == 'Fusion_mesh_000') {
        scenes[dir] = (cur.$1, Uint8List.fromList(files[name]!));
      }
    }
    for (final (world, blob) in scenes.values) {
      if (world != null && blob != null) meshes.addAll(_decodeScene(world, blob, scale));
    }
  }
  return meshes;
}

/// `.f3d` is itself; `.f3z` archives hold member `.f3d` archives.
Iterable<Archive> _archives(Uint8List bytes) sync* {
  final archive = ZipDecoder().decodeBytes(bytes);
  final nested = archive.files.where((f) => f.isFile && f.name.toLowerCase().endsWith('.f3d'));
  if (nested.isEmpty) {
    yield archive;
  } else {
    for (final f in nested) {
      yield ZipDecoder().decodeBytes(Uint8List.fromList(f.content as List<int>));
    }
  }
}

List<Mesh3> _decodeScene(Uint8List world, Uint8List blob, double scale) {
  if (world.length < 5 || _readWstr(world, 0)?.$1 != _worldMagic) return const [];
  final v = ByteData.sublistView(blob);

  // One pass: read each node's descriptor and group buffers under the nearest
  // preceding Body node (buffers before the first Body are loose geometry).
  final groups = <({List<Vec3> pos, List<int> idx, List<List<Vec3>> edges})>[];
  void put(_Buffer b) {
    if (groups.isEmpty) groups.add((pos: [], idx: [], edges: []));
    final g = groups.last;
    if (b.kind == _kindTriangles) {
      final base = g.pos.length;
      for (var i = 0; i < b.vertices; i++) {
        final o = b.offset + i * 32;
        g.pos.add(Vec3(
            v.getFloat32(o, Endian.little) * scale,
            v.getFloat32(o + 4, Endian.little) * scale,
            v.getFloat32(o + 8, Endian.little) * scale));
      }
      for (var i = 0; i < b.indices; i++) {
        g.idx.add(base + v.getUint32(b.offset + b.vertices * 32 + i * 4, Endian.little));
      }
    } else {
      g.edges.add([
        for (var i = 0; i < b.vertices; i++)
          Vec3(
              v.getFloat32(b.offset + i * 24, Endian.little) * scale,
              v.getFloat32(b.offset + i * 24 + 4, Endian.little) * scale,
              v.getFloat32(b.offset + i * 24 + 8, Endian.little) * scale)
      ]);
    }
  }

  final spans = <(int, int)>[];
  for (final node in _walk(world)) {
    if (node.name == 'Body') groups.add((pos: [], idx: [], edges: []));
    final b = _descriptor(world, node, blob.length);
    if (b == null) continue;
    spans.add((b.offset, b.offset + b.size));
    put(b);
  }
  if (groups.isEmpty) return const [];

  // Coverage check: buffers must tile the blob with no overlap — an overlap
  // means the walk misread the stream and the meshes would be garbage.
  spans.sort((a, b) => a.$1.compareTo(b.$1));
  var reach = 0;
  for (final (start, stop) in spans) {
    if (start < reach) return const [];
    reach = stop;
  }

  return [
    for (final g in groups)
      if (g.idx.isNotEmpty)
        Mesh3(
            Float64List.fromList([for (final p in g.pos) ...[p.x, p.y, p.z]]),
            Uint32List.fromList(g.idx),
            edges: g.edges)
  ];
}
