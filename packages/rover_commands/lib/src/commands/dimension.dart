import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../input_parser.dart';
import '../registry.dart';
import '../session.dart';

void registerDimensionCommands(CommandRegistry r) {
  for (final (name, body, desc) in [
    ('DIMLINEAR', dimLinear, 'Creates a horizontal, vertical, or rotated linear dimension'),
    ('DIMALIGNED', dimAligned, 'Creates an aligned linear dimension'),
    ('DIMRADIUS', dimRadius, 'Creates a radius dimension for a circle or arc'),
    ('DIMDIAMETER', dimDiameter, 'Creates a diameter dimension for a circle or arc'),
    ('DIMANGULAR', dimAngular, 'Creates an angular dimension'),
    ('DIMSTYLE', dimStyleCmd, 'Changes dimension style variables'),
  ]) {
    r.register(CommandDef(name, body, description: desc, group: 'Annotate'));
  }
}

List<Curve2> _preview(CommandContext ctx, DimensionEntity dim) {
  final d = dim.copyWith(measurement: dim.measure());
  return [for (final e in buildDimensionGeometry(d, ctx.drawing.dimStyle(d.style))) if (e is! PointEntity) ...e.outline];
}

/// Points are UCS-plane (u, v); the entity stores world coordinates.
DimensionEntity _base(CommandContext ctx, DimType type, Vec2 def, {Vec2? p13, Vec2? p14, Vec2? p15, double rotation = 0}) =>
    DimensionEntity(
      dimType: type,
      defPoint: ctx.fromUcs(def),
      textMid: ctx.fromUcs(def),
      style: ctx.drawing.currentDimStyle,
      rotation: rotation,
      p13: p13 == null ? null : ctx.fromUcs(p13),
      p14: p14 == null ? null : ctx.fromUcs(p14),
      p15: p15 == null ? null : ctx.fromUcs(p15),
      common: ctx.newCommon(),
    );

/// Extension line origins picked as points or from a selected line/arc,
/// in UCS-plane (u, v) coordinates.
Future<(Vec2, Vec2)?> _origins(CommandContext ctx) async {
  final r = await ctx.getPoint('Specify first extension line origin or <select object>');
  if (r is PointResult) {
    final a = r.point;
    final b = await ctx.point('Specify second extension line origin', base: a);
    return b == null ? null : (ctx.uv(a), ctx.uv(b));
  }
  if (r is! NoneResult) return null;
  final picked = await ctx.getEntity('Select object to dimension');
  if (picked == null) return null;
  return switch (picked.$1) {
    LineEntity(:final start, :final end) => (ctx.uv(start), ctx.uv(end)),
    ArcEntity(:final arc) => (ctx.uv(arc.start.toVec3()), ctx.uv(arc.end.toVec3())),
    _ => throw const CommandError('Select a line or arc.'),
  };
}

Future<void> dimLinear(CommandContext ctx) async {
  final o = await _origins(ctx);
  if (o == null) return;
  final (a, b) = o;
  double? fixed;
  var override = '';
  double autoRotation(Vec2 loc) {
    final box = BBox2.fromCorners(a, b);
    final outY = loc.y > box.maxY ? loc.y - box.maxY : (loc.y < box.minY ? box.minY - loc.y : 0.0);
    final outX = loc.x > box.maxX ? loc.x - box.maxX : (loc.x < box.minX ? box.minX - loc.x : 0.0);
    return outX > outY ? math.pi / 2 : 0;
  }

  DimensionEntity make(Vec2 loc) =>
      _base(ctx, DimType.linear, loc, p13: a, p14: b, rotation: fixed ?? autoRotation(loc)).copyWith(textOverride: override);
  while (true) {
    final r = await ctx.getPoint('Specify dimension line location',
        keywords: ['Text', 'Horizontal', 'Vertical', 'Rotated'], preview: (c) => _preview(ctx, make(ctx.uv(c))));
    switch (r) {
      case PointResult(:final point):
        ctx.add(make(ctx.uv(point)));
        return;
      case KeywordResult(keyword: 'Text'):
        override = await ctx.getString('Enter dimension text (<> = measured value)', defaultValue: '<>') ?? '';
        if (override == '<>') override = '';
      case KeywordResult(keyword: 'Horizontal'):
        fixed = 0;
      case KeywordResult(keyword: 'Vertical'):
        fixed = math.pi / 2;
      case KeywordResult(keyword: 'Rotated'):
        fixed = await ctx.getAngle('Specify angle of dimension line', defaultValue: '0') ?? fixed;
      default:
        return;
    }
  }
}

Future<void> dimAligned(CommandContext ctx) async {
  final o = await _origins(ctx);
  if (o == null) return;
  final (a, b) = o;
  var override = '';
  DimensionEntity make(Vec2 loc) => _base(ctx, DimType.aligned, loc, p13: a, p14: b).copyWith(textOverride: override);
  while (true) {
    final r = await ctx.getPoint('Specify dimension line location', keywords: ['Text'], preview: (c) => _preview(ctx, make(ctx.uv(c))));
    switch (r) {
      case PointResult(:final point):
        ctx.add(make(ctx.uv(point)));
        return;
      case KeywordResult():
        override = await ctx.getString('Enter dimension text (<> = measured value)', defaultValue: '<>') ?? '';
        if (override == '<>') override = '';
      default:
        return;
    }
  }
}

Future<(Vec2, double)?> _circle(CommandContext ctx, String what) async {
  final picked = await ctx.getEntity('Select arc or circle');
  if (picked == null) return null;
  return switch (picked.$1) {
    CircleEntity(:final center, :final radius) => (ctx.uv(center), radius),
    ArcEntity(:final center, :final radius) => (ctx.uv(center), radius),
    _ => throw CommandError('Select an arc or circle to $what.'),
  };
}

Future<void> dimRadius(CommandContext ctx) async {
  final c = await _circle(ctx, 'dimension');
  if (c == null) return;
  final (center, r) = c;
  DimensionEntity make(Vec2 loc) {
    final u = (loc - center).normalized == Vec2.zero ? Vec2.unitX : (loc - center).normalized;
    return _base(ctx, DimType.radius, center, p15: center + u * r).copyWith(textMid: ctx.fromUcs(loc), userText: true);
  }

  final loc = await ctx.point('Specify dimension line location', preview: (p) => _preview(ctx, make(ctx.uv(p))));
  if (loc != null) ctx.add(make(ctx.uv(loc)));
}

Future<void> dimDiameter(CommandContext ctx) async {
  final c = await _circle(ctx, 'dimension');
  if (c == null) return;
  final (center, r) = c;
  DimensionEntity make(Vec2 loc) {
    final u = (loc - center).normalized == Vec2.zero ? Vec2.unitX : (loc - center).normalized;
    return _base(ctx, DimType.diameter, center - u * r, p15: center + u * r).copyWith(textMid: ctx.fromUcs(loc), userText: true);
  }

  final loc = await ctx.point('Specify dimension line location', preview: (p) => _preview(ctx, make(ctx.uv(p))));
  if (loc != null) ctx.add(make(ctx.uv(loc)));
}

Future<void> dimAngular(CommandContext ctx) async {
  Vec2 vertex, p1, p2;
  final first = await ctx.getEntity('Select arc, circle, line, or <specify vertex>');
  if (first == null) {
    final v = await ctx.point('Specify angle vertex');
    if (v == null) return;
    final a = await ctx.point('Specify first angle endpoint', base: v);
    if (a == null) return;
    final b = await ctx.point('Specify second angle endpoint', base: v);
    if (b == null) return;
    (vertex, p1, p2) = (ctx.uv(v), ctx.uv(a), ctx.uv(b));
  } else {
    switch (first.$1) {
      case ArcEntity(:final arc):
        (vertex, p1, p2) = (ctx.uv(arc.center.toVec3()), ctx.uv(arc.start.toVec3()), ctx.uv(arc.end.toVec3()));
      case LineEntity(line: final l1):
        final second = await ctx.getEntity('Select second line');
        if (second == null) return;
        final e2 = second.$1;
        if (e2 is! LineEntity) throw const CommandError('Select a line.');
        final xs = intersectCurves(l1, e2.line, extendA: true, extendB: true);
        if (xs.isEmpty) throw const CommandError('Lines are parallel.');
        vertex = xs.first;
        // Use the picked side of each line.
        Vec2 side(Line2 l, Vec2 pick) {
          final foot = l.perpendicularFoot(pick);
          final far = l.a.distanceTo(vertex) > l.b.distanceTo(vertex) ? l.a : l.b;
          return (foot - vertex).dot(far - vertex) >= 0 ? far : vertex * 2 - far;
        }
        p1 = side(l1, first.$2);
        p2 = side(e2.line, second.$2);
      default:
        throw const CommandError('Select an arc or line.');
    }
  }
  DimensionEntity make(Vec2 loc) => _base(ctx, DimType.angular3p, loc, p13: p1, p14: p2, p15: vertex);
  final loc = await ctx.point('Specify dimension arc line location', preview: (p) => _preview(ctx, make(ctx.uv(p))));
  if (loc != null) ctx.add(make(ctx.uv(loc)));
}

/// Dimension variables changeable with DIMSTYLE (name → group code).
const dimVariables = {
  'DIMSCALE': 40, 'DIMASZ': 41, 'DIMEXO': 42, 'DIMEXE': 44, 'DIMTXT': 140, 'DIMCEN': 141, 'DIMGAP': 147,
  'DIMLFAC': 144, 'DIMRND': 45, 'DIMDEC': 271, 'DIMADEC': 179, 'DIMZIN': 78, 'DIMTAD': 77, 'DIMTIH': 73,
  'DIMTOH': 74, 'DIMCLRD': 176, 'DIMCLRE': 177, 'DIMCLRT': 178,
};

Future<void> dimStyleCmd(CommandContext ctx) async {
  final d = ctx.drawing;
  while (true) {
    final name = d.currentDimStyle;
    final rec = d.table(TableType.dimstyle)[name];
    final v = (await ctx.getString('Current dimension style: $name. Enter variable name, List, or DIMDSEP'))?.trim().toUpperCase();
    if (v == null || v.isEmpty) return;
    if (v == 'LIST' || v == 'L') {
      final st = d.dimStyle(name);
      ctx.message('DIMSCALE=${st.scale} DIMASZ=${st.arrowSize} DIMTXT=${st.textHeight} DIMGAP=${st.textGap} '
          'DIMEXO=${st.extOffset} DIMEXE=${st.extExtension} DIMDEC=${st.decimals} DIMTAD=${st.textAbove} DIMDSEP=${st.decimalSeparator}');
      continue;
    }
    final code = v == 'DIMDSEP' ? 278 : dimVariables[v];
    if (code == null || rec == null) {
      ctx.message('Unknown dimension variable "$v".');
      continue;
    }
    final value = await ctx.getString('Enter new value for $v');
    if (value == null || value.isEmpty) continue;
    final stored = code == 278 ? '${value.codeUnitAt(0)}' : (parseNumber(value)?.toString() ?? '');
    if (stored.isEmpty) {
      ctx.message('Invalid value.');
      continue;
    }
    final updated = GenericRecord(
        type: TableType.dimstyle, name: rec.name, flags: rec.flags, appData: rec.appData, xdata: rec.xdata,
        extra: setTag(rec.extra, code, stored));
    ctx.transaction((tx) {
      tx.putRecord(updated);
      // Regenerate dimensions that use this style.
      for (final e in d.allEntities.whereType<DimensionEntity>().toList()) {
        if (e.style.toUpperCase() == rec.key) tx.replace(e.copyWith());
      }
    });
  }
}
