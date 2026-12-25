import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

import 'color.dart';
import 'drawing.dart';
import 'entities.dart';
import 'entity.dart';
import 'tables.dart';
import 'tags.dart';
import 'text.dart';
import 'text_entities.dart';

/// Dimension variables of a DIMSTYLE record (with AutoCAD defaults).
class DimStyle {
  final String name;
  final Map<int, String> _values;
  final bool metric;
  DimStyle(this.name, List<RawTag> tags, {this.metric = true})
      : _values = {for (final t in tags) t.code: t.value.trim()};

  double _d(int code, double metricDefault, double imperialDefault) =>
      double.tryParse(_values[code] ?? '') ?? (metric ? metricDefault : imperialDefault);
  int _i(int code, int metricDefault, int imperialDefault) =>
      double.tryParse(_values[code] ?? '')?.round() ?? (metric ? metricDefault : imperialDefault);

  double get scale {
    final s = _d(40, 1, 1);
    return s <= 0 ? 1 : s;
  }

  double get arrowSize => _d(41, 2.5, 0.18);
  double get extOffset => _d(42, 0.625, 0.0625);
  double get extExtension => _d(44, 1.25, 0.18);
  double get textHeight => _d(140, 2.5, 0.18);
  double get centerMark => _d(141, 2.5, 0.09);
  double get textGap => _d(147, 0.625, 0.09);
  double get linearFactor => _d(144, 1, 1);
  double get rounding => _d(45, 0, 0);
  int get decimals => _i(271, 2, 4);
  int get angularDecimals => _i(179, 0, 0);
  int get zeroSuppression => _i(78, 8, 0);
  int get textAbove => _i(77, 1, 0);
  bool get textInsideHorizontal => _i(73, 0, 1) != 0;
  String get decimalSeparator {
    final c = int.tryParse(_values[278] ?? '');
    return c == null ? (metric ? ',' : '.') : String.fromCharCode(c);
  }

  String get postfix => _values[3] ?? '';
  AcColor get lineColor => AcColor(_i(176, 0, 0));
  AcColor get extColor => AcColor(_i(177, 0, 0));
  AcColor get textColor => AcColor(_i(178, 0, 0));

  /// Formats a linear measurement.
  String formatLinear(double v) {
    var x = v * linearFactor;
    if (rounding > 0) x = (x / rounding).roundToDouble() * rounding;
    return _fmt(x, decimals);
  }

  String formatAngle(double radians) => '${_fmt(radToDeg(radians), angularDecimals)}°';

  String _fmt(double x, int dec) {
    var s = x.toStringAsFixed(dec.clamp(0, 8));
    if (zeroSuppression & 8 != 0 && s.contains('.')) {
      s = s.replaceFirst(RegExp(r'\.?0+$'), '');
    }
    if (zeroSuppression & 4 != 0 && s.startsWith('0.')) s = s.substring(1);
    if (s == '-0') s = '0';
    return s.replaceFirst('.', decimalSeparator);
  }

  /// The dimension text for [measurement] given an override.
  String text(String override, String measured) {
    if (override.isEmpty) return postfix.isEmpty ? measured : postfix.replaceFirst('<>', measured);
    if (override == '.') return '';
    return override.replaceAll('<>', measured);
  }
}

/// Default ISO-25 dimension variables.
List<RawTag> iso25DimVars() => const [
      RawTag(41, '2.5'),
      RawTag(42, '0.625'),
      RawTag(44, '1.25'),
      RawTag(140, '2.5'),
      RawTag(141, '2.5'),
      RawTag(147, '0.625'),
      RawTag(73, '0'),
      RawTag(74, '0'),
      RawTag(77, '1'),
      RawTag(78, '8'),
      RawTag(271, '2'),
      RawTag(278, '44'),
    ];

enum DimType {
  linear(0),
  aligned(1),
  angular(2),
  diameter(3),
  radius(4),
  angular3p(5),
  ordinate(6);

  final int code;
  const DimType(this.code);
  static DimType fromCode(int c) => values.firstWhere((t) => t.code == (c & 7), orElse: () => linear);
}

/// An associative-style dimension whose graphics live in an anonymous block.
///
/// Point roles follow DXF:
/// - linear/aligned: [p13]/[p14] extension line origins, [defPoint] on the
///   dimension line.
/// - angular3p: [p15] vertex, [p13]/[p14] points on each side, [defPoint] on
///   the dimension arc.
/// - angular (2-line): [p13]-[p14] first line, [p15]-[defPoint] second line,
///   [p16] on the dimension arc.
/// - radius: [defPoint] center, [p15] point on the curve.
/// - diameter: [p15] and [defPoint] opposite points on the curve.
class DimensionEntity extends Entity {
  final DimType dimType;
  final String blockName;
  final Vec3 defPoint;
  final Vec3 textMid;
  final bool userText;
  final String textOverride;
  final String style;
  final double measurement;
  final double rotation;
  final double textRotation;
  final Vec3? p13, p14, p15, p16;
  final double leaderLength;

  const DimensionEntity({
    required this.dimType,
    this.blockName = '',
    required this.defPoint,
    required this.textMid,
    this.userText = false,
    this.textOverride = '',
    this.style = 'Standard',
    this.measurement = 0,
    this.rotation = 0,
    this.textRotation = 0,
    this.p13,
    this.p14,
    this.p15,
    this.p16,
    this.leaderLength = 0,
    EntityCommon common = const EntityCommon(),
  }) : super(common);

  DimensionEntity copyWith({
    String? blockName,
    Vec3? defPoint,
    Vec3? textMid,
    bool? userText,
    String? textOverride,
    String? style,
    double? measurement,
    double? rotation,
    Vec3? p13,
    Vec3? p14,
    Vec3? p15,
    Vec3? p16,
    EntityCommon? common,
  }) =>
      DimensionEntity(
        dimType: dimType,
        blockName: blockName ?? this.blockName,
        defPoint: defPoint ?? this.defPoint,
        textMid: textMid ?? this.textMid,
        userText: userText ?? this.userText,
        textOverride: textOverride ?? this.textOverride,
        style: style ?? this.style,
        measurement: measurement ?? this.measurement,
        rotation: rotation ?? this.rotation,
        textRotation: textRotation,
        p13: p13 ?? this.p13,
        p14: p14 ?? this.p14,
        p15: p15 ?? this.p15,
        p16: p16 ?? this.p16,
        leaderLength: leaderLength,
        common: common ?? this.common,
      );

  /// Computes the measured value from the definition points.
  double measure() {
    Vec2 v(Vec3? p) => (p ?? Vec3.zero).xy;
    switch (dimType) {
      case DimType.linear:
        return (v(p14) - v(p13)).dot(Vec2.polar(1, rotation)).abs();
      case DimType.aligned:
        return v(p14).distanceTo(v(p13));
      case DimType.radius || DimType.diameter:
        return v(p15).distanceTo(defPoint.xy);
      case DimType.angular3p:
        final (a1, a2) = angularRays();
        return ccwSweep(a1, a2);
      case DimType.angular:
        final (a1, a2) = angularRays();
        return ccwSweep(a1, a2);
      case DimType.ordinate:
        return 0;
    }
  }

  /// Vertex of an angular dimension.
  Vec2 get vertex {
    if (dimType == DimType.angular3p) return (p15 ?? Vec3.zero).xy;
    final xs = intersectCurves(Line2((p13 ?? Vec3.zero).xy, (p14 ?? Vec3.zero).xy),
        Line2((p15 ?? Vec3.zero).xy, defPoint.xy), extendA: true, extendB: true);
    return xs.isEmpty ? (p14 ?? Vec3.zero).xy : xs.first;
  }

  /// Arc location point for angular dimensions.
  Vec2 get arcPoint => dimType == DimType.angular3p ? defPoint.xy : (p16 ?? defPoint).xy;

  /// Start and end ray angles (CCW) of an angular dimension, chosen so the
  /// arc passes through [arcPoint].
  (double, double) angularRays() {
    final v = vertex;
    Vec2 far(Vec2 a, Vec2 b) => a.distanceTo(v) >= b.distanceTo(v) ? a : b;
    final Vec2 r1, r2;
    if (dimType == DimType.angular3p) {
      r1 = (p13 ?? Vec3.zero).xy;
      r2 = (p14 ?? Vec3.zero).xy;
    } else {
      r1 = far((p13 ?? Vec3.zero).xy, (p14 ?? Vec3.zero).xy);
      r2 = far((p15 ?? Vec3.zero).xy, defPoint.xy);
    }
    final a1 = normalizeAngle((r1 - v).angle), a2 = normalizeAngle((r2 - v).angle);
    final ap = (arcPoint - v).angle;
    // The arc may sit in any of the four sectors formed by the two lines.
    for (final (s, e) in [(a1, a2), (a2, a1), (normalizeAngle(a1 + math.pi), a2), (a2, normalizeAngle(a1 + math.pi)),
      (a1, normalizeAngle(a2 + math.pi)), (normalizeAngle(a2 + math.pi), a1)]) {
      if (angleInSweep(ap, s, e) && ccwSweep(s, e) <= math.pi + 1e-9) return (s, e);
    }
    return (a1, a2);
  }

  @override
  String get dxfType => 'DIMENSION';
  @override
  DimensionEntity withCommon(EntityCommon common) => copyWith(common: common);
  @override
  List<Curve2> get curves => const [];
  @override
  BBox2 get bbox => BBox2.fromPoints([defPoint.xy, textMid.xy, for (final p in [p13, p14, p15, p16]) if (p != null) p.xy]);

  @override
  DimensionEntity transform(Matrix3 m) {
    Vec3? t(Vec3? p) => p == null ? null : m.transform(p.xy).toVec3(p.z);
    final dir = m.transformVector(Vec2.polar(1, rotation));
    var out = DimensionEntity(
      dimType: dimType,
      blockName: blockName,
      defPoint: t(defPoint)!,
      textMid: t(textMid)!,
      userText: userText,
      textOverride: textOverride,
      style: style,
      measurement: measurement,
      rotation: normalizeAngle(dir.angle),
      textRotation: textRotation,
      p13: t(p13),
      p14: t(p14),
      p15: t(p15),
      p16: t(p16),
      leaderLength: leaderLength * m.uniformScale,
      common: common,
    );
    if (m.isReflection && dimType == DimType.angular3p) out = out.copyWith(p13: out.p14, p14: out.p13);
    return out;
  }

  @override
  DimensionEntity translate3(Vec3 delta) => copyWith(
      defPoint: defPoint + delta,
      textMid: textMid + delta,
      p13: p13 == null ? null : p13! + delta,
      p14: p14 == null ? null : p14! + delta,
      p15: p15 == null ? null : p15! + delta,
      p16: p16 == null ? null : p16! + delta);

  @override
  List<Vec2> get gripPoints => switch (dimType) {
        DimType.linear || DimType.aligned => [p13!.xy, p14!.xy, defPoint.xy, textMid.xy],
        DimType.radius || DimType.diameter => [p15!.xy, defPoint.xy, textMid.xy],
        DimType.angular3p => [p13!.xy, p14!.xy, p15!.xy, defPoint.xy, textMid.xy],
        _ => [textMid.xy],
      };

  @override
  Entity? moveGrip(int index, Vec2 to) {
    final grips = gripPoints;
    if (index == grips.length - 1) return copyWith(textMid: to.toVec3(), userText: true);
    final p = to.toVec3();
    return switch (dimType) {
      DimType.linear || DimType.aligned => switch (index) {
          0 => copyWith(p13: p),
          1 => copyWith(p14: p),
          _ => copyWith(defPoint: p, userText: false),
        },
      DimType.radius || DimType.diameter => index == 0 ? copyWith(p15: p) : copyWith(defPoint: p),
      DimType.angular3p => switch (index) {
          0 => copyWith(p13: p),
          1 => copyWith(p14: p),
          2 => copyWith(p15: p),
          _ => copyWith(defPoint: p),
        },
      _ => null,
    };
  }

  @override
  Map<String, String> describe() => {
        'type': dimType.name,
        'measurement': measurement.toStringAsFixed(4),
        'style': style,
        if (textOverride.isNotEmpty) 'text override': textOverride,
      };
}

/// Builds the graphics of [dim] (lines, arrowheads, text, defpoints).
List<Entity> buildDimensionGeometry(DimensionEntity dim, DimStyle st) {
  final s = st.scale;
  final asz = st.arrowSize * s, exo = st.extOffset * s, exe = st.extExtension * s;
  final th = st.textHeight * s, gap = st.textGap * s;
  const byBlock = EntityCommon(color: AcColor.byBlock, linetype: 'ByBlock', lineweight: Lineweight.byBlock);
  EntityCommon col(AcColor c) => c.aci == 0 ? byBlock : byBlock.copyWith(color: c);
  final lineC = col(st.lineColor), extC = col(st.extColor), textC = col(st.textColor);
  const defC = EntityCommon(layer: 'Defpoints');
  final out = <Entity>[];

  void line(Vec2 a, Vec2 b, EntityCommon c) {
    if (a.distanceTo(b) > 1e-12) out.add(LineEntity(a.toVec3(), b.toVec3(), c));
  }

  void arrow(Vec2 tip, Vec2 towardTail) {
    final u = towardTail.normalized;
    if (u == Vec2.zero) return;
    final back = tip + u * asz;
    final n = u.perp * (asz / 6);
    out.add(SolidEntity([tip.toVec3(), (back + n).toVec3(), (back - n).toVec3()], lineC));
  }

  double readable(double a) {
    final n = normalizeAngle(a);
    return n > math.pi / 2 + 1e-9 && n <= 3 * math.pi / 2 + 1e-9 ? normalizeAngle(n + math.pi) : n;
  }

  void text(String value, Vec2 at, double angle) {
    if (value.isEmpty) return;
    out.add(MTextEntity(insertion: at.toVec3(), text: value, height: th, attachment: 5, rotation: angle, style: 'Standard', common: textC));
  }

  final measured = dim.measure();
  switch (dim.dimType) {
    case DimType.linear || DimType.aligned:
      final a = dim.p13!.xy, b = dim.p14!.xy;
      final dir = dim.dimType == DimType.aligned ? (b - a).normalized : Vec2.polar(1, dim.rotation);
      if (dir == Vec2.zero) break;
      final loc = dim.defPoint.xy;
      final d1 = loc + dir * (a - loc).dot(dir), d2 = loc + dir * (b - loc).dot(dir);
      for (final (p, d) in [(a, d1), (b, d2)]) {
        final n = (d - p).normalized;
        if (n == Vec2.zero) continue;
        if (p.distanceTo(d) > exo) line(p + n * exo, d + n * exe, extC);
      }
      final value = st.text(dim.textOverride, st.formatLinear(measured));
      final angle = readable((d2 - d1).length > 1e-12 ? (d2 - d1).angle : dir.angle);
      final tw = TextMetrics.width(value, th);
      final length = d1.distanceTo(d2);
      final u = (d2 - d1).normalized == Vec2.zero ? dir : (d2 - d1).normalized;
      final inside = length >= 2 * asz + (st.textAbove == 0 ? tw + 2 * gap : 0);
      if (inside) {
        arrow(d1, u);
        arrow(d2, -u);
      } else {
        arrow(d1, -u);
        arrow(d2, u);
        line(d1 - u * (2 * asz), d1, lineC);
        line(d2, d2 + u * (2 * asz), lineC);
      }
      final mid = d1.midpoint(d2);
      final up = Vec2.polar(1, angle).perp;
      final textAt = dim.userText ? dim.textMid.xy : (st.textAbove != 0 ? mid + up * (gap + th / 2) : mid);
      if (st.textAbove == 0 && !dim.userText && inside && length > tw + 2 * gap) {
        final half = (tw / 2 + gap);
        line(d1, mid - u * half, lineC);
        line(mid + u * half, d2, lineC);
      } else {
        line(d1, d2, lineC);
      }
      text(value, textAt, angle);
      out.addAll([PointEntity(a.toVec3(), defC), PointEntity(b.toVec3(), defC), PointEntity(loc.toVec3(), defC)]);
    case DimType.radius || DimType.diameter:
      final isDia = dim.dimType == DimType.diameter;
      final far = dim.p15!.xy, near = dim.defPoint.xy;
      final center = isDia ? far.midpoint(near) : near;
      final r = isDia ? far.distanceTo(near) / 2 : far.distanceTo(near);
      final u = (far - center).normalized;
      if (u == Vec2.zero) break;
      final value = st.text(dim.textOverride, '${isDia ? '⌀' : 'R'}${st.formatLinear(measured)}');
      final tw = TextMetrics.width(value, th);
      final angle = readable(u.angle);
      final outsideText = dim.userText ? dim.textMid.xy : far + u * (asz + gap + tw / 2);
      arrow(far, -u);
      if (isDia) {
        arrow(near, u);
        line(near, far, lineC);
      } else {
        line(center, far, lineC);
      }
      final textOutside = (outsideText - center).length > r;
      if (textOutside) line(far, far + u * ((outsideText - far).length - tw / 2 - gap).clamp(0, double.infinity), lineC);
      final up = Vec2.polar(1, angle).perp;
      text(value, textOutside ? outsideText + up * (gap + th / 2) * (st.textAbove != 0 ? 1 : 0) : outsideText, angle);
      if (!isDia && st.centerMark > 0) {
        final c = st.centerMark * s;
        line(center - Vec2(c, 0), center + Vec2(c, 0), lineC);
        line(center - Vec2(0, c), center + Vec2(0, c), lineC);
      }
      out.addAll([PointEntity(far.toVec3(), defC), PointEntity(near.toVec3(), defC)]);
    case DimType.angular3p || DimType.angular:
      final v = dim.vertex;
      final (a1, a2) = dim.angularRays();
      final r = dim.arcPoint.distanceTo(v);
      if (r < 1e-12) break;
      final arc = Arc2(v, r, a1, a2);
      out.add(ArcEntity.fromArc(arc, lineC));
      final pts = dim.dimType == DimType.angular3p
          ? [dim.p13!.xy, dim.p14!.xy]
          : [dim.p13!.xy.distanceTo(v) > dim.p14!.xy.distanceTo(v) ? dim.p13!.xy : dim.p14!.xy, dim.p15!.xy.distanceTo(v) > dim.defPoint.xy.distanceTo(v) ? dim.p15!.xy : dim.defPoint.xy];
      for (final (p, ang) in [(pts[0], a1), (pts[1], a2)]) {
        final dist = p.distanceTo(v);
        final onArc = v + Vec2.polar(r, ang);
        if (r > dist + exo) line(v + Vec2.polar(dist + exo, ang), v + Vec2.polar(r + exe, ang), extC);
        if (r < dist - exo) line(v + Vec2.polar(dist - exo, ang), v + Vec2.polar(r - exe, ang), extC);
        if ((r - dist).abs() <= exo) line(onArc, onArc, extC);
      }
      arrow(arc.start, arc.derivativeAt(0));
      arrow(arc.end, -arc.derivativeAt(1));
      final value = st.text(dim.textOverride, st.formatAngle(measured));
      final mid = arc.midpoint;
      final out1 = (mid - v).normalized;
      final angle = readable(out1.perp.angle);
      text(value, dim.userText ? dim.textMid.xy : mid + out1 * (gap + th / 2), angle);
      out.add(PointEntity(v.toVec3(), defC));
    case DimType.ordinate:
      break;
  }
  return out;
}

extension DrawingDimensions on Drawing {
  String get currentDimStyle => header.getString(r'$DIMSTYLE') ?? 'Standard';

  DimStyle dimStyle(String name) {
    final r = table(TableType.dimstyle)[name] ?? table(TableType.dimstyle)['Standard'];
    final metric = header.getInt(r'$MEASUREMENT') != 0;
    return DimStyle(r?.name ?? name, r?.extra ?? const [], metric: metric);
  }

  /// Entities displayed by [dim]: its block content, or freshly built
  /// geometry if the block is missing.
  List<Entity> dimensionParts(DimensionEntity dim) {
    final b = dim.blockName.isEmpty ? null : block(dim.blockName);
    if (b != null) return blockEntities(b).toList();
    return buildDimensionGeometry(dim, dimStyle(dim.style));
  }
}
