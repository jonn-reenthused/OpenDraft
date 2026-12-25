import 'dart:math' as math;

import 'vec.dart';

/// Axis-aligned 2D bounding box.
class BBox2 {
  final double minX, minY, maxX, maxY;
  const BBox2(this.minX, this.minY, this.maxX, this.maxY);

  static const empty = BBox2(double.infinity, double.infinity,
      double.negativeInfinity, double.negativeInfinity);

  factory BBox2.fromPoints(Iterable<Vec2> pts) {
    var minX = double.infinity, minY = double.infinity;
    var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    for (final p in pts) {
      minX = math.min(minX, p.x);
      minY = math.min(minY, p.y);
      maxX = math.max(maxX, p.x);
      maxY = math.max(maxY, p.y);
    }
    return BBox2(minX, minY, maxX, maxY);
  }

  factory BBox2.fromCorners(Vec2 a, Vec2 b) => BBox2.fromPoints([a, b]);

  factory BBox2.around(Vec2 c, double r) => BBox2(c.x - r, c.y - r, c.x + r, c.y + r);

  bool get isEmpty => minX > maxX || minY > maxY;
  double get width => isEmpty ? 0 : maxX - minX;
  double get height => isEmpty ? 0 : maxY - minY;
  double get area => width * height;
  Vec2 get center => Vec2((minX + maxX) / 2, (minY + maxY) / 2);
  Vec2 get min => Vec2(minX, minY);
  Vec2 get max => Vec2(maxX, maxY);

  BBox2 union(BBox2 o) {
    if (isEmpty) return o;
    if (o.isEmpty) return this;
    return BBox2(math.min(minX, o.minX), math.min(minY, o.minY),
        math.max(maxX, o.maxX), math.max(maxY, o.maxY));
  }

  BBox2 include(Vec2 p) => union(BBox2(p.x, p.y, p.x, p.y));

  BBox2 inflate(double d) => isEmpty ? this : BBox2(minX - d, minY - d, maxX + d, maxY + d);

  bool intersects(BBox2 o) =>
      !isEmpty && !o.isEmpty && minX <= o.maxX && maxX >= o.minX && minY <= o.maxY && maxY >= o.minY;

  bool containsPoint(Vec2 p) => p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY;

  bool containsBox(BBox2 o) =>
      !o.isEmpty && o.minX >= minX && o.maxX <= maxX && o.minY >= minY && o.maxY <= maxY;

  /// Area increase required to include [o].
  double enlargement(BBox2 o) => union(o).area - area;

  @override
  bool operator ==(Object other) =>
      other is BBox2 && other.minX == minX && other.minY == minY && other.maxX == maxX && other.maxY == maxY;

  @override
  int get hashCode => Object.hash(minX, minY, maxX, maxY);

  @override
  String toString() => 'BBox2($minX, $minY, $maxX, $maxY)';
}
