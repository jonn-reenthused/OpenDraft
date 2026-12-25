import 'dart:math' as math;

import 'vec.dart';

/// 2D affine transform stored as a 3x3 matrix:
/// ```
/// | a c e |
/// | b d f |
/// | 0 0 1 |
/// ```
class Matrix3 {
  final double a, b, c, d, e, f;
  const Matrix3(this.a, this.b, this.c, this.d, this.e, this.f);

  static const identity = Matrix3(1, 0, 0, 1, 0, 0);

  factory Matrix3.translation(Vec2 t) => Matrix3(1, 0, 0, 1, t.x, t.y);
  factory Matrix3.scaling(double sx, [double? sy]) => Matrix3(sx, 0, 0, sy ?? sx, 0, 0);
  factory Matrix3.rotation(double angle) {
    final cs = math.cos(angle), sn = math.sin(angle);
    return Matrix3(cs, sn, -sn, cs, 0, 0);
  }

  /// Rotation about [center].
  factory Matrix3.rotationAbout(Vec2 center, double angle) =>
      Matrix3.translation(center) * Matrix3.rotation(angle) * Matrix3.translation(-center);

  /// Uniform scale about [center].
  factory Matrix3.scalingAbout(Vec2 center, double s) =>
      Matrix3.translation(center) * Matrix3.scaling(s) * Matrix3.translation(-center);

  /// Reflection across the line through [p1] and [p2].
  factory Matrix3.mirror(Vec2 p1, Vec2 p2) {
    final dir = (p2 - p1).normalized;
    final ang = 2 * dir.angle;
    final cs = math.cos(ang), sn = math.sin(ang);
    final reflect = Matrix3(cs, sn, sn, -cs, 0, 0);
    return Matrix3.translation(p1) * reflect * Matrix3.translation(-p1);
  }

  Matrix3 operator *(Matrix3 o) => Matrix3(
        a * o.a + c * o.b,
        b * o.a + d * o.b,
        a * o.c + c * o.d,
        b * o.c + d * o.d,
        a * o.e + c * o.f + e,
        b * o.e + d * o.f + f,
      );

  Vec2 transform(Vec2 p) => Vec2(a * p.x + c * p.y + e, b * p.x + d * p.y + f);
  Vec2 transformVector(Vec2 v) => Vec2(a * v.x + c * v.y, b * v.x + d * v.y);

  double get determinant => a * d - b * c;

  /// Whether this transform flips orientation (e.g. a mirror).
  bool get isReflection => determinant < 0;

  /// Average linear scale factor (exact for similarity transforms).
  double get uniformScale => math.sqrt(determinant.abs());

  /// Rotation angle of the X axis.
  double get rotation => math.atan2(b, a);

  Matrix3 inverted() {
    final det = determinant;
    if (det == 0) throw StateError('Matrix is not invertible');
    final ia = d / det, ib = -b / det, ic = -c / det, id = a / det;
    return Matrix3(ia, ib, ic, id, -(ia * e + ic * f), -(ib * e + id * f));
  }

  @override
  String toString() => 'Matrix3($a, $b, $c, $d, $e, $f)';
}

/// Column-major 4x4 matrix for 3D transforms.
class Matrix4 {
  final List<double> m;
  Matrix4(List<double> values) : m = List.unmodifiable(values) {
    if (values.length != 16) throw ArgumentError('Matrix4 needs 16 values');
  }

  factory Matrix4.identity() =>
      Matrix4(const [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);

  factory Matrix4.translation(Vec3 t) =>
      Matrix4([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, t.x, t.y, t.z, 1]);

  factory Matrix4.fromMatrix3(Matrix3 t) =>
      Matrix4([t.a, t.b, 0, 0, t.c, t.d, 0, 0, 0, 0, 1, 0, t.e, t.f, 0, 1]);

  double at(int row, int col) => m[col * 4 + row];

  Matrix4 operator *(Matrix4 o) {
    final r = List<double>.filled(16, 0);
    for (var col = 0; col < 4; col++) {
      for (var row = 0; row < 4; row++) {
        var s = 0.0;
        for (var k = 0; k < 4; k++) {
          s += at(row, k) * o.at(k, col);
        }
        r[col * 4 + row] = s;
      }
    }
    return Matrix4(r);
  }

  factory Matrix4.scaling(double sx, [double? sy, double? sz]) =>
      Matrix4([sx, 0, 0, 0, 0, sy ?? sx, 0, 0, 0, 0, sz ?? sx, 0, 0, 0, 0, 1]);

  /// Rotation by [angle] radians about [axis] through the origin.
  factory Matrix4.rotation(Vec3 axis, double angle) {
    final a = axis.normalized;
    final c = math.cos(angle), s = math.sin(angle), t = 1 - c;
    return Matrix4([
      t * a.x * a.x + c, t * a.x * a.y + s * a.z, t * a.x * a.z - s * a.y, 0,
      t * a.x * a.y - s * a.z, t * a.y * a.y + c, t * a.y * a.z + s * a.x, 0,
      t * a.x * a.z + s * a.y, t * a.y * a.z - s * a.x, t * a.z * a.z + c, 0,
      0, 0, 0, 1,
    ]);
  }

  /// Rotation about an axis through [center].
  factory Matrix4.rotationAbout(Vec3 center, Vec3 axis, double angle) =>
      Matrix4.translation(center) * Matrix4.rotation(axis, angle) * Matrix4.translation(-center);

  /// Reflection across the plane through [point] with unit-ish [normal].
  factory Matrix4.reflection(Vec3 point, Vec3 normal) {
    final n = normal.normalized;
    final l = <double>[
      1 - 2 * n.x * n.x, -2 * n.x * n.y, -2 * n.x * n.z, 0,
      -2 * n.x * n.y, 1 - 2 * n.y * n.y, -2 * n.y * n.z, 0,
      -2 * n.x * n.z, -2 * n.y * n.z, 1 - 2 * n.z * n.z, 0,
      0, 0, 0, 1,
    ];
    return Matrix4.translation(point) * Matrix4(l) * Matrix4.translation(-point);
  }

  /// Maps the local frame (origin, x, y, z axes) to world.
  factory Matrix4.frame(Vec3 origin, Vec3 x, Vec3 y, Vec3 z) =>
      Matrix4([x.x, x.y, x.z, 0, y.x, y.y, y.z, 0, z.x, z.y, z.z, 0, origin.x, origin.y, origin.z, 1]);

  /// Right-handed view matrix looking from [eye] at [target].
  factory Matrix4.lookAt(Vec3 eye, Vec3 target, Vec3 up) {
    final f = (target - eye).normalized;
    var s = f.cross(up);
    if (s.length < 1e-12) s = f.cross(f.z.abs() < 0.9 ? Vec3.unitZ : const Vec3(0, 1, 0));
    s = s.normalized;
    final u = s.cross(f);
    return Matrix4([
      s.x, u.x, -f.x, 0,
      s.y, u.y, -f.y, 0,
      s.z, u.z, -f.z, 0,
      -s.dot(eye), -u.dot(eye), f.dot(eye), 1,
    ]);
  }

  /// OpenGL-style orthographic projection to clip space.
  factory Matrix4.orthographic(double left, double right, double bottom, double top, double near, double far) => Matrix4([
        2 / (right - left), 0, 0, 0,
        0, 2 / (top - bottom), 0, 0,
        0, 0, -2 / (far - near), 0,
        -(right + left) / (right - left), -(top + bottom) / (top - bottom), -(far + near) / (far - near), 1,
      ]);

  /// OpenGL-style perspective projection ([fovY] in radians).
  factory Matrix4.perspective(double fovY, double aspect, double near, double far) {
    final f = 1 / math.tan(fovY / 2);
    return Matrix4([
      f / aspect, 0, 0, 0,
      0, f, 0, 0,
      0, 0, (far + near) / (near - far), -1,
      0, 0, 2 * far * near / (near - far), 0,
    ]);
  }

  /// Applies the linear part only (no translation).
  Vec3 transformVector(Vec3 v) => Vec3(
        at(0, 0) * v.x + at(0, 1) * v.y + at(0, 2) * v.z,
        at(1, 0) * v.x + at(1, 1) * v.y + at(1, 2) * v.z,
        at(2, 0) * v.x + at(2, 1) * v.y + at(2, 2) * v.z,
      );

  /// Uniform scale factor of the linear part (cube root of |det|).
  double get uniformScale {
    final d = at(0, 0) * (at(1, 1) * at(2, 2) - at(1, 2) * at(2, 1)) -
        at(0, 1) * (at(1, 0) * at(2, 2) - at(1, 2) * at(2, 0)) +
        at(0, 2) * (at(1, 0) * at(2, 1) - at(1, 1) * at(2, 0));
    return math.pow(d.abs(), 1 / 3).toDouble();
  }

  /// General inverse (throws if singular).
  Matrix4 inverted() {
    final a = m;
    final inv = List<double>.filled(16, 0);
    inv[0] = a[5] * a[10] * a[15] - a[5] * a[11] * a[14] - a[9] * a[6] * a[15] + a[9] * a[7] * a[14] + a[13] * a[6] * a[11] - a[13] * a[7] * a[10];
    inv[4] = -a[4] * a[10] * a[15] + a[4] * a[11] * a[14] + a[8] * a[6] * a[15] - a[8] * a[7] * a[14] - a[12] * a[6] * a[11] + a[12] * a[7] * a[10];
    inv[8] = a[4] * a[9] * a[15] - a[4] * a[11] * a[13] - a[8] * a[5] * a[15] + a[8] * a[7] * a[13] + a[12] * a[5] * a[11] - a[12] * a[7] * a[9];
    inv[12] = -a[4] * a[9] * a[14] + a[4] * a[10] * a[13] + a[8] * a[5] * a[14] - a[8] * a[6] * a[13] - a[12] * a[5] * a[10] + a[12] * a[6] * a[9];
    inv[1] = -a[1] * a[10] * a[15] + a[1] * a[11] * a[14] + a[9] * a[2] * a[15] - a[9] * a[3] * a[14] - a[13] * a[2] * a[11] + a[13] * a[3] * a[10];
    inv[5] = a[0] * a[10] * a[15] - a[0] * a[11] * a[14] - a[8] * a[2] * a[15] + a[8] * a[3] * a[14] + a[12] * a[2] * a[11] - a[12] * a[3] * a[10];
    inv[9] = -a[0] * a[9] * a[15] + a[0] * a[11] * a[13] + a[8] * a[1] * a[15] - a[8] * a[3] * a[13] - a[12] * a[1] * a[11] + a[12] * a[3] * a[9];
    inv[13] = a[0] * a[9] * a[14] - a[0] * a[10] * a[13] - a[8] * a[1] * a[14] + a[8] * a[2] * a[13] + a[12] * a[1] * a[10] - a[12] * a[2] * a[9];
    inv[2] = a[1] * a[6] * a[15] - a[1] * a[7] * a[14] - a[5] * a[2] * a[15] + a[5] * a[3] * a[14] + a[13] * a[2] * a[7] - a[13] * a[3] * a[6];
    inv[6] = -a[0] * a[6] * a[15] + a[0] * a[7] * a[14] + a[4] * a[2] * a[15] - a[4] * a[3] * a[14] - a[12] * a[2] * a[7] + a[12] * a[3] * a[6];
    inv[10] = a[0] * a[5] * a[15] - a[0] * a[7] * a[13] - a[4] * a[1] * a[15] + a[4] * a[3] * a[13] + a[12] * a[1] * a[7] - a[12] * a[3] * a[5];
    inv[14] = -a[0] * a[5] * a[14] + a[0] * a[6] * a[13] + a[4] * a[1] * a[14] - a[4] * a[2] * a[13] - a[12] * a[1] * a[6] + a[12] * a[2] * a[5];
    inv[3] = -a[1] * a[6] * a[11] + a[1] * a[7] * a[10] + a[5] * a[2] * a[11] - a[5] * a[3] * a[10] - a[9] * a[2] * a[7] + a[9] * a[3] * a[6];
    inv[7] = a[0] * a[6] * a[11] - a[0] * a[7] * a[10] - a[4] * a[2] * a[11] + a[4] * a[3] * a[10] + a[8] * a[2] * a[7] - a[8] * a[3] * a[6];
    inv[11] = -a[0] * a[5] * a[11] + a[0] * a[7] * a[9] + a[4] * a[1] * a[11] - a[4] * a[3] * a[9] - a[8] * a[1] * a[7] + a[8] * a[3] * a[5];
    inv[15] = a[0] * a[5] * a[10] - a[0] * a[6] * a[9] - a[4] * a[1] * a[10] + a[4] * a[2] * a[9] + a[8] * a[1] * a[6] - a[8] * a[2] * a[5];
    final det = a[0] * inv[0] + a[1] * inv[4] + a[2] * inv[8] + a[3] * inv[12];
    if (det.abs() < 1e-300) throw StateError('Matrix4 is singular');
    return Matrix4([for (final v in inv) v / det]);
  }

  @override
  bool operator ==(Object other) {
    if (other is! Matrix4) return false;
    for (var i = 0; i < 16; i++) {
      if (other.m[i] != m[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(m);

  Vec3 transform(Vec3 p) {
    final w = at(3, 0) * p.x + at(3, 1) * p.y + at(3, 2) * p.z + at(3, 3);
    return Vec3(
          at(0, 0) * p.x + at(0, 1) * p.y + at(0, 2) * p.z + at(0, 3),
          at(1, 0) * p.x + at(1, 1) * p.y + at(1, 2) * p.z + at(1, 3),
          at(2, 0) * p.x + at(2, 1) * p.y + at(2, 2) * p.z + at(2, 3),
        ) /
        w;
  }
}
