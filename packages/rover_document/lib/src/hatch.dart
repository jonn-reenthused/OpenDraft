import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

import 'entity.dart';

/// One family of parallel pattern lines, in world units.
class HatchPatternLine {
  /// Line direction (radians).
  final double angle;
  final Vec2 base;

  /// Offset between successive lines (world vector).
  final Vec2 offset;

  /// Dash pattern: positive dash, negative gap, zero dot. Empty = solid.
  final List<double> dashes;
  const HatchPatternLine(this.angle, this.base, this.offset, [this.dashes = const []]);

  HatchPatternLine transform(Matrix3 m) {
    final dir = m.transformVector(Vec2.polar(1, angle));
    final s = m.uniformScale;
    return HatchPatternLine(normalizeAngle(dir.angle), m.transform(base), m.transformVector(offset),
        [for (final d in dashes) d * s]);
  }
}

/// A pattern definition in `.pat` form (offsets in the line's own frame).
class HatchPattern {
  final String name;
  final String description;

  /// Each entry: angle (deg), origin x, origin y, delta-x, delta-y, dashes.
  final List<(double, double, double, double, double, List<double>)> lines;
  const HatchPattern(this.name, this.description, this.lines);

  bool get isSolid => lines.isEmpty;

  /// Pattern lines in world units for [scale] and [angle] (radians).
  List<HatchPatternLine> worldLines(double scale, double angle) => [
        for (final (a, x, y, dx, dy, dashes) in lines)
          HatchPatternLine(
            normalizeAngle(degToRad(a) + angle),
            Vec2(x, y).rotate(angle) * scale,
            Vec2(dx, dy).rotate(degToRad(a) + angle) * scale,
            [for (final d in dashes) d * scale],
          ),
      ];

  /// Built-in patterns (acadiso.pat values, millimetres).
  static const builtins = <String, HatchPattern>{
    'SOLID': HatchPattern('SOLID', 'Solid fill', []),
    'ANSI31': HatchPattern('ANSI31', 'ANSI Iron, Brick, Stone masonry', [(45, 0, 0, 0, 3.175, [])]),
    'ANSI32': HatchPattern('ANSI32', 'ANSI Steel', [(45, 0, 0, 0, 9.525, []), (45, 4.490128, 0, 0, 9.525, [])]),
    'ANSI37': HatchPattern('ANSI37', 'ANSI Lead, Zinc, Magnesium, Sound/Heat/Elec Insulation', [
      (45, 0, 0, 0, 3.175, []),
      (135, 0, 0, 0, 3.175, []),
    ]),
    'ANSI38': HatchPattern('ANSI38', 'ANSI Aluminum', [
      (45, 0, 0, 0, 3.175, []),
      (135, 0, 0, 6.35, 3.175, [7.9375, -4.7625]),
    ]),
    'LINE': HatchPattern('LINE', 'Parallel horizontal lines', [(0, 0, 0, 0, 3.175, [])]),
    'NET': HatchPattern('NET', 'Horizontal / vertical grid', [(0, 0, 0, 0, 3.175, []), (90, 0, 0, 0, 3.175, [])]),
    'DOTS': HatchPattern('DOTS', 'Series of dots', [(0, 0, 0, 0.79375, 1.5875, [0, -1.5875])]),
    'BRICK': HatchPattern('BRICK', 'Brick or masonry-type surface', [
      (0, 0, 0, 0, 6.35, []),
      (90, 0, 0, 6.35, 6.35, [6.35, -6.35]),
      (90, 3.175, 0, 6.35, 6.35, [-6.35, 6.35]),
    ]),
    'CROSS': HatchPattern('CROSS', 'A series of crosses', [
      (0, 0, 0, 6.35, 6.35, [3.175, -9.525]),
      (90, 1.5875, -1.5875, 6.35, 6.35, [3.175, -9.525]),
    ]),
  };
}

/// A hatch or solid fill bounded by closed loops (filled even-odd).
class HatchEntity extends Entity {
  final List<Polyline2> loops;
  final String pattern;
  final bool solid;
  final double patternAngle;
  final double patternScale;

  /// Pattern type (DXF 76): 0 user-defined, 1 predefined, 2 custom.
  final int patternType;

  /// Hatch style (DXF 75): 0 normal, 1 outer, 2 ignore.
  final int style;
  final List<HatchPatternLine> patternLines;
  final double elevation;

  HatchEntity({
    required List<Polyline2> loops,
    this.pattern = 'SOLID',
    this.solid = true,
    this.patternAngle = 0,
    this.patternScale = 1,
    this.patternType = 1,
    this.style = 0,
    List<HatchPatternLine> patternLines = const [],
    this.elevation = 0,
    EntityCommon common = const EntityCommon(),
  })  : loops = List.unmodifiable(loops),
        patternLines = List.unmodifiable(patternLines),
        super(common);

  /// A hatch using a built-in pattern.
  factory HatchEntity.withPattern(List<Polyline2> loops, String name,
      {double scale = 1, double angle = 0, EntityCommon common = const EntityCommon()}) {
    final p = HatchPattern.builtins[name.toUpperCase()] ?? HatchPattern.builtins['ANSI31']!;
    return HatchEntity(
      loops: loops,
      pattern: p.name,
      solid: p.isSolid,
      patternAngle: angle,
      patternScale: scale,
      patternLines: p.worldLines(scale, angle),
      common: common,
    );
  }

  HatchEntity copyWith({List<Polyline2>? loops, List<HatchPatternLine>? patternLines, double? patternAngle, double? patternScale, double? elevation, EntityCommon? common}) =>
      HatchEntity(
        loops: loops ?? this.loops,
        pattern: pattern,
        solid: solid,
        patternAngle: patternAngle ?? this.patternAngle,
        patternScale: patternScale ?? this.patternScale,
        patternType: patternType,
        style: style,
        patternLines: patternLines ?? this.patternLines,
        elevation: elevation ?? this.elevation,
        common: common ?? this.common,
      );

  @override
  String get dxfType => 'HATCH';
  @override
  HatchEntity withCommon(EntityCommon common) => copyWith(common: common);
  @override
  List<Curve2> get curves => const [];
  @override
  HatchEntity translate3(Vec3 delta) => copyWith(elevation: elevation + delta.z);
  @override
  List<Curve2> get outline => loops;
  @override
  BBox2 get bbox => loops.fold(BBox2.empty, (b, l) => b.union(l.bbox));

  /// Area enclosed (even-odd, assuming islands are nested inside loop 0).
  double get area {
    if (loops.isEmpty) return 0;
    var a = loops.first.signedArea.abs();
    for (final l in loops.skip(1)) {
      a -= l.signedArea.abs();
    }
    return a;
  }

  bool contains(Vec2 p) {
    var inside = false;
    for (final l in loops) {
      if (curveContains(l, p)) inside = !inside;
    }
    return inside;
  }

  @override
  HatchEntity transform(Matrix3 m) {
    final dir = m.transformVector(Vec2.polar(1, patternAngle));
    return copyWith(
      loops: [for (final l in loops) l.transform(m)],
      patternLines: [for (final p in patternLines) p.transform(m)],
      patternAngle: normalizeAngle(dir.angle),
      patternScale: patternScale * m.uniformScale,
    );
  }

  @override
  List<Vec2> get gripPoints => loops.isEmpty ? const [] : [bbox.center];
  @override
  Entity? moveGrip(int index, Vec2 to) => transform(Matrix3.translation(to - bbox.center));

  /// Unclipped pattern segments covering the hatch's bounding box, or `null`
  /// if more than [maxSegments] would be needed (too dense to draw).
  List<Line2>? patternSegments({int maxSegments = 50000}) {
    if (solid || loops.isEmpty) return const [];
    final box = bbox;
    final corners = [box.min, Vec2(box.maxX, box.minY), box.max, Vec2(box.minX, box.maxY)];
    final out = <Line2>[];
    for (final pl in patternLines) {
      final u = Vec2.polar(1, pl.angle), n = u.perp;
      final spacing = pl.offset.dot(n);
      if (spacing.abs() < 1e-12) continue;
      final ts = [for (final c in corners) (c - pl.base).dot(n) / spacing];
      final k0 = ts.reduce(math.min).floor(), k1 = ts.reduce(math.max).ceil();
      if ((k1 - k0) > maxSegments) return null;
      final total = pl.dashes.fold(0.0, (s, d) => s + d.abs());
      for (var k = k0; k <= k1; k++) {
        final origin = pl.base + pl.offset * k.toDouble();
        final us = [for (final c in corners) (c - origin).dot(u)];
        final umin = us.reduce(math.min), umax = us.reduce(math.max);
        if (pl.dashes.isEmpty || total <= 0) {
          out.add(Line2(origin + u * umin, origin + u * umax));
        } else {
          var pos = (umin / total).floor() * total;
          if ((umax - pos) / total * pl.dashes.length > maxSegments) return null;
          var i = 0;
          while (pos < umax) {
            final d = pl.dashes[i % pl.dashes.length];
            final len = d.abs();
            if (d >= 0) {
              final end = pos + math.max(len, total * 1e-3);
              if (end > umin) out.add(Line2(origin + u * pos, origin + u * end));
            }
            pos += len;
            i++;
            if (len == 0 && d < 0) break;
          }
        }
        if (out.length > maxSegments) return null;
      }
    }
    return out;
  }

  @override
  Map<String, String> describe() => {
        'pattern': pattern,
        'scale': patternScale.toStringAsFixed(4),
        'angle': '${radToDeg(patternAngle).toStringAsFixed(2)}°',
        'loops': '${loops.length}',
        'area': area.toStringAsFixed(4),
      };
}
