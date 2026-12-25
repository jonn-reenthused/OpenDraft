import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../registry.dart';
import '../session.dart';

void registerHatchCommands(CommandRegistry r) {
  r.register(const CommandDef('HATCH', hatch, description: 'Fills an enclosed area with a hatch pattern or solid fill', group: 'Draw'));
}

String _pattern = 'ANSI31';
double _scale = 1;
double _angle = 0;

/// Closed loops for a selected object, or empty if it is not closed.
List<Polyline2> loopsOf(Entity e) => switch (e) {
      CircleEntity(:final center, :final radius) => [
          Polyline2([PolyVertex(center.xy + Vec2(radius, 0), 1), PolyVertex(center.xy - Vec2(radius, 0), 1)], closed: true),
        ],
      LwPolylineEntity(:final closed) when closed && e.vertices.length >= 3 => [e.polyline],
      EllipseEntity(:final ellipse) when ellipse.isFull =>
        [Polyline2.fromPoints(ellipse.tessellate(ellipse.majorAxis.length * 1e-5)..removeLast(), closed: true)],
      SplineEntity() when e.curves.isNotEmpty && e.curves.first.isClosed => [
          Polyline2.fromPoints(e.curves.first.tessellate((e.bbox.width + e.bbox.height) * 1e-4)..removeLast(), closed: true),
        ],
      _ => const [],
    };

/// Finds the boundary around [p] from visible geometry, searching outward.
List<Polyline2>? detectBoundary(Drawing d, Vec2 p, {Handle? space}) {
  final ext = d.extentsOf(space ?? d.modelSpace);
  if (ext.isEmpty) return null;
  var r = (ext.width + ext.height) / 50;
  while (true) {
    final box = BBox2.around(p, r);
    final curves = [
      for (final e in d.query(box, space: space))
        if (d.isVisible(e) && e is! HatchEntity && e is! TextLikeEntity && e is! MTextEntity && e is! DimensionEntity) ...d.curvesOf(e)
    ];
    final found = findBoundary(curves, p);
    if (found != null && box.containsBox(found.first.bbox.inflate(r * 1e-6))) return found;
    if (box.containsBox(ext)) return found;
    r *= 3;
  }
}

Future<void> hatch(CommandContext ctx) async {
  final d = ctx.drawing;
  final loops = <Polyline2>[];
  while (true) {
    final r = await ctx.getPoint(
      'Pattern: $_pattern  Scale: $_scale  Angle: ${radToDeg(_angle).toStringAsFixed(0)}°. Pick internal point',
      keywords: ['Select', 'Pattern', 'Scale', 'Angle', 'Undo'],
      preview: (_) => loops,
    );
    switch (r) {
      case PointResult(:final point):
        final b = detectBoundary(d, ctx.uv(point), space: ctx.session.space);
        if (b == null) {
          ctx.message('Valid hatch boundary not found.');
        } else {
          loops.addAll(b);
          ctx.message('Boundary found${b.length > 1 ? ' with ${b.length - 1} island(s)' : ''}.');
        }
      case KeywordResult(keyword: 'Select'):
        final sel = await ctx.getSelection(usePickfirst: false);
        final found = [for (final e in sel) ...loopsOf(e)];
        if (found.isEmpty) ctx.message('No closed objects selected.');
        loops.addAll(found);
      case KeywordResult(keyword: 'Pattern'):
        final names = HatchPattern.builtins.keys.toList();
        final p = await ctx.getString('Enter pattern name (${names.join(', ')})', defaultValue: _pattern);
        if (p != null && HatchPattern.builtins.containsKey(p.toUpperCase())) {
          _pattern = p.toUpperCase();
        } else if (p != null) {
          ctx.message('Unknown pattern "$p".');
        }
      case KeywordResult(keyword: 'Scale'):
        final s = await ctx.getNumber('Specify pattern scale', defaultValue: '$_scale');
        if (s != null && s > 0) _scale = s;
      case KeywordResult(keyword: 'Angle'):
        _angle = await ctx.getAngle('Specify pattern angle', defaultValue: '${radToDeg(_angle)}') ?? _angle;
      case KeywordResult(keyword: 'Undo'):
        if (loops.isNotEmpty) loops.removeLast();
      default:
        if (loops.isEmpty) return;
        final h = HatchEntity.withPattern(loops, _pattern, scale: _scale, angle: _angle, common: ctx.newCommon());
        if (!h.solid && h.patternSegments() == null) {
          ctx.message('Hatch pattern is very dense; consider a larger scale.');
        }
        ctx.add(h);
        return;
    }
  }
}
