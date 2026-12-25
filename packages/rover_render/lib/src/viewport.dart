import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'entity_paths.dart';
import 'gizmo.dart';
import 'overlays.dart';
import 'tool_gizmo.dart';
import 'rasters.dart';
import 'renderer.dart';
import 'view_controller.dart';
import 'gpu3d.dart';
import 'view3d.dart';
import 'view_transform.dart';

/// Adapts an [Observable] to a [Listenable].
class ObservableListenable extends ChangeNotifier {
  final Observable source;
  ObservableListenable(this.source) {
    source.addListener(notifyListeners);
  }
  @override
  void dispose() {
    source.removeListener(notifyListeners);
    super.dispose();
  }
}

/// The interactive drawing area: renders a drawing and forwards pointer input
/// to a [CommandSession].
class CadViewport extends StatefulWidget {
  final CommandSession session;
  final ViewController controller;
  final Color background;
  final ViewportRenderer Function(Drawing drawing)? rendererFactory;
  final List<OverlayCallback> overlays;

  /// Decoded images and PDF pages for IMAGE and PDFUNDERLAY entities.
  final RasterSource? rasters;

  const CadViewport({
    super.key,
    required this.session,
    required this.controller,
    this.background = const Color(0xFF212830),
    this.rendererFactory,
    this.overlays = const [],
    this.rasters,
  });

  @override
  State<CadViewport> createState() => _CadViewportState();
}

class _CadViewportState extends State<CadViewport> {
  late ViewportRenderer _renderer;
  late ObservableListenable _sessionL;
  late ObservableListenable _settingsL;
  final _drawingTick = ValueNotifier(0);
  final _mouse = ValueNotifier<Offset?>(null);
  StreamSubscription<DrawingChange>? _sub;
  Set<Handle> _lastHighlighted = const {};
  bool _panning = false;
  DateTime _lastMiddle = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _attach();
  }

  void _attach() {
    final s = widget.session;
    _renderer = widget.rendererFactory?.call(s.drawing) ?? CanvasRenderer(s.drawing);
    final r = _renderer;
    if (r is CanvasRenderer) r.rasters = widget.rasters;
    _sessionL = ObservableListenable(s)..addListener(_onSession);
    _settingsL = ObservableListenable(s.settings);
    _sub = s.drawing.changes.listen((_) => _drawingTick.value++);
    s.viewHost = widget.controller;
    s.services[view3dServiceKey] = widget.controller;
    _scene3d = Scene3DRenderer(s.drawing);
    _gpu3d = GpuScene3DRenderer(s.drawing);
    GpuScene3DRenderer.warmUp(() {
      if (mounted) _drawingTick.value++;
    });
    // In 3D views, entity and feature picking use a ray through the pointer.
    s.picker = (world, tol) {
      final v = _v3;
      final at = _lastPointer;
      if (v == null || at == null) return null;
      return pickCandidates3d(s.drawing, v, at, space: s.space, tolerancePx: s.settings.pickboxPixels.toDouble());
    };
    s.featurePicker = (world, tol) {
      final v = _v3;
      final at = _lastPointer;
      if (v == null || at == null) return null;
      return pickFeature3d(s.drawing, v, at, space: s.space, tolerancePx: s.settings.pickboxPixels.toDouble());
    };
    s.edgePicker = (world, tol) {
      final v = _v3;
      final at = _lastPointer;
      if (v == null || at == null) return null;
      return pickSolidEdge3d(s.drawing, v, at, space: s.space, tolerancePx: s.settings.pickboxPixels.toDouble());
    };
    s.facePicker = (world, tol) {
      final v = _v3;
      final at = _lastPointer;
      if (v == null || at == null) return null;
      return pickSolidFace3d(s.drawing, v, at, space: s.space, tolerancePx: s.settings.pickboxPixels.toDouble());
    };
    // 3D object snap: nearest entity grip (corner, edge centre, face
    // centre) under the pointer, keeping its real Z.
    s.snap3d = (modes) {
      final v = _v3;
      final at = _lastPointer;
      if (v == null || at == null) return null;
      return gripSnap3d(s.drawing, v, at,
          space: s.space,
          exclude: s.snap3dExclude,
          modes: modes,
          tolerancePx: s.settings.aperturePixels.toDouble());
    };
  }

  late Scene3DRenderer _scene3d;
  late GpuScene3DRenderer _gpu3d;
  final _gizmo = TransformGizmo();
  ToolGizmo? _toolG;

  /// The gadget for [CommandSession.tool], rebuilt when a command installs
  /// or replaces its virtual-tool model.
  ToolGizmo? _toolGizmo() {
    final t = widget.session.tool;
    if (t == null) return _toolG = null;
    if (_toolG?.tool == t) return _toolG;
    return _toolG = toolGizmoFor(t);
  }

  void _detach() {
    _sub?.cancel();
    _sessionL
      ..removeListener(_onSession)
      ..dispose();
    _settingsL.dispose();
    _renderer.dispose();
  }

  @override
  void didUpdateWidget(CadViewport old) {
    super.didUpdateWidget(old);
    if (!identical(old.session, widget.session) || !identical(old.controller, widget.controller)) {
      _detach();
      _attach();
    }
  }

  @override
  void dispose() {
    _detach();
    _drawingTick.dispose();
    _mouse.dispose();
    _gizmo.dispose();
    _toolG?.dispose();
    super.dispose();
  }

  void _onSession() {
    if (!widget.session.isIdle && _gizmo.dragging) _gizmo.cancel(widget.session);
    if (widget.session.space != widget.controller.space) {
      widget.controller.setSpace(widget.session.space);
      if (mounted) setState(() {});
    }
    final h = widget.session.highlighted;
    if (h.length != _lastHighlighted.length || !h.containsAll(_lastHighlighted)) {
      _lastHighlighted = h;
      _drawingTick.value++;
    }
  }

  ViewTransform get _view => widget.controller.view;

  ProjectedViewTransform? get _v3 => widget.controller.is3D ? _view as ProjectedViewTransform : null;
  Offset? _lastPointer;
  bool _orbiting = false;

  /// The world point under [local]: on the UCS drawing plane in 3D views,
  /// on Z = 0 in 2D views.
  Vec3 _pointerWorld(Offset local) {
    final v = _v3;
    if (v != null) {
      final ucs = widget.session.ucs;
      return v.planePoint(local, ucs.origin, ucs.zAxis) ?? v.screenToWorld(local).toVec3();
    }
    return _view.screenToWorld(local).toVec3();
  }

  void _hover(Offset local) {
    _mouse.value = local;
    _lastPointer = local;
    if (_gizmo.dragging) return;
    final tg = _toolGizmo();
    tg?.hover(local, _view);
    _gizmo.hover(local, widget.session, _view);
    // While a tool owns the pointer, osnap markers would land on UCS-plane
    // projections — skip them.
    if (tg == null) widget.session.hover3(_pointerWorld(local), _view.pixelSize);
  }

  void _onDown(PointerDownEvent e) {
    _lastPointer = e.localPosition;
    if (e.buttons & kMiddleMouseButton != 0 && HardwareKeyboard.instance.isShiftPressed) {
      _orbiting = true;
      return;
    }
    if (e.buttons & kMiddleMouseButton != 0) {
      final now = DateTime.now();
      if (now.difference(_lastMiddle).inMilliseconds < 350) widget.controller.zoomExtents();
      _lastMiddle = now;
      _panning = true;
      return;
    }
    if (e.buttons & kSecondaryMouseButton != 0) {
      widget.session.enter();
      return;
    }
    if (e.buttons & kPrimaryMouseButton != 0) {
      final tg = _toolGizmo();
      if (tg != null) {
        final h = tg.hitAt(e.localPosition, _view);
        if (h != null) {
          tg.begin(h, e.localPosition, _view);
        } else {
          // The tool owns the pointer while it's installed: a click off the
          // handles repositions it on the face rather than resolving the
          // pending prompt with a UCS-plane/snapped point.
          tg.tap(e.localPosition, widget.session, _view);
        }
        return;
      }
      if (_gizmo.hitAt(e.localPosition, widget.session, _view) case final h?) {
        _gizmo.begin(h, e.localPosition, widget.session, _view);
        return;
      }
      // In 3D views, grips (corners, edge/face centres) hit-test in screen
      // space — the click's world point sits on the UCS plane and can't
      // reach grips above it. Dragging a grip moves the solid by that
      // anchor, snapping to other grips: pick-and-place alignment.
      if (_v3 case final v?) {
        if (gripHit3d(widget.session.drawing, widget.session.selection, v,
                e.localPosition,
                tolerancePx: widget.session.settings.aperturePixels.toDouble())
            case final hit?) {
          widget.session.startGripEdit(hit.$1, hit.$2);
          return;
        }
      }
      final shift = HardwareKeyboard.instance.isShiftPressed;
      widget.session.click3(_pointerWorld(e.localPosition), pixelSize: _view.pixelSize, shift: shift);
    }
  }

  void _onMove(PointerMoveEvent e) {
    if (_toolGizmo()?.dragging == true) {
      _mouse.value = e.localPosition;
      _toolG!.dragTo(e.localPosition, _view);
      return;
    }
    if (_gizmo.dragging) {
      _mouse.value = e.localPosition;
      _gizmo.dragTo(e.localPosition, widget.session, _view);
      return;
    }
    if (_orbiting) {
      widget.controller.orbit(e.delta);
    } else if (_panning) {
      if (widget.controller.is3D) {
        widget.controller.pan3d(e.delta);
      } else {
        widget.controller.view = _view.pan(e.delta);
      }
    }
    _hover(e.localPosition);
  }

  void _onScroll(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      final factor = math.exp(-e.scrollDelta.dy / 400);
      if (widget.controller.is3D) {
        widget.controller.zoom3d(e.localPosition, factor);
      } else {
        widget.controller.view = _view.zoomAt(e.localPosition, factor);
      }
      _hover(e.localPosition);
    }
  }

  void _onPanZoom(PointerPanZoomUpdateEvent e) {
    final c = widget.controller;
    if (c.is3D) {
      // Two-finger drag orbits with Shift, otherwise pans; pinch zooms.
      if (HardwareKeyboard.instance.isShiftPressed) {
        c.orbit(e.panDelta);
      } else {
        c.pan3d(e.panDelta);
      }
      if (e.scale != 1) c.zoom3d(e.localPosition, e.scale / _lastScale);
      _lastScale = e.scale;
      return;
    }
    var v = _view.pan(e.panDelta);
    if (e.scale != 1) v = v.zoomAt(e.localPosition, e.scale / _lastScale);
    _lastScale = e.scale;
    c.view = v;
  }

  double _lastScale = 1;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.controller.resize(size);
      });
      return ClipRect(
        child: MouseRegion(
          cursor: SystemMouseCursors.none,
          onExit: (_) => _mouse.value = null,
          child: Listener(
            onPointerHover: (e) => _hover(e.localPosition),
            onPointerDown: _onDown,
            onPointerMove: _onMove,
            onPointerUp: (_) {
              _panning = false;
              _orbiting = false;
              _toolG?.end();
              _gizmo.end(widget.session);
            },
            onPointerSignal: _onScroll,
            onPointerPanZoomStart: (_) => _lastScale = 1,
            onPointerPanZoomUpdate: _onPanZoom,
            child: ColoredBox(
              color: widget.controller.isPaper ? const Color(0xFF5B6068) : widget.background,
              child: Stack(fit: StackFit.expand, children: [
                RepaintBoundary(
                  child: CustomPaint(
                    painter: _DrawingPainter(
                      renderer: _renderer,
                      scene3d: _scene3d,
                      gpu3d: _gpu3d,
                      pixelRatio: MediaQuery.maybeDevicePixelRatioOf(context) ?? 1,
                      background: widget.background,
                      controller: widget.controller,
                      session: widget.session,
                      repaint: Listenable.merge([widget.controller, _drawingTick, ?widget.rasters]),
                    ),
                  ),
                ),
                RepaintBoundary(
                  child: ListenableBuilder(
                    listenable: Listenable.merge([widget.controller, _sessionL, _settingsL, _mouse, _gizmo]),
                    builder: (context, _) => CustomPaint(
                      painter: OverlayPainter(
                          session: widget.session,
                          view: _view,
                          mouse: _mouse.value,
                          paper: widget.controller.isPaper,
                          extra: widget.overlays,
                          gizmo: _gizmo,
                          tool: _toolGizmo()),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
      );
    });
  }
}

class _DrawingPainter extends CustomPainter {
  final ViewportRenderer renderer;
  final Scene3DRenderer scene3d;
  final GpuScene3DRenderer gpu3d;
  final double pixelRatio;
  final Color background;
  final ViewController controller;
  final CommandSession session;

  _DrawingPainter(
      {required this.renderer,
      required this.scene3d,
      required this.gpu3d,
      required this.pixelRatio,
      required this.background,
      required this.controller,
      required this.session,
      super.repaint});

  @override
  void paint(Canvas canvas, Size size) {
    final view = controller.view;
    if (view is ProjectedViewTransform) {
      ui.Image? img;
      if (controller.preferGpu) {
        try {
          img = gpu3d.render(view, size, pixelRatio,
              style: controller.visualStyle, space: controller.space, highlighted: session.highlighted, background: background);
        } on Object catch (e) {
          // Fall back to the software renderer for the rest of the session.
          controller.preferGpu = false;
          debugPrint('Flutter GPU 3D rendering failed, using the software renderer: $e');
        }
      }
      controller.lastRenderUsedGpu = img != null;
      if (img != null) {
        canvas.drawImageRect(img, Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()), Offset.zero & size,
            Paint()..filterQuality = FilterQuality.medium);
        img.dispose();
        return;
      }
      scene3d.paint(canvas, view,
          style: controller.visualStyle, space: controller.space, highlighted: session.highlighted, background: background);
      return;
    }
    final space = controller.space;
    if (!controller.isPaper) {
      renderer.paintDrawing(canvas, view,
          space: space, highlighted: session.highlighted, showLineweights: controller.showLineweights);
      return;
    }
    final d = controller.drawing;
    final layout = controller.layout!;
    final paper = layout.paperSize;
    final sheet = Rect.fromPoints(view.worldToScreen(Vec2.zero), view.worldToScreen(paper));
    canvas.drawRect(sheet.shift(const Offset(4, 4)), Paint()..color = const Color(0x66000000));
    canvas.drawRect(sheet, Paint()..color = const Color(0xFFFFFFFF));
    final pa = layout.printableArea;
    canvas.drawPath(
        dashPath(Path()..addRect(Rect.fromPoints(view.worldToScreen(pa.min), view.worldToScreen(pa.max))), const [4, -3], 1),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = const Color(0xFFB0B0B0));
    for (final vp in d.entitiesOf(space).whereType<ViewportEntity>()) {
      if (vp.isSheet || !vp.isOn || !d.isVisible(vp) || vp.viewHeight <= 0) continue;
      final r = Rect.fromPoints(view.worldToScreen(vp.rect.min), view.worldToScreen(vp.rect.max));
      canvas.save();
      canvas.clipRect(r);
      final mv = ViewTransform(
        center: vp.viewCenter + (view.center - vp.center.xy) / vp.scale,
        scale: view.scale * vp.scale,
        size: view.size,
      );
      renderer.paintDrawing(canvas, mv, space: d.modelSpace, invertWhite: true, showLineweights: controller.showLineweights);
      canvas.restore();
    }
    renderer.paintDrawing(canvas, view,
        space: space, invertWhite: true, highlighted: session.highlighted, showLineweights: controller.showLineweights);
  }

  @override
  bool shouldRepaint(covariant _DrawingPainter old) =>
      !identical(old.renderer, renderer) || !identical(old.controller, controller);
}
