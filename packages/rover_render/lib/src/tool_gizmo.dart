import 'dart:math' as math;

import 'package:flutter/material.dart' hide Matrix4;
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'view3d.dart';
import 'view_transform.dart';

/// The viewport's contract for a command-installed virtual tool gadget:
/// screen-space hit-testing, drags that mutate the tool model, and painting
/// the ghost preview. Built by [toolGizmoFor] when [CommandSession.tool]
/// is set; discarded when the command clears it.
abstract class ToolGizmo extends ChangeNotifier {
  VirtualTool get tool;
  bool get dragging;
  String? get feedback;
  Object? hitAt(Offset p, ViewTransform view);
  void begin(Object handle, Offset p, ViewTransform view);
  void dragTo(Offset p, ViewTransform view);
  void end();
  void cancel();
  void hover(Offset p, ViewTransform view);

  /// A click that hit no handle — e.g. repositioning the tool on the face.
  /// Routed here instead of the session's point prompt because prompt clicks
  /// resolve on the UCS plane (and snap), which lands the tool somewhere
  /// else entirely in a perspective view.
  void tap(Offset p, CommandSession session, ViewTransform view);
  void paint(Canvas canvas, ViewTransform view, Offset? mouse);
}

ToolGizmo? toolGizmoFor(VirtualTool? t) {
  return switch (t) {
    final DrillTool d => DrillToolGizmo(d),
    final MitreTool m => MitreToolGizmo(m),
    final RouterTool r => RouterToolGizmo(r),
    final PlaneTool p => PlaneToolGizmo(p),
    _ => null,
  };
}

/// Shared bits for face-anchored tools: projecting the pointer onto the
/// face plane and the same-face "click to reposition" behavior.
mixin _FaceToolGizmo on ToolGizmo {
  FaceTool get faceTool;

  Vec3? _facePoint(ViewTransform view, Offset p, Vec3 pos, Vec3 normal) {
    if (view is ProjectedViewTransform) return view.planePoint(p, pos, normal);
    return view.screenToWorld(p).toVec3();
  }

  /// World parameter of [p] along the ray `from + dir·t`: closest point on
  /// the ray's screen projection. Null when the ray is screen-degenerate.
  double? _dirParam(Offset p, ViewTransform view, Vec3 from, Vec3 dir) {
    final a = view.worldToScreen3(from);
    final b = view.worldToScreen3(from + dir);
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 < 1e-12) return null;
    return ((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2;
  }

  void _tapFace(Offset p, CommandSession session, ViewTransform view) {
    if (view is ProjectedViewTransform) {
      // Only a real hit on the picked face moves the tool — the point lands
      // exactly under the cursor (and on the surface for curved faces).
      // Off-face clicks are ignored rather than throwing the tool onto the
      // face plane somewhere far away.
      final w = _facePoint(view, p, faceTool.pos, faceTool.normal);
      final tol = session.settings.pickboxPixels * session.pixelSize;
      final hit = session.facePicker?.call(w?.xy ?? Vec2.zero, tol);
      if (hit == null || hit.$1.handle != faceTool.solid || hit.$2 != faceTool.face) return;
      faceTool.pos = hit.$3;
    } else {
      final w = _facePoint(view, p, faceTool.pos, faceTool.normal);
      if (w == null) return;
      faceTool.moveTo(w);
    }
    notifyListeners();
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

enum DrillHandle { center, tilt, rim, depth }

const _toolColor = Color(0xFFFFB300);
const _hitPx = 8.0;

/// The drill-press gadget: a ghost cylinder for the pending hole plus
/// handles — center crosshair (drag on the face to position), tilt stub
/// (lean the drill axis off the face normal), rim (bit diameter), and the
/// bottom cap (depth; dragging past the far side snaps back to through).
class DrillToolGizmo extends ToolGizmo with _FaceToolGizmo {
  DrillToolGizmo(this.tool);

  @override
  final DrillTool tool;

  @override
  FaceTool get faceTool => tool;

  DrillHandle? _drag;
  DrillHandle? _hovered;
  Vec3 _grabOff = Vec3.zero;

  @override
  String? feedback;

  @override
  bool get dragging => _drag != null;

  /// World parameter of [p] along the drill axis: closest point on the
  /// screen projection of the axis line.
  double _axisParam(Offset p, ViewTransform view) =>
      _dirParam(p, view, tool.pos, tool.axis) ?? tool.len;

  @override
  Object? hitAt(Offset p, ViewTransform view) {
    Offset s(Vec3 w) => view.worldToScreen3(w);
    // Center first: looking straight down the axis collapses the tilt tip
    // and bottom cap onto it, where repositioning is the sane action.
    for (final (h, w) in [
      (DrillHandle.center, tool.centerHandle),
      (DrillHandle.rim, tool.rimHandle),
      (DrillHandle.tilt, tool.tiltHandle),
      (DrillHandle.depth, tool.depthHandle),
    ]) {
      if ((s(w) - p).distance <= _hitPx) return h;
    }
    return null;
  }

  @override
  void hover(Offset p, ViewTransform view) {
    final h = _drag ?? hitAt(p, view) as DrillHandle?;
    if (h != _hovered) {
      _hovered = h;
      notifyListeners();
    }
  }

  @override
  void begin(Object handle, Offset p, ViewTransform view) {
    _drag = handle as DrillHandle;
    _hovered = _drag;
    if (_drag == DrillHandle.center) {
      final w = _facePoint(view, p, tool.pos, tool.normal);
      _grabOff = w != null ? w - tool.pos : Vec3.zero;
    }
    feedback = null;
    notifyListeners();
  }

  @override
  void dragTo(Offset p, ViewTransform view) {
    switch (_drag) {
      case DrillHandle.center:
        final w = _facePoint(view, p, tool.pos, tool.normal);
        if (w != null) tool.moveTo(w - _grabOff);
      case DrillHandle.tilt:
        final w = _facePoint(view, p, tool.pos, tool.normal);
        if (w != null) tool.tiltTo(w);
      case DrillHandle.rim:
        final w = _facePoint(view, p, tool.pos, tool.normal);
        if (w != null) tool.radiusTo(w);
      case DrillHandle.depth:
        tool.depthTo(_axisParam(p, view));
      case null:
        return;
    }
    feedback = tool.spec;
    notifyListeners();
  }

  @override
  void end() {
    _drag = null;
    feedback = null;
    notifyListeners();
  }

  @override
  void cancel() => end();

  @override
  void tap(Offset p, CommandSession session, ViewTransform view) {
    _tapFace(p, session, view);
    feedback = tool.spec;
  }

  // ------------------------------------------------------------- painting

  @override
  void paint(Canvas canvas, ViewTransform view, Offset? mouse) {
    final ghost = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = _toolColor;
    final dim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = _toolColor.withValues(alpha: 0.45);
    final polylines = tool.ghost();
    for (var i = 0; i < polylines.length; i++) {
      final path = Path();
      for (var j = 0; j < polylines[i].length; j++) {
        final s = view.worldToScreen3(polylines[i][j]);
        if (j == 0) {
          path.moveTo(s.dx, s.dy);
        } else {
          path.lineTo(s.dx, s.dy);
        }
      }
      canvas.drawPath(path, i < 2 ? ghost : dim);
    }
    // Entry crosshair on the face plane.
    final (u, v) = tool.basis;
    final r = tool.dia / 2;
    for (final d in [u, v]) {
      canvas.drawLine(view.worldToScreen3(tool.pos - d * (r * 1.4)),
          view.worldToScreen3(tool.pos + d * (r * 1.4)), dim);
    }
    // Tilt stub: a short rod out of the hole along -axis, tip is the handle.
    final c = view.worldToScreen3(tool.pos);
    final tip = view.worldToScreen3(tool.tiltHandle);
    canvas.drawLine(
        c, tip, Paint()..color = _toolColor..strokeWidth = 2..strokeCap = StrokeCap.round);
    _handleDot(canvas, tip, DrillHandle.tilt);
    _handleDot(canvas, view.worldToScreen3(tool.rimHandle), DrillHandle.rim);
    _handleDot(canvas, view.worldToScreen3(tool.depthHandle), DrillHandle.depth);
    _handleDot(canvas, c, DrillHandle.center);
    final label = feedback ?? tool.spec;
    if (mouse != null) _tooltip(canvas, label, mouse.translate(16, 14));
  }

  void _handleDot(Canvas canvas, Offset at, DrillHandle h) {
    final hot = _hovered == h || _drag == h;
    canvas.drawCircle(at, hot ? 5 : 4, Paint()..color = hot ? Colors.white : _toolColor);
    canvas.drawCircle(
        at, hot ? 5 : 4, Paint()..style = PaintingStyle.stroke..color = Colors.black45);
  }
}

enum MitreHandle { center, angle }

const _sawColor = Color(0xFFFFD000);
const _offcutColor = Color(0xFFE05050);

/// The mitre-saw gadget: a translucent yellow section polygon showing the
/// exact cut footprint (blade plane ∩ solid box), the blade's trace line on
/// the face, an angle handle that swings the blade around the pivot, and a
/// red arrow marking the side that drops away.
class MitreToolGizmo extends ToolGizmo with _FaceToolGizmo {
  MitreToolGizmo(this.tool);

  @override
  final MitreTool tool;

  @override
  FaceTool get faceTool => tool;

  MitreHandle? _drag;
  MitreHandle? _hovered;
  Vec3 _grabOff = Vec3.zero;

  @override
  String? feedback;

  @override
  bool get dragging => _drag != null;

  String get _label => '${radToDeg(tool.angle).toStringAsFixed(1)}°${tool.flipSide ? ' (flipped)' : ''}';

  @override
  Object? hitAt(Offset p, ViewTransform view) {
    Offset s(Vec3 w) => view.worldToScreen3(w);
    for (final (h, w) in [
      (MitreHandle.center, tool.centerHandle),
      (MitreHandle.angle, tool.angleHandle),
    ]) {
      if ((s(w) - p).distance <= _hitPx) return h;
    }
    return null;
  }

  @override
  void hover(Offset p, ViewTransform view) {
    final h = _drag ?? hitAt(p, view) as MitreHandle?;
    if (h != _hovered) {
      _hovered = h;
      notifyListeners();
    }
  }

  @override
  void begin(Object handle, Offset p, ViewTransform view) {
    _drag = handle as MitreHandle;
    _hovered = _drag;
    if (_drag == MitreHandle.center) {
      final w = _facePoint(view, p, tool.pos, tool.normal);
      _grabOff = w != null ? w - tool.pos : Vec3.zero;
    }
    feedback = null;
    notifyListeners();
  }

  @override
  void dragTo(Offset p, ViewTransform view) {
    switch (_drag) {
      case MitreHandle.center:
        final w = _facePoint(view, p, tool.pos, tool.normal);
        if (w != null) tool.moveTo(w - _grabOff);
      case MitreHandle.angle:
        final w = _facePoint(view, p, tool.pos, tool.normal);
        if (w != null) tool.angleTo(w);
      case null:
        return;
    }
    feedback = _label;
    notifyListeners();
  }

  @override
  void end() {
    _drag = null;
    feedback = null;
    notifyListeners();
  }

  @override
  void cancel() => end();

  @override
  void tap(Offset p, CommandSession session, ViewTransform view) {
    _tapFace(p, session, view);
    feedback = _label;
  }

  // ------------------------------------------------------------- painting

  @override
  void paint(Canvas canvas, ViewTransform view, Offset? mouse) {
    final c = view.worldToScreen3(tool.pos);
    // The blade plane: a faint quad, and the bright polygon where it
    // actually cuts through the solid.
    final quad = Path()
      ..addPolygon([
        for (final w in [
          tool.pos + tool.trace * tool.arm + tool.normal * tool.arm,
          tool.pos - tool.trace * tool.arm + tool.normal * tool.arm,
          tool.pos - tool.trace * tool.arm - tool.normal * tool.arm,
          tool.pos + tool.trace * tool.arm - tool.normal * tool.arm,
        ])
          view.worldToScreen3(w)
      ], true);
    canvas.drawPath(quad, Paint()..color = _sawColor.withValues(alpha: 0.08));
    final section = tool.section();
    if (section.isNotEmpty) {
      final poly = Path()..addPolygon([for (final w in section) view.worldToScreen3(w)], true);
      canvas.drawPath(poly, Paint()..color = _sawColor.withValues(alpha: 0.4));
      canvas.drawPath(
          poly,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = _sawColor);
    }
    // Edge datum (the 0° direction) and the blade trace on the face plane.
    final dim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = _sawColor.withValues(alpha: 0.45);
    canvas.drawLine(view.worldToScreen3(tool.pos - tool.edge * (tool.arm * 0.6)),
        view.worldToScreen3(tool.pos + tool.edge * (tool.arm * 0.6)), dim);
    final tip = view.worldToScreen3(tool.angleHandle);
    canvas.drawLine(view.worldToScreen3(tool.pos - tool.trace * tool.arm), tip,
        Paint()..color = _sawColor..strokeWidth = 2..strokeCap = StrokeCap.round);
    // Offcut arrow: the side that drops away.
    final offDir = tool.blade * -tool.side.toDouble();
    final a0 = view.worldToScreen3(tool.pos + offDir * (tool.arm * 0.15));
    final a1 = view.worldToScreen3(tool.pos + offDir * (tool.arm * 0.5));
    final dp = Paint()
      ..color = _offcutColor
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(a0, a1, dp);
    final dir = (a1 - a0) / math.max((a1 - a0).distance, 1e-9);
    final n = Offset(-dir.dy, dir.dx);
    canvas.drawPath(
        Path()
          ..moveTo(a1.dx + dir.dx * 8, a1.dy + dir.dy * 8)
          ..lineTo(a1.dx + n.dx * 4, a1.dy + n.dy * 4)
          ..lineTo(a1.dx - n.dx * 4, a1.dy - n.dy * 4)
          ..close(),
        Paint()..color = _offcutColor);
    _dot(canvas, tip, MitreHandle.angle);
    _dot(canvas, c, MitreHandle.center);
    if (mouse != null) _tooltip(canvas, feedback ?? _label, mouse.translate(16, 14));
  }

  void _dot(Canvas canvas, Offset at, MitreHandle h) {
    final hot = _hovered == h || _drag == h;
    canvas.drawCircle(at, hot ? 5 : 4, Paint()..color = hot ? Colors.white : _sawColor);
    canvas.drawCircle(
        at, hot ? 5 : 4, Paint()..style = PaintingStyle.stroke..color = Colors.black45);
  }
}

enum RouterHandle { start, end, rim, depth }

/// The router gadget: a ghost slot (top/bottom rectangles + walls +
/// centerline) for the pending channel, with draggable start/end points, a
/// rim handle for bit diameter, and a depth cap under the start.
class RouterToolGizmo extends ToolGizmo with _FaceToolGizmo {
  RouterToolGizmo(this.tool);

  @override
  final RouterTool tool;

  @override
  FaceTool get faceTool => tool;

  RouterHandle? _drag;
  RouterHandle? _hovered;
  Vec3 _grabOff = Vec3.zero;

  @override
  String? feedback;

  @override
  bool get dragging => _drag != null;

  @override
  Object? hitAt(Offset p, ViewTransform view) {
    Offset s(Vec3 w) => view.worldToScreen3(w);
    for (final (h, w) in [
      (RouterHandle.start, tool.startHandle),
      (RouterHandle.end, tool.endHandle),
      (RouterHandle.rim, tool.rimHandle),
      (RouterHandle.depth, tool.depthHandle),
    ]) {
      if ((s(w) - p).distance <= _hitPx) return h;
    }
    return null;
  }

  @override
  void hover(Offset p, ViewTransform view) {
    final h = _drag ?? hitAt(p, view) as RouterHandle?;
    if (h != _hovered) {
      _hovered = h;
      notifyListeners();
    }
  }

  @override
  void begin(Object handle, Offset p, ViewTransform view) {
    _drag = handle as RouterHandle;
    _hovered = _drag;
    final anchor = switch (_drag) {
      RouterHandle.start => tool.a,
      RouterHandle.end => tool.b,
      _ => null,
    };
    if (anchor != null) {
      final w = _facePoint(view, p, anchor, tool.normal);
      _grabOff = w != null ? w - anchor : Vec3.zero;
    }
    feedback = null;
    notifyListeners();
  }

  @override
  void dragTo(Offset p, ViewTransform view) {
    switch (_drag) {
      case RouterHandle.start:
        final w = _facePoint(view, p, tool.a, tool.normal);
        if (w != null) tool.startTo(w - _grabOff);
      case RouterHandle.end:
        final w = _facePoint(view, p, tool.b, tool.normal);
        if (w != null) tool.endTo(w - _grabOff);
      case RouterHandle.rim:
        final w = _facePoint(view, p, tool.a, tool.normal);
        if (w != null) tool.radiusTo(w);
      case RouterHandle.depth:
        final t = _dirParam(p, view, tool.a, -tool.normal);
        if (t != null) tool.depthTo(t);
      case null:
        return;
    }
    feedback = tool.spec;
    notifyListeners();
  }

  @override
  void end() {
    _drag = null;
    feedback = null;
    notifyListeners();
  }

  @override
  void cancel() => end();

  @override
  void tap(Offset p, CommandSession session, ViewTransform view) {
    _tapFace(p, session, view);
    feedback = tool.spec;
  }

  // ------------------------------------------------------------- painting

  @override
  void paint(Canvas canvas, ViewTransform view, Offset? mouse) {
    final ghost = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = _sawColor;
    final dim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = _sawColor.withValues(alpha: 0.45);
    final polylines = tool.ghost();
    for (var i = 0; i < polylines.length; i++) {
      final path = Path();
      for (var j = 0; j < polylines[i].length; j++) {
        final s = view.worldToScreen3(polylines[i][j]);
        if (j == 0) {
          path.moveTo(s.dx, s.dy);
        } else {
          path.lineTo(s.dx, s.dy);
        }
      }
      canvas.drawPath(path, i == 0 ? ghost : dim);
    }
    _dot(canvas, view.worldToScreen3(tool.rimHandle), RouterHandle.rim);
    _dot(canvas, view.worldToScreen3(tool.depthHandle), RouterHandle.depth);
    _dot(canvas, view.worldToScreen3(tool.startHandle), RouterHandle.start);
    _dot(canvas, view.worldToScreen3(tool.endHandle), RouterHandle.end);
    if (mouse != null) _tooltip(canvas, feedback ?? tool.spec, mouse.translate(16, 14));
  }

  void _dot(Canvas canvas, Offset at, RouterHandle h) {
    final hot = _hovered == h || _drag == h;
    canvas.drawCircle(at, hot ? 5 : 4, Paint()..color = hot ? Colors.white : _sawColor);
    canvas.drawCircle(
        at, hot ? 5 : 4, Paint()..style = PaintingStyle.stroke..color = Colors.black45);
  }
}

enum PlaneHandle { center, tilt, slide }

/// The slice-plane gadget: a translucent yellow polygon showing the exact
/// cut footprint (plane ∩ union box of the targets), a normal stub whose
/// tip leans the plane and whose shaft slides it along the normal, a
/// center handle that slides the origin within the plane, and a red arrow
/// marking the side that drops away.
class PlaneToolGizmo extends ToolGizmo with _FaceToolGizmo {
  PlaneToolGizmo(this.tool);

  @override
  final PlaneTool tool;

  @override
  FaceTool get faceTool => tool;

  PlaneHandle? _drag;
  PlaneHandle? _hovered;
  Vec3 _grabOff = Vec3.zero;
  Vec3 _tiltBase = Vec3.unitZ;
  Vec3 _pos0 = Vec3.zero;
  double _t0 = 0;

  @override
  String? feedback;

  @override
  bool get dragging => _drag != null;

  String get _label =>
      'cut plane${tool.flipSide ? ' (flipped)' : ''}${tool.both ? ' · both sides' : ''}';

  @override
  Object? hitAt(Offset p, ViewTransform view) {
    final c = view.worldToScreen3(tool.centerHandle);
    if ((c - p).distance <= _hitPx) return PlaneHandle.center;
    final tip = view.worldToScreen3(tool.tiltHandle);
    if ((tip - p).distance <= _hitPx) return PlaneHandle.tilt;
    // Shaft band: near the screen segment pos→tip (dots checked first).
    final seg = tip - c;
    final l2 = seg.dx * seg.dx + seg.dy * seg.dy;
    if (l2 < 1e-9) return null;
    final t = (((p - c).dx * seg.dx + (p - c).dy * seg.dy) / l2).clamp(0.0, 1.0);
    final proj = c + seg * t;
    return (p - proj).distance <= 4 ? PlaneHandle.slide : null;
  }

  @override
  void hover(Offset p, ViewTransform view) {
    final h = _drag ?? hitAt(p, view) as PlaneHandle?;
    if (h != _hovered) {
      _hovered = h;
      notifyListeners();
    }
  }

  @override
  void begin(Object handle, Offset p, ViewTransform view) {
    _drag = handle as PlaneHandle;
    _hovered = _drag;
    _pos0 = tool.pos;
    switch (_drag) {
      case PlaneHandle.center:
        final w = _facePoint(view, p, tool.pos, tool.normal);
        _grabOff = w != null ? w - tool.pos : Vec3.zero;
      case PlaneHandle.tilt:
        _tiltBase = tool.normal;
      case PlaneHandle.slide:
        _t0 = _dirParam(p, view, tool.pos, tool.normal) ?? 0;
      case null:
        break;
    }
    feedback = null;
    notifyListeners();
  }

  @override
  void dragTo(Offset p, ViewTransform view) {
    switch (_drag) {
      case PlaneHandle.center:
        final w = _facePoint(view, p, tool.pos, tool.normal);
        if (w != null) tool.moveTo(w - _grabOff);
      case PlaneHandle.tilt:
        // Fixed reference plane from drag start so the projection plane
        // doesn't rotate under the cursor as the normal leans.
        final w = _facePoint(view, p, tool.pos, _tiltBase);
        if (w != null) tool.tiltToward(w, _tiltBase);
      case PlaneHandle.slide:
        final t = _dirParam(p, view, tool.pos, tool.normal);
        if (t != null) tool.pos = _pos0 + tool.normal * (t - _t0);
      case null:
        return;
    }
    feedback = _label;
    notifyListeners();
    tool.onChanged?.call();
  }

  @override
  void end() {
    _drag = null;
    feedback = null;
    notifyListeners();
  }

  @override
  void cancel() => end();

  @override
  void tap(Offset p, CommandSession session, ViewTransform view) {
    // A click on any face puts the plane flush on it (position + normal);
    // empty space just recenters the pivot inside the current plane.
    if (view is ProjectedViewTransform) {
      final w = _facePoint(view, p, tool.pos, tool.normal);
      final tol = session.settings.pickboxPixels * session.pixelSize;
      final hit = session.facePicker?.call(w?.xy ?? Vec2.zero, tol);
      if (hit != null) {
        tool.adoptFace(hit.$3, hit.$4);
      } else if (w != null) {
        tool.moveTo(w);
      }
    } else {
      final w = _facePoint(view, p, tool.pos, tool.normal);
      if (w != null) tool.moveTo(w);
    }
    feedback = _label;
    notifyListeners();
    tool.onChanged?.call();
  }

  // ------------------------------------------------------------- painting

  @override
  void paint(Canvas canvas, ViewTransform view, Offset? mouse) {
    final c = view.worldToScreen3(tool.pos);
    // Plane footprint through the targets.
    final section = tool.section();
    if (section.isNotEmpty) {
      final poly = Path()..addPolygon([for (final w in section) view.worldToScreen3(w)], true);
      canvas.drawPath(poly, Paint()..color = _sawColor.withValues(alpha: 0.4));
      canvas.drawPath(
          poly,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = _sawColor);
    }
    // A faint quad hinting at the wider plane, centered on the footprint.
    final o = section.isEmpty ? tool.pos : tool.centroid;
    final (u, v) = tool.basis2;
    final quad = Path()
      ..addPolygon([
        for (final w in [
          o + u * tool.arm + v * tool.arm,
          o - u * tool.arm + v * tool.arm,
          o - u * tool.arm - v * tool.arm,
          o + u * tool.arm - v * tool.arm,
        ])
          view.worldToScreen3(w)
      ], true);
    canvas.drawPath(quad, Paint()..color = _sawColor.withValues(alpha: 0.08));
    // Normal stub: shaft drags along-normal, tip leans the plane.
    final tip = view.worldToScreen3(tool.tiltHandle);
    canvas.drawLine(c, tip,
        Paint()..color = _sawColor..strokeWidth = 2..strokeCap = StrokeCap.round);
    // Offcut arrow: the side that drops away (unless keeping both).
    if (!tool.both) {
      final offDir = tool.normal * -tool.side.toDouble();
      final a0 = view.worldToScreen3(tool.pos + offDir * (tool.arm * 0.15));
      final a1 = view.worldToScreen3(tool.pos + offDir * (tool.arm * 0.5));
      final dp = Paint()
        ..color = _offcutColor
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(a0, a1, dp);
      final dir = (a1 - a0) / math.max((a1 - a0).distance, 1e-9);
      final n = Offset(-dir.dy, dir.dx);
      canvas.drawPath(
          Path()
            ..moveTo(a1.dx + dir.dx * 8, a1.dy + dir.dy * 8)
            ..lineTo(a1.dx + n.dx * 4, a1.dy + n.dy * 4)
            ..lineTo(a1.dx - n.dx * 4, a1.dy - n.dy * 4)
            ..close(),
          Paint()..color = _offcutColor);
    }
    _dot(canvas, tip, PlaneHandle.tilt);
    _dot(canvas, c, PlaneHandle.center);
    if (mouse != null) _tooltip(canvas, feedback ?? _label, mouse.translate(16, 14));
  }

  void _dot(Canvas canvas, Offset at, PlaneHandle h) {
    final hot = _hovered == h || _drag == h;
    canvas.drawCircle(at, hot ? 5 : 4, Paint()..color = hot ? Colors.white : _sawColor);
    canvas.drawCircle(
        at, hot ? 5 : 4, Paint()..style = PaintingStyle.stroke..color = Colors.black45);
  }
}
