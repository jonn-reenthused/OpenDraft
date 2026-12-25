import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'settings.dart';

/// A snapped point and how it was found.
class SnapResult {
  /// The snapped point in world coordinates.
  final Vec3 point;

  /// The object snap used, or `null` for grid/ortho/polar/free points.
  final OsnapMode? mode;

  /// `ORTHO`, `POLAR`, `GRID`, or `null`.
  final String? aid;
  final Handle? entity;
  final double? polarAngle;

  const SnapResult(this.point, {this.mode, this.aid, this.entity, this.polarAngle});

  String? get label => mode?.label ?? (aid == 'POLAR' && polarAngle != null
      ? 'Polar < ${radToDeg(polarAngle!).toStringAsFixed(0)}°'
      : aid);
}

class _Candidate {
  final Vec2 point;
  final OsnapMode mode;
  final Handle handle;
  const _Candidate(this.point, this.mode, this.handle);
}

const _tieOrder = [
  OsnapMode.endpoint,
  OsnapMode.intersection,
  OsnapMode.midpoint,
  OsnapMode.center,
  OsnapMode.quadrant,
  OsnapMode.node,
  OsnapMode.insertion,
  OsnapMode.perpendicular,
  OsnapMode.tangent,
  OsnapMode.nearest,
];

int _tier(OsnapMode m) => switch (m) {
      OsnapMode.nearest => 2,
      OsnapMode.perpendicular || OsnapMode.tangent => 1,
      _ => 0,
    };

/// Finds object snap points near the cursor.
class OsnapEngine {
  final Drawing drawing;
  OsnapEngine(this.drawing);

  /// Returns the best snap for [cursor] within [aperture] world units.
  SnapResult? snap(Vec2 cursor, double aperture, Set<OsnapMode> modes, {Vec2? base, Handle? space}) {
    if (modes.isEmpty) return null;
    final box = BBox2.around(cursor, aperture);
    final entities = drawing.query(box, space: space).where(drawing.isVisible).toList();
    final cands = <_Candidate>[];
    final curvesByEntity = <Handle, List<Curve2>>{};
    for (final e in entities) {
      _entityPoints(e, modes, cands, e.handle, cursor, base);
      curvesByEntity[e.handle] = [
        for (final c in drawing.curvesOf(e))
          if (c.bbox.inflate(aperture).containsPoint(cursor)) c
      ];
    }
    if (modes.contains(OsnapMode.intersection)) {
      final keys = curvesByEntity.keys.toList();
      for (var i = 0; i < keys.length; i++) {
        final ci = curvesByEntity[keys[i]]!;
        // Self-intersections between parts of one entity (e.g. exploded blocks).
        for (var a = 0; a < ci.length; a++) {
          for (var b = a + 1; b < ci.length; b++) {
            for (final p in intersectCurves(ci[a], ci[b])) {
              cands.add(_Candidate(p, OsnapMode.intersection, keys[i]));
            }
          }
          for (var j = i + 1; j < keys.length; j++) {
            for (final cj in curvesByEntity[keys[j]]!) {
              for (final p in intersectCurves(ci[a], cj)) {
                cands.add(_Candidate(p, OsnapMode.intersection, keys[i]));
              }
            }
          }
        }
      }
    }
    for (final entry in curvesByEntity.entries) {
      for (final c in entry.value) {
        if (base != null && modes.contains(OsnapMode.perpendicular)) {
          for (final p in perpendicularPoints(c, base)) {
            if (c.distanceTo(p) < 1e-6) cands.add(_Candidate(p, OsnapMode.perpendicular, entry.key));
          }
        }
        if (base != null && modes.contains(OsnapMode.tangent)) {
          final circ = switch (c) {
            Circle2() => c,
            Arc2() => Circle2(c.center, c.radius),
            _ => null,
          };
          if (circ != null) {
            for (final p in tangentPoints(circ, base)) {
              if (c.distanceTo(p) < 1e-6) cands.add(_Candidate(p, OsnapMode.tangent, entry.key));
            }
          }
        }
        if (modes.contains(OsnapMode.nearest)) {
          cands.add(_Candidate(c.closestPoint(cursor), OsnapMode.nearest, entry.key));
        }
      }
    }
    _Candidate? best;
    var bestKey = (99, double.infinity);
    for (final c in cands) {
      if (!modes.contains(c.mode)) continue;
      final d = c.point.distanceTo(cursor);
      if (d > aperture) continue;
      final key = (_tier(c.mode), d);
      final tie = best != null && key.$1 == bestKey.$1 && (key.$2 - bestKey.$2).abs() <= 1e-9;
      if (tie ? _tieOrder.indexOf(c.mode) < _tieOrder.indexOf(best.mode)
          : key.$1 < bestKey.$1 || (key.$1 == bestKey.$1 && key.$2 < bestKey.$2)) {
        best = c;
        bestKey = key;
      }
    }
    return best == null ? null : SnapResult(best.point.toVec3(), mode: best.mode, entity: best.handle);
  }

  void _entityPoints(Entity e, Set<OsnapMode> modes, List<_Candidate> out, Handle h, Vec2 cursor, Vec2? base,
      [int depth = 0]) {
    void add(OsnapMode m, Vec2 p) {
      if (modes.contains(m)) out.add(_Candidate(p, m, h));
    }

    switch (e) {
      case PointEntity():
        add(OsnapMode.node, e.location.xy);
      case LineEntity():
        add(OsnapMode.endpoint, e.start.xy);
        add(OsnapMode.endpoint, e.end.xy);
        add(OsnapMode.midpoint, e.start.xy.midpoint(e.end.xy));
      case CircleEntity():
        add(OsnapMode.center, e.center.xy);
        for (var q = 0; q < 4; q++) {
          add(OsnapMode.quadrant, e.circle.pointAt(q / 4));
        }
      case ArcEntity():
        final a = e.arc;
        add(OsnapMode.endpoint, a.start);
        add(OsnapMode.endpoint, a.end);
        add(OsnapMode.midpoint, a.midpoint);
        add(OsnapMode.center, a.center);
        for (var q = 0; q < 4; q++) {
          final ang = q * kTwoPi / 4;
          if (a.containsAngle(ang)) add(OsnapMode.quadrant, a.center + Vec2.polar(a.radius, ang));
        }
      case LwPolylineEntity():
        if (e.vertices.length < 2) {
          for (final v in e.vertices) {
            add(OsnapMode.endpoint, v.point);
          }
          return;
        }
        for (final s in e.polyline.segments) {
          add(OsnapMode.endpoint, s.start);
          add(OsnapMode.endpoint, s.end);
          add(OsnapMode.midpoint, s.pointAt(0.5));
          if (s.isArc) add(OsnapMode.center, s.center);
        }
      case EllipseEntity():
        final el = e.ellipse;
        add(OsnapMode.center, el.center);
        for (final u in [0.0, kTwoPi / 4, kTwoPi / 2, 3 * kTwoPi / 4]) {
          if (el.isFull || angleInSweep(u, el.startParam, el.endParam)) add(OsnapMode.quadrant, el.pointAtParam(u));
        }
        if (!el.isFull) {
          add(OsnapMode.endpoint, el.start);
          add(OsnapMode.endpoint, el.end);
        }
      case SplineEntity():
        final cs = e.curves;
        if (cs.isNotEmpty && !cs.first.isClosed) {
          add(OsnapMode.endpoint, cs.first.start);
          add(OsnapMode.endpoint, cs.first.end);
        }
      case DimensionEntity():
        if (depth < 4) {
          for (final s in drawing.dimensionParts(e)) {
            if (s is! PointEntity) _entityPoints(s, modes, out, h, cursor, base, depth + 1);
          }
        }
      case TextLikeEntity():
        add(OsnapMode.insertion, e.gripPoints.first);
      case MTextEntity():
        add(OsnapMode.insertion, e.insertion.xy);
      case InsertEntity():
        add(OsnapMode.insertion, e.insertion.xy);
        if (depth < 4) {
          for (final s in drawing.explodeInsert(e)) {
            _entityPoints(s, modes, out, h, cursor, base, depth + 1);
          }
        }
    }
  }
}

/// Applies ortho, polar tracking, and grid snap to a raw cursor point in the
/// construction plane. Returns `(point, aid, polarAngle)`.
(Vec2, String?, double?) applyDraftingAids(Vec2 cursor, DraftingSettings s, {Vec2? base, double tolerance = 0}) {
  var p = cursor;
  String? aid;
  if (s.gridSnap && s.snapSpacing > 0) {
    p = Vec2((p.x / s.snapSpacing).roundToDouble() * s.snapSpacing,
        (p.y / s.snapSpacing).roundToDouble() * s.snapSpacing);
    aid = 'GRID';
  }
  if (base != null && p.distanceTo(base) > 1e-12) {
    final d = p - base;
    if (s.ortho) {
      p = d.x.abs() >= d.y.abs() ? Vec2(p.x, base.y) : Vec2(base.x, p.y);
      return (p, 'ORTHO', null);
    }
    if (s.polar && s.polarIncrement > 0) {
      final ang = normalizeAngle(d.angle);
      final snapped = (ang / s.polarIncrement).roundToDouble() * s.polarIncrement;
      final dir = Vec2.polar(1, snapped);
      final along = d.dot(dir);
      final perpDist = (d - dir * along).length;
      if (along > 0 && perpDist <= tolerance) {
        return (base + dir * along, 'POLAR', normalizeAngle(snapped));
      }
    }
  }
  return (p, aid, null);
}
