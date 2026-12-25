import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../entity_utils.dart';
import '../registry.dart';
import '../session.dart';

void registerDrawCommands(CommandRegistry r) {
  for (final (name, body, desc) in [
    ('LINE', line, 'Creates straight line segments'),
    ('PLINE', pline, 'Creates a polyline with line and arc segments'),
    ('CIRCLE', circle, 'Creates a circle'),
    ('ARC', arc, 'Creates an arc'),
    ('RECTANG', rectang, 'Creates a rectangular polyline'),
    ('ELLIPSE', ellipse, 'Creates an ellipse'),
    ('POINT', point, 'Creates a point object'),
  ]) {
    r.register(CommandDef(name, body, description: desc, group: 'Draw'));
  }
}

Future<void> line(CommandContext ctx) async {
  final first = await ctx.point('Specify first point');
  if (first == null) return;
  final pts = [first];
  final created = <Handle>[];
  while (true) {
    final r = await ctx.getPoint('Specify next point',
        base: pts.last,
        keywords: [if (created.length >= 2) 'Close', if (created.isNotEmpty) 'Undo'],
        preview: (c) => ctx.previewFromUcs([Line2(ctx.uv(pts.last), ctx.uv(c))]));
    switch (r) {
      case PointResult(:final point):
        if (point.equals(pts.last)) continue;
        created.add(ctx.add(LineEntity(pts.last, point, ctx.newCommon())).handle);
        pts.add(point);
      case KeywordResult(keyword: 'Undo'):
        ctx.transaction((tx) => tx.erase(created.removeLast()));
        pts.removeLast();
      case KeywordResult(keyword: 'Close'):
        ctx.add(LineEntity(pts.last, pts.first, ctx.newCommon()));
        return;
      default:
        return;
    }
  }
}

/// Bulge for an arc leaving [from] with tangent direction [tangent] and ending
/// at [to].
double _tangentBulge(Vec2 from, Vec2 tangent, Vec2 to) {
  final chord = to - from;
  if (chord.length < 1e-12) return 0;
  final half = math.atan2(tangent.cross(chord), tangent.dot(chord));
  return math.tan(half / 2);
}

Future<void> pline(CommandContext ctx) async {
  final start = await ctx.point('Specify start point');
  if (start == null) return;
  final verts = <PolyVertex>[PolyVertex(ctx.uv(start))];
  var arcMode = false;

  Vec2 endTangent() {
    if (verts.length < 2) return Vec2.unitX;
    final pl = Polyline2(verts);
    return pl.tangentAt(1);
  }

  List<PolyVertex> withNext(Vec3 c) {
    final vs = List.of(verts);
    final last = vs.removeLast();
    final b = arcMode ? _tangentBulge(last.point, endTangent(), ctx.uv(c)) : 0.0;
    return [...vs, PolyVertex(last.point, b), PolyVertex(ctx.uv(c))];
  }

  Polyline2 worldPolyline(List<PolyVertex> vs, {bool closed = false}) => Polyline2(
      [for (final v in vs) PolyVertex(ctx.fromUcs(v.point).xy, v.bulge)], closed: closed);

  void finish({bool closed = false}) {
    if (verts.length < 2) return;
    final vs = List.of(verts);
    if (closed && arcMode) {
      final last = vs.removeLast();
      vs.add(PolyVertex(last.point, _tangentBulge(last.point, endTangent(), vs.first.point)));
    }
    ctx.add(LwPolylineEntity.fromPolyline(worldPolyline(vs, closed: closed),
        common: ctx.newCommon(), elevation: ctx.fromUcs(vs.first.point).z));
  }

  while (true) {
    final kws = [
      arcMode ? 'Line' : 'Arc',
      if (!arcMode && verts.length >= 2) 'Length',
      if (verts.length >= 3) 'Close',
      if (verts.length >= 2) 'Undo',
    ];
    final r = await ctx.getPoint(arcMode ? 'Specify endpoint of arc' : 'Specify next point',
        base: ctx.fromUcs(verts.last.point), keywords: kws,
        preview: (c) => [worldPolyline(withNext(c))]);
    switch (r) {
      case PointResult(:final point):
        if (ctx.uv(point).equals(verts.last.point)) continue;
        final next = withNext(point);
        verts
          ..clear()
          ..addAll(next);
      case KeywordResult(keyword: 'Arc'):
        arcMode = true;
      case KeywordResult(keyword: 'Length'):
        final last = ctx.fromUcs(verts.last.point);
        final len = await ctx.getDistance('Specify length of line', base: last);
        if (len == null) continue;
        if (len <= 0) {
          ctx.message('Length must be positive.');
          continue;
        }
        verts.add(PolyVertex(verts.last.point + endTangent() * len));
      case KeywordResult(keyword: 'Line'):
        arcMode = false;
      case KeywordResult(keyword: 'Undo'):
        verts.removeLast();
        verts[verts.length - 1] = PolyVertex(verts.last.point);
      case KeywordResult(keyword: 'Close'):
        finish(closed: true);
        return;
      default:
        finish();
        return;
    }
  }
}

Future<void> circle(CommandContext ctx) async {
  final r = await ctx.getPoint('Specify center point for circle', keywords: ['3P', '2P', 'Ttr']);
  Circle2? c;
  switch (r) {
    case PointResult(point: final center):
      final uc = ctx.uv(center);
      final rr = await ctx.getDistanceOrKeyword('Specify radius of circle',
          base: center, keywords: ['Diameter'], preview: (p) => ctx.previewFromUcs([Circle2(uc, ctx.uv(p).distanceTo(uc))]));
      switch (rr) {
        case ValueResult(:final value):
          c = Circle2(uc, value);
        case KeywordResult():
          final d = await ctx.getDistance('Specify diameter of circle',
              base: center, preview: (p) => ctx.previewFromUcs([Circle2(uc, ctx.uv(p).distanceTo(uc) / 2)]));
          if (d != null) c = Circle2(uc, d / 2);
        default:
          return;
      }
    case KeywordResult(keyword: '3P'):
      final a = await ctx.point('Specify first point on circle');
      if (a == null) return;
      final b = await ctx.point('Specify second point on circle', base: a);
      if (b == null) return;
      final p3 = await ctx.point('Specify third point on circle',
          preview: (p) => ctx.previewFromUcs([?circleFrom3Points(ctx.uv(a), ctx.uv(b), ctx.uv(p))]));
      if (p3 == null) return;
      c = circleFrom3Points(ctx.uv(a), ctx.uv(b), ctx.uv(p3));
      if (c == null) throw const CommandError('Points are collinear.');
    case KeywordResult(keyword: '2P'):
      final a = await ctx.point("Specify first end point of circle's diameter");
      if (a == null) return;
      final b = await ctx.point("Specify second end point of circle's diameter",
          base: a, preview: (p) => ctx.previewFromUcs([circleFrom2Points(ctx.uv(a), ctx.uv(p))]));
      if (b == null) return;
      c = circleFrom2Points(ctx.uv(a), ctx.uv(b));
    case KeywordResult(keyword: 'Ttr'):
      final t1 = await ctx.getEntity('Specify point on object for first tangent of circle');
      if (t1 == null) return;
      final t2 = await ctx.getEntity('Specify point on object for second tangent of circle');
      if (t2 == null) return;
      final radius = await ctx.getDistance('Specify radius of circle');
      if (radius == null) return;
      final c1 = primaryCurve(t1.$1), c2 = primaryCurve(t2.$1);
      if (c1 == null || c2 == null) throw const CommandError('Objects must be lines, arcs, or circles.');
      c = circleTangentTangentRadius(c1, t1.$2, c2, t2.$2, radius);
      if (c == null) throw const CommandError('Circle does not exist.');
    default:
      return;
  }
  if (c != null && c.radius > 0) ctx.add(CircleEntity(ctx.fromUcs(c.center), c.radius, ctx.newCommon()));
}

Future<void> arc(CommandContext ctx) async {
  final r = await ctx.getPoint('Specify start point of arc', keywords: ['Center']);
  Arc2? a;
  switch (r) {
    case PointResult(point: final start):
      final r2 = await ctx.getPoint('Specify second point of arc', base: start, keywords: ['Center']);
      switch (r2) {
        case PointResult(point: final mid):
          final end = await ctx.point('Specify end point of arc',
              preview: (p) => ctx.previewFromUcs([?arcFrom3Points(ctx.uv(start), ctx.uv(mid), ctx.uv(p))]));
          if (end == null) return;
          a = arcFrom3Points(ctx.uv(start), ctx.uv(mid), ctx.uv(end));
          if (a == null) throw const CommandError('Points are collinear.');
        case KeywordResult():
          final center = await ctx.point('Specify center point of arc');
          if (center == null) return;
          final end = await ctx.point('Specify end point of arc',
              base: center, preview: (p) => ctx.previewFromUcs([arcFromStartCenterEnd(ctx.uv(start), ctx.uv(center), ctx.uv(p))]));
          if (end == null) return;
          a = arcFromStartCenterEnd(ctx.uv(start), ctx.uv(center), ctx.uv(end));
        default:
          return;
      }
    case KeywordResult():
      final center = await ctx.point('Specify center point of arc');
      if (center == null) return;
      final start = await ctx.point('Specify start point of arc', base: center);
      if (start == null) return;
      final end = await ctx.point('Specify end point of arc',
          base: center, preview: (p) => ctx.previewFromUcs([arcFromStartCenterEnd(ctx.uv(start), ctx.uv(center), ctx.uv(p))]));
      if (end == null) return;
      a = arcFromStartCenterEnd(ctx.uv(start), ctx.uv(center), ctx.uv(end));
    default:
      return;
  }
  ctx.add(ArcEntity.fromArc(a.transform(ctx.ucsToWorldXY), ctx.newCommon(), ctx.fromUcs(a.center).z));
}

Polyline2 _rect(Vec2 a, Vec2 b) =>
    Polyline2.fromPoints([a, Vec2(b.x, a.y), b, Vec2(a.x, b.y)], closed: true);

Future<void> rectang(CommandContext ctx) async {
  final a = await ctx.point('Specify first corner point');
  if (a == null) return;
  final ua = ctx.uv(a);
  final r = await ctx.getPoint('Specify other corner point or [Dimensions]',
      base: a, keywords: ['Dimensions'], preview: (p) => ctx.previewFromUcs([_rect(ua, ctx.uv(p))]));
  Vec2 ub;
  switch (r) {
    case PointResult(:final point):
      ub = ctx.uv(point);
    case KeywordResult():
      final len = (await ctx.getDistance('Specify length for rectangles', base: a))?.abs();
      if (len == null || len == 0) return;
      final wid = (await ctx.getDistance('Specify width for rectangles', base: a))?.abs();
      if (wid == null || wid == 0) return;
      Vec2 corner(Vec2 towards) =>
          ua + Vec2(towards.x < ua.x ? -len : len, towards.y < ua.y ? -wid : wid);
      final c = await ctx.point('Specify other corner point',
          preview: (p) => ctx.previewFromUcs([_rect(ua, corner(ctx.uv(p)))]));
      if (c == null) return;
      ub = corner(ctx.uv(c));
    default:
      return;
  }
  if ((ub.x - ua.x).abs() < 1e-12 || (ub.y - ua.y).abs() < 1e-12) {
    throw const CommandError('Rectangle has zero width or height.');
  }
  ctx.add(LwPolylineEntity.fromPolyline(_rect(ua, ub).transform(ctx.ucsToWorldXY),
      common: ctx.newCommon(), elevation: a.z));
}

Future<void> ellipse(CommandContext ctx) async {
  final r = await ctx.getPoint('Specify axis endpoint of ellipse', keywords: ['Center']);
  Vec2 center, axisEnd;
  var elevation = 0.0;
  switch (r) {
    case PointResult(point: final p1):
      final p2 = await ctx.point('Specify other endpoint of axis', base: p1, preview: (p) => ctx.previewFromUcs([Line2(ctx.uv(p1), ctx.uv(p))]));
      if (p2 == null) return;
      center = ctx.uv(p1).midpoint(ctx.uv(p2));
      axisEnd = ctx.uv(p2);
      elevation = ctx.fromUcs(center).z;
    case KeywordResult():
      final c = await ctx.point('Specify center of ellipse');
      if (c == null) return;
      final e = await ctx.point('Specify endpoint of axis', base: c, preview: (p) => ctx.previewFromUcs([Line2(ctx.uv(c), ctx.uv(p))]));
      if (e == null) return;
      center = ctx.uv(c);
      axisEnd = ctx.uv(e);
      elevation = c.z;
    default:
      return;
  }
  final axis = axisEnd - center;
  Ellipse2 make(double other) {
    final o = other.abs();
    return o > axis.length
        ? Ellipse2(center, axis.perp.normalized * o, axis.length / o)
        : Ellipse2(center, axis, o / axis.length);
  }

  final d = await ctx.getDistance('Specify distance to other axis',
      base: ctx.fromUcs(center), preview: (p) => ctx.previewFromUcs([make(ctx.uv(p).distanceTo(center))]));
  if (d == null || d <= 0) return;
  ctx.add(EllipseEntity.fromEllipse(make(d).transform(ctx.ucsToWorldXY), ctx.newCommon(), elevation));
}

Future<void> point(CommandContext ctx) async {
  while (true) {
    final p = await ctx.point('Specify a point');
    if (p == null) return;
    ctx.add(PointEntity(p, ctx.newCommon()));
  }
}
