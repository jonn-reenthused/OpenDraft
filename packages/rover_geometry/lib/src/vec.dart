import 'dart:math' as math;

import 'tolerance.dart';

/// Immutable 2D vector / point.
class Vec2 {
  final double x;
  final double y;
  const Vec2(this.x, this.y);

  static const zero = Vec2(0, 0);
  static const unitX = Vec2(1, 0);
  static const unitY = Vec2(0, 1);

  factory Vec2.polar(double length, double angle) =>
      Vec2(length * math.cos(angle), length * math.sin(angle));

  Vec2 operator +(Vec2 o) => Vec2(x + o.x, y + o.y);
  Vec2 operator -(Vec2 o) => Vec2(x - o.x, y - o.y);
  Vec2 operator *(double s) => Vec2(x * s, y * s);
  Vec2 operator /(double s) => Vec2(x / s, y / s);
  Vec2 operator -() => Vec2(-x, -y);

  double dot(Vec2 o) => x * o.x + y * o.y;
  double cross(Vec2 o) => x * o.y - y * o.x;
  double get length => math.sqrt(x * x + y * y);
  double get lengthSquared => x * x + y * y;
  double get angle => math.atan2(y, x);
  double distanceTo(Vec2 o) => (this - o).length;
  double distanceSquaredTo(Vec2 o) => (this - o).lengthSquared;
  double angleTo(Vec2 o) => (o - this).angle;

  Vec2 get normalized {
    final l = length;
    return l == 0 ? Vec2.zero : Vec2(x / l, y / l);
  }

  /// Rotated 90° counter-clockwise.
  Vec2 get perp => Vec2(-y, x);

  Vec2 rotate(double angle, [Vec2 about = Vec2.zero]) {
    final c = math.cos(angle), s = math.sin(angle);
    final dx = x - about.x, dy = y - about.y;
    return Vec2(about.x + dx * c - dy * s, about.y + dx * s + dy * c);
  }

  Vec2 lerp(Vec2 o, double t) => Vec2(x + (o.x - x) * t, y + (o.y - y) * t);
  Vec2 midpoint(Vec2 o) => lerp(o, 0.5);

  bool equals(Vec2 o, [double tol = kEpsilon]) =>
      nearlyEqual(x, o.x, tol) && nearlyEqual(y, o.y, tol);

  Vec3 toVec3([double z = 0]) => Vec3(x, y, z);

  @override
  bool operator ==(Object other) => other is Vec2 && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => 'Vec2($x, $y)';
}

/// Immutable 3D vector / point.
class Vec3 {
  final double x;
  final double y;
  final double z;
  const Vec3(this.x, this.y, this.z);

  static const zero = Vec3(0, 0, 0);
  static const unitX = Vec3(1, 0, 0);
  static const unitY = Vec3(0, 1, 0);
  static const unitZ = Vec3(0, 0, 1);

  double distanceTo(Vec3 o) => (this - o).length;
  Vec3 midpoint(Vec3 o) => Vec3((x + o.x) / 2, (y + o.y) / 2, (z + o.z) / 2);
  Vec3 lerp(Vec3 o, double t) => this + (o - this) * t;

  Vec3 operator +(Vec3 o) => Vec3(x + o.x, y + o.y, z + o.z);
  Vec3 operator -(Vec3 o) => Vec3(x - o.x, y - o.y, z - o.z);
  Vec3 operator *(double s) => Vec3(x * s, y * s, z * s);
  Vec3 operator /(double s) => Vec3(x / s, y / s, z / s);
  Vec3 operator -() => Vec3(-x, -y, -z);

  double dot(Vec3 o) => x * o.x + y * o.y + z * o.z;
  Vec3 cross(Vec3 o) =>
      Vec3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x);
  double get length => math.sqrt(x * x + y * y + z * z);
  double get lengthSquared => x * x + y * y + z * z;
  Vec3 get normalized {
    final l = length;
    return l == 0 ? Vec3.zero : this / l;
  }

  Vec2 get xy => Vec2(x, y);

  bool equals(Vec3 o, [double tol = kEpsilon]) =>
      nearlyEqual(x, o.x, tol) && nearlyEqual(y, o.y, tol) && nearlyEqual(z, o.z, tol);

  @override
  bool operator ==(Object other) =>
      other is Vec3 && other.x == x && other.y == y && other.z == z;

  @override
  int get hashCode => Object.hash(x, y, z);

  @override
  String toString() => 'Vec3($x, $y, $z)';
}
