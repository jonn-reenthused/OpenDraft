import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'model.dart';

/// Degrees of freedom of an entity as a flat list of doubles.
List<double>? entityDofs(Entity e) => switch (e) {
      LineEntity(:final start, :final end) => [start.x, start.y, end.x, end.y],
      CircleEntity(:final center, :final radius) => [center.x, center.y, radius],
      ArcEntity(:final center, :final radius, :final startAngle, :final endAngle) => [center.x, center.y, radius, startAngle, endAngle],
      PointEntity(:final location) => [location.x, location.y],
      LwPolylineEntity(:final vertices) => [for (final v in vertices) ...[v.point.x, v.point.y]],
      _ => null,
    };

/// [e] rebuilt from [dofs].
Entity withDofs(Entity e, List<double> x) => switch (e) {
      LineEntity() => LineEntity(Vec3(x[0], x[1], e.start.z), Vec3(x[2], x[3], e.end.z), e.common),
      CircleEntity() => CircleEntity(Vec3(x[0], x[1], e.center.z), x[2].abs(), e.common),
      ArcEntity() => ArcEntity(Vec3(x[0], x[1], e.center.z), x[2].abs(), normalizeAngle(x[3]), normalizeAngle(x[4]), e.common),
      PointEntity() => PointEntity(Vec3(x[0], x[1], e.location.z), e.common),
      LwPolylineEntity() => e.copyWith(vertices: [
          for (var i = 0; i < e.vertices.length; i++) e.vertices[i].copyWith(point: Vec2(x[2 * i], x[2 * i + 1]))
        ]),
      _ => e,
    };

/// Reads points and curves of referenced entities from a DOF vector.
class Geometry {
  final Map<Handle, Entity> entities;
  final Map<Handle, int> offsets;
  final List<double> x;
  const Geometry(this.entities, this.offsets, this.x);

  double _v(Handle h, int i) => x[offsets[h]! + i];

  bool supports(Ref r) => entities.containsKey(r.handle) && (point(r) != null || line(r) != null || circle(r) != null);

  Vec2? point(Ref r) {
    final e = entities[r.handle];
    if (e == null) return null;
    final h = r.handle;
    switch (e) {
      case LineEntity():
        final a = Vec2(_v(h, 0), _v(h, 1)), b = Vec2(_v(h, 2), _v(h, 3));
        return switch (r.part) { 'start' => a, 'end' => b, 'mid' => a.midpoint(b), _ => null };
      case CircleEntity():
        return r.part == 'center' ? Vec2(_v(h, 0), _v(h, 1)) : null;
      case ArcEntity():
        final c = Vec2(_v(h, 0), _v(h, 1)), rad = _v(h, 2);
        return switch (r.part) {
          'center' => c,
          'start' => c + Vec2.polar(rad, _v(h, 3)),
          'end' => c + Vec2.polar(rad, _v(h, 4)),
          'mid' => c + Vec2.polar(rad, _v(h, 3) + ccwSweep(_v(h, 3), _v(h, 4)) / 2),
          _ => null,
        };
      case PointEntity():
        return r.part == 'point' ? Vec2(_v(h, 0), _v(h, 1)) : null;
      case LwPolylineEntity():
        if (r.part.startsWith('vertex:')) {
          final i = int.parse(r.part.substring(7));
          if (i < 0 || i >= e.vertices.length) return null;
          return Vec2(_v(h, 2 * i), _v(h, 2 * i + 1));
        }
        return null;
      default:
        return null;
    }
  }

  /// A line (two points) for line entities and polyline segments.
  (Vec2, Vec2)? line(Ref r) {
    final e = entities[r.handle];
    final h = r.handle;
    if (e is LineEntity && r.part == 'curve') return (Vec2(_v(h, 0), _v(h, 1)), Vec2(_v(h, 2), _v(h, 3)));
    if (e is LwPolylineEntity && r.part.startsWith('seg:')) {
      final i = int.parse(r.part.substring(4));
      final n = e.vertices.length;
      if (i < 0 || i >= (e.closed ? n : n - 1)) return null;
      final j = (i + 1) % n;
      return (Vec2(_v(h, 2 * i), _v(h, 2 * i + 1)), Vec2(_v(h, 2 * j), _v(h, 2 * j + 1)));
    }
    return null;
  }

  (Vec2, double)? circle(Ref r) {
    final e = entities[r.handle];
    if ((e is CircleEntity || e is ArcEntity) && (r.part == 'curve' || r.part == 'center')) {
      return (Vec2(_v(r.handle, 0), _v(r.handle, 1)), _v(r.handle, 2));
    }
    return null;
  }

  /// Endpoints of a line ref, or the point itself.
  List<Vec2>? points(Ref r) {
    final p = point(r);
    if (p != null) return [p];
    final l = line(r);
    return l == null ? null : [l.$1, l.$2];
  }
}

double _signedAngle(Vec2 a, Vec2 b) => math.atan2(a.cross(b), a.dot(b));

/// Residuals of [c] (zero when satisfied). Returns `null` if [c] does not
/// apply to the referenced geometry.
List<double>? residuals(Constraint c, Geometry g, Map<String, double> params) {
  final r = c.refs;
  double value() {
    final v = params[c.name] ?? (c.data['value'] as num?)?.toDouble() ?? 0;
    return v;
  }

  switch (c.type) {
    case ConstraintType.coincident:
      final a = g.point(r[0]), b = g.point(r[1]);
      if (a == null || b == null) return null;
      return [b.x - a.x, b.y - a.y];
    case ConstraintType.pointOnCurve:
      final p = g.point(r[0]);
      if (p == null) return null;
      final l = g.line(r[1]);
      if (l != null) {
        final d = l.$2 - l.$1;
        final len = d.length;
        return len < 1e-12 ? [0] : [d.cross(p - l.$1) / len];
      }
      final ci = g.circle(r[1]);
      return ci == null ? null : [p.distanceTo(ci.$1) - ci.$2];
    case ConstraintType.horizontal || ConstraintType.vertical:
      final pts = r.length == 2 ? [g.point(r[0]), g.point(r[1])] : g.points(r[0]);
      if (pts == null || pts.length != 2 || pts.contains(null)) return null;
      final d = pts[1]! - pts[0]!;
      return [c.type == ConstraintType.horizontal ? d.y : d.x];
    case ConstraintType.parallel || ConstraintType.perpendicular || ConstraintType.collinear:
      final l1 = g.line(r[0]), l2 = g.line(r[1]);
      if (l1 == null || l2 == null) return null;
      final u1 = (l1.$2 - l1.$1).normalized, u2 = (l2.$2 - l2.$1).normalized;
      if (c.type == ConstraintType.perpendicular) return [u1.dot(u2)];
      if (c.type == ConstraintType.parallel) return [u1.cross(u2)];
      return [u1.cross(u2), u1.cross(l2.$1 - l1.$1)];
    case ConstraintType.tangent:
      final l = g.line(r[0]) ?? g.line(r[1]);
      final c1 = g.circle(r[0]), c2 = g.circle(r[1]);
      if (l != null && (c1 ?? c2) != null) {
        final ci = (c1 ?? c2)!;
        final d = l.$2 - l.$1;
        return [d.cross(ci.$1 - l.$1).abs() / math.max(d.length, 1e-12) - ci.$2];
      }
      if (c1 != null && c2 != null) {
        final dist = c1.$1.distanceTo(c2.$1);
        return [c.data['internal'] == true ? dist - (c1.$2 - c2.$2).abs() : dist - (c1.$2 + c2.$2)];
      }
      return null;
    case ConstraintType.concentric:
      final c1 = g.circle(r[0]), c2 = g.circle(r[1]);
      if (c1 == null || c2 == null) return null;
      return [c2.$1.x - c1.$1.x, c2.$1.y - c1.$1.y];
    case ConstraintType.equal:
      final l1 = g.line(r[0]), l2 = g.line(r[1]);
      if (l1 != null && l2 != null) return [l1.$1.distanceTo(l1.$2) - l2.$1.distanceTo(l2.$2)];
      final c1 = g.circle(r[0]), c2 = g.circle(r[1]);
      if (c1 != null && c2 != null) return [c1.$2 - c2.$2];
      return null;
    case ConstraintType.fix:
      final target = (c.data['at'] as List?)?.map((v) => (v as num).toDouble()).toList();
      if (target == null) return null;
      final p = g.point(r[0]);
      if (p != null) return [p.x - target[0], p.y - target[1]];
      final e = g.entities[r[0].handle];
      if (e == null) return null;
      final off = g.offsets[r[0].handle]!;
      return [for (var i = 0; i < target.length; i++) g.x[off + i] - target[i]];
    case ConstraintType.symmetric:
      final a = g.point(r[0]), b = g.point(r[1]);
      final l = g.line(r[2]);
      if (a == null || b == null || l == null) return null;
      final u = (l.$2 - l.$1).normalized;
      return [u.cross(a.midpoint(b) - l.$1), (b - a).dot(u)];
    case ConstraintType.dimHorizontal || ConstraintType.dimVertical || ConstraintType.dimAligned:
      final pts = r.length == 2 ? [g.point(r[0]), g.point(r[1])] : g.points(r[0]);
      if (pts == null || pts.length != 2 || pts.contains(null)) return null;
      final d = pts[1]! - pts[0]!;
      final sense = (c.data['sense'] as num?)?.toDouble() ?? 1;
      return [
        switch (c.type) {
          ConstraintType.dimHorizontal => d.x * sense - value(),
          ConstraintType.dimVertical => d.y * sense - value(),
          _ => d.length - value(),
        }
      ];
    case ConstraintType.dimRadius || ConstraintType.dimDiameter:
      final ci = g.circle(r[0]);
      if (ci == null) return null;
      return [(c.type == ConstraintType.dimDiameter ? 2 * ci.$2 : ci.$2) - value()];
    case ConstraintType.dimAngular:
      final l1 = g.line(r[0]), l2 = g.line(r[1]);
      if (l1 == null || l2 == null) return null;
      final sense = (c.data['sense'] as num?)?.toDouble() ?? 1;
      final a = _signedAngle(l1.$2 - l1.$1, l2.$2 - l2.$1) * sense;
      return [a - value() * math.pi / 180];
  }
}

/// The current measured value of a dimensional constraint (degrees for
/// angles).
double? measure(Constraint c, Geometry g) {
  final res = residuals(c, g, {if (c.name != null) c.name!: 0});
  if (res == null) return null;
  final v = res.first + 0;
  return c.type == ConstraintType.dimAngular ? v * 180 / math.pi : v;
}
