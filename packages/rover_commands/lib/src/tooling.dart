import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

/// A live virtual-tool model a command installs on [CommandSession.tool]
/// while its prompt runs, so the viewport can show a draggable gadget and a
/// ghost preview of the pending operation. Pure data and geometry — the
/// viewport is responsible for screen-space hit-testing and painting.
abstract class VirtualTool {}

/// A tool anchored to a picked solid face: clicks and drags reposition it
/// on that face.
abstract class FaceTool extends VirtualTool {
  Vec3 get pos;
  set pos(Vec3 v);
  Vec3 get normal;
  Handle? get solid;
  int? get face;
  void moveTo(Vec3 w);
}

/// The intersection polygon of a plane with a bounding box — the cut
/// footprint for plane-based tool previews. Empty when the plane misses.
List<Vec3> planeBoxSection(Vec3 point, Vec3 normal, BBox3 box) {
  final mn = box.min, mx = box.max;
  final pts = <Vec3>[];
  for (final (a, b) in [
    for (final y in [mn.y, mx.y])
      for (final z in [mn.z, mx.z]) (Vec3(mn.x, y, z), Vec3(mx.x, y, z)),
    for (final x in [mn.x, mx.x])
      for (final z in [mn.z, mx.z]) (Vec3(x, mn.y, z), Vec3(x, mx.y, z)),
    for (final x in [mn.x, mx.x])
      for (final y in [mn.y, mx.y]) (Vec3(x, y, mn.z), Vec3(x, y, mx.z)),
  ]) {
    final da = (a - point).dot(normal), db = (b - point).dot(normal);
    if (da * db < 0) pts.add(a + (b - a) * (da / (da - db)));
  }
  if (pts.length < 3) return const [];
  var c = Vec3.zero;
  for (final p in pts) {
    c = c + p;
  }
  c = c / pts.length.toDouble();
  var u = normal.cross(Vec3.unitZ);
  if (u.length < 1e-9) u = normal.cross(Vec3.unitX);
  u = u.normalized;
  final v = normal.cross(u);
  pts.sort((a, b) =>
      math.atan2((a - c).dot(v), (a - c).dot(u)).compareTo(math.atan2((b - c).dot(v), (b - c).dot(u))));
  return pts;
}

/// The drill-press tool: an entry point sliding on a picked face plane, a
/// drill axis that can be tilted off the face normal, a bit diameter, and a
/// depth (0 = through the solid's bounding box).
class DrillTool extends FaceTool {
  DrillTool(
      {required this.pos,
      required Vec3 normal,
      required this.bbox,
      this.solid,
      this.face,
      this.dia = 6,
      this.depth = 0})
      : normal = normal.normalized,
        axis = -normal.normalized;

  /// The solid and face index the hole is attached to — lets the viewport
  /// restrict "click to reposition" to the picked face.
  @override
  final Handle? solid;
  @override
  final int? face;

  /// Entry point, constrained to the face plane.
  @override
  Vec3 pos;

  /// The picked face's outward normal — the plane [pos] slides on.
  @override
  final Vec3 normal;

  /// Drill direction (into the material). Starts at [-normal]; the tilt
  /// handle leans it toward a face-plane direction.
  Vec3 axis;

  /// Bit diameter in mm.
  double dia;

  /// Hole depth; 0 = through (the cylinder spans the solid).
  double depth;

  /// Cosmetic thread spec (major, pitch), if a threaded hole was chosen.
  (double, double)? thread;

  /// The solid's bounding box at pick time — sets the through length and
  /// the drag-past-the-bottom snap back to `depth = 0`.
  final BBox3 bbox;

  /// Angle between [axis] and the face normal's inward direction.
  double get tilt => math.acos((-normal).dot(axis).clamp(-1.0, 1.0));

  /// Length of the visible ghost and the axis parameter range.
  double get len => depth > 0 ? depth : exitLen;

  /// Distance along [axis] from [pos] to where the ray exits [bbox].
  double get exitLen {
    var t = double.infinity;
    for (final (o, d, lo, hi) in [
      (pos.x, axis.x, bbox.min.x, bbox.max.x),
      (pos.y, axis.y, bbox.min.y, bbox.max.y),
      (pos.z, axis.z, bbox.min.z, bbox.max.z),
    ]) {
      if (d.abs() < 1e-12) continue;
      final t1 = (lo - o) / d, t2 = (hi - o) / d;
      t = math.min(t, math.max(t1, t2));
    }
    return t.isFinite ? math.max(t, dia) : bbox.diagonal;
  }

  /// Arm of the tilt handle: how far the stub sits above the face.
  double get arm => math.max(3 * dia, 8);

  /// Handle positions (world) for the viewport's hit-testing:
  /// the center crosshair, the tilt stub tip, the diameter rim, and the
  /// bottom cap.
  Vec3 get centerHandle => pos;
  Vec3 get tiltHandle => pos - axis * arm;
  Vec3 get rimHandle => pos + basis.$1 * (dia / 2);
  Vec3 get depthHandle => pos + axis * len;

  /// Ortho basis (u, v) perpendicular to [axis] for the ghost rings.
  (Vec3, Vec3) get basis {
    var u = axis.cross(normal);
    if (u.length < 1e-9) u = axis.cross(axis.z.abs() < 0.9 ? Vec3.unitZ : Vec3.unitX);
    u = u.normalized;
    return (u, axis.cross(u));
  }

  /// Slides [pos] to the face-plane point nearest [w].
  @override
  void moveTo(Vec3 w) => pos = w - normal * (w - pos).dot(normal);

  /// Leans the axis toward [w] (a face-plane point): full-length drags cap
  /// at 80 degrees off the normal.
  void tiltTo(Vec3 w) {
    final off = w - pos;
    final inPlane = off - normal * off.dot(normal);
    final d = inPlane.length;
    if (d < 1e-9) {
      axis = -normal;
      return;
    }
    final t = math.min(d / arm, math.tan(80 * math.pi / 180));
    axis = (-normal + inPlane.normalized * t).normalized;
  }

  /// Sets the bit diameter from a face-plane drag: twice the distance from
  /// the entry point, projected on the handle's in-plane direction.
  void radiusTo(Vec3 w) {
    final u = basis.$1;
    final uf = u - normal * u.dot(normal);
    final denom = uf.length * uf.length;
    if (denom < 1e-9) return;
    dia = math.max(0.5, 2 * (w - pos).dot(uf).abs() / denom);
  }

  /// Sets the depth from a parameter along [axis]; reaching the far side of
  /// [bbox] snaps back to through (depth 0).
  void depthTo(double t) => depth = t >= exitLen * 0.98 ? 0 : math.max(t, 0.5);

  /// Ghost wireframe of the pending hole: the entry ring, the bottom ring,
  /// and four generators — all in world space.
  List<List<Vec3>> ghost() {
    final (u, v) = basis;
    final r = dia / 2;
    final bottom = pos + axis * len;
    List<Vec3> ring(Vec3 c) => [
          for (var i = 0; i <= 16; i++)
            c + u * (r * math.cos(i * math.pi / 8)) + v * (r * math.sin(i * math.pi / 8)),
        ];
    return [
      ring(pos),
      ring(bottom),
      for (var i = 0; i < 4; i++)
        [pos + u * (r * math.cos(i * math.pi / 2)) + v * (r * math.sin(i * math.pi / 2)),
         bottom + u * (r * math.cos(i * math.pi / 2)) + v * (r * math.sin(i * math.pi / 2))],
    ];
  }

  /// `Ø6 ×4 ∠15° M6×1` style summary for the gadget label.
  String get spec {
    final b = StringBuffer('Ø${_fmt(dia)} ${depth > 0 ? '×${_fmt(depth)}' : 'through'}');
    if (tilt > 1e-3) b.write(' ∠${radToDeg(tilt).toStringAsFixed(1)}°');
    if (thread != null) b.write(' M${_fmt(thread!.$1)}×${_fmt(thread!.$2)}');
    return b.toString();
  }

  static String _fmt(double v) => v.toStringAsFixed(4).replaceFirst(RegExp(r'\.?0+$'), '');
}

/// The mitre-saw tool: a vertical blade through a point on the face plane,
/// at [angle] to the picked edge's in-plane direction (the 0° datum). The
/// kept side is the one facing [centroid], or the opposite when flipped.
class MitreTool extends FaceTool {
  MitreTool(
      {required this.pos,
      required Vec3 normal,
      required Vec3 edge,
      required this.bbox,
      required this.centroid,
      this.solid,
      this.face,
      this.angle = math.pi / 4})
      : normal = normal.normalized,
        edge = edge.normalized;

  /// Blade pivot, constrained to the face plane.
  @override
  Vec3 pos;

  /// The picked face's outward normal — the blade always contains it.
  @override
  final Vec3 normal;

  /// The picked edge's direction in the face plane — the angle datum.
  final Vec3 edge;

  /// Blade angle from [edge], CCW around [normal].
  double angle;

  /// Whether to keep the side away from [centroid] instead.
  bool flipSide = false;

  /// Solid bbox at pick time — sizes the cut-footprint preview.
  final BBox3 bbox;

  /// Solid centroid at pick time — decides the default kept side.
  final Vec3 centroid;

  @override
  final Handle? solid;
  @override
  final int? face;

  /// The blade plane's normal: edge rotated by [angle] toward
  /// `normal × edge`, then crossed with the face normal to stand vertical.
  Vec3 get blade {
    final d = edge * math.cos(angle) + normal.cross(edge) * math.sin(angle);
    return d.cross(normal).normalized;
  }

  /// The blade's trace direction on the face plane (the cut line).
  Vec3 get trace => edge * math.cos(angle) + normal.cross(edge).normalized * math.sin(angle);

  /// Handle positions (world): the pivot and the trace tip to swing the
  /// blade with.
  Vec3 get centerHandle => pos;
  Vec3 get angleHandle => pos + trace * arm;
  double get arm => math.max(bbox.diagonal * 0.3, 10);

  /// ±1: which side of the blade the solid centroid sits on.
  int get centroidSide => (centroid - pos).dot(blade) >= 0 ? 1 : -1;

  /// The kept-side sign after [flipSide]: slice keeps `blade * side`.
  int get side => flipSide ? -centroidSide : centroidSide;

  /// Slides [pos] to the face-plane point nearest [w].
  @override
  void moveTo(Vec3 w) => pos = w - normal * (w - pos).dot(normal);

  /// Swings the blade so its trace points toward [w] (a face-plane point).
  void angleTo(Vec3 w) {
    final off = w - pos;
    final ip = off - normal * off.dot(normal);
    if (ip.length < 1e-9) return;
    final d = ip.normalized;
    angle = math.atan2(normal.dot(edge.cross(d)), edge.dot(d));
  }

  /// The blade plane ∩ solid bounding box: the polygon that will actually
  /// be cut. Empty when the blade misses the solid.
  List<Vec3> section() => planeBoxSection(pos, blade, bbox);
}

/// The router tool: a flat-bottom channel swept along a straight path on
/// the face plane — endpoints [a] and [b], bit diameter [dia], and cut
/// [depth] into the material.
class RouterTool extends FaceTool {
  RouterTool(
      {required this.a,
      required this.b,
      required Vec3 normal,
      required this.bbox,
      this.solid,
      this.face,
      this.dia = 6,
      this.depth = 3})
      : normal = normal.normalized;

  /// Channel endpoints, constrained to the face plane.
  Vec3 a, b;

  /// The picked face's outward normal — the channel plane and cut direction.
  @override
  final Vec3 normal;

  /// Bit diameter (channel width) in mm.
  double dia;

  /// Cut depth in mm.
  double depth;

  /// The solid's bounding box at pick time.
  final BBox3 bbox;

  @override
  final Handle? solid;
  @override
  final int? face;

  /// The tool's anchor is the channel start: setting it translates the
  /// whole channel.
  @override
  Vec3 get pos => a;
  @override
  set pos(Vec3 v) {
    b = b + (v - a);
    a = v;
  }

  /// Translates the channel so [a] lands on the face-plane point nearest [w].
  @override
  void moveTo(Vec3 w) => pos = w - normal * (w - a).dot(normal);

  /// Channel direction and length.
  Vec3 get u {
    final d = b - a;
    final len = d.length;
    if (len < 1e-9) return Vec3.zero;
    return d / len;
  }

  double get len => (b - a).length;

  /// Sideways unit direction of the slot on the face plane.
  Vec3 get vDir => normal.cross(u).normalized;

  /// Handle positions (world): the two endpoints, the bit rim at the start,
  /// and the depth cap at the bottom of the start wall.
  Vec3 get startHandle => a;
  Vec3 get endHandle => b;
  Vec3 get rimHandle => a + vDir * (dia / 2);
  Vec3 get depthHandle => a - normal * depth;

  Vec3 _onPlane(Vec3 w) => w - normal * (w - a).dot(normal);

  void startTo(Vec3 w) => a = _onPlane(w);
  void endTo(Vec3 w) => b = _onPlane(w);

  /// Sets the bit diameter from a face-plane drag off the start point.
  void radiusTo(Vec3 w) {
    final uf = vDir - normal * vDir.dot(normal);
    final denom = uf.length * uf.length;
    if (denom < 1e-9) return;
    dia = math.max(0.5, 2 * (w - a).dot(uf).abs() / denom);
  }

  void depthTo(double t) => depth = math.max(t, 0.1);

  /// Ghost wireframe of the pending slot: top and bottom rectangles, four
  /// corner walls, and the centerline.
  List<List<Vec3>> ghost() {
    final r = dia / 2;
    List<Vec3> rect(Vec3 off) => [
          a + vDir * r + off,
          b + vDir * r + off,
          b - vDir * r + off,
          a - vDir * r + off,
          a + vDir * r + off,
        ];
    final down = -normal * depth;
    return [
      rect(Vec3.zero),
      rect(down),
      for (final s in [
        a + vDir * r, b + vDir * r, b - vDir * r, a - vDir * r,
      ])
        [s, s + down],
      [a, b],
    ];
  }

  /// `Ø6 ×3 L40` style summary for the gadget label.
  String get spec => 'Ø${DrillTool._fmt(dia)} ×${DrillTool._fmt(depth)} L${DrillTool._fmt(len)}';
}

/// A free cutting plane for SLICE: a point it passes through plus a
/// mutable normal. Clicking a face in the viewport adopts both; the tilt
/// stub leans the normal, the shaft slides the plane along it, and [Flip]
/// swaps the kept side.
class PlaneTool extends FaceTool {
  PlaneTool(
      {required this.pos,
      required Vec3 normal,
      required this.bbox,
      required this.centroid,
      this.solid,
      this.face,
      this.sectionMode = false})
      : normal = normal.normalized;

  /// A point on the plane — also the gadget's pivot.
  @override
  Vec3 pos;

  /// The plane's normal (mutable: tilt drags and face clicks change it).
  @override
  Vec3 normal;

  /// Whether to keep the side away from [centroid] instead.
  bool flipSide = false;

  /// Keep both halves (two parts) instead of dropping one side.
  bool both = false;

  /// Section-plane mode: the clip keeps the +normal side unless flipped —
  /// no centroid-based default.
  final bool sectionMode;

  /// Fired by the gizmo after every mutation so commands can live-sync a
  /// preview entity (the section plane's indicator/clip).
  void Function()? onChanged;

  /// Union box of the solids being cut — sizes the footprint preview.
  final BBox3 bbox;

  /// Union-box center — decides the default kept side.
  final Vec3 centroid;

  /// Face-anchoring is advisory for a free plane — viewport clicks adopt
  /// any face's position and orientation rather than repositioning.
  @override
  final Handle? solid;
  @override
  final int? face;

  /// Stub arm for the tilt handle.
  double get arm => math.max(bbox.diagonal * 0.3, 10);

  Vec3 get centerHandle => pos;
  Vec3 get tiltHandle => pos + normal * arm;

  /// ±1: which side the union center sits on.
  int get centroidSide => (centroid - pos).dot(normal) >= 0 ? 1 : -1;

  /// The kept-side sign after [flipSide].
  int get side =>
      sectionMode ? (flipSide ? -1 : 1) : (flipSide ? -centroidSide : centroidSide);

  /// Ortho basis (u, v) in the plane for the footprint quad.
  (Vec3, Vec3) get basis2 {
    var u = normal.cross(normal.z.abs() < 0.9 ? Vec3.unitZ : Vec3.unitX);
    u = u.normalized;
    return (u, normal.cross(u));
  }

  /// Slides [pos] within the current plane toward [w].
  @override
  void moveTo(Vec3 w) => pos = w - normal * (w - pos).dot(normal);

  /// Leans [normal] off [base] toward the (base-plane) point [w],
  /// capped at 80°.
  void tiltToward(Vec3 w, Vec3 base) {
    final off = w - pos;
    final ip = off - base * off.dot(base);
    final d = ip.length;
    if (d < 1e-9) {
      normal = base;
      return;
    }
    final t = math.min(d / arm, math.tan(80 * math.pi / 180));
    normal = (base + ip.normalized * t).normalized;
  }

  /// Slides the plane along its normal by [t].
  void slideBy(double t) => pos = pos + normal * t;

  /// Adopts a picked face's position and orientation.
  void adoptFace(Vec3 point, Vec3 faceNormal) {
    pos = point;
    normal = faceNormal.normalized;
    flipSide = false;
  }

  /// The plane ∩ union box: the polygon that will actually cut.
  List<Vec3> section() => planeBoxSection(pos, normal, bbox);
}
