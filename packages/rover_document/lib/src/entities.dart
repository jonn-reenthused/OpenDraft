import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

import 'entity.dart';
import 'handle.dart';
import 'text_entities.dart';
import 'tags.dart';

String _fmt(double v) => v.toStringAsFixed(4);
String _pt(Vec3 p) => 'X=${_fmt(p.x)}  Y=${_fmt(p.y)}  Z=${_fmt(p.z)}';

Vec3 _tx(Matrix3 m, Vec3 p) {
  final r = m.transform(p.xy);
  return Vec3(r.x, r.y, p.z);
}

class PointEntity extends Entity {
  final Vec3 location;
  const PointEntity(this.location, [super.common = const EntityCommon()]);

  @override
  String get dxfType => 'POINT';
  @override
  PointEntity withCommon(EntityCommon common) => PointEntity(location, common);
  @override
  List<Curve2> get curves => const [];
  @override
  BBox2 get bbox => BBox2.fromPoints([location.xy]);
  @override
  PointEntity transform(Matrix3 m) => PointEntity(_tx(m, location), common);
  @override
  PointEntity transform3(Matrix4 m) => PointEntity(m.transform(location), common);
  @override
  PointEntity translate3(Vec3 delta) => PointEntity(location + delta, common);
  @override
  List<Vec2> get gripPoints => [location.xy];
  @override
  List<Vec3> get gripPoints3 => [location];
  @override
  Entity? moveGrip(int index, Vec2 to) => PointEntity(to.toVec3(location.z), common);
  @override
  Map<String, String> describe() => {'at point': _pt(location)};
}

class LineEntity extends Entity {
  final Vec3 start;
  final Vec3 end;
  const LineEntity(this.start, this.end, [super.common = const EntityCommon()]);

  Line2 get line => Line2(start.xy, end.xy);

  LineEntity copyWith({Vec3? start, Vec3? end}) =>
      LineEntity(start ?? this.start, end ?? this.end, common);

  @override
  String get dxfType => 'LINE';
  @override
  LineEntity withCommon(EntityCommon common) => LineEntity(start, end, common);
  @override
  List<Curve2> get curves => [line];
  @override
  LineEntity transform(Matrix3 m) => LineEntity(_tx(m, start), _tx(m, end), common);
  @override
  LineEntity transform3(Matrix4 m) => LineEntity(m.transform(start), m.transform(end), common);
  @override
  LineEntity translate3(Vec3 delta) => LineEntity(start + delta, end + delta, common);
  @override
  List<Vec2> get gripPoints => [start.xy, start.xy.midpoint(end.xy), end.xy];
  @override
  List<Vec3> get gripPoints3 => [start, start.midpoint(end), end];
  @override
  Entity? moveGrip(int index, Vec2 to) => switch (index) {
        0 => copyWith(start: to.toVec3(start.z)),
        2 => copyWith(end: to.toVec3(end.z)),
        _ => transform(Matrix3.translation(to - gripPoints[1])),
      };
  @override
  Map<String, String> describe() => {
        'from point': _pt(start),
        'to point': _pt(end),
        'length': _fmt(line.length),
        'angle in XY plane': '${_fmt(normalizeAngle(line.direction.angle) * 180 / math.pi)}°',
      };
}

class CircleEntity extends Entity {
  final Vec3 center;
  final double radius;
  const CircleEntity(this.center, this.radius, [super.common = const EntityCommon()]);

  Circle2 get circle => Circle2(center.xy, radius);

  @override
  String get dxfType => 'CIRCLE';
  @override
  CircleEntity withCommon(EntityCommon common) => CircleEntity(center, radius, common);
  @override
  List<Curve2> get curves => [circle];
  @override
  CircleEntity transform(Matrix3 m) => CircleEntity(_tx(m, center), radius * m.uniformScale, common);
  @override
  CircleEntity translate3(Vec3 delta) => CircleEntity(center + delta, radius, common);
  @override
  List<Vec2> get gripPoints => [
        center.xy,
        for (var q = 0; q < 4; q++) center.xy + Vec2.polar(radius, q * math.pi / 2),
      ];
  @override
  List<Vec3> get gripPoints3 => [
        center,
        for (var q = 0; q < 4; q++)
          center + Vec3(radius * math.cos(q * math.pi / 2), radius * math.sin(q * math.pi / 2), 0),
      ];
  @override
  Entity? moveGrip(int index, Vec2 to) => index == 0
      ? CircleEntity(to.toVec3(center.z), radius, common)
      : CircleEntity(center, to.distanceTo(center.xy), common);
  @override
  Map<String, String> describe() => {
        'center point': _pt(center),
        'radius': _fmt(radius),
        'circumference': _fmt(circle.length),
        'area': _fmt(math.pi * radius * radius),
      };
}

class ArcEntity extends Entity {
  final Vec3 center;
  final double radius;

  /// Radians, counter-clockwise.
  final double startAngle;
  final double endAngle;
  const ArcEntity(this.center, this.radius, this.startAngle, this.endAngle,
      [super.common = const EntityCommon()]);

  factory ArcEntity.fromArc(Arc2 a, [EntityCommon common = const EntityCommon(), double z = 0]) =>
      ArcEntity(a.center.toVec3(z), a.radius, a.startAngle, a.endAngle, common);

  Arc2 get arc => Arc2(center.xy, radius, startAngle, endAngle);

  @override
  String get dxfType => 'ARC';
  @override
  ArcEntity withCommon(EntityCommon common) =>
      ArcEntity(center, radius, startAngle, endAngle, common);
  @override
  List<Curve2> get curves => [arc];
  @override
  ArcEntity transform(Matrix3 m) => ArcEntity.fromArc(arc.transform(m), common, center.z);
  @override
  ArcEntity translate3(Vec3 delta) => ArcEntity(center + delta, radius, startAngle, endAngle, common);
  @override
  List<Vec2> get gripPoints => [arc.start, arc.midpoint, arc.end, center.xy];
  @override
  List<Vec3> get gripPoints3 =>
      [arc.start, arc.midpoint, arc.end, center.xy].map((p) => p.toVec3(center.z)).toList();
  @override
  Entity? moveGrip(int index, Vec2 to) {
    final a = arc;
    return switch (index) {
      0 => arcFrom3Points(to, a.midpoint, a.end).let((n) => ArcEntity.fromArc(n, common, center.z)),
      1 => arcFrom3Points(a.start, to, a.end).let((n) => ArcEntity.fromArc(n, common, center.z)),
      2 => arcFrom3Points(a.start, a.midpoint, to).let((n) => ArcEntity.fromArc(n, common, center.z)),
      _ => transform(Matrix3.translation(to - center.xy)),
    };
  }

  @override
  Map<String, String> describe() => {
        'center point': _pt(center),
        'radius': _fmt(radius),
        'start angle': '${_fmt(radToDeg(startAngle))}°',
        'end angle': '${_fmt(radToDeg(endAngle))}°',
        'length': _fmt(arc.length),
      };
}

extension _Let<T extends Object> on T? {
  R? let<R>(R Function(T) f) => this == null ? null : f(this as T);
}

/// A lightweight polyline vertex with optional widths.
class LwVertex {
  final Vec2 point;
  final double bulge;
  final double startWidth;
  final double endWidth;
  const LwVertex(this.point, {this.bulge = 0, this.startWidth = 0, this.endWidth = 0});

  LwVertex copyWith({Vec2? point, double? bulge}) =>
      LwVertex(point ?? this.point, bulge: bulge ?? this.bulge, startWidth: startWidth, endWidth: endWidth);
}

class LwPolylineEntity extends Entity {
  final List<LwVertex> vertices;
  final bool closed;
  final double elevation;
  final double constantWidth;

  /// Linetype generation flag (DXF 70 bit 128).
  final bool plinegen;

  LwPolylineEntity(List<LwVertex> vertices,
      {this.closed = false,
      this.elevation = 0,
      this.constantWidth = 0,
      this.plinegen = false,
      EntityCommon common = const EntityCommon()})
      : vertices = List.unmodifiable(vertices),
        super(common);

  factory LwPolylineEntity.fromPolyline(Polyline2 pl, {EntityCommon common = const EntityCommon(), double elevation = 0}) =>
      LwPolylineEntity([for (final v in pl.vertices) LwVertex(v.point, bulge: v.bulge)],
          closed: pl.closed, elevation: elevation, common: common);

  Polyline2 get polyline =>
      Polyline2([for (final v in vertices) PolyVertex(v.point, v.bulge)], closed: closed);

  LwPolylineEntity copyWith(
          {List<LwVertex>? vertices, bool? closed, double? elevation, double? constantWidth, EntityCommon? common}) =>
      LwPolylineEntity(vertices ?? this.vertices,
          closed: closed ?? this.closed,
          elevation: elevation ?? this.elevation,
          constantWidth: constantWidth ?? this.constantWidth,
          plinegen: plinegen,
          common: common ?? this.common);

  @override
  String get dxfType => 'LWPOLYLINE';
  @override
  LwPolylineEntity withCommon(EntityCommon common) => copyWith(common: common);
  @override
  List<Curve2> get curves => vertices.length < 2 ? const [] : [polyline];
  @override
  BBox2 get bbox => vertices.length < 2 ? BBox2.fromPoints(vertices.map((v) => v.point)) : polyline.bbox;
  @override
  LwPolylineEntity transform(Matrix3 m) {
    final flip = m.isReflection ? -1.0 : 1.0;
    final s = m.uniformScale;
    return LwPolylineEntity(
        [
          for (final v in vertices)
            LwVertex(m.transform(v.point),
                bulge: v.bulge * flip, startWidth: v.startWidth * s, endWidth: v.endWidth * s)
        ],
        closed: closed,
        elevation: elevation,
        constantWidth: constantWidth * s,
        plinegen: plinegen,
        common: common);
  }

  @override
  LwPolylineEntity translate3(Vec3 delta) => copyWith(elevation: elevation + delta.z);

  @override
  List<Vec2> get gripPoints => [for (final v in vertices) v.point];
  @override
  List<Vec3> get gripPoints3 => [for (final v in vertices) v.point.toVec3(elevation)];
  @override
  Entity? moveGrip(int index, Vec2 to) {
    final vs = List.of(vertices);
    vs[index] = vs[index].copyWith(point: to);
    return copyWith(vertices: vs);
  }

  @override
  Map<String, String> describe() => {
        'vertices': '${vertices.length}',
        'closed': closed ? 'yes' : 'no',
        'length': _fmt(curves.isEmpty ? 0 : polyline.length),
        if (closed && vertices.length > 2) 'area': _fmt(polyline.signedArea.abs()),
      };
}

class EllipseEntity extends Entity {
  final Vec3 center;

  /// Major axis endpoint relative to [center].
  final Vec3 majorAxis;
  final double ratio;
  final double startParam;
  final double endParam;
  const EllipseEntity(this.center, this.majorAxis, this.ratio,
      [this.startParam = 0, this.endParam = kTwoPi, super.common = const EntityCommon()]);

  factory EllipseEntity.fromEllipse(Ellipse2 e, [EntityCommon common = const EntityCommon(), double z = 0]) =>
      EllipseEntity(e.center.toVec3(z), e.majorAxis.toVec3(), e.ratio, e.startParam, e.endParam, common);

  Ellipse2 get ellipse => Ellipse2(center.xy, majorAxis.xy, ratio, startParam, endParam);

  @override
  String get dxfType => 'ELLIPSE';
  @override
  EllipseEntity withCommon(EntityCommon common) =>
      EllipseEntity(center, majorAxis, ratio, startParam, endParam, common);
  @override
  List<Curve2> get curves => [ellipse];
  @override
  EllipseEntity transform(Matrix3 m) => EllipseEntity.fromEllipse(ellipse.transform(m), common, center.z);
  @override
  EllipseEntity translate3(Vec3 delta) =>
      EllipseEntity(center + delta, majorAxis, ratio, startParam, endParam, common);
  @override
  List<Vec2> get gripPoints {
    final e = ellipse;
    return [e.center, e.center + e.majorAxis, e.center - e.majorAxis, e.center + e.minorAxis, e.center - e.minorAxis];
  }

  @override
  List<Vec3> get gripPoints3 => [for (final p in gripPoints) p.toVec3(center.z)];

  @override
  Entity? moveGrip(int index, Vec2 to) {
    if (index == 0) return transform(Matrix3.translation(to - center.xy));
    final e = ellipse;
    if (index <= 2) {
      final major = index == 1 ? to - e.center : e.center - to;
      final minorLen = e.minorAxis.length;
      return EllipseEntity(center, major.toVec3(), minorLen / major.length, startParam, endParam, common);
    }
    final minorLen = (to - e.center).length;
    return EllipseEntity(center, majorAxis, minorLen / majorAxis.length, startParam, endParam, common);
  }

  @override
  Map<String, String> describe() => {
        'center': _pt(center),
        'major axis': _fmt(majorAxis.length),
        'minor axis': _fmt(majorAxis.length * ratio),
      };
}

class SplineEntity extends Entity {
  final int degree;

  /// DXF 70 flags (1 closed, 2 periodic, 4 rational, 8 planar).
  final int flags;
  final List<double> knots;
  final List<Vec3> controlPoints;
  final List<double> weights;
  final List<Vec3> fitPoints;

  SplineEntity({
    required this.degree,
    this.flags = 8,
    required List<double> knots,
    required List<Vec3> controlPoints,
    List<double> weights = const [],
    List<Vec3> fitPoints = const [],
    EntityCommon common = const EntityCommon(),
  })  : knots = List.unmodifiable(knots),
        controlPoints = List.unmodifiable(controlPoints),
        weights = List.unmodifiable(weights),
        fitPoints = List.unmodifiable(fitPoints),
        super(common);

  bool get isValidNurbs =>
      controlPoints.length > degree && knots.length == controlPoints.length + degree + 1;

  @override
  String get dxfType => 'SPLINE';
  @override
  SplineEntity withCommon(EntityCommon common) => SplineEntity(
      degree: degree, flags: flags, knots: knots, controlPoints: controlPoints,
      weights: weights, fitPoints: fitPoints, common: common);

  @override
  List<Curve2> get curves {
    if (isValidNurbs) {
      return [
        Spline2(
          degree: degree,
          controlPoints: [for (final p in controlPoints) p.xy],
          knots: knots,
          weights: weights.length == controlPoints.length ? weights : null,
          closed: flags & 1 != 0,
        )
      ];
    }
    if (fitPoints.length >= 2) return [Polyline2.fromPoints(fitPoints.map((p) => p.xy))];
    return const [];
  }

  @override
  SplineEntity transform(Matrix3 m) => SplineEntity(
      degree: degree,
      flags: flags,
      knots: knots,
      controlPoints: [for (final p in controlPoints) _tx(m, p)],
      weights: weights,
      fitPoints: [for (final p in fitPoints) _tx(m, p)],
      common: common);

  @override
  SplineEntity transform3(Matrix4 m) => SplineEntity(
      degree: degree,
      flags: flags,
      knots: knots,
      controlPoints: [for (final p in controlPoints) m.transform(p)],
      weights: weights,
      fitPoints: [for (final p in fitPoints) m.transform(p)],
      common: common);

  @override
  SplineEntity translate3(Vec3 delta) => transform3(Matrix4.translation(delta));

  @override
  List<Vec2> get gripPoints => [for (final p in (controlPoints.isEmpty ? fitPoints : controlPoints)) p.xy];
  @override
  List<Vec3> get gripPoints3 => List.of(controlPoints.isEmpty ? fitPoints : controlPoints);

  @override
  Entity? moveGrip(int index, Vec2 to) {
    if (controlPoints.isEmpty) return null;
    final cps = List.of(controlPoints);
    cps[index] = to.toVec3(cps[index].z);
    return SplineEntity(degree: degree, flags: flags, knots: knots, controlPoints: cps, weights: weights, common: common);
  }

  @override
  Map<String, String> describe() => {
        'degree': '$degree',
        'control points': '${controlPoints.length}',
        'fit points': '${fitPoints.length}',
      };
}

/// A block reference.
class InsertEntity extends Entity {
  final String blockName;
  final Vec3 insertion;
  final Vec3 scale;

  /// Radians.
  final double rotation;

  /// Attribute values, owned by this reference.
  final List<AttribEntity> attributes;

  /// Handle of the SEQEND that terminates [attributes].
  final Handle seqend;

  /// Non-attribute sub-entities that followed the INSERT, kept verbatim.
  final List<List<RawTag>> trailing;

  InsertEntity(this.blockName, this.insertion,
      {this.scale = const Vec3(1, 1, 1),
      this.rotation = 0,
      List<AttribEntity> attributes = const [],
      this.seqend = Handle.none,
      List<List<RawTag>> trailing = const [],
      EntityCommon common = const EntityCommon()})
      : attributes = List.unmodifiable(attributes),
        trailing = List.unmodifiable(trailing),
        super(common);

  /// Block-space to world transform (excluding the block base point).
  Matrix3 get matrix =>
      Matrix3.translation(insertion.xy) * Matrix3.rotation(rotation) * Matrix3.scaling(scale.x, scale.y);

  InsertEntity copyWith(
          {Vec3? insertion, Vec3? scale, double? rotation, List<AttribEntity>? attributes, Handle? seqend, EntityCommon? common}) =>
      InsertEntity(blockName, insertion ?? this.insertion,
          scale: scale ?? this.scale,
          rotation: rotation ?? this.rotation,
          attributes: attributes ?? this.attributes,
          seqend: seqend ?? this.seqend,
          trailing: trailing,
          common: common ?? this.common);

  /// A copy whose attributes are owned by [handle] with handles from [next]
  /// (fresh handles when [fresh] is set, e.g. for copies).
  InsertEntity ownAttributes(Handle Function() next, {bool fresh = false}) {
    if (attributes.isEmpty) return this;
    return copyWith(
      attributes: [for (final a in attributes) ownAttrib(a, handle, next, fresh: fresh)],
      seqend: fresh || seqend.isNone ? next() : seqend,
    );
  }

  AttribEntity? attribute(String tag) {
    for (final a in attributes) {
      if (a.tag.toUpperCase() == tag.toUpperCase()) return a;
    }
    return null;
  }

  @override
  String get dxfType => 'INSERT';
  @override
  InsertEntity withCommon(EntityCommon common) => copyWith(common: common);
  @override
  List<Curve2> get curves => const [];
  @override
  BBox2 get bbox => BBox2.fromPoints([insertion.xy]);
  @override
  InsertEntity transform(Matrix3 m) {
    final lin = m * matrix;
    final ins = m.transform(insertion.xy).toVec3(insertion.z);
    final s = m.uniformScale;
    final attrs = [for (final a in attributes) a.withProps(a.props.transform(m))];
    if (m.isReflection) {
      final sign = scale.x >= 0 ? 1.0 : -1.0;
      return copyWith(
          insertion: ins,
          scale: Vec3(-scale.x * s, scale.y * s, scale.z),
          rotation: normalizeAngle(math.atan2(-sign * lin.b, -sign * lin.a)),
          attributes: attrs);
    }
    return copyWith(
        insertion: ins, scale: Vec3(scale.x * s, scale.y * s, scale.z), rotation: rotation + m.rotation, attributes: attrs);
  }

  @override
  InsertEntity translate3(Vec3 delta) => copyWith(insertion: insertion + delta);

  @override
  List<Vec2> get gripPoints => [insertion.xy];
  @override
  List<Vec3> get gripPoints3 => [insertion];
  @override
  Entity? moveGrip(int index, Vec2 to) => transform(Matrix3.translation(to - insertion.xy));
  @override
  Map<String, String> describe() => {
        'block': blockName,
        for (final a in attributes) 'attribute ${a.tag}': a.props.value,
        'at point': _pt(insertion),
        'scale': '${_fmt(scale.x)}, ${_fmt(scale.y)}, ${_fmt(scale.z)}',
        'rotation': '${_fmt(radToDeg(rotation))}°',
      };
}

/// An entity OpenDraft does not understand. Its tags are written back verbatim.
class UnknownEntity extends Entity {
  @override
  final String dxfType;

  /// All tags after the `0 <TYPE>` line, excluding handle/owner/layer that are
  /// captured in [common] (those are re-emitted at their original positions).
  final List<RawTag> tags;

  /// Following sub-entities (e.g. VERTEX ... SEQEND), kept verbatim.
  final List<List<RawTag>> trailing;

  UnknownEntity(this.dxfType, List<RawTag> tags,
      {List<List<RawTag>> trailing = const [], EntityCommon common = const EntityCommon()})
      : tags = List.unmodifiable(tags),
        trailing = List.unmodifiable(trailing),
        super(common);

  @override
  UnknownEntity withCommon(EntityCommon common) =>
      UnknownEntity(dxfType, tags, trailing: trailing, common: common);
  @override
  List<Curve2> get curves => const [];
  @override
  BBox2 get bbox => BBox2.empty;
  @override
  Entity? transform(Matrix3 m) => null;
  @override
  List<Vec2> get gripPoints => const [];
}

/// A filled triangle or quadrilateral (SOLID). DXF corner order is
/// 1, 2, 3, 4 with the polygon running 1-2-4-3.
class SolidEntity extends Entity {
  final List<Vec3> corners;
  SolidEntity(List<Vec3> corners, [super.common = const EntityCommon()])
      : corners = List.unmodifiable(corners.length == 3 ? [...corners, corners[2]] : corners) {
    if (this.corners.length != 4) throw ArgumentError('SOLID needs 3 or 4 corners');
  }

  /// Corners in drawing order.
  List<Vec2> get polygon => [corners[0].xy, corners[1].xy, corners[3].xy, corners[2].xy];

  @override
  String get dxfType => 'SOLID';
  @override
  SolidEntity withCommon(EntityCommon common) => SolidEntity(corners, common);
  @override
  List<Curve2> get curves => [Polyline2.fromPoints(polygon, closed: true)];
  @override
  SolidEntity transform(Matrix3 m) => SolidEntity([for (final c in corners) _tx(m, c)], common);
  @override
  SolidEntity transform3(Matrix4 m) => SolidEntity([for (final c in corners) m.transform(c)], common);
  @override
  SolidEntity translate3(Vec3 delta) => transform3(Matrix4.translation(delta));
  @override
  List<Vec2> get gripPoints => [for (final c in corners) c.xy];
  @override
  Entity? moveGrip(int index, Vec2 to) {
    final cs = List.of(corners);
    cs[index] = to.toVec3(cs[index].z);
    return SolidEntity(cs, common);
  }
}

/// A paper-space viewport showing model space (plan view).
class ViewportEntity extends Entity {
  /// Center of the viewport on paper.
  final Vec3 center;
  final double width;
  final double height;

  /// Stacking order; 0 = off; -1 = off-screen. The paper-space "sheet"
  /// viewport has id 1.
  final int status;
  final int id;

  /// Model-space point shown at the viewport center.
  final Vec2 viewCenter;

  /// Model-space height shown in the viewport.
  final double viewHeight;

  const ViewportEntity({
    required this.center,
    required this.width,
    required this.height,
    this.status = 1,
    this.id = 2,
    this.viewCenter = Vec2.zero,
    this.viewHeight = 1,
    EntityCommon common = const EntityCommon(),
  }) : super(common);

  /// Paper units per model unit.
  double get scale => viewHeight <= 0 ? 1 : height / viewHeight;

  /// Whether this is the paper-space sheet viewport (not drawn as a window).
  bool get isSheet => id == 1;
  bool get isOn => status > 0;

  BBox2 get rect => BBox2(center.x - width / 2, center.y - height / 2, center.x + width / 2, center.y + height / 2);

  /// Maps a model point into paper space.
  Vec2 modelToPaper(Vec2 m) => center.xy + (m - viewCenter) * scale;
  Vec2 paperToModel(Vec2 p) => viewCenter + (p - center.xy) / scale;

  ViewportEntity copyWith({Vec3? center, double? width, double? height, Vec2? viewCenter, double? viewHeight, int? status, EntityCommon? common}) =>
      ViewportEntity(
        center: center ?? this.center,
        width: width ?? this.width,
        height: height ?? this.height,
        status: status ?? this.status,
        id: id,
        viewCenter: viewCenter ?? this.viewCenter,
        viewHeight: viewHeight ?? this.viewHeight,
        common: common ?? this.common,
      );

  /// A copy showing model scale [s] (paper units per model unit).
  ViewportEntity withScale(double s) => copyWith(viewHeight: height / s);

  /// A copy fitted to show [box] of model space.
  ViewportEntity fitTo(BBox2 box) {
    if (box.isEmpty) return this;
    final s = [width / (box.width == 0 ? 1 : box.width), height / (box.height == 0 ? 1 : box.height)].reduce(math.min);
    return copyWith(viewCenter: box.center, viewHeight: height / s);
  }

  @override
  String get dxfType => 'VIEWPORT';
  @override
  ViewportEntity withCommon(EntityCommon common) => copyWith(common: common);
  @override
  List<Curve2> get curves => isSheet
      ? const []
      : [Polyline2.fromPoints([rect.min, Vec2(rect.maxX, rect.minY), rect.max, Vec2(rect.minX, rect.maxY)], closed: true)];
  @override
  ViewportEntity transform(Matrix3 m) {
    final s = m.uniformScale;
    return copyWith(center: _tx(m, center), width: width * s, height: height * s, viewHeight: viewHeight * s);
  }

  @override
  ViewportEntity translate3(Vec3 delta) => copyWith(center: center + delta);

  @override
  List<Vec2> get gripPoints => isSheet ? const [] : [rect.min, Vec2(rect.maxX, rect.minY), rect.max, Vec2(rect.minX, rect.maxY)];
  @override
  Entity? moveGrip(int index, Vec2 to) {
    final corners = gripPoints;
    final opposite = corners[(index + 2) % 4];
    final box = BBox2.fromCorners(opposite, to);
    final k = scale;
    return copyWith(center: box.center.toVec3(center.z), width: box.width, height: box.height, viewHeight: box.height / k);
  }

  @override
  Map<String, String> describe() => {
        'center': _pt(center),
        'size': '${_fmt(width)} x ${_fmt(height)}',
        'scale': '1:${_fmt(1 / scale)}',
      };
}
