import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_gpu/gpu.dart' as gpu;
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'view3d.dart';

const _shaderBundle = 'packages/rover_render/build/shaderbundles/rover3d.shaderbundle';

/// Flutter GPU renderer for 3D views: depth-tested shaded faces and edges,
/// rendered offscreen and returned as an image. Falls back to
/// [Scene3DRenderer] when Flutter GPU is unavailable.
class GpuScene3DRenderer {
  final Drawing drawing;
  GpuScene3DRenderer(this.drawing);

  static gpu.ShaderLibrary? _library;
  static bool _loading = false;
  static bool _failed = false;

  /// Whether Flutter GPU is enabled and the shaders loaded.
  static bool get ready => _library != null;

  /// Starts loading shaders; [onReady] is called once they are available.
  static void warmUp(void Function() onReady) {
    if (_library != null || _loading || _failed) return;
    _loading = true;
    try {
      gpu.gpuContext;
    } on Object {
      _failed = true;
      _loading = false;
      return;
    }
    gpu.ShaderLibrary.fromAsset(_shaderBundle).then((lib) {
      _library = lib;
      _failed = lib == null;
      _loading = false;
      if (lib != null) onReady();
    }, onError: (Object _) {
      _failed = true;
      _loading = false;
    });
  }

  gpu.RenderPipeline? _pipeline;
  static gpu.PixelFormat? _colorFormat;

  /// An offscreen colour target. Some embedders report an unknown default
  /// format, so common 8-bit formats are tried in turn.
  static gpu.Texture? _colorTexture(gpu.GpuContext ctx, int w, int h) {
    final candidates = [?_colorFormat, if (ctx.defaultColorFormat != gpu.PixelFormat.unknown) ctx.defaultColorFormat,
      gpu.PixelFormat.b8g8r8a8UNormInt, gpu.PixelFormat.r8g8b8a8UNormInt];
    for (final f in candidates) {
      try {
        final t = ctx.createTexture(gpu.StorageMode.devicePrivate, w, h, format: f);
        _colorFormat = f;
        return t;
      } on Object {
        continue;
      }
    }
    return null;
  }
  /// Vertex buffers cached per (mesh, shading colour): uploaded once to a
  /// device buffer instead of staged through the per-frame [HostBuffer].
  /// (HostBuffer.emplace overflows its 1MB block list on big scenes —
  /// the write lands past the block end and throws.)
  final Map<(Mesh3, int), (gpu.BufferView, int)> _vbCache = {};

  static const _floatsPerVertex = 10; // position, normal, colour

  /// Uploads [data] to a device buffer and returns a view covering it.
  gpu.BufferView _upload(gpu.GpuContext ctx, ByteData data) {
    final buf = ctx.createDeviceBufferWithCopy(data)..flush();
    return gpu.BufferView(buf, offsetInBytes: 0, lengthInBytes: data.lengthInBytes);
  }

  void _vertex(List<double> out, Vec3 p, Vec3 n, ui.Color c) =>
      out.addAll([p.x, p.y, p.z, n.x, n.y, n.z, c.r, c.g, c.b, c.a]);

  Float32List _meshTriangles(Mesh3 m, ui.Color color) {
    final out = <double>[];
    for (var t = 0; t < m.triangleCount; t++) {
      final (a, b, c) = m.triangle(t);
      final n = (b - a).cross(c - a).normalized;
      _vertex(out, a, n, color);
      _vertex(out, b, n, color);
      _vertex(out, c, n, color);
    }
    return Float32List.fromList(out);
  }

  /// Renders the scene to an image of [size] physical pixels, or `null` if
  /// Flutter GPU is not ready.
  ui.Image? render(ProjectedViewTransform view, ui.Size size, double pixelRatio,
      {required VisualStyle style, Handle? space, Set<Handle> highlighted = const {}, ui.Color background = const ui.Color(0xFF212830)}) {
    final lib = _library;
    if (lib == null) return null;
    final w = math.max(1, (size.width * pixelRatio).round()), h = math.max(1, (size.height * pixelRatio).round());
    final ctx = gpu.gpuContext;
    _pipeline ??= ctx.createRenderPipeline(lib['MeshVertex']!, lib['MeshFragment']!);
    final pipeline = _pipeline!;

    final color = _colorTexture(ctx, w, h);
    if (color == null) return null;
    final depth = ctx.createTexture(gpu.StorageMode.deviceTransient, w, h,
        format: ctx.defaultDepthStencilFormat, enableShaderReadUsage: false);
    final target = gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: color, clearValue: vm.Vector4(background.r, background.g, background.b, 1)),
      depthStencilAttachment: gpu.DepthStencilAttachment(texture: depth, depthClearValue: 1.0),
    );

    // Geometry: shaded triangles, then edge lines.
    final faces = style != VisualStyle.wireframe && style != VisualStyle.wireframe2d;
    final edges = style != VisualStyle.shaded;
    final tris = <(gpu.BufferView, int)>[];
    final trisTranslucent = <(gpu.BufferView, int)>[];
    final lines = <double>[];
    const hlColor = ui.Color(0xFF4FA3FF);
    final planes = sectionPlanes(drawing, space);
    void line(List<Vec3> pts, ui.Color c) {
      for (var i = 1; i < pts.length; i++) {
        _vertex(lines, pts[i - 1], Vec3.zero, c);
        _vertex(lines, pts[i], Vec3.zero, c);
      }
    }

    void entity(Entity e, ui.Color? inherited, int depthLevel, [Entity? parent]) {
      if (depthLevel > 8 || !drawing.isVisible(e)) return;
      final hl = highlighted.contains(e.handle);
      final mat = drawing.materialOf(e, parent: parent);
      final rgb = mat?.diffuseRgb ?? drawing.effectiveColor(e).resolvedRgb;
      final opacity = (mat?.opacity ?? 1).clamp(0.0, 1.0);
      final c = inherited ??
          ui.Color.fromARGB((255 * opacity).round(), (rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
      final base = rgb == 0xFFFFFF ? c.withRed(0xC8).withGreen(0xCD).withBlue(0xD2) : c;
      Mesh3? mesh;
      List<List<Vec3>> meshEdges = const [];
      switch (e) {
        case Solid3dEntity():
          mesh = e.mesh;
          meshEdges = mesh.edges.isNotEmpty ? mesh.edges : mesh.featureEdges();
        case MeshEntity():
          mesh = e.mesh;
          meshEdges = e.displayEdges;
        case RegionEntity():
          final m = e.frame.toWorldMatrix;
          for (final l in e.loops) {
            line([for (final p in l.tessellate(view.pixelSize)) m.transform(p.toVec3())], hl ? hlColor : c);
          }
        case SectionPlaneEntity():
          final q = _meshTriangles(e.quadMesh, hl ? hlColor.withAlpha(60) : const ui.Color(0x2E4FA3FF));
          trisTranslucent.add((_upload(ctx, q.buffer.asByteData()), q.length ~/ _floatsPerVertex));
          line([...e.quadPoints, e.quadPoints.first], hl ? hlColor : const ui.Color(0xFF4FA3FF));
        case InsertEntity():
          for (final p in drawing.renderParts(e)) {
            entity(p, hl ? hlColor : null, depthLevel + 1, e);
          }
        default:
          final z = switch (e) { LwPolylineEntity(:final elevation) => elevation, CircleEntity(:final center) => center.z, ArcEntity(:final center) => center.z, _ => 0.0 };
          for (final cv in drawing.curvesOf(e)) {
            line([for (final p in cv.tessellate(view.pixelSize * 0.5)) p.toVec3(z)], hl ? hlColor : c);
          }
      }
      if (mesh != null) {
        final m = mesh;
        if (faces) {
          final shade = style == VisualStyle.hidden ? background : (hl ? ui.Color.lerp(base, hlColor, 0.35)! : base);
          final key = (m, shade.toARGB32());
          final vb = _vbCache[key] ??= () {
            final data = _meshTriangles(m, shade);
            return (_upload(ctx, data.buffer.asByteData()), data.length ~/ _floatsPerVertex);
          }();
          (shade.a < 1 ? trisTranslucent : tris).add(vb);
          // Section caps: the shader clips the walls; the cut face itself is
          // generated from the clip boundary.
          for (var i = 0; i < planes.length; i++) {
            final r = clipMesh(mesh, planes[i]);
            var cap = sectionCapMesh(r.capLoops, planes[i]);
            for (var j = 0; j < planes.length; j++) {
              if (cap != null && j != i) cap = clipMesh(cap, planes[j]).mesh;
            }
            if (cap != null && cap.triangleCount > 0) {
              final data = _meshTriangles(cap, shade);
              tris.add((_upload(ctx, data.buffer.asByteData()), data.length ~/ _floatsPerVertex));
            }
            for (final l in r.capLoops) {
              line([...l, l.first], base);
            }
          }
        }
        if (edges || hl) {
          final ec = hl ? hlColor : (faces && style != VisualStyle.hidden ? const ui.Color(0xFF101010) : base);
          for (final ed in meshEdges) {
            line(ed, ec);
          }
          if (!faces && planes.isNotEmpty) {
            for (final pl in planes) {
              for (final l in clipMesh(mesh, pl).capLoops) {
                line([...l, l.first], base);
              }
            }
          }
        }
      }
    }

    for (final e in drawing.entitiesOf(space ?? drawing.modelSpace)) {
      if (e is! ViewportEntity) entity(e, null, 0);
    }

    // Clip space: OpenGL-style z in [-1, 1] remapped to Impeller's [0, 1].
    final depthFix = Matrix4([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0.5, 0, 0, 0, 0.5, 1]);
    final mvp = depthFix * view.viewProjection;
    final light = (view.camera.direction + Vec3.unitZ * 0.6 + view.camera.screenAxes.$1 * 0.3).normalized;
    final host = ctx.createHostBuffer();
    gpu.BufferView frame(double bias) => host.emplace(Float32List.fromList([...mvp.m, bias, 0, 0, 0]).buffer.asByteData());
    // FragInfo: light, params (style, clip count), background, clip mat4
    // (columns are planes (nx, ny, nz, -n·o), up to 4).
    final clip = [
      for (var i = 0; i < 4; i++)
        i < planes.length
            ? [planes[i].normal.x, planes[i].normal.y, planes[i].normal.z, -planes[i].origin.dot(planes[i].normal)]
            : const [0.0, 0.0, 0.0, 1.0],
    ];
    gpu.BufferView frag(int s) => host.emplace(Float32List.fromList(
        [light.x, light.y, light.z, 0, s.toDouble(), planes.length.toDouble(), 0, 0, background.r, background.g, background.b, 1,
         for (final p in clip) ...p]).buffer.asByteData());

    final cb = ctx.createCommandBuffer();
    final pass = cb.createRenderPass(target)
      ..bindPipeline(pipeline)
      ..setDepthWriteEnable(true)
      ..setColorBlendEnable(true)
      ..setColorBlendEquation(gpu.ColorBlendEquation(
        sourceColorBlendFactor: gpu.BlendFactor.sourceAlpha,
        destinationColorBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
      ))
      ..setDepthCompareOperation(gpu.CompareFunction.lessEqual);
    final vSlot = pipeline.vertexShader.getUniformSlot('FrameInfo');
    final fSlot = pipeline.fragmentShader.getUniformSlot('FragInfo');
    final faceStyle = switch (style) { VisualStyle.hidden => 0, VisualStyle.conceptual => 2, _ => 1 };
    if (tris.isNotEmpty || trisTranslucent.isNotEmpty) {
      pass
        ..setPrimitiveType(gpu.PrimitiveType.triangle)
        ..bindUniform(vSlot, frame(0))
        ..bindUniform(fSlot, frag(faceStyle));
      for (final (v, n) in tris.followedBy(trisTranslucent)) {
        pass
          ..bindVertexBuffer(v)
          ..draw(n);
      }
    }
    if (lines.isNotEmpty) {
      final data = Float32List.fromList(lines);
      pass
        ..setPrimitiveType(gpu.PrimitiveType.line)
        ..bindUniform(vSlot, frame(faces ? 2e-4 : 0))
        ..bindUniform(fSlot, frag(0))
        ..bindVertexBuffer(_upload(ctx, data.buffer.asByteData()))
        ..draw(data.length ~/ _floatsPerVertex);
    }
    cb.submit();
    return color.asImage();
  }
}
