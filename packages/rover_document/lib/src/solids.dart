import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

import 'entity.dart';

List<Curve2> _projectEdges(List<List<Vec3>> edges) => [
      for (final e in edges)
        if (e.length >= 2) Polyline2.fromPoints([for (final p in e) p.xy])
    ];

/// A 3D solid: an OpenCascade B-rep ([brep], in local coordinates) placed by
/// [placement], with a cached tessellation for display without the kernel.
class Solid3dEntity extends Entity {
  final String brep;
  final Matrix4 placement;

  /// Tessellation in local coordinates (faces, plus B-rep edge polylines).
  final Mesh3 localMesh;

  /// 1-based B-rep edge index for each polyline in `localMesh.edges`.
  final List<int> edgeIds;

  Solid3dEntity({
    required this.brep,
    required this.localMesh,
    Matrix4? placement,
    this.edgeIds = const [],
    EntityCommon common = const EntityCommon(),
  })  : placement = placement ?? Matrix4.identity(),
        super(common);

  Mesh3? _world;

  /// Tessellation in world coordinates.
  Mesh3 get mesh => _world ??= _isIdentity(placement) ? localMesh : localMesh.transform(placement);

  static bool _isIdentity(Matrix4 m) => m == Matrix4.identity();

  Solid3dEntity copyWith({String? brep, Mesh3? localMesh, Matrix4? placement, List<int>? edgeIds, EntityCommon? common}) =>
      Solid3dEntity(
        brep: brep ?? this.brep,
        localMesh: localMesh ?? this.localMesh,
        placement: placement ?? this.placement,
        edgeIds: edgeIds ?? this.edgeIds,
        common: common ?? this.common,
      );

  @override
  String get dxfType => '3DSOLID';
  @override
  Solid3dEntity withCommon(EntityCommon common) => copyWith(common: common);

  /// Plan-view curves: B-rep edges projected onto XY.
  @override
  List<Curve2> get curves => _projectEdges(mesh.edges);
  @override
  BBox3 get bbox3 => mesh.bbox;
  @override
  BBox2 get bbox {
    final b = mesh.bbox;
    return b.isEmpty ? BBox2.empty : BBox2(b.min.x, b.min.y, b.max.x, b.max.y);
  }

  @override
  Solid3dEntity transform(Matrix3 m) => transform3(Matrix4.fromMatrix3(m));
  @override
  Solid3dEntity transform3(Matrix4 m) => copyWith(placement: m * placement);

  (List<Vec3>, List<Grip3Kind>)? _gripData;

  (List<Vec3>, List<Grip3Kind>) get _grips => _gripData ??= _computeGrips3();

  /// Corners (vertices shared by two or more feature edges), the arc-length
  /// midpoint of each feature edge, and the centroid of each B-rep face —
  /// the grips a solid offers for picking up and aligning by.
  (List<Vec3>, List<Grip3Kind>) _computeGrips3() {
    final pts = <Vec3>[];
    final kinds = <Grip3Kind>[];
    void add(Vec3 p, Grip3Kind k) {
      pts.add(p);
      kinds.add(k);
    }

    (int, int, int) key(Vec3 v) =>
        ((v.x * 1e5).round(), (v.y * 1e5).round(), (v.z * 1e5).round());
    final edges = mesh.edges;
    if (edges.isNotEmpty) {
      // A vertex touched by two or more distinct edge polylines is a corner
      // (tessellation vertices lie on a single edge and are skipped).
      final vertEdges = <(int, int, int), Set<int>>{};
      final vertPos = <(int, int, int), Vec3>{};
      for (var i = 0; i < edges.length; i++) {
        for (final v in edges[i]) {
          final k = key(v);
          (vertEdges[k] ??= {}).add(i);
          vertPos[k] ??= v;
        }
      }
      for (final e in vertEdges.entries) {
        if (e.value.length >= 2) add(vertPos[e.key]!, Grip3Kind.corner);
      }
      // Arc-length midpoint of each edge polyline.
      for (final e in edges) {
        if (e.length < 2) continue;
        var total = 0.0;
        for (var i = 1; i < e.length; i++) {
          total += (e[i] - e[i - 1]).length;
        }
        if (total < 1e-12) continue;
        var acc = 0.0;
        for (var i = 1; i < e.length; i++) {
          final seg = e[i] - e[i - 1];
          final l = seg.length;
          if (acc + l >= total / 2) {
            add(e[i - 1] + seg * ((total / 2 - acc) / l), Grip3Kind.edge);
            break;
          }
          acc += l;
        }
      }
    }
    // Face centres: triangle groups by source face id.
    if (mesh.faceIds.isNotEmpty) {
      final areas = <int, double>{};
      final cents = <int, Vec3>{};
      for (var t = 0; t < mesh.triangleCount; t++) {
        final f = mesh.faceIds[t];
        final (a, b, c) = mesh.triangle(t);
        final ar = (b - a).cross(c - a).length / 2;
        areas[f] = (areas[f] ?? 0) + ar;
        cents[f] = (cents[f] ?? Vec3.zero) + (a + b + c) * (ar / 3);
      }
      for (final f in areas.keys) {
        if (areas[f]! > 1e-12) add(cents[f]! / areas[f]!, Grip3Kind.face);
      }
    }
    if (pts.isEmpty) {
      final b = mesh.bbox;
      if (!b.isEmpty) add(b.center, Grip3Kind.point);
    }
    return (pts, kinds);
  }

  @override
  List<Vec2> get gripPoints => [for (final g in gripPoints3) g.xy];

  @override
  List<Vec3> get gripPoints3 => _grips.$1;

  @override
  List<Grip3Kind>? get gripKinds3 => _grips.$2;

  @override
  Entity? moveGrip(int index, Vec2 to) =>
      transform(Matrix3.translation(to - gripPoints[index]));

  /// Moving a 3D grip translates the whole solid — picking it up by that
  /// corner, edge centre or face centre and dropping it on a target is how
  /// parts get aligned.
  @override
  Entity? moveGrip3(int index, Vec3 to) =>
      transform3(Matrix4.translation(to - gripPoints3[index]));

  /// The real 3D feature edges — the ghost shown while a grip drags.
  @override
  List<List<Vec3>> get previewCurves3 =>
      mesh.edges.isNotEmpty ? mesh.edges : super.previewCurves3;

  @override
  Map<String, String> describe() {
    final b = mesh.bbox;
    final s = b.size;
    return {
      'size': '${s.x.toStringAsFixed(4)} x ${s.y.toStringAsFixed(4)} x ${s.z.toStringAsFixed(4)}',
      'volume (mesh)': mesh.volume.toStringAsFixed(4),
    };
  }
}

/// A polygon mesh (AutoCAD MESH; also STL imports).
class MeshEntity extends Entity {
  final Mesh3 mesh;
  MeshEntity(this.mesh, {EntityCommon common = const EntityCommon()}) : super(common);

  List<List<Vec3>>? _edges;
  List<List<Vec3>> get displayEdges => _edges ??= mesh.edges.isNotEmpty ? mesh.edges : mesh.featureEdges(math.pi / 6);

  @override
  String get dxfType => 'MESH';
  @override
  MeshEntity withCommon(EntityCommon common) => MeshEntity(mesh, common: common);
  @override
  List<Curve2> get curves => _projectEdges(displayEdges);
  @override
  BBox3 get bbox3 => mesh.bbox;
  @override
  BBox2 get bbox {
    final b = mesh.bbox;
    return b.isEmpty ? BBox2.empty : BBox2(b.min.x, b.min.y, b.max.x, b.max.y);
  }

  @override
  MeshEntity transform(Matrix3 m) => transform3(Matrix4.fromMatrix3(m));
  @override
  MeshEntity transform3(Matrix4 m) => MeshEntity(mesh.transform(m), common: common);
  @override
  List<Vec2> get gripPoints => [for (final g in gripPoints3) g.xy];

  /// Box corners plus centre — raw meshes have no B-rep structure to hang
  /// finer grips on.
  @override
  List<Vec3> get gripPoints3 {
    final b = mesh.bbox;
    return b.isEmpty ? const [] : [...b.corners, b.center];
  }

  @override
  Entity? moveGrip(int index, Vec2 to) =>
      transform(Matrix3.translation(to - gripPoints[index]));

  @override
  Entity? moveGrip3(int index, Vec3 to) =>
      transform3(Matrix4.translation(to - gripPoints3[index]));

  @override
  List<List<Vec3>> get previewCurves3 => displayEdges;

  @override
  Map<String, String> describe() => {
        'vertices': '${mesh.vertexCount}',
        'faces': '${mesh.triangleCount}',
        'closed': mesh.isClosed ? 'yes' : 'no',
      };
}

/// A live section plane for 3D views: renderers clip scene geometry to the
/// half-space the plane's normal points into. The quad (frame XY, [halfSize])
/// is only the interactive indicator — clipping is unbounded. Hiding the
/// entity turns the section off.
class SectionPlaneEntity extends Entity {
  /// Plane placement: [Frame3.origin] is a point on the plane and
  /// [Frame3.zAxis] is the keep-side normal.
  final Frame3 frame;

  /// Half extents of the indicator quad in the frame's XY.
  final Vec2 halfSize;

  SectionPlaneEntity({required this.frame, Vec2? halfSize, EntityCommon common = const EntityCommon()})
      : halfSize = halfSize ?? const Vec2(10, 10),
        super(common);

  Vec3 get origin => frame.origin;
  Vec3 get normal => frame.zAxis;

  /// The keep half-space this plane clips to.
  ClipPlane get clipPlane => (origin: origin, normal: normal);

  /// The indicator quad's corners in world coordinates.
  List<Vec3> get quadPoints => [
        for (final (x, y) in [(-halfSize.x, -halfSize.y), (halfSize.x, -halfSize.y), (halfSize.x, halfSize.y), (-halfSize.x, halfSize.y)])
          frame.toWorld(Vec3(x, y, 0))
      ];

  /// Quad surface, so picks can hit the plane face in 3D views.
  Mesh3 get quadMesh => Mesh3.fromTriangles(quadPoints, const [0, 1, 2, 0, 2, 3]);

  SectionPlaneEntity copyWith({Frame3? frame, Vec2? halfSize, EntityCommon? common}) =>
      SectionPlaneEntity(frame: frame ?? this.frame, halfSize: halfSize ?? this.halfSize, common: common ?? this.common);

  @override
  String get dxfType => 'SECTIONPLANE';
  @override
  SectionPlaneEntity withCommon(EntityCommon common) => copyWith(common: common);

  @override
  List<Curve2> get curves =>
      [Polyline2.fromPoints([for (final p in quadPoints) p.xy], closed: true)];
  @override
  BBox3 get bbox3 => BBox3.fromPoints(quadPoints);

  @override
  SectionPlaneEntity transform(Matrix3 m) => transform3(Matrix4.fromMatrix3(m));
  @override
  SectionPlaneEntity transform3(Matrix4 m) => copyWith(frame: frame.transform(m));

  @override
  List<Vec2> get gripPoints => [for (final p in quadPoints) p.xy, frame.origin.xy];
  @override
  List<Vec3> get gripPoints3 => [...quadPoints, frame.origin];
  @override
  Entity? moveGrip(int index, Vec2 to) =>
      transform3(Matrix4.translation((to - gripPoints[index]).toVec3()));
  @override
  Entity? moveGrip3(int index, Vec3 to) =>
      transform3(Matrix4.translation(to - gripPoints3[index]));

  @override
  List<List<Vec3>> get previewCurves3 => [quadPoints];

  @override
  Map<String, String> describe() => {
        'origin': origin.toString(),
        'normal': normal.toString(),
        'kept side': '+normal half-space',
      };
}

/// A planar region: an outer loop and holes (possibly several disjoint
/// areas), in the XY plane of [frame].
class RegionEntity extends Entity {
  /// Closed loops in frame coordinates; orientation is normalized so
  /// filled areas are counter-clockwise and holes clockwise.
  final List<Polyline2> loops;
  final Frame3 frame;

  RegionEntity(List<Polyline2> loops, {Frame3? frame, EntityCommon common = const EntityCommon()})
      : loops = List.unmodifiable(loops),
        frame = frame ?? Frame3.world,
        super(common);

  /// Net area (filled minus holes).
  double get area => loops.fold(0.0, (a, l) => a + l.signedArea);

  /// Perimeter of all loops.
  double get perimeter => loops.fold(0.0, (a, l) => a + l.length);

  /// Centroid in frame coordinates.
  Vec2 get centroid {
    var cx = 0.0, cy = 0.0, a = 0.0;
    for (final l in loops) {
      final pts = l.tessellate(1e-3 * math.max(1, l.bbox.width + l.bbox.height));
      for (var i = 0; i + 1 < pts.length; i++) {
        final c = pts[i].cross(pts[i + 1]);
        cx += (pts[i].x + pts[i + 1].x) * c;
        cy += (pts[i].y + pts[i + 1].y) * c;
        a += c;
      }
    }
    return a.abs() < 1e-300 ? Vec2.zero : Vec2(cx / (3 * a), cy / (3 * a));
  }

  bool get isPlanXY => frame.zAxis.equals(Vec3.unitZ, 1e-9) && frame.origin.z.abs() < 1e-12;

  bool contains(Vec2 p) {
    var inside = false;
    for (final l in loops) {
      if (curveContains(l, p)) inside = !inside;
    }
    return inside;
  }

  RegionEntity copyWith({List<Polyline2>? loops, Frame3? frame, EntityCommon? common}) =>
      RegionEntity(loops ?? this.loops, frame: frame ?? this.frame, common: common ?? this.common);

  @override
  String get dxfType => 'REGION';
  @override
  RegionEntity withCommon(EntityCommon common) => copyWith(common: common);

  @override
  List<Curve2> get curves {
    if (frame.isWorld) return loops;
    final m = frame.toWorldMatrix;
    return [
      for (final l in loops) Polyline2.fromPoints([for (final p in l.tessellate(1e-3 * (l.bbox.width + l.bbox.height + 1))) m.transform(p.toVec3()).xy])
    ];
  }

  @override
  BBox3 get bbox3 {
    final m = frame.toWorldMatrix;
    var b = BBox3.empty;
    for (final l in loops) {
      final bb = l.bbox;
      for (final p in [bb.min, bb.max, Vec2(bb.minX, bb.maxY), Vec2(bb.maxX, bb.minY)]) {
        b = b.include(m.transform(p.toVec3()));
      }
    }
    return b;
  }

  @override
  RegionEntity transform(Matrix3 m) {
    if (frame.isWorld) {
      final mirrored = m.determinant < 0;
      return copyWith(loops: [for (final l in loops) mirrored ? l.transform(m).reversed() : l.transform(m)]);
    }
    return transform3(Matrix4.fromMatrix3(m));
  }

  @override
  RegionEntity transform3(Matrix4 m) => copyWith(frame: frame.transform(m));

  @override
  List<Vec2> get gripPoints => [for (final l in loops) ...l.vertices.map((v) => v.point)];

  @override
  List<Vec3> get gripPoints3 =>
      [for (final l in loops) ...l.vertices.map((v) => frame.toWorld(v.point.toVec3()))];

  @override
  Map<String, String> describe() => {
        'area': area.toStringAsFixed(4),
        'perimeter': perimeter.toStringAsFixed(4),
        'loops': '${loops.length}',
      };
}
