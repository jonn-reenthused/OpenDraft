import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_occt/rover_occt.dart';

import 'convert.dart';

/// Finds the `openscad` executable from `OPENSCAD`, `PATH`, or standard
/// install locations. `null` when OpenSCAD is not installed.
String? findOpenscad({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  final explicit = env['OPENSCAD'];
  if (explicit != null && File(explicit).existsSync()) return explicit;
  final sep = Platform.isWindows ? ';' : ':';
  for (final dir in (env['PATH'] ?? '').split(sep)) {
    if (dir.isEmpty) continue;
    for (final name in const ['openscad', 'openscad.exe', 'OpenSCAD']) {
      final c = '$dir${Platform.isWindows ? '\\' : '/'}$name';
      if (File(c).existsSync()) return c;
    }
  }
  final candidates = <String>[
    if (Platform.isMacOS) '/Applications/OpenSCAD.app/Contents/MacOS/OpenSCAD',
    if (Platform.isLinux) ...['/usr/bin/openscad', '/usr/local/bin/openscad', '/snap/bin/openscad'],
    if (Platform.isWindows)
      for (final root in [env['ProgramFiles'], env['ProgramFiles(x86)'], env['LOCALAPPDATA']])
        if (root != null) '$root\\OpenSCAD\\openscad.exe',
  ];
  for (final c in candidates) {
    if (File(c).existsSync()) return c;
  }
  return null;
}

/// Runs `openscad` to convert [input] (.scad or .csg) into [output] (.csg
/// or .stl). Throws [FormatException] on failure.
Future<void> _render(String exe, String input, String output, String workDir, {Map<String, String>? environment}) async {
  ProcessResult r;
  try {
    r = await Process.run(exe, ['-o', output, input], workingDirectory: workDir, environment: environment)
        .timeout(const Duration(minutes: 2));
  } on TimeoutException {
    throw const FormatException('openscad timed out after 2 minutes');
  }
  if (r.exitCode != 0 || !File(output).existsSync()) {
    throw FormatException('openscad failed (exit ${r.exitCode}): ${'${r.stderr}'.trim()}');
  }
}

/// Renders with [tmp] as the child's working directory — under the macOS
/// app sandbox an inherited cwd can be unreadable, which aborts openscad
/// in getcwd before it does anything. If it cannot read [input] anyway
/// (sandboxed children do not always inherit the app's file access), the
/// file is copied into [tmp] and openscad retries there, with
/// OPENSCADPATH pointing at the source directory for `use <>`/`include <>`
/// lookups.
Future<void> _renderIn(String exe, String input, String output, Directory tmp) async {
  try {
    await _render(exe, input, output, tmp.path);
  } on FormatException catch (first) {
    final copy = '${tmp.path}/input.${input.split('.').last}';
    await File(input).copy(copy);
    final env = {...Platform.environment, 'OPENSCADPATH': File(input).parent.path};
    try {
      await _render(exe, copy, output, tmp.path, environment: env);
    } on FormatException {
      throw first;
    }
  }
}

/// Imports an OpenSCAD `.scad` or `.csg` file. `.scad` needs the openscad
/// CLI ([findOpenscad]); it is first flattened to a `.csg` CSG tree whose
/// analytic primitives become real B-rep solids. Ops outside the buildable
/// subset (hull, minkowski, resize, projection, surface, offset, text,
/// import, twisted or scaled extrudes) fall back to openscad's own STL
/// output — watertight meshes are sewn into solids when the kernel is
/// available. Coordinates are treated as millimeters.
Future<List<Entity>> importScadFile(String path, {EntityCommon common = const EntityCommon(), Units units = Units.unitless}) async {
  final isCsg = path.split('.').last.toLowerCase() == 'csg';
  final exe = findOpenscad();
  final tmp = await Directory.systemTemp.createTemp('opendraft_scad');
  try {
    final String csgText;
    if (isCsg) {
      csgText = await File(path).readAsString();
    } else {
      if (exe == null) {
        throw UnsupportedError(
            'OpenSCAD import needs the openscad command-line tool — install OpenSCAD or set OPENSCAD to its path.');
      }
      final csg = '${tmp.path}/model.csg';
      await _renderIn(exe, path, csg, tmp);
      csgText = await File(csg).readAsString();
    }
    try {
      return decodeCsg(csgText, common: common, units: units);
    } on _UnsupportedCsg catch (e) {
      if (exe == null) {
        throw UnsupportedError(
            'This CSG uses "${e.node}", which needs openscad to render — install OpenSCAD or set OPENSCAD to its path.');
      }
    } on OcctException {
      if (exe == null) rethrow;
    }
    // The CSG used unbuildable ops (or the kernel build failed) — render
    // the file to STL instead (openscad accepts .csg input too).
    final stl = '${tmp.path}/model.stl';
    await _renderIn(exe, path, stl, tmp);
    var mesh = decodeStl(await File(stl).readAsBytes());
    final scale = 1 / _mmPerUnits(units);
    if (scale != 1) mesh = mesh.transform(Matrix4.scaling(scale));
    return [meshOrSolid(mesh, common)];
  } finally {
    await tmp.delete(recursive: true);
  }
}

// ---------------------------------------------------------------------------
// .csg parsing and building
// ---------------------------------------------------------------------------

/// A CSG-tree node uses geometry we cannot build (hull, minkowski, ...).
class _UnsupportedCsg implements Exception {
  final String node;
  const _UnsupportedCsg(this.node);
  @override
  String toString() => 'unsupported CSG node "$node"';
}

class _CsgNode {
  final String name;
  final Map<String, Object?> named;
  final List<Object?> positional;
  final List<_CsgNode> children;
  _CsgNode(this.name, this.named, this.positional, this.children);

  Object? _arg(String name, int index) => named[name] ?? (index >= 0 && index < positional.length ? positional[index] : null);

  double numArg(String name, int index, double def) {
    final v = _arg(name, index);
    return v is num ? v.toDouble() : def;
  }

  bool boolArg(String name, int index, bool def) {
    final v = _arg(name, index);
    return v is bool ? v : def;
  }

  List<Object?>? listArg(String name, int index) {
    final v = _arg(name, index);
    return v is List ? v : null;
  }

  /// Component [axis] of a scalar-or-vector size argument.
  double sizeArg(String name, int index, int axis, double def) {
    final v = _arg(name, index);
    if (v is num) return v.toDouble();
    if (v is List && axis < v.length && v[axis] is num) return (v[axis] as num).toDouble();
    return def;
  }

  /// Explicit `$fn` facets requested on this node, or `null` when unset.
  int? get fn {
    final v = named[r'$fn'];
    return v is num && v > 0 ? v.round() : null;
  }
}

class _CsgParser {
  final String src;
  int i = 0;
  _CsgParser(this.src);

  static bool _ws(int c) => c == 32 || c == 9 || c == 10 || c == 13;
  static bool _digit(int c) => c >= 48 && c <= 57;
  static bool _ident(int c) =>
      c >= 65 && c <= 90 || c >= 97 && c <= 122 || c == 95 || c == 36 || _digit(c); // letters, _, $, digits

  void _skip() {
    while (i < src.length) {
      final c = src.codeUnitAt(i);
      if (_ws(c)) {
        i++;
      } else if (c == 47 && i + 1 < src.length && src.codeUnitAt(i + 1) == 47) {
        while (i < src.length && src.codeUnitAt(i) != 10) {
          i++;
        }
      } else if (c == 47 && i + 1 < src.length && src.codeUnitAt(i + 1) == 42) {
        i += 2;
        while (i + 1 < src.length && !(src.codeUnitAt(i) == 42 && src.codeUnitAt(i + 1) == 47)) {
          i++;
        }
        i = math.min(i + 2, src.length);
      } else {
        break;
      }
    }
  }

  int _peek() {
    _skip();
    return i < src.length ? src.codeUnitAt(i) : -1;
  }

  void _expect(int c) {
    if (_peek() != c) {
      throw FormatException('CSG syntax error at offset $i: expected "${String.fromCharCode(c)}"');
    }
    i++;
  }

  List<_CsgNode> parse() => _nodes(-1);

  List<_CsgNode> _nodes(int end) {
    final out = <_CsgNode>[];
    for (;;) {
      final c = _peek();
      if (c < 0 || c == end) break;
      out.add(_node());
    }
    return out;
  }

  String _name() {
    _skip();
    final start = i;
    while (i < src.length && _ident(src.codeUnitAt(i))) {
      i++;
    }
    if (i == start) throw FormatException('CSG syntax error at offset $i: expected a name');
    return src.substring(start, i);
  }

  _CsgNode _node() {
    final name = _name();
    final named = <String, Object?>{};
    final positional = <Object?>[];
    _expect(40); // (
    while (_peek() != 41) {
      // )
      final mark = i;
      final c = _peek();
      if (c != 91 && c != 34 && c != 45 && c != 43 && c != 46 && !_digit(c)) {
        final id = _name();
        if (_peek() == 61) {
          // =
          i++;
          named[id] = _value();
        } else {
          i = mark;
          positional.add(_value());
        }
      } else {
        positional.add(_value());
      }
      if (_peek() == 44) i++; // ,
    }
    _expect(41); // )
    final children = <_CsgNode>[];
    if (_peek() == 123) {
      // {
      i++;
      children.addAll(_nodes(125));
      _expect(125); // }
    } else {
      _expect(59); // ;
    }
    return _CsgNode(name, named, positional, children);
  }

  Object? _value() {
    final c = _peek();
    if (c == 91) {
      // [
      i++;
      final list = <Object?>[];
      while (_peek() != 93) {
        list.add(_value());
        if (_peek() == 44) i++;
      }
      _expect(93); // ]
      return list;
    }
    if (c == 34) {
      // "
      i++;
      final start = i;
      while (i < src.length && src.codeUnitAt(i) != 34) {
        i += src.codeUnitAt(i) == 92 ? 2 : 1;
      }
      final s = src.substring(start, i);
      _expect(34); // "
      return s;
    }
    if (_digit(c) || c == 45 || c == 43 || c == 46) {
      final start = i;
      if (c == 45 || c == 43) i++;
      while (i < src.length) {
        final d = src.codeUnitAt(i);
        final exp = d == 45 || d == 43;
        if (_digit(d) || d == 46 || d == 69 || d == 101 || (exp && i > start && (src.codeUnitAt(i - 1) == 69 || src.codeUnitAt(i - 1) == 101))) {
          i++;
        } else {
          break;
        }
      }
      return double.parse(src.substring(start, i));
    }
    final word = _name();
    return switch (word) {
      'true' => true,
      'false' => false,
      'undef' => null,
      _ => throw FormatException('CSG syntax error at offset $i: unexpected "$word"'),
    };
  }
}

/// Millimeters per drawing unit; CSG coordinates are conventionally mm.
double _mmPerUnits(Units u) => switch (u) {
      Units.inches => 25.4,
      Units.feet => 304.8,
      Units.centimeters => 10,
      Units.meters => 1000,
      _ => 1,
    };

/// Geometry produced by building a CSG node.
sealed class _CsgGeom {
  AcColor? color;
}

/// A kernel shape (solid, face, or compound).
class _Shape extends _CsgGeom {
  final OcctShape shape;
  _Shape(this.shape);
}

/// A raw mesh (a polyhedron on a kernel-free platform).
class _Mesh extends _CsgGeom {
  final Mesh3 mesh;
  _Mesh(this.mesh);
}

class _Empty extends _CsgGeom {}

/// Builds [text] (.csg / normalized-CSG syntax) into entities — one
/// [Solid3dEntity] per solid plus [MeshEntity] for meshes. Throws
/// [_UnsupportedCsg] for ops outside the buildable subset, [OcctException]
/// on kernel failures, and [FormatException] for malformed input or files
/// with no 3D geometry.
List<Entity> decodeCsg(String text, {EntityCommon common = const EntityCommon(), Units units = Units.unitless}) {
  final nodes = _CsgParser(text).parse();
  final out = <Entity>[];
  var saw2d = false;
  final scale = 1 / _mmPerUnits(units);
  for (final n in nodes) {
    final g = _build(n);
    final c = g.color == null ? common : common.copyWith(color: g.color);
    switch (g) {
      case _Shape(:final shape):
        var s = shape;
        if (scale != 1) s = s.transform(Matrix4.scaling(scale));
        final count = s.solidCount;
        if (count == 0) {
          saw2d = true; // a face or wire — 2D-only content
          continue;
        }
        if (count == 1) {
          out.add(solidFromShape(s, common: c));
        } else {
          for (var i = 1; i <= count; i++) {
            out.add(solidFromShape(s.solid(i), common: c));
          }
        }
      case _Mesh(:final mesh):
        out.add(MeshEntity(scale != 1 ? mesh.transform(Matrix4.scaling(scale)) : mesh, common: c));
      case _Empty():
        break;
    }
  }
  if (out.isEmpty) {
    throw FormatException(saw2d
        ? 'This file contains only 2D geometry — nothing to import as 3D.'
        : 'No geometry found — nothing in the file instantiates a solid '
            '(a .scad that only defines modules/functions, e.g. a library, '
            'cannot be imported — write a .scad that calls the module).');
  }
  return out;
}

/// A mesh operand inside a boolean or extrude must sew into a solid.
OcctShape _meshShape(Mesh3 m) {
  if (!OcctKernel.available) throw const _UnsupportedCsg('polyhedron');
  return OcctShape.fromMesh(m, tolerance: m.bbox.diagonal * 1e-6);
}

Mesh3 _mergeMeshes(List<Mesh3> meshes) {
  final pos = <double>[];
  final idx = <int>[];
  for (final m in meshes) {
    final base = pos.length ~/ 3;
    pos.addAll(m.positions);
    idx.addAll([for (final i in m.indices) i + base]);
  }
  return Mesh3.fromTriangles([for (var i = 0; i < pos.length; i += 3) Vec3(pos[i], pos[i + 1], pos[i + 2])], idx);
}

_CsgGeom _build(_CsgNode n) {
  AcColor? color;
  while (n.name == 'color' || n.name == 'render') {
    if (n.name == 'color') {
      final c = n._arg('c', 0);
      if (c is List && c.length >= 3) {
        num v(int i) => (c[i] as num).clamp(0, 1);
        color = AcColor.rgb((v(0) * 255).round() << 16 | (v(1) * 255).round() << 8 | (v(2) * 255).round());
      }
    }
    // color/render are transparent wrappers — their children act as a group.
    n = _CsgNode('group', const {}, const [], n.children);
  }

  List<_CsgGeom> kids() => [for (final k in n.children) _build(k)];

  /// [gs] as shapes; meshes must sew, empty children are dropped.
  List<OcctShape> operandShapes(List<_CsgGeom> gs) => [
        for (final g in gs)
          switch (g) {
            _Shape(:final shape) => shape,
            _Mesh(:final mesh) => _meshShape(mesh),
            _Empty() => null,
          }
      ].nonNulls.toList();

  _Shape shaped(OcctShape s) => _Shape(s)..color = color;

  switch (n.name) {
    case 'group' || 'union':
      final parts = kids().where((g) => g is! _Empty).toList();
      if (parts.isEmpty) return _Empty();
      if (parts.every((g) => g is _Mesh)) {
        return _Mesh(_mergeMeshes([for (final g in parts) (g as _Mesh).mesh]))..color = color;
      }
      final s = [
        for (final g in parts)
          switch (g) {
            _Shape(:final shape) => shape,
            _Mesh(:final mesh) => _meshShape(mesh),
            _Empty() => null,
          }
      ].nonNulls.reduce((a, b) => a.union(b));
      return shaped(s);
    case 'difference':
      final parts = operandShapes(kids());
      if (parts.isEmpty) return _Empty();
      var s = parts.first;
      for (final p in parts.skip(1)) {
        s = s.subtract(p);
      }
      return shaped(s);
    case 'intersection':
      final gs = kids();
      // An empty operand empties the intersection.
      if (gs.any((g) => g is _Empty)) return _Empty();
      final parts = operandShapes(gs);
      if (parts.isEmpty) return _Empty();
      var s = parts.first;
      for (final p in parts.skip(1)) {
        s = s.intersect(p);
      }
      return shaped(s);
    case 'multmatrix':
      final m = n.listArg('m', 0);
      if (m == null || m.length != 4) return _Empty();
      final rows = [
        for (final r in m)
          if (r is List) [for (final v in r) (v as num).toDouble()]
      ];
      if (rows.length != 4 || rows.any((r) => r.length != 4)) return _Empty();
      // Reject degenerate transforms — they hang BRepBuilderAPI_Transform.
      final det = rows[0][0] * (rows[1][1] * rows[2][2] - rows[1][2] * rows[2][1]) -
          rows[0][1] * (rows[1][0] * rows[2][2] - rows[1][2] * rows[2][0]) +
          rows[0][2] * (rows[1][0] * rows[2][1] - rows[1][1] * rows[2][0]);
      if (det.abs() < 1e-12) throw const _UnsupportedCsg('multmatrix (degenerate)');
      // .csg rows are row-major; Matrix4 stores column-major.
      final t = Matrix4([
        for (var c = 0; c < 4; c++)
          for (var r = 0; r < 4; r++) rows[r][c]
      ]);
      final moved = [
        for (final g in kids())
          switch (g) {
            _Shape(:final shape) => _Shape(shape.transform(t))..color = g.color,
            _Mesh(:final mesh) => _Mesh(mesh.transform(t))..color = g.color,
            _Empty() => g,
          }
      ];
      if (moved.every((g) => g is _Empty)) return _Empty();
      if (moved.every((g) => g is _Empty || g is _Mesh)) {
        return _Mesh(_mergeMeshes([for (final g in moved) if (g is _Mesh) g.mesh]))..color = color;
      }
      final s = [
        for (final g in moved)
          switch (g) {
            _Shape(:final shape) => shape,
            _Mesh(:final mesh) => _meshShape(mesh),
            _Empty() => null,
          }
      ].nonNulls.reduce((a, b) => a.union(b));
      return shaped(s);
    case 'cube':
      final dx = n.sizeArg('size', 0, 0, 1);
      final dy = n.sizeArg('size', 0, 1, dx);
      final dz = n.sizeArg('size', 0, 2, dx);
      var s = OcctShape.box(Vec3.zero, dx, dy, dz);
      if (n.boolArg('center', 1, false)) {
        s = s.transform(Matrix4.translation(Vec3(-dx / 2, -dy / 2, -dz / 2)));
      }
      return shaped(s);
    case 'cylinder':
      final h = n.numArg('h', 0, 1);
      final r1 = n.numArg('r1', 1, n.numArg('r', -1, 1));
      final r2 = n.numArg('r2', 2, r1);
      var s = _cylinder(r1, r2, h, n.fn);
      if (n.boolArg('center', 3, false)) s = s.transform(Matrix4.translation(Vec3(0, 0, -h / 2)));
      return shaped(s);
    case 'sphere':
      return shaped(_sphere(n.numArg('r', 0, 1), n.fn));
    case 'polyhedron':
      final verts = [
        for (final p in n.listArg('points', 0) ?? const [])
          if (p is List && p.length >= 3) Vec3((p[0] as num).toDouble(), (p[1] as num).toDouble(), (p[2] as num).toDouble())
      ];
      // OpenSCAD faces are clockwise viewed from outside — reverse into our
      // counter-clockwise-outward mesh convention (fan-triangulating).
      final faces = n.listArg('faces', 1) ?? n.listArg('triangles', 1) ?? const [];
      final idx = <int>[
        for (final f in faces)
          if (f is List && f.length >= 3)
            for (var k = 1; k + 1 < f.length; k++) ...[(f[0] as num).toInt(), (f[k + 1] as num).toInt(), (f[k] as num).toInt()]
      ];
      final mesh = Mesh3.fromTriangles(verts, idx);
      if (!OcctKernel.available) return _Mesh(mesh)..color = color;
      try {
        return shaped(OcctShape.fromMesh(mesh, tolerance: mesh.bbox.diagonal * 1e-6));
      } on OcctException {
        return _Mesh(mesh)..color = color;
      }
    case 'linear_extrude':
      final h = n.numArg('height', 0, 1);
      if (n.numArg('twist', -1, 0) != 0) throw const _UnsupportedCsg('linear_extrude (twist)');
      final sv = n._arg('scale', -1);
      final scaled = sv is num ? sv != 1 : sv is List && sv.any((v) => v != 1);
      if (scaled) throw const _UnsupportedCsg('linear_extrude (scale)');
      final parts = operandShapes(kids());
      if (parts.isEmpty) return _Empty();
      var r = parts.first.extrude(Vec3(0, 0, h));
      for (final f in parts.skip(1)) {
        r = r.union(f.extrude(Vec3(0, 0, h)));
      }
      if (n.boolArg('center', 1, false)) r = r.transform(Matrix4.translation(Vec3(0, 0, -h / 2)));
      return shaped(r);
    case 'rotate_extrude':
      final angle = n.numArg('angle', 0, 360) * math.pi / 180;
      final parts = operandShapes(kids());
      if (parts.isEmpty) return _Empty();
      // scad profile (x,y) → our XZ half-plane (x,0,y): rotate +90° about X.
      final toXZ = Matrix4.rotation(Vec3.unitX, math.pi / 2);
      var r = parts.first.transform(toXZ).revolve(Vec3.zero, Vec3.unitZ, angle);
      for (final f in parts.skip(1)) {
        r = r.union(f.transform(toXZ).revolve(Vec3.zero, Vec3.unitZ, angle));
      }
      return shaped(r);
    case 'square':
      final w = n.sizeArg('size', 0, 0, 1);
      final h = n.sizeArg('size', 0, 1, w);
      final o = n.boolArg('center', 1, false) ? Vec2(-w / 2, -h / 2) : Vec2.zero;
      return shaped(OcctShape.face([
        [
          LineSegment3(o.toVec3(), Vec2(o.x + w, o.y).toVec3()),
          LineSegment3(Vec2(o.x + w, o.y).toVec3(), Vec2(o.x + w, o.y + h).toVec3()),
          LineSegment3(Vec2(o.x + w, o.y + h).toVec3(), Vec2(o.x, o.y + h).toVec3()),
          LineSegment3(Vec2(o.x, o.y + h).toVec3(), o.toVec3()),
        ]
      ]));
    case 'circle':
      final fn = n.fn;
      final r = n.numArg('r', 0, 1);
      return shaped(OcctShape.face([
        fn != null ? _ngon(r, fn) : [CircleSegment3(Vec3.zero, Vec3.unitZ, r)]
      ]));
    case 'polygon':
      return shaped(_polygonShape(n));
    default:
      throw _UnsupportedCsg(n.name);
  }
}

/// An n-gon loop on radius [r] in the XY plane (vertices on the circle,
/// matching OpenSCAD's faceting).
List<ProfileSegment> _ngon(double r, int n) {
  final pts = [for (var i = 0; i < n; i++) Vec2(r * math.cos(2 * math.pi * i / n), r * math.sin(2 * math.pi * i / n))];
  return [for (var i = 0; i < n; i++) LineSegment3(pts[i].toVec3(), pts[(i + 1) % n].toVec3())];
}

OcctShape _cylinder(double r1, double r2, double h, int? fn) {
  if (fn != null) {
    // Explicit faceting: prism/cone over n-gon loops (circumradius r).
    final n = fn.clamp(3, 360);
    List<ProfileSegment> ng(double r, double z) => [
          for (var i = 0; i < n; i++)
            LineSegment3(Vec3(r * math.cos(2 * math.pi * i / n), r * math.sin(2 * math.pi * i / n), z),
                Vec3(r * math.cos(2 * math.pi * (i + 1) / n), r * math.sin(2 * math.pi * (i + 1) / n), z))
        ];
    if (r1 == r2) return OcctShape.face([ng(r1, 0)]).extrude(Vec3(0, 0, h));
    return OcctShape.loft([ng(r1, 0), ng(r2, h)], ruled: true);
  }
  return r1 == r2 ? OcctShape.cylinder(Vec3.zero, r1, h) : OcctShape.cone(Vec3.zero, r1, r2, h);
}

OcctShape _sphere(double r, int? fn) {
  if (fn == null) return OcctShape.sphere(Vec3.zero, r);
  // Explicit faceting: revolve an n-gon semicircle about Z.
  final n = fn.clamp(4, 360);
  final k = math.max(2, n ~/ 2);
  final pts = [for (var i = 0; i <= k; i++) Vec3(r * math.sin(math.pi * i / k), 0, -r * math.cos(math.pi * i / k))];
  return OcctShape.face([
    [
      for (var i = 0; i + 1 < pts.length; i++) LineSegment3(pts[i], pts[i + 1]),
      LineSegment3(pts.last, pts.first),
    ]
  ]).revolve(Vec3.zero, Vec3.unitZ, 2 * math.pi);
}

/// Faces for a `polygon` node: each even-depth path is an outer loop and
/// its odd-depth children are holes (OpenSCAD even-odd fill). Disjoint
/// outers — islands inside holes — become a compound of faces.
OcctShape _polygonShape(_CsgNode n) {
  final pts = [
    for (final p in n.listArg('points', 0) ?? const [])
      if (p is List && p.length >= 2) Vec2((p[0] as num).toDouble(), (p[1] as num).toDouble())
  ];
  var paths = [
    for (final path in n.listArg('paths', 1) ?? const [])
      if (path is List) [for (final v in path) (v as num).toInt()]
  ];
  if (paths.isEmpty) paths = [[for (var i = 0; i < pts.length; i++) i]];
  // Normalize every loop to CCW.
  final loops = <List<Vec2>>[];
  for (final path in paths) {
    final loop = [for (final i in path) pts[i]];
    var area = 0.0;
    for (var i = 0; i < loop.length; i++) {
      final a = loop[i], b = loop[(i + 1) % loop.length];
      area += a.x * b.y - b.x * a.y;
    }
    loops.add(area >= 0 ? loop : loop.reversed.toList());
  }
  final polys = [for (final l in loops) Polyline2.fromPoints(l, closed: true)];
  int depth(int i) {
    var d = 0;
    for (var j = 0; j < loops.length; j++) {
      if (j != i && curveContains(polys[j], loops[i].first)) d++;
    }
    return d;
  }

  List<ProfileSegment> segs(List<Vec2> l) =>
      [for (var k = 0; k < l.length; k++) LineSegment3(l[k].toVec3(), l[(k + 1) % l.length].toVec3())];
  final faces = <OcctShape>[];
  for (var o = 0; o < loops.length; o++) {
    if (depth(o) % 2 != 0) continue;
    // Holes are the odd-depth loops this outer directly contains.
    final holes = [
      for (var h = 0; h < loops.length; h++)
        if (h != o && depth(h) == depth(o) + 1 && curveContains(polys[o], loops[h].first)) segs(loops[h])
    ];
    faces.add(OcctShape.face([segs(loops[o]), ...holes]));
  }
  if (faces.isEmpty) throw const FormatException('polygon has no usable paths');
  return faces.length == 1 ? faces.single : OcctShape.compound(faces);
}

// ---------------------------------------------------------------------------
// .scad emission
// ---------------------------------------------------------------------------

String _f(double v) {
  if (v == v.roundToDouble() && v.abs() < 1e15) return '${v.round()}';
  final s = v.toStringAsPrecision(12);
  if (s.contains('e') || s.contains('E')) return v.toStringAsFixed(9);
  return s.contains('.') ? s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '') : s;
}

String _multmatrix(Matrix4 m) =>
    '[[${_f(m.at(0, 0))}, ${_f(m.at(0, 1))}, ${_f(m.at(0, 2))}, ${_f(m.at(0, 3))}], '
    '[${_f(m.at(1, 0))}, ${_f(m.at(1, 1))}, ${_f(m.at(1, 2))}, ${_f(m.at(1, 3))}], '
    '[${_f(m.at(2, 0))}, ${_f(m.at(2, 1))}, ${_f(m.at(2, 2))}, ${_f(m.at(2, 3))}], [0, 0, 0, 1]]';

/// A mesh as an OpenSCAD `polyhedron` expression — faces are emitted
/// clockwise viewed from outside, the reverse of [Mesh3]'s CCW-outward
/// convention.
String _polyhedronScad(Mesh3 m, {int convexity = 10}) {
  final b = StringBuffer('polyhedron(points = [');
  for (var i = 0; i < m.positions.length; i += 3) {
    if (i > 0) b.write(', ');
    b.write('[${_f(m.positions[i])}, ${_f(m.positions[i + 1])}, ${_f(m.positions[i + 2])}]');
  }
  b.write('], faces = [');
  for (var i = 0; i < m.indices.length; i += 3) {
    if (i > 0) b.write(', ');
    b.write('[${m.indices[i]}, ${m.indices[i + 2]}, ${m.indices[i + 1]}]');
  }
  return '$b], convexity = $convexity)';
}

/// Exports [entities] (solids and meshes) as an OpenSCAD script. Solids
/// carry their feature recipe into readable CSG — `cube`, `cylinder`,
/// `sphere`, `difference`, `linear_extrude`, `rotate_extrude` — wrapped in
/// `multmatrix` for placement; meshes and recipe-less or unmappable solids
/// become `polyhedron` calls.
String encodeScad(List<Entity> entities, {Drawing? drawing}) {
  final b = StringBuffer('// Exported by OpenDraft\n');
  final seen = <int>{};
  for (final e in entities) {
    final s = _entityScad(e, drawing, seen);
    if (s != null) b.writeln(s);
  }
  return b.toString();
}

/// One statement for [e], or `null` to skip it.
String? _entityScad(Entity e, Drawing? d, Set<int> seen) {
  switch (e) {
    case Solid3dEntity():
      if (!seen.add(e.handle.value)) return null;
      final r = d == null ? null : featureRecipe(e);
      final inner = r == null ? null : _recipeScad(r, d!, seen);
      if (inner == null) {
        final m = exportMeshes([e]);
        return m.isEmpty ? null : '${_polyhedronScad(m.first)};';
      }
      // Groups end with '}', leaf expressions need their ';'.
      final stmt = inner.endsWith('}') ? inner : '$inner;';
      return e.placement == Matrix4.identity()
          ? stmt
          : 'multmatrix(${_multmatrix(e.placement)}) {\n  ${stmt.replaceAll('\n', '\n  ')}\n}';
    case MeshEntity():
      return '${_polyhedronScad(e.mesh)};';
    default:
      return null;
  }
}

/// The CSG expression for a recipe, or `null` to fall back to polyhedron.
String? _recipeScad(FeatureRecipe r, Drawing d, Set<int> seen) {
  final p = r.params;
  Entity? src(int i) => i < r.sources.length ? d[r.sources[i]] : null;

  List<String>? children(int from, int to) {
    final out = <String>[];
    for (var i = from; i < to && i < r.sources.length; i++) {
      final s = src(i);
      if (s == null) return null;
      final n = _entityScad(s, d, seen);
      if (n == null) return null;
      out.add(n);
    }
    return out;
  }

  switch (r.op) {
    case 'box':
      return 'cube([${_f(p[0])}, ${_f(p[1])}, ${_f(p[2])}])';
    case 'wedge':
      return _wedgeScad(p[0], p[1], p[2]);
    case 'cylinder':
      return 'cylinder(r = ${_f(p[0])}, h = ${_f(p[1])})';
    case 'cone':
      return 'cylinder(r1 = ${_f(p[0])}, r2 = ${_f(p[1])}, h = ${_f(p[2])})';
    case 'sphere':
      return 'sphere(r = ${_f(p[0])})';
    case 'torus':
      return 'rotate_extrude() {\n  translate([${_f(p[0])}, 0, 0]) circle(r = ${_f(p[1])});\n}';
    case 'union' || 'intersect':
      final kids = children(0, r.sources.length);
      if (kids == null) return null;
      return '${r.op == 'union' ? 'union' : 'intersection'}() {\n${kids.map((k) => '  $k').join('\n')}\n}';
    case 'subtract':
      final nKeep = p[0].round();
      final keeps = children(0, nKeep);
      final tools = children(nKeep, r.sources.length);
      if (keeps == null || tools == null) return null;
      final keep = keeps.length == 1 ? keeps.single : 'union() {\n${keeps.map((k) => '    $k').join('\n')}\n  }';
      return 'difference() {\n  $keep\n${tools.map((k) => '  $k').join('\n')}\n}';
    case 'extrude':
      if (p[3] != 0) return null; // tapered — scad can't express it
      final s = src(0);
      return s == null ? null : _extrudeScad(d, s, Vec3(p[0], p[1], p[2]));
    case 'revolve':
      final s = src(0);
      return s == null ? null : _revolveScad(d, s, Vec3(p[0], p[1], p[2]), Vec3(p[3], p[4], p[5]), p[6]);
    default:
      return null;
  }
}

String _wedgeScad(double dx, double dy, double dz) {
  // The wedge slopes from full height at x=0 to zero at x=dx.
  final mesh = Mesh3.fromTriangles(
      [const Vec3(0, 0, 0), Vec3(dx, 0, 0), Vec3(dx, dy, 0), Vec3(0, dy, 0), Vec3(0, 0, dz), Vec3(0, dy, dz)],
      [0, 3, 2, 0, 2, 1, 0, 5, 3, 0, 4, 5, 0, 1, 4, 3, 5, 2, 1, 2, 4, 2, 5, 4]);
  return _polyhedronScad(mesh, convexity: 2);
}

/// A planar profile's loops tessellated into world-space points.
List<List<Vec3>>? _profilePoints(Drawing d, Entity e) {
  final loops = profileLoops(d, e);
  if (loops == null) return null;
  return [for (final l in loops) tessellateSegments(l)];
}

/// An orthonormal frame on [pts]' plane: x, y, and z = the plane normal.
(Vec3, Vec3, Vec3)? _planeFrame(List<Vec3> pts) {
  final o = pts.first;
  Vec3? x;
  for (var i = 1; i < pts.length; i++) {
    final d = pts[i] - o;
    if (d.length > 1e-9) {
      x = d.normalized;
      break;
    }
  }
  if (x == null) return null;
  Vec3? n;
  for (var i = 1; i + 1 < pts.length; i++) {
    final c = (pts[i] - o).cross(pts[i + 1] - o);
    if (c.length > 1e-9) {
      n = c.normalized;
      break;
    }
  }
  if (n == null) return null;
  return (x, n.cross(x), n);
}

/// `polygon` (or `translate` + `circle` for a circle profile) with [e]'s
/// loops expressed in the frame defined by [x]/[y] through [origin].
String _profileScad(Drawing d, Entity e, Vec3 origin, Vec3 x, Vec3 y) {
  if (e is CircleEntity) {
    final c = e.center - origin;
    return 'translate([${_f(c.dot(x))}, ${_f(c.dot(y))}]) circle(r = ${_f(e.radius)});';
  }
  final pts = <String>[];
  final paths = <String>[];
  var base = 0;
  for (final loop in _profilePoints(d, e)!) {
    var n = loop.length;
    while (n > 1 && loop[n - 1].distanceTo(loop[0]) < 1e-9) {
      n--; // drop the closing duplicate
    }
    paths.add('[${[for (var i = 0; i < n; i++) base + i].join(', ')}]');
    for (var i = 0; i < n; i++) {
      final q = loop[i] - origin;
      pts.add('[${_f(q.dot(x))}, ${_f(q.dot(y))}]');
    }
    base += n;
  }
  return 'polygon(points = [${pts.join(', ')}], paths = [${paths.join(', ')}], convexity = 10);';
}

String? _extrudeScad(Drawing d, Entity e, Vec3 dir) {
  final loops = _profilePoints(d, e);
  if (loops == null || loops.isEmpty) return null;
  final frame = _planeFrame(loops.first);
  if (frame == null) return null;
  var (x, y, n) = frame;
  final len = dir.length;
  if (len < 1e-9) return null;
  // OpenSCAD extrudes perpendicular to the profile plane only.
  if ((dir / len).dot(n).abs() < 1 - 1e-6) return null;
  if ((dir / len).dot(n) < 0) {
    n = -n;
    x = -x; // keep the frame right-handed
  }
  final origin = loops.first.first;
  final m = Matrix4.frame(origin, x, y, n);
  final profile = _profileScad(d, e, origin, x, y);
  final extrude = 'linear_extrude(height = ${_f(len)}) {\n  $profile\n}';
  return m == Matrix4.identity() ? extrude : 'multmatrix(${_multmatrix(m)}) {\n  $extrude\n}';
}

String? _revolveScad(Drawing d, Entity e, Vec3 a, Vec3 axis, double angle) {
  final loops = _profilePoints(d, e);
  if (loops == null || loops.isEmpty) return null;
  final frame = _planeFrame(loops.first);
  if (frame == null) return null;
  final v = axis.normalized;
  // The axis must lie in the profile plane (be perpendicular to its normal).
  if (v.dot(frame.$3).abs() > 1e-6) return null;
  var u = v.cross(frame.$3).normalized; // radial direction in the plane
  // Point u toward the profile — rotate_extrude wants x ≥ 0.
  var toward = 0.0;
  for (final loop in loops) {
    for (final q in loop) {
      toward += (q - a).dot(u);
    }
  }
  if (toward < 0) u = -u;
  final m = Matrix4.frame(a, u, v.cross(u), v);
  final profile = _profileScad(d, e, a, u, v);
  return 'multmatrix(${_multmatrix(m)}) {\n  rotate_extrude(angle = ${_f(angle * 180 / math.pi)}) {\n    $profile\n  }\n}';
}
