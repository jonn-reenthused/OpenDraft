import 'package:flutter/widgets.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'view3d.dart';
import 'view_transform.dart';

/// Owns the view of a drawing and implements the command engine's view hooks.
class ViewController extends ChangeNotifier implements ViewHost, View3DHost {
  final Drawing drawing;
  ViewTransform _view = const ViewTransform(scale: 2);
  bool _fitPending = true;
  Handle? _space;
  final Map<Handle, ViewTransform> _views = {};

  /// Display lineweights (LWDISPLAY).
  bool showLineweights = false;

  /// Use Flutter GPU for 3D views when available.
  bool preferGpu = true;

  /// Whether the last 3D frame was drawn by Flutter GPU (diagnostics).
  bool lastRenderUsedGpu = false;

  ViewController(this.drawing);

  /// The 3D camera, or `null` for the plan (2D) view.
  Camera3? _camera;
  @override
  Camera3? get camera => _camera;
  VisualStyle _style = VisualStyle.conceptual;

  @override
  bool get is3D => _camera != null && !isPaper;

  BBox3 get scene => sceneBounds(drawing, space);

  /// The active transform: plan view, or a projection of the 3D camera.
  ViewTransform get view => is3D ? ProjectedViewTransform(_camera!, scene, _view.size) : _view;

  @override
  set camera(Camera3? c) {
    _camera = c;
    notifyListeners();
  }

  double get _aspect => _view.size.width / (_view.size.height <= 0 ? 1 : _view.size.height);

  /// Looks straight down [frame]'s Z axis with its Y up — the UCS plan view.
  @override
  void setPlanView(Frame3 frame) {
    final box = scene.isEmpty ? BBox3(frame.origin, frame.origin + const Vec3(100, 100, 0)) : scene;
    _camera = Camera3(target: box.center, direction: frame.zAxis, up: frame.yAxis, height: box.diagonal)
        .copyWith(perspective: _camera?.perspective)
        .fit(box, _aspect);
    notifyListeners();
  }

  /// Axes parallel to the screen: X right, Y up, Z toward the eye.
  @override
  Frame3? get viewFrame {
    final c = _camera;
    if (c == null) return null;
    final (r, u) = c.screenAxes;
    return Frame3(c.target, r, u);
  }

  @override
  void setNamedView(NamedView? v) {
    if (v == null) {
      _camera = null;
      notifyListeners();
      return;
    }
    final box = scene.isEmpty ? const BBox3(Vec3.zero, Vec3(100, 100, 0)) : scene;
    _camera = Camera3.named(v, target: box.center, height: box.diagonal).copyWith(perspective: _camera?.perspective).fit(box, _aspect);
    notifyListeners();
  }

  @override
  VisualStyle get visualStyle => _style;
  @override
  set visualStyle(VisualStyle s) {
    _style = s;
    if (s == VisualStyle.wireframe2d) _camera = null;
    notifyListeners();
  }

  @override
  bool get perspective => _camera?.perspective ?? false;
  @override
  set perspective(bool v) {
    if (_camera == null) setNamedView(NamedView.swIso);
    _camera = _camera!.copyWith(perspective: v);
    notifyListeners();
  }

  /// Orbits the 3D camera by screen pixels.
  void orbit(Offset delta) {
    _camera ??= Camera3.named(NamedView.top, target: scene.isEmpty ? Vec3.zero : scene.center, height: _view.size.height / _view.scale);
    _camera = _camera!.orbit(-delta.dx * 0.008, -delta.dy * 0.008);
    notifyListeners();
  }

  /// Pans the 3D camera by screen pixels.
  void pan3d(Offset delta) {
    final px = _camera!.height / (_view.size.height <= 0 ? 1 : _view.size.height);
    _camera = _camera!.pan(-delta.dx * px, delta.dy * px);
    notifyListeners();
  }

  /// Zooms the 3D camera by [factor] (>1 zooms in) toward [screen].
  void zoom3d(Offset screen, double factor) {
    final v = view as ProjectedViewTransform;
    final anchor = v.ground(screen) ?? _camera!.target;
    final c = _camera!;
    final t = c.target + (anchor - c.target) * (1 - 1 / factor);
    _camera = c.copyWith(target: t, height: (c.height / factor).clamp(1e-9, 1e12));
    notifyListeners();
  }

  /// The space being viewed: model space or a layout's paper space.
  Handle get space => _space ?? drawing.modelSpace;
  bool get isPaper => drawing.isPaperSpace(space);
  Layout? get layout => drawing.layoutForSpace(space);

  void setSpace(Handle s) {
    if (s == space) return;
    _views[space] = _view;
    _space = s;
    final saved = _views[s];
    _view = saved == null ? _fitExtents(_view) : saved.copyWith(size: _view.size);
    notifyListeners();
  }
  set view(ViewTransform v) {
    _view = v;
    notifyListeners();
  }

  /// A camera equivalent of the flat plan view, for persisting view state.
  Camera3 get planCamera => Camera3(
      target: _view.center.toVec3(),
      direction: Vec3.unitZ,
      up: Vec3.unitY,
      height: _view.size.height <= 0 ? 1 : _view.size.height / _view.scale);

  /// A plan-view camera to apply once the viewport knows its size.
  Camera3? _restorePlan;

  /// Restores the camera stored in the drawing's `*Active` VPORT record
  /// (call once after creating the controller). A plan-view camera's pan
  /// and zoom are applied when the viewport reports its size.
  void restoreSavedView() {
    final c = drawing.savedCamera;
    if (c == null) return;
    if (c.isPlan) {
      _restorePlan = c;
    } else {
      _camera = c;
    }
    _fitPending = false;
  }

  /// Called by the viewport when its size changes.
  void resize(Size size) {
    if (size == _view.size) return;
    _view = _view.copyWith(size: size);
    final restore = _restorePlan;
    if (restore != null && !size.isEmpty) {
      _restorePlan = null;
      _fitPending = false;
      _view = _view.copyWith(center: restore.target.xy, scale: size.height / restore.height);
    } else if (_fitPending && !size.isEmpty) {
      _fitPending = false;
      _view = _fitExtents(_view);
    }
    notifyListeners();
  }

  ViewTransform _fitExtents(ViewTransform v) {
    if (isPaper) {
      final paper = layout!.paperSize;
      return v.fit(BBox2(0, 0, paper.x, paper.y).union(drawing.extentsOf(space)), margin: 30);
    }
    final ext = drawing.extents;
    if (ext.isEmpty) {
      final lim = drawing.header.getPoint(r'$LIMMAX');
      return v.fit(BBox2(0, 0, lim?.x ?? 420, lim?.y ?? 297));
    }
    return v.fit(ext);
  }

  @override
  void zoomExtents() {
    if (is3D) {
      final box = scene;
      if (!box.isEmpty) camera = _camera!.fit(box, _aspect);
      return;
    }
    view = _fitExtents(_view);
  }

  @override
  void zoomWindow(BBox2 box) {
    if (is3D) {
      camera = _camera!.fit(BBox3(box.min.toVec3(), box.max.toVec3()), _aspect, margin: 1.02);
      return;
    }
    view = _view.fit(box, margin: 4);
  }

  @override
  void zoomScale(double factor) {
    if (is3D) {
      zoom3d(Offset(_view.size.width / 2, _view.size.height / 2), factor);
      return;
    }
    view = _view.zoomAt(Offset(_view.size.width / 2, _view.size.height / 2), factor);
  }
}
