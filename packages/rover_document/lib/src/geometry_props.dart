import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

import 'entities.dart';
import 'entity.dart';
import 'hatch.dart';
import 'solids.dart';
import 'text_entities.dart';

/// One geometric property of an entity, as listed in the properties panel.
/// Properties with [set] are editable; applying a value produces a new
/// entity, or `null` when the value is rejected.
final class GeometryProp {
  /// Label shown in the panel, e.g. `Radius`, `Start X`.
  final String label;

  /// Current numeric value (null for text-only properties).
  final double? value;

  /// Display string for read-only or non-numeric properties.
  final String? text;

  /// Unit suffix shown after the field, e.g. `°`.
  final String suffix;

  /// Apply a new value; `null` when the property is read-only.
  final Entity? Function(double v)? set;

  const GeometryProp(this.label, {this.value, this.text, this.suffix = '', this.set});
}

String _fmt(double v) => v.toStringAsFixed(4).replaceFirst(RegExp(r'\.?0+$'), '');

GeometryProp _num(String label, double value, Entity? Function(double v) set, {String suffix = ''}) =>
    GeometryProp(label, value: value, suffix: suffix, set: set);

GeometryProp _ro(String label, Object v) => GeometryProp(label, text: v is double ? _fmt(v) : '$v');

/// The geometry properties of [e], or an empty list when the entity type has
/// none (use `Entity.describe` as a fallback).
List<GeometryProp> geometryProps(Entity e) => switch (e) {
      final PointEntity e => [
          ..._pos3(e.location, (p) => PointEntity(p, e.common), 'Position'),
        ],
      final LineEntity e => [
          ..._pos3(e.start, (p) => e.copyWith(start: p), 'Start'),
          ..._pos3(e.end, (p) => e.copyWith(end: p), 'End'),
          _num('Length', e.line.length, (v) {
            final d = e.end - e.start;
            if (v <= 0 || d.length < 1e-12) return null;
            return e.copyWith(end: e.start + d.normalized * v);
          }),
          _num('Angle', radToDeg(normalizeAngle(e.line.direction.angle)), (v) {
            final len = e.line.length;
            if (len < 1e-12) return null;
            final p = Vec2.polar(len, degToRad(v));
            return e.copyWith(end: Vec3(e.start.x + p.x, e.start.y + p.y, e.end.z));
          }, suffix: '°'),
        ],
      final CircleEntity e => [
          ..._pos3(e.center, (p) => CircleEntity(p, e.radius, e.common), 'Center'),
          _num('Radius', e.radius, (v) => v > 0 ? CircleEntity(e.center, v, e.common) : null),
          _num('Diameter', e.radius * 2, (v) => v > 0 ? CircleEntity(e.center, v / 2, e.common) : null),
          _num('Circumference', e.circle.length, (v) => v > 0 ? CircleEntity(e.center, v / kTwoPi, e.common) : null),
          _num('Area', math.pi * e.radius * e.radius, (v) => v > 0 ? CircleEntity(e.center, math.sqrt(v / math.pi), e.common) : null),
        ],
      final ArcEntity e => [
          ..._pos3(e.center, (p) => ArcEntity(p, e.radius, e.startAngle, e.endAngle, e.common), 'Center'),
          _num('Radius', e.radius, (v) => v > 0 ? ArcEntity(e.center, v, e.startAngle, e.endAngle, e.common) : null),
          _num('Start angle', radToDeg(e.startAngle),
              (v) => ArcEntity(e.center, e.radius, degToRad(v), e.endAngle, e.common), suffix: '°'),
          _num('End angle', radToDeg(e.endAngle),
              (v) => ArcEntity(e.center, e.radius, e.startAngle, degToRad(v), e.common), suffix: '°'),
          _num('Total angle', radToDeg(normalizeAngle(e.endAngle - e.startAngle)),
              (v) => v > 0 ? ArcEntity(e.center, e.radius, e.startAngle, e.startAngle + degToRad(v), e.common) : null,
              suffix: '°'),
          _num('Arc length', e.arc.length,
              (v) => v > 0 ? ArcEntity(e.center, e.radius, e.startAngle, e.startAngle + v / e.radius, e.common) : null),
        ],
      final EllipseEntity e => [
          ..._pos3(e.center,
              (p) => EllipseEntity(p, e.majorAxis, e.ratio, e.startParam, e.endParam, e.common), 'Center'),
          _num('Major radius', e.majorAxis.length, (v) {
            final l = e.majorAxis.length;
            return v > 0 && l > 1e-12
                ? EllipseEntity(e.center, e.majorAxis * (v / l), e.ratio, e.startParam, e.endParam, e.common)
                : null;
          }),
          _num('Minor radius', e.majorAxis.length * e.ratio, (v) {
            final l = e.majorAxis.length;
            return v > 0 && l > 1e-12
                ? EllipseEntity(e.center, e.majorAxis, v / l, e.startParam, e.endParam, e.common)
                : null;
          }),
          _ro('Radius ratio', e.ratio),
          if (e.endParam - e.startParam < kTwoPi - 1e-9) ...[
            _num('Start angle', radToDeg(e.startParam),
                (v) => EllipseEntity(e.center, e.majorAxis, e.ratio, degToRad(v), e.endParam, e.common), suffix: '°'),
            _num('End angle', radToDeg(e.endParam),
                (v) => EllipseEntity(e.center, e.majorAxis, e.ratio, e.startParam, degToRad(v), e.common), suffix: '°'),
          ],
        ],
      final LwPolylineEntity e => [
          _num('Elevation', e.elevation, (v) => e.copyWith(elevation: v)),
          _num('Global width', e.constantWidth, (v) => v >= 0 ? e.copyWith(constantWidth: v) : null),
          _ro('Vertices', e.vertices.length),
          _ro('Closed', e.closed ? 'Yes' : 'No'),
          _ro('Length', e.curves.isEmpty ? 0.0 : e.polyline.length),
          if (e.closed && e.vertices.length > 2) _ro('Area', e.polyline.signedArea.abs()),
        ],
      final SolidEntity e => [
          _ro('Area', Polyline2.fromPoints(e.polygon, closed: true).signedArea.abs()),
        ],
      final InsertEntity e => [
          _ro('Block', e.blockName),
          ..._pos3(e.insertion, (p) => e.copyWith(insertion: p), 'Position'),
          _num('Scale X', e.scale.x, (v) => v != 0 ? e.copyWith(scale: Vec3(v, e.scale.y, e.scale.z)) : null),
          _num('Scale Y', e.scale.y, (v) => v != 0 ? e.copyWith(scale: Vec3(e.scale.x, v, e.scale.z)) : null),
          _num('Scale Z', e.scale.z, (v) => v != 0 ? e.copyWith(scale: Vec3(e.scale.x, e.scale.y, v)) : null),
          _num('Rotation', radToDeg(e.rotation), (v) => e.copyWith(rotation: degToRad(v)), suffix: '°'),
        ],
      final TextLikeEntity e => [
          _ro('Contents', e.props.value),
          ..._pos3(e.props.insertion, (p) => e.withProps(e.props.copyWith(insertion: p)), 'Position'),
          _num('Height', e.props.height, (v) => v > 0 ? e.withProps(e.props.copyWith(height: v)) : null),
          _num('Width factor', e.props.widthFactor, (v) => v > 0 ? e.withProps(e.props.copyWith(widthFactor: v)) : null),
          _num('Rotation', radToDeg(e.props.rotation), (v) => e.withProps(e.props.copyWith(rotation: degToRad(v))),
              suffix: '°'),
        ],
      final MTextEntity e => [
          _ro('Contents', e.plainText),
          ..._pos3(e.insertion, (p) => e.copyWith(insertion: p), 'Position'),
          _num('Height', e.height, (v) => v > 0 ? e.copyWith(height: v) : null),
          _num('Width', e.width, (v) => v >= 0 ? e.copyWith(width: v) : null),
          _num('Rotation', radToDeg(e.rotation), (v) => e.copyWith(rotation: degToRad(v)), suffix: '°'),
        ],
      final ViewportEntity e => [
          _num('Center X', e.center.x, (v) => e.copyWith(center: Vec3(v, e.center.y, e.center.z))),
          _num('Center Y', e.center.y, (v) => e.copyWith(center: Vec3(e.center.x, v, e.center.z))),
          _num('Width', e.width, (v) => v > 0 ? e.copyWith(width: v) : null),
          _num('Height', e.height, (v) => v > 0 ? e.copyWith(height: v) : null),
        ],
      final HatchEntity e => [
          _ro('Pattern', e.pattern),
          _num('Pattern angle', radToDeg(e.patternAngle), (v) {
            final delta = degToRad(v) - e.patternAngle;
            return e.copyWith(
                patternAngle: normalizeAngle(degToRad(v)),
                patternLines: [for (final l in e.patternLines) l.transform(Matrix3.rotation(delta))]);
          }, suffix: '°'),
          _num('Pattern scale', e.patternScale, (v) {
            if (v <= 0) return null;
            final k = v / e.patternScale;
            return e.copyWith(
                patternScale: v, patternLines: [for (final l in e.patternLines) l.transform(Matrix3.scaling(k, k))]);
          }),
          _ro('Area', e.loops.fold(0.0, (a, l) => a + l.signedArea).abs()),
        ],
      final RegionEntity e => [
          _ro('Area', e.area),
          _ro('Perimeter', e.perimeter),
        ],
      _ => const [],
    };

List<GeometryProp> _pos3(Vec3 p, Entity? Function(Vec3) set, String label) => [
      _num('$label X', p.x, (v) => set(Vec3(v, p.y, p.z))),
      _num('$label Y', p.y, (v) => set(Vec3(p.x, v, p.z))),
      _num('$label Z', p.z, (v) => set(Vec3(p.x, p.y, v))),
    ];
