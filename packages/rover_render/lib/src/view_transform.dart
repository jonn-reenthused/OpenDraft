import 'dart:math' as math;
import 'dart:ui';

import 'package:rover_geometry/rover_geometry.dart';

/// Maps world coordinates (Y up) to screen pixels (Y down).
class ViewTransform {
  /// World point shown at the center of the viewport.
  final Vec2 center;

  /// Pixels per world unit.
  final double scale;
  final Size size;

  const ViewTransform({this.center = Vec2.zero, this.scale = 1, this.size = const Size(800, 600)});

  double get pixelSize => 1 / scale;

  Offset worldToScreen(Vec2 p) =>
      Offset(size.width / 2 + (p.x - center.x) * scale, size.height / 2 - (p.y - center.y) * scale);

  /// Projects a world-space 3D point; the 2D view drops the Z component.
  Offset worldToScreen3(Vec3 p) => worldToScreen(p.xy);

  /// The world point under [o] lying on the plane Z = 0.
  Vec3 screenToGround(Offset o) => screenToWorld(o).toVec3();

  Vec2 screenToWorld(Offset o) =>
      Vec2(center.x + (o.dx - size.width / 2) / scale, center.y - (o.dy - size.height / 2) / scale);

  BBox2 get visibleWorld => BBox2.fromCorners(screenToWorld(Offset.zero), screenToWorld(Offset(size.width, size.height)));

  ViewTransform copyWith({Vec2? center, double? scale, Size? size}) =>
      ViewTransform(center: center ?? this.center, scale: scale ?? this.scale, size: size ?? this.size);

  /// Zooms by [factor] keeping the world point under [screen] fixed.
  ViewTransform zoomAt(Offset screen, double factor) {
    final s = (scale * factor).clamp(1e-9, 1e9);
    final anchor = screenToWorld(screen);
    final f = scale / s;
    return copyWith(scale: s, center: anchor + (center - anchor) * f);
  }

  ViewTransform pan(Offset delta) => copyWith(center: center - Vec2(delta.dx / scale, -delta.dy / scale));

  /// Fits [box] into the viewport with a pixel [margin].
  ViewTransform fit(BBox2 box, {double margin = 24}) {
    if (box.isEmpty) return copyWith(center: Vec2.zero, scale: 1);
    final w = math.max(box.width, 1e-9), h = math.max(box.height, 1e-9);
    final sx = (size.width - 2 * margin) / w, sy = (size.height - 2 * margin) / h;
    var s = math.min(sx, sy);
    if (!s.isFinite || s <= 0) s = 1;
    if (box.width == 0 && box.height == 0) s = scale;
    return copyWith(center: box.center, scale: s);
  }
}
