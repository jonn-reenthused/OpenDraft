import 'dart:math' as math;

import 'package:flutter/material.dart' hide Matrix4;
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'view3d.dart';
import 'view_transform.dart';

/// Which gadget handle the pointer grabbed.
class GizmoHandle {
  /// 0 = X, 1 = Y, 2 = Z (rotation axis or translation direction).
  final int axis;

  /// Rotate only: grabbed the outer ring — snap to 15-degree increments.
  final bool snap;
  const GizmoHandle(this.axis, {this.snap = false});
}

const _axisColors = [Color(0xFFE05050), Color(0xFF50C050), Color(0xFF5080F0)];
const _axisNames = ['X', 'Y', 'Z'];
const _arrowPx = 80.0;
const _innerRingPx = 52.0;
const _outerRingPx = 66.0;
const _hitPx = 7.0;

/// The on-screen transform gadget: axis arrows for [GizmoMode.move], inner
/// (free) and outer (15-degree snap) rings for [GizmoMode.rotate]. The layout
/// is recomputed by [update] during paint so hit-testing sees what was drawn.
///
/// In 2D views the move gadget shows only the X and Y arrows and the rotate
/// gadget only the Z ring (rotation in the drawing plane).
class TransformGizmo extends ChangeNotifier {
  GizmoHandle? hovered;
  String? feedback;

  Vec3 _anchor = Vec3.zero;
  List<Vec3> _axes = const [];

  /// Drawn arrows as (axis index, start, tip) screen segments.
  List<(int, Offset, Offset)> _arrows = const [];
  bool _is3d = false;
  double _pp = 1; // world units per screen pixel at the anchor

  GizmoHandle? _drag;
  List<Entity> _dragEntities = const []; // pre-drag originals
  int _skipped = 0;
  Vec3 _u3 = Vec3.unitX, _v3 = Vec3.unitY; // ring angle basis
  double _grabT = 0; // axis parameter at grab (move)
  double _grabAngle = 0; // plane angle at grab (rotate)
  Matrix4 _m = Matrix4.identity();

  bool get dragging => _drag != null;

  /// Whether the gadget should be shown (mode on, selection, session idle).
  bool activeFor(CommandSession session) =>
      session.gizmoMode != GizmoMode.none && session.selection.isNotEmpty && session.isIdle;

  /// Recomputes anchor and handle geometry for the current view/selection.
  /// Called every paint; hit-testing uses the last computed layout. While a
  /// drag is in progress the anchor and handles stay frozen at the grab state:
  /// the entities are being transformed by the drag itself, so recomputing
  /// from them would make the anchor chase its own transform.
  void update(CommandSession session, ViewTransform view) {
    if (_drag != null) return;
    _arrows = const [];
    if (!activeFor(session)) return;
    _is3d = view is ProjectedViewTransform;
    _axes = [session.ucs.xAxis, session.ucs.yAxis, session.ucs.zAxis];
    _pp = view.pixelSize;

    var box = BBox3.empty;
    for (final h in session.selection) {
      final e = session.drawing[h];
      if (e != null) box = box.union(e.bbox3);
    }
    _anchor = box.isEmpty ? Vec3.zero : box.center;

    if (session.gizmoMode == GizmoMode.move) {
      final a = view.worldToScreen3(_anchor);
      final arrows = <(int, Offset, Offset)>[];
      for (var i = 0; i < (_is3d ? 3 : 2); i++) {
        final tip = _arrowEnd(view, a, i);
        if (tip != null) arrows.add((i, a, tip));
      }
      _arrows = arrows;
    }
  }

  /// Whether axis [i] is drawable in this view (not pointing at the camera).
  bool _visibleAxis(ViewTransform view, int i) =>
      view is! ProjectedViewTransform || _axes[i].dot(view.camera.direction).abs() <= 0.97;

  Offset? _arrowEnd(ViewTransform view, Offset a, int i) {
    if (!_visibleAxis(view, i)) return null;
    final s = view.worldToScreen3(_anchor + _axes[i] * _arrowPx * _pp);
    final d = s - a;
    if (d.distance < 10) return null;
    return a + d / d.distance * _arrowPx;
  }

  double _distToSeg(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final d = p - a;
    final t = ab.distance < 1e-9
        ? 0.0
        : ((d.dx * ab.dx + d.dy * ab.dy) / ab.distanceSquared).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  /// The handle under [p], if any.
  GizmoHandle? hitAt(Offset p, CommandSession session, ViewTransform view) {
    if (!activeFor(session)) return null;
    if (session.gizmoMode == GizmoMode.move) {
      for (final (axis, a, tip) in _arrows) {
        if (_distToSeg(p, a, tip) <= _hitPx) return GizmoHandle(axis);
      }
      return null;
    }
    // Rotate: band distance to each axis ring in its own plane.
    GizmoHandle? best;
    var bestErr = _hitPx;
    final n = _is3d ? 3 : 1;
    for (var i = 0; i < n; i++) {
      final axis = _is3d ? _axes[i] : _axes[2]; // 2D: Z ring only
      if (view is ProjectedViewTransform && axis.dot(view.camera.direction).abs() < 0.15) continue;
      final w = _planePoint(view, p, _anchor, axis);
      if (w == null) continue;
      final d = _planeRadius(w, axis);
      for (final (r, snap) in [(_innerRingPx, false), (_outerRingPx, true)]) {
        final err = (d / _pp - r).abs();
        if (err <= _hitPx && err < bestErr) {
          best = GizmoHandle(_is3d ? i : 2, snap: snap);
          bestErr = err;
        }
      }
    }
    return best;
  }

  Vec3? _planePoint(ViewTransform view, Offset p, Vec3 origin, Vec3 normal) {
    if (view is ProjectedViewTransform) return view.planePoint(p, origin, normal);
    return view.screenToWorld(p).toVec3();
  }

  double _planeRadius(Vec3 w, Vec3 axis) {
    final v = w - _anchor;
    // Radial distance in the plane perpendicular to axis.
    return (v - axis * v.dot(axis)).length;
  }

  /// Hover highlight update; returns true when the hovered handle changed.
  bool hover(Offset p, CommandSession session, ViewTransform view) {
    final h = _drag ?? hitAt(p, session, view);
    if (h?.axis == hovered?.axis && h?.snap == hovered?.snap) return false;
    hovered = h;
    notifyListeners();
    return true;
  }

  /// Begins a drag on [h]: captures the entities and the grab parameter.
  void begin(GizmoHandle h, Offset p, CommandSession session, ViewTransform view) {
    _drag = h;
    hovered = h;
    _dragEntities = [for (final h in session.selection) ?session.drawing[h]];
    _m = Matrix4.identity();
    _skipped = 0;
    feedback = null;
    final axis = _axes[h.axis];
    if (session.gizmoMode == GizmoMode.move) {
      _grabT = _axisParam(p, view, axis) ?? 0;
    } else {
      _basis(axis);
      _grabAngle = _angleAt(p, view, axis) ?? 0;
    }
    notifyListeners();
  }

  /// World parameter of [p] projected onto [axis] through the anchor.
  double? _axisParam(Offset p, ViewTransform view, Vec3 axis) {
    Vec3? w;
    if (view is ProjectedViewTransform) {
      // Plane containing the axis and roughly facing the camera.
      var n = axis.cross(view.camera.direction);
      if (n.length < 1e-9) n = axis.cross(Vec3.unitZ);
      if (n.length < 1e-9) n = axis.cross(Vec3.unitX);
      n = axis.cross(n).normalized;
      w = view.planePoint(p, _anchor, n);
    } else {
      w = view.screenToWorld(p).toVec3();
    }
    if (w == null) return null;
    return (w - _anchor).dot(axis);
  }

  /// Plane basis (u, v) perpendicular to [axis] for angle measurement.
  void _basis(Vec3 axis) {
    final u0 = axis.cross(Vec3.unitZ);
    _u3 = (u0.length < 1e-9 ? axis.cross(Vec3.unitX) : u0).normalized;
    _v3 = axis.cross(_u3);
  }

  /// Angle of [p] around [axis] in the plane through the anchor.
  double? _angleAt(Offset p, ViewTransform view, Vec3 axis) {
    final w = _planePoint(view, p, _anchor, axis);
    if (w == null) return null;
    final v = w - _anchor;
    return math.atan2(v.dot(_v3), v.dot(_u3));
  }

  /// Updates the drag from the pointer position: transform, preview, feedback.
  void dragTo(Offset p, CommandSession session, ViewTransform view) {
    final h = _drag;
    if (h == null) return;
    if (session.gizmoMode == GizmoMode.move) {
      final t = _axisParam(p, view, _axes[h.axis]);
      if (t == null) return;
      final delta = t - _grabT;
      _m = Matrix4.translation(_axes[h.axis] * delta);
      feedback = 'Δ${_fmt(delta)} along ${_axisNames[h.axis]}';
    } else {
      final a = _angleAt(p, view, _axes[h.axis]);
      if (a == null) return;
      var delta = a - _grabAngle;
      if (h.snap) delta = (delta * 12 / math.pi).round() * math.pi / 12;
      _m = Matrix4.rotationAbout(_anchor, _axes[h.axis], delta);
      final deg = delta * 180 / math.pi;
      feedback = '${deg.toStringAsFixed(deg == deg.roundToDouble() ? 0 : 1)}°'
          '${h.snap ? ' (snap 15°)' : ''} about ${_axisNames[h.axis]}';
    }
    // Apply the transform to the real entities so the model itself moves in
    // the viewport during the drag (recomputed from the originals each move,
    // so no rounding drift accumulates).
    _skipped = 0;
    session.drawing.transaction((tx) {
      for (final e in _dragEntities) {
        if (e.transform3(_m) case final t?) {
          tx.replace(t);
        } else {
          _skipped++;
        }
      }
    });
    notifyListeners();
  }

  /// Ends the drag; the last applied transform already stands.
  void end(CommandSession session) {
    if (_drag == null) return;
    _drag = null;
    final moved = _dragEntities.length - _skipped;
    if (moved > 0 && _m != Matrix4.identity()) {
      final what = session.gizmoMode == GizmoMode.move ? 'Moved' : 'Rotated';
      session.message('$what $moved object(s)${feedback != null ? ' ($feedback)' : ''}.');
    }
    if (_skipped > 0) session.message('$_skipped object(s) could not be transformed.');
    feedback = null;
    notifyListeners();
  }

  /// Cancels an in-progress drag, restoring the pre-drag entities.
  void cancel(CommandSession session) {
    if (_drag == null) return;
    session.drawing.transaction((tx) {
      for (final e in _dragEntities) {
        tx.replace(e);
      }
    });
    _drag = null;
    feedback = null;
    notifyListeners();
  }

  static String _fmt(double v) => v.toStringAsFixed(4).replaceFirst(RegExp(r'\.?0+$'), '');

  // ------------------------------------------------------------- painting

  void paint(Canvas canvas, ViewTransform view, CommandSession session, Offset? mouse) {
    if (!activeFor(session)) return;
    if (session.gizmoMode == GizmoMode.move) {
      _paintMove(canvas);
    } else {
      _paintRotate(canvas, view);
    }
    if (feedback != null && mouse != null) _tooltip(canvas, feedback!, mouse.translate(16, 14));
  }

  void _paintMove(Canvas canvas) {
    for (final (axis, a, tip) in _arrows) {
      final hot = hovered?.axis == axis;
      final color = hot ? Colors.white : _axisColors[axis];
      final paint = Paint()
        ..color = color
        ..strokeWidth = hot ? 3 : 2
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(a, tip, paint);
      final dir = (tip - a) / math.max((tip - a).distance, 1e-9);
      final n = Offset(-dir.dy, dir.dx);
      final path = Path()
        ..moveTo(tip.dx + dir.dx * 8, tip.dy + dir.dy * 8)
        ..lineTo(tip.dx + n.dx * 4, tip.dy + n.dy * 4)
        ..lineTo(tip.dx - n.dx * 4, tip.dy - n.dy * 4)
        ..close();
      canvas.drawPath(path, Paint()..color = color);
      _text(canvas, _axisNames[axis], tip.translate(10, -8), color);
    }
  }

  void _paintRotate(Canvas canvas, ViewTransform view) {
    final n = _is3d ? 3 : 1;
    for (var i = 0; i < n; i++) {
      final axis = _is3d ? _axes[i] : _axes[2];
      final idx = _is3d ? i : 2;
      if (view is ProjectedViewTransform && axis.dot(view.camera.direction).abs() < 0.15) continue;
      final hot = hovered?.axis == idx;
      var color = _axisColors[idx];
      if (hot) color = Colors.white;
      // Inner ring: free rotation. Outer ring: 15-degree snap + tick marks.
      _ring(canvas, view, axis, _innerRingPx, color, width: hot ? 2.5 : 1.5);
      _ring(canvas, view, axis, _outerRingPx, hot ? Colors.white : color.withValues(alpha: 0.55));
      _ticks(canvas, view, axis, color);
    }
    canvas.drawCircle(view.worldToScreen3(_anchor), 3, Paint()..color = Colors.white);
  }

  (Vec3, Vec3) _ringBasis(Vec3 axis) {
    final u0 = axis.cross(Vec3.unitZ);
    final u = (u0.length < 1e-9 ? axis.cross(Vec3.unitX) : u0).normalized;
    return (u, axis.cross(u));
  }

  void _ring(Canvas canvas, ViewTransform view, Vec3 axis, double radiusPx, Color color, {double width = 1}) {
    final (u, v) = _ringBasis(axis);
    final r = radiusPx * _pp;
    final path = Path();
    for (var i = 0; i <= 72; i++) {
      final a = i / 72 * 2 * math.pi;
      final w = _anchor + u * (math.cos(a) * r) + v * (math.sin(a) * r);
      final s = view.worldToScreen3(w);
      if (i == 0) {
        path.moveTo(s.dx, s.dy);
      } else {
        path.lineTo(s.dx, s.dy);
      }
    }
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = color
          ..strokeWidth = width);
  }

  void _ticks(Canvas canvas, ViewTransform view, Vec3 axis, Color color) {
    final (u, v) = _ringBasis(axis);
    final paint = Paint()
      ..color = color.withValues(alpha: 0.8)
      ..strokeWidth = 1;
    for (var k = 0; k < 24; k++) {
      final a = k * math.pi / 12;
      final dir = u * math.cos(a) + v * math.sin(a);
      canvas.drawLine(view.worldToScreen3(_anchor + dir * (_outerRingPx * _pp)),
          view.worldToScreen3(_anchor + dir * ((_outerRingPx + (k % 6 == 0 ? 7 : 4)) * _pp)), paint);
    }
  }

  void _text(Canvas canvas, String text, Offset at, Color color) {
    final tp = TextPainter(
        text: TextSpan(text: text, style: TextStyle(color: color, fontSize: 11)),
        textDirection: TextDirection.ltr)
      ..layout();
    tp.paint(canvas, at);
  }

  void _tooltip(Canvas canvas, String text, Offset at) {
    final tp = TextPainter(
        text: TextSpan(text: text, style: const TextStyle(color: Colors.black, fontSize: 11)),
        textDirection: TextDirection.ltr)
      ..layout();
    final r = Rect.fromLTWH(at.dx, at.dy, tp.width + 8, tp.height + 4);
    canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(3)), Paint()..color = const Color(0xFFFFF4C2));
    tp.paint(canvas, at.translate(4, 2));
  }
}
