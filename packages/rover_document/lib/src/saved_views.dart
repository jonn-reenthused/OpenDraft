// Saved 3D views: the *Active VPORT record and VIEW table records.
import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

import 'tables.dart';
import 'tags.dart';

/// Camera parameters stored in a VPORT or VIEW table record.
final class SavedView {
  /// Unit vector from the view target toward the eye.
  final Vec3 direction;
  final Vec3 target;

  /// World units shown vertically (orthographic) or the eye-distance
  /// factor for perspective.
  final double height;

  /// Viewport width / height.
  final double aspect;

  /// Focal length in mm (perspective).
  final double lens;

  /// Roll about the view direction, radians.
  final double twist;

  /// View-mode bit 0: perspective projection.
  final bool perspective;

  /// DCS view center (VPORT 12/22): the point at screen center. For
  /// plan-like views it is the pan position and wins over [target].
  final Vec2? center;

  const SavedView({
    this.direction = Vec3.unitZ,
    this.target = Vec3.zero,
    this.height = 100,
    this.aspect = 1,
    this.lens = 50,
    this.twist = 0,
    this.perspective = false,
    this.center,
  });

  /// The up vector a twist-free view of [dir] implies.
  static Vec3 naturalUp(Vec3 dir) => dir.z.abs() > 0.999 ? Vec3(0, dir.z.sign, 0) : Vec3.unitZ;

  /// The up vector of a view twisted by [twist] radians about [dir].
  static Vec3 upOf(Vec3 dir, double twist) =>
      twist == 0 ? naturalUp(dir) : Matrix4.rotation(dir, twist).transformVector(naturalUp(dir));

  /// Signed angle from [dir]'s natural up to [up], measured about [dir].
  /// Both vectors are projected onto the plane perpendicular to [dir]
  /// first, so the result is the true roll even when the natural up is
  /// not perpendicular to the view direction.
  static double twistOf(Vec3 dir, Vec3 up) {
    final d = dir.normalized;
    Vec3 perp(Vec3 v) => v - d * v.dot(d);
    final n = perp(naturalUp(d)), u = perp(up);
    if (n.lengthSquared < 1e-24 || u.lengthSquared < 1e-24) return 0;
    return math.atan2(n.cross(u).dot(d), n.dot(u));
  }

  /// The equivalent interactive camera (plan view when [direction] is +Z
  /// with no twist).
  Camera3 toCamera() => Camera3(
      target: center != null && direction.z.abs() > 0.999
          ? Vec3(center!.x, center!.y, target.z)
          : target,
      direction: direction,
      up: upOf(direction, twist),
      height: height,
      perspective: perspective,
      lens: lens);

  /// Captures [c]'s parameters; [c.up] folds into [twist].
  static SavedView fromCamera(Camera3 c) => SavedView(
      direction: c.direction,
      target: c.target,
      height: c.height,
      lens: c.lens,
      twist: twistOf(c.direction, c.up),
      perspective: c.perspective);

  static double _f(Map<int, String> v, int c, double d) => double.tryParse(v[c] ?? '') ?? d;
  static Vec3 _p3(Map<int, String> v, int x, Vec3 d) =>
      Vec3(_f(v, x, d.x), _f(v, x + 10, d.y), _f(v, x + 20, d.z));

  SavedView _from(Map<int, String> v, {required int dirX, required int targetX, required int twistCode, int? centerX}) {
    final h = _f(v, 40, 1), w = _f(v, 41, h);
    return SavedView(
      direction: _p3(v, dirX, Vec3.unitZ),
      target: _p3(v, targetX, Vec3.zero),
      height: h <= 0 ? 1 : h,
      aspect: w <= 0 || h <= 0 ? 1 : w / h,
      lens: _f(v, 42, 50),
      twist: _f(v, twistCode, 0) * math.pi / 180,
      perspective: (_f(v, 71, 0).toInt() & 1) != 0,
      center: centerX != null && v.containsKey(centerX) ? Vec2(_f(v, centerX, 0), _f(v, centerX + 10, 0)) : null,
    );
  }

  /// VPORT record: 16/26/36 direction, 17/27/37 target, 12/22 DCS center,
  /// 40 height, 41 aspect, 42 lens, 51 twist (deg), 71 view-mode. `null`
  /// when the record carries no view data.
  static SavedView? fromVport(TableRecord r) {
    final v = {for (final t in r.extra) t.code: t.value};
    if (!v.containsKey(16)) return null;
    return const SavedView()._from(v, dirX: 16, targetX: 17, twistCode: 51, centerX: 12);
  }

  /// VIEW record: 11/21/31 direction, 12/22/32 target, 10/20 center,
  /// 40 height, 41 width, 42 lens, 50 twist (deg), 71 view-mode.
  static SavedView? fromView(TableRecord r) {
    final v = {for (final t in r.extra) t.code: t.value};
    if (!v.containsKey(11)) return null;
    return const SavedView()._from(v, dirX: 11, targetX: 12, twistCode: 50, centerX: 10);
  }

  static String _n(double v) => v == v.roundToDouble() && v.abs() < 1e15 ? v.toStringAsFixed(1) : '$v';

  /// The tags carrying this view inside a VPORT ([vport]) or VIEW record.
  List<RawTag> tags({required bool vport}) => [
        // View center (DCS): keep the target's XY so the view stays centered.
        RawTag(vport ? 12 : 10, _n(center?.x ?? target.x)),
        RawTag(vport ? 22 : 20, _n(center?.y ?? target.y)),
        for (final (x, p) in [(vport ? 16 : 11, direction), (vport ? 17 : 12, target)]) ...[
          RawTag(x, _n(p.x)), RawTag(x + 10, _n(p.y)), RawTag(x + 20, _n(p.z)),
        ],
        RawTag(40, _n(height)),
        RawTag(41, _n(vport ? aspect : height * aspect)),
        RawTag(42, _n(lens)),
        RawTag(vport ? 51 : 50, _n(twist * 180 / math.pi)),
        RawTag(71, perspective ? '1' : '0'),
      ];

  /// Replaces the camera fields inside [extra], keeping unrelated tags in
  /// place and appending whatever was missing.
  List<RawTag> mergeInto(List<RawTag> extra, {required bool vport}) {
    final mine = {for (final t in tags(vport: vport)) t.code};
    final out = <RawTag>[];
    var merged = false;
    for (final t in extra) {
      if (!mine.contains(t.code)) {
        out.add(t);
      } else if (!merged) {
        out.addAll(tags(vport: vport));
        merged = true;
      }
    }
    if (!merged) out.addAll(tags(vport: vport));
    return out;
  }
}
