import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_modeling/rover_modeling.dart';
import 'package:rover_occt/rover_occt.dart';

import 'manifest.dart';
import 'runtime.dart';

/// The `rover.cad` natives: OpenSCAD-style solid modeling. Constructors add a
/// [Solid3dEntity] and return its handle; CSG ops consume their operands into
/// a parametric [FeatureRecipe] (like UNION/SUBTRACT) and return the new
/// handle. Everything needs the OCCT kernel.
Map<String, LuaNative> cadNatives({
  required CommandSession Function() session,
  required void Function(String permission) requirePerm,
}) {
  Drawing drawing() => session().drawing;

  T shaped<T>(T Function() f) {
    if (!OcctKernel.available) {
      throw const LuaApiError('the 3D kernel (OpenCascade) is not available in this build');
    }
    try {
      return f();
    } on OcctException catch (e) {
      throw LuaApiError(e.message);
    }
  }

  // ------------------------------------------------------------------ args

  double num_(Object? v, String what) =>
      v is num ? v.toDouble() : throw LuaApiError('$what must be a number, got $v');

  /// The options table: the last argument if it is a map.
  Map<Object?, Object?> opts(List<Object?> a) =>
      a.lastOrNull is Map ? a.last! as Map<Object?, Object?> : const <Object?, Object?>{};

  Vec3 vec3(Object? v, String what) => switch (v) {
        {'x': final num x, 'y': final num y, 'z': final num z} =>
          Vec3(x.toDouble(), y.toDouble(), z.toDouble()),
        {'x': final num x, 'y': final num y} => Vec3(x.toDouble(), y.toDouble(), 0),
        [final num x, final num y, final num z, ...] =>
          Vec3(x.toDouble(), y.toDouble(), z.toDouble()),
        [final num x, final num y] => Vec3(x.toDouble(), y.toDouble(), 0),
        _ => throw LuaApiError('$what must be a point {x=,y=,z=} or {x,y,z}, got $v'),
      };

  /// `size`: scalar, {x,y(,z)}, or {dx=,dy=,dz=}; missing components default
  /// to the first (like OpenSCAD's `size`).
  (double, double, double) size3(Object? v) {
    if (v is num) {
      final d = v.toDouble();
      return (d, d, d);
    }
    if (v is Map) {
      final dx = num_(v['dx'] ?? v['x'], '"size"');
      return (
        dx,
        (v['dy'] ?? v['y']) is num ? num_(v['dy'] ?? v['y'], 'size.dy') : dx,
        (v['dz'] ?? v['z']) is num ? num_(v['dz'] ?? v['z'], 'size.dz') : dx,
      );
    }
    if (v is List && v.isNotEmpty) {
      final dx = num_(v[0], 'size[1]');
      return (
        dx,
        v.length > 1 ? num_(v[1], 'size[2]') : dx,
        v.length > 2 ? num_(v[2], 'size[3]') : dx,
      );
    }
    throw LuaApiError('"size" must be a number or {dx,dy,dz}, got $v');
  }

  /// `r`, or `d`/2; [def] controls the missing-both case.
  double radius(Map<Object?, Object?> o, {String k = 'r', String dk = 'd', double? def}) {
    final r = o[k], d = o[dk];
    if (r is num) return r.toDouble();
    if (d is num) return d.toDouble() / 2;
    if (def != null) return def;
    throw LuaApiError('"$k" (or "$dk") required');
  }

  /// Placement from `at` (the local origin lands there) plus [centerOffset]
  /// (e.g. `center = true` re-centers a box/cylinder on `at`).
  Matrix4 placementOf(Map<Object?, Object?> o, {Vec3 centerOffset = Vec3.zero}) {
    var m = Matrix4.translation(centerOffset);
    final center = o['center'];
    if (center is Map || center is List) {
      m = Matrix4.translation(vec3(center, '"center"')) * m;
    } else if (o['at'] != null) {
      m = Matrix4.translation(vec3(o['at'], '"at"')) * m;
    }
    return m;
  }

  /// `axis`: 'x'/'y'/'z' or a direction vector; [def] when absent.
  Vec3 axisOf(Object? v, Vec3 def) => switch (v) {
        'x' => Vec3.unitX,
        'y' => Vec3.unitY,
        'z' => Vec3.unitZ,
        null => def,
        _ => vec3(v, '"axis"'),
      };

  Solid3dEntity solid(Object? v, String what) {
    final h = v is String ? Handle.tryParse(v) : null;
    final e = h == null ? null : drawing()[h];
    if (e is! Solid3dEntity) throw LuaApiError('$what must be a solid handle, got $v');
    if (isFeatureConsumed(e)) {
      throw LuaApiError('$what: solid $v is already consumed by a feature');
    }
    return e;
  }

  List<Solid3dEntity> solids(Object? v, String what) =>
      [for (final x in v is List ? v : [v]) solid(x, what)];

  EntityCommon newCommon() {
    final h = drawing().header;
    return EntityCommon(
      layer: h.currentLayer,
      color: AcColor(h.getInt(r'$CECOLOR') ?? 256),
      linetype: h.getString(r'$CELTYPE') ?? 'ByLayer',
      lineweight: h.getInt(r'$CELWEIGHT') ?? Lineweight.byLayer,
    );
  }

  /// Adds [e] preserving its common (feature recipe included); [props] can
  /// override layer/color/linetype.
  Handle addEntity(Entity e, Object? props) {
    var c = e.common;
    if (props is Map) {
      final color = props['color'];
      c = c.copyWith(
        layer: props['layer'] as String?,
        color: color is int ? AcColor(color) : (color == 'bylayer' ? AcColor.byLayer : null),
        linetype: props['linetype'] as String?,
      );
    }
    final s = session();
    final stored = s.drawing.transaction((tx) => tx.add(e.withCommon(c), owner: s.space), name: 'LUA');
    s.lastCreated = stored.handle;
    return stored.handle;
  }

  String add(OcctShape shape, FeatureRecipe? recipe, Matrix4 placement, Object? props) =>
      addEntity(solidFromShape(shape, common: withFeatureRecipe(newCommon(), recipe)).copyWith(placement: placement),
              props)
          .hex;

  /// Consumes keep + tools into a feature recipe and adds the result.
  /// [op] is 'union', 'intersect', or 'subtract' (nKeep sources are kept,
  /// the rest are cutting tools).
  String commitBoolean(List<Solid3dEntity> keep, List<Solid3dEntity> tools, String op) {
    final all = [...keep, ...tools];
    final shape = shaped(() {
      var s = shapeOf(keep[0]);
      for (final e in keep.skip(1)) {
        s = s.union(shapeOf(e));
      }
      for (final e in tools) {
        s = op == 'intersect' ? s.intersect(shapeOf(e)) : s.subtract(shapeOf(e));
      }
      return s;
    });
    if (shape.solidCount == 0) throw const LuaApiError('the result is empty');
    final recipe = FeatureRecipe(op, [for (final e in all) e.handle],
        op == 'subtract' ? [keep.length.toDouble()] : const []);
    late Entity stored;
    drawing().transaction((tx) {
      for (final e in all) {
        tx.replace(e.withCommon(withFeatureConsumed(e.common, true)));
      }
      stored = tx.add(
          solidFromShape(shape,
              common: withFeatureRecipe(keep[0].common, recipe)
                  .copyWith(handle: Handle.none, owner: Handle.none, invisible: false)),
          owner: session().space);
    }, name: 'LUA');
    return stored.handle.hex;
  }

  /// A closed profile: an entity handle (pline/circle/region — left visible,
  /// as in EXTRUDE) or a point list (becomes a hidden consumed pline so the
  /// recipe still resolves it).
  (Entity, OcctShape) profile(Object? v) {
    if (v is String) {
      final h = Handle.tryParse(v);
      final e = h == null ? null : drawing()[h];
      if (e == null) throw LuaApiError('no entity with handle "$v"');
      return (e, shaped(() => faceOf(drawing(), e)));
    }
    if (v is List && v.length >= 3) {
      final verts = [for (final p in v) LwVertex(vec3(p, 'profile point').xy)];
      late Entity stored;
      drawing().transaction((tx) {
        stored = tx.add(
            LwPolylineEntity(verts, closed: true).withCommon(withFeatureConsumed(newCommon(), true)),
            owner: session().space);
      }, name: 'LUA');
      return (stored, shaped(() => faceOf(drawing(), stored)));
    }
    throw LuaApiError('profile must be an entity handle or a list of points, got $v');
  }

  void transformAll(Object? hs, Matrix4 m) {
    final list = solids(hs, 'handle');
    drawing().transaction((tx) {
      for (final e in list) {
        tx.replace(e.transform3(m));
      }
    }, name: 'LUA');
  }

  // ---------------------------------------------------------------- natives

  return {
    'cad_box': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final o = opts(a);
      final (dx, dy, dz) = a.isNotEmpty && a[0] is num
          ? (num_(a[0], 'dx'), num_(a[1], 'dy'), num_(a[2], 'dz'))
          : size3(o['size'] ?? o['s']);
      return [
        add(
            shaped(() => OcctShape.box(Vec3.zero, dx, dy, dz)),
            FeatureRecipe('box', const [], [dx, dy, dz]),
            placementOf(o, centerOffset: o['center'] == true ? Vec3(-dx / 2, -dy / 2, -dz / 2) : Vec3.zero),
            o)
      ];
    },
    'cad_cylinder': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final o = opts(a);
      final h =
          a.isNotEmpty && a[0] is num ? num_(a.elementAtOrNull(1), 'h') : num_(o['h'] ?? o['height'], '"h"');
      final r = a.isNotEmpty && a[0] is num
          ? num_(a[0], 'r')
          : radius(o, def: o['r1'] is num || o['d1'] is num ? radius(o, k: 'r1', dk: 'd1') : null);
      final r1 = o['r1'] is num || o['d1'] is num ? radius(o, k: 'r1', dk: 'd1') : r;
      final r2 = o['r2'] is num || o['d2'] is num ? radius(o, k: 'r2', dk: 'd2') : r1;
      final isCone = (r1 - r2).abs() > 1e-12;
      final shape =
          shaped(() => isCone ? OcctShape.cone(Vec3.zero, r1, r2, h.abs()) : OcctShape.cylinder(Vec3.zero, r1, h.abs()));
      return [
        add(
            shape,
            FeatureRecipe(isCone ? 'cone' : 'cylinder', const [], isCone ? [r1, r2, h.abs()] : [r1, h.abs()]),
            placementOf(o, centerOffset: o['center'] == true ? Vec3(0, 0, -h / 2) : Vec3.zero),
            o)
      ];
    },
    'cad_sphere': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final o = opts(a);
      final r = a.isNotEmpty && a[0] is num ? num_(a[0], 'r') : radius(o);
      return [
        add(shaped(() => OcctShape.sphere(Vec3.zero, r)), FeatureRecipe('sphere', const [], [r]),
            placementOf(o), o)
      ];
    },
    'cad_torus': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final o = opts(a);
      final r = a.isNotEmpty && a[0] is num ? num_(a[0], 'r') : radius(o);
      final t = a.length > 1 && a[1] is num ? num_(a[1], 'tube') : radius(o, k: 'tube', dk: 'd2');
      return [
        add(shaped(() => OcctShape.torus(Vec3.zero, r, t)), FeatureRecipe('torus', const [], [r, t]),
            placementOf(o), o)
      ];
    },
    'cad_wedge': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final o = opts(a);
      final (dx, dy, dz) = a.isNotEmpty && a[0] is num
          ? (num_(a[0], 'dx'), num_(a[1], 'dy'), num_(a[2], 'dz'))
          : size3(o['size'] ?? o['s']);
      return [
        add(shaped(() => OcctShape.wedge(Vec3.zero, dx, dy, dz)),
            FeatureRecipe('wedge', const [], [dx, dy, dz]), placementOf(o), o)
      ];
    },
    'cad_polyhedron': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final o = opts(a);
      final pts = o['points'], faces = o['faces'] ?? o['triangles'];
      if (pts is! List || pts.length < 4) throw const LuaApiError('polyhedron needs at least 4 points');
      if (faces is! List || faces.isEmpty) throw const LuaApiError('polyhedron needs faces');
      final verts = [for (final p in pts) vec3(p, 'point')];
      // Faces are counter-clockwise viewed from outside (our Mesh3
      // convention — the opposite of OpenSCAD).
      final idx = <int>[
        for (final f in faces)
          if (f is List && f.length >= 3)
            for (var k = 1; k + 1 < f.length; k++) ...[
              (f[0] as num).toInt(),
              (f[k] as num).toInt(),
              (f[k + 1] as num).toInt()
            ]
      ];
      final mesh = Mesh3.fromTriangles(verts, idx);
      return [
        add(shaped(() => OcctShape.fromMesh(mesh, tolerance: mesh.bbox.diagonal * 1e-6)), null,
            Matrix4.identity(), o)
      ];
    },
    'cad_extrude': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final o = opts(a);
      final (src, face) = profile(a.elementAtOrNull(0));
      final Vec3 dir;
      if (o['direction'] != null) {
        dir = vec3(o['direction'], '"direction"');
      } else {
        dir = Vec3(0, 0, num_(o['height'] ?? o['h'], '"height"'));
      }
      final taper = degToRad((o['taper'] as num?)?.toDouble() ?? 0);
      final shape = shaped(() => face.extrude(dir, taper: taper));
      var m = o['center'] == true ? Matrix4.translation(Vec3(0, 0, -dir.z / 2)) : Matrix4.identity();
      if (o['at'] != null) m = Matrix4.translation(vec3(o['at'], '"at"')) * m;
      return [
        add(shape, FeatureRecipe('extrude', [src.handle], [dir.x, dir.y, dir.z, taper]), m, o)
      ];
    },
    'cad_revolve': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final o = opts(a);
      final (src, face) = profile(a.elementAtOrNull(0));
      final sweep = degToRad(num_(o['angle'] ?? 360, '"angle"'));
      // OpenSCAD's rotate_extrude spins the profile about its local Y axis.
      final axis = axisOf(o['axis'], Vec3.unitY);
      final origin = o['origin'] == null ? Vec3.zero : vec3(o['origin'], '"origin"');
      final shape = shaped(() => face.revolve(origin, axis, sweep));
      final m = o['at'] == null ? Matrix4.identity() : Matrix4.translation(vec3(o['at'], '"at"'));
      return [
        add(shape,
            FeatureRecipe('revolve', [src.handle], [origin.x, origin.y, origin.z, axis.x, axis.y, axis.z, sweep]),
            m, o)
      ];
    },
    'cad_union': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final list = solids(a.length == 1 ? a[0] : a, 'operand');
      if (list.length < 2) throw const LuaApiError('union needs at least two solids');
      return [commitBoolean(list, const [], 'union')];
    },
    'cad_subtract': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      List<Solid3dEntity> keep, tools;
      if (a.length == 1 && a[0] is Map && (a[0]! as Map).containsKey('keep')) {
        keep = solids((a[0]! as Map)['keep'], '"keep"');
        tools = solids((a[0]! as Map)['tools'], '"tools"');
      } else {
        final flat = [for (final v in a) ...(v is List ? v : [v])];
        keep = [solid(flat.elementAtOrNull(0), 'first operand')];
        tools = solids(flat.sublist(1), 'tool');
      }
      if (keep.isEmpty || tools.isEmpty) {
        throw const LuaApiError('subtract needs a base solid and at least one tool');
      }
      return [commitBoolean(keep, tools, 'subtract')];
    },
    'cad_intersect': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final list = solids(a.length == 1 ? a[0] : a, 'operand');
      if (list.length < 2) throw const LuaApiError('intersection needs at least two solids');
      return [commitBoolean([list[0]], list.sublist(1), 'intersect')];
    },
    'cad_move': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final d = a.length > 2
          ? Vec3(num_(a[1], 'dx'), num_(a[2], 'dy'), a.length > 3 ? num_(a[3], 'dz') : 0)
          : vec3(a.elementAtOrNull(1), 'offset');
      transformAll(a.elementAtOrNull(0), Matrix4.translation(d));
      return const [];
    },
    'cad_rotate': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final o = opts(a);
      final angle = degToRad(num_(o['angle'] ?? a.elementAtOrNull(1), '"angle"'));
      final axis = axisOf(o['axis'], Vec3.unitZ);
      final origin = o['origin'] == null ? Vec3.zero : vec3(o['origin'], '"origin"');
      transformAll(a.elementAtOrNull(0), Matrix4.rotationAbout(origin, axis, angle));
      return const [];
    },
    'cad_scale': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final o = opts(a);
      final f = o['factor'] ?? o['f'] ?? a.elementAtOrNull(1);
      final origin = o['origin'] == null ? Vec3.zero : vec3(o['origin'], '"origin"');
      final m = Matrix4.translation(origin) *
          (f is List
              ? Matrix4.scaling(num_(f[0], 'sx'), num_(f[1], 'sy'), num_(f[2], 'sz'))
              : Matrix4.scaling(num_(f, 'factor'))) *
          Matrix4.translation(-origin);
      transformAll(a.elementAtOrNull(0), m);
      return const [];
    },
    'cad_copy': (l, a) {
      requirePerm(PluginPermission.documentWrite);
      final e = solid(a.elementAtOrNull(0), 'handle');
      late Entity stored;
      drawing().transaction((tx) {
        stored = tx.add(
            e.withCommon(withFeatureConsumed(e.common, false)
                .copyWith(handle: Handle.none, owner: Handle.none, invisible: false)),
            owner: session().space);
      }, name: 'LUA');
      return [stored.handle.hex];
    },
    'cad_mass': (l, a) {
      requirePerm(PluginPermission.documentRead);
      final m = shaped(() => shapeOf(solid(a.elementAtOrNull(0), 'handle')).mass);
      return [
        {
          'volume': m.volume,
          'area': m.area,
          'com': {'x': m.centroid.x, 'y': m.centroid.y, 'z': m.centroid.z},
        }
      ];
    },
  };
}
