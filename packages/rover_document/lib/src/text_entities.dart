import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

import 'entity.dart';
import 'handle.dart';
import 'tags.dart';
import 'text.dart';

/// Horizontal justification (DXF 72).
abstract final class HAlign {
  static const left = 0, center = 1, right = 2, aligned = 3, middle = 4, fit = 5;
}

/// Vertical justification (DXF 73 for TEXT, 74 for ATTRIB/ATTDEF).
abstract final class VAlign {
  static const baseline = 0, bottom = 1, middle = 2, top = 3;
}

/// Properties of single-line text (TEXT, ATTDEF, ATTRIB).
class TextProps {
  final Vec3 insertion;

  /// Second alignment point (DXF 11), used when not left/baseline.
  final Vec3? alignPoint;
  final double height;
  final String value;
  final double rotation;
  final double widthFactor;
  final double oblique;
  final String style;
  final int halign;
  final int valign;

  /// Text generation flags (DXF 71): 2 backwards, 4 upside down.
  final int generation;

  const TextProps({
    required this.insertion,
    this.alignPoint,
    this.height = 2.5,
    this.value = '',
    this.rotation = 0,
    this.widthFactor = 1,
    this.oblique = 0,
    this.style = 'Standard',
    this.halign = HAlign.left,
    this.valign = VAlign.baseline,
    this.generation = 0,
  });

  bool get isDefaultAlignment => halign == HAlign.left && valign == VAlign.baseline;

  TextProps copyWith({
    Vec3? insertion,
    Vec3? Function()? alignPoint,
    double? height,
    String? value,
    double? rotation,
    double? widthFactor,
    String? style,
    int? halign,
    int? valign,
  }) =>
      TextProps(
        insertion: insertion ?? this.insertion,
        alignPoint: alignPoint != null ? alignPoint() : this.alignPoint,
        height: height ?? this.height,
        value: value ?? this.value,
        rotation: rotation ?? this.rotation,
        widthFactor: widthFactor ?? this.widthFactor,
        oblique: oblique,
        style: style ?? this.style,
        halign: halign ?? this.halign,
        valign: valign ?? this.valign,
        generation: generation,
      );

  /// Lays out [display] (defaults to [value]).
  TextLayout layout([String? display]) {
    final text = decodeTextCodes(display ?? value);
    var h = height;
    var wf = clampWidthFactor(widthFactor);
    var rot = rotation;
    final ins = insertion.xy;
    final align = alignPoint?.xy;
    Vec2 anchor;
    double ox = 0, oy = 0;
    if ((halign == HAlign.aligned || halign == HAlign.fit) && align != null && align.distanceTo(ins) > 1e-12) {
      final d = align - ins;
      rot = d.angle;
      final natural = TextMetrics.width(text, h, 1);
      if (natural > 0) {
        if (halign == HAlign.fit) {
          wf = d.length / natural;
        } else {
          h = h * d.length / (natural * wf);
        }
      }
      anchor = ins;
    } else {
      anchor = isDefaultAlignment || align == null ? ins : align;
      final w = TextMetrics.width(text, h, wf);
      ox = switch (halign) {
        HAlign.center || HAlign.middle => -w / 2,
        HAlign.right => -w,
        _ => 0,
      };
      oy = halign == HAlign.middle
          ? -h / 2
          : switch (valign) {
              VAlign.bottom => TextMetrics.descent / TextMetrics.capHeight * h,
              VAlign.middle => -h / 2,
              VAlign.top => -h,
              _ => 0,
            };
    }
    final w = TextMetrics.width(text, h, wf);
    final desc = TextMetrics.descent / TextMetrics.capHeight * h;
    return TextLayout(
      lines: [TextLine(text, Vec2(ox, oy), w)],
      anchor: anchor,
      rotation: rot,
      height: h,
      widthFactor: wf,
      oblique: oblique,
      style: style,
      localBox: BBox2(ox, oy - desc, ox + math.max(w, h * 0.1), oy + h),
    );
  }

  /// Transforms the text, keeping it readable under mirroring (MIRRTEXT=0).
  TextProps transform(Matrix3 m) {
    Vec3 tx(Vec3 p) => m.transform(p.xy).toVec3(p.z);
    final s = m.uniformScale;
    final dir = Vec2.polar(1, rotation);
    var d = m.transformVector(dir).normalized;
    var h = halign, v = valign;
    var ins = tx(insertion);
    var al = alignPoint == null ? null : tx(alignPoint!);
    if (m.isReflection) {
      if (d.dot(dir) < 0 || (d.dot(dir) == 0 && d.cross(dir) > 0)) {
        d = -d;
        h = switch (h) { HAlign.left => HAlign.right, HAlign.right => HAlign.left, _ => h };
        if ((h == HAlign.aligned || h == HAlign.fit) && al != null) (ins, al) = (al, ins);
      } else {
        v = switch (v) { VAlign.top => VAlign.bottom, VAlign.bottom => VAlign.top, VAlign.baseline => VAlign.top, _ => v };
      }
    }
    return TextProps(
      insertion: ins,
      alignPoint: al,
      height: height * s,
      value: value,
      rotation: normalizeAngle(d.angle),
      widthFactor: widthFactor,
      oblique: oblique,
      style: style,
      halign: h,
      valign: v,
      generation: generation,
    );
  }

  TextProps moveTo(Vec2 to) {
    final delta = to - insertion.xy;
    return copyWith(
      insertion: to.toVec3(insertion.z),
      alignPoint: () => alignPoint == null ? null : (alignPoint!.xy + delta).toVec3(alignPoint!.z),
    );
  }

  Map<String, String> describe() => {
        'style': style,
        'height': height.toStringAsFixed(4),
        'rotation': '${radToDeg(rotation).toStringAsFixed(4)}°',
        'start point': 'X=${insertion.x.toStringAsFixed(4)}  Y=${insertion.y.toStringAsFixed(4)}',
      };
}

/// Shared behavior of entities that display single-line text.
abstract class TextLikeEntity extends Entity {
  final TextProps props;
  const TextLikeEntity(this.props, super.common);

  /// The string displayed (attribute definitions show their tag).
  String get displayText => props.value;

  TextLayout get layout => props.layout(displayText);

  TextLikeEntity withProps(TextProps p);

  @override
  List<Curve2> get curves => const [];
  @override
  List<Curve2> get outline => [layout.outline];
  @override
  BBox2 get bbox => layout.outline.bbox;
  @override
  List<Vec2> get gripPoints => [
        props.isDefaultAlignment || props.alignPoint == null ? props.insertion.xy : props.alignPoint!.xy,
      ];
  @override
  Entity? moveGrip(int index, Vec2 to) {
    final cur = gripPoints.first;
    return withProps(props.moveTo(props.insertion.xy + (to - cur)));
  }

  @override
  Entity? transform(Matrix3 m) => withProps(props.transform(m));

  @override
  Entity? translate3(Vec3 delta) => withProps(props.copyWith(insertion: props.insertion + delta));
}

class TextEntity extends TextLikeEntity {
  const TextEntity(super.props, [super.common = const EntityCommon()]);

  @override
  String get dxfType => 'TEXT';
  @override
  TextEntity withCommon(EntityCommon common) => TextEntity(props, common);
  @override
  TextEntity withProps(TextProps p) => TextEntity(p, common);
  @override
  Map<String, String> describe() => {'text': props.value, ...props.describe()};
}

/// Attribute flags (DXF 70).
abstract final class AttFlags {
  static const invisible = 1, constant = 2, verify = 4, preset = 8;
}

/// An attribute definition (ATTDEF) inside a block definition.
class AttDefEntity extends TextLikeEntity {
  final String tag;
  final String prompt;
  final int flags;
  const AttDefEntity(TextProps props, {required this.tag, this.prompt = '', this.flags = 0, EntityCommon common = const EntityCommon()})
      : super(props, common);

  bool get isConstant => flags & AttFlags.constant != 0;
  bool get isInvisible => flags & AttFlags.invisible != 0;
  String get defaultValue => props.value;

  @override
  String get displayText => tag;
  @override
  String get dxfType => 'ATTDEF';
  @override
  AttDefEntity withCommon(EntityCommon common) => AttDefEntity(props, tag: tag, prompt: prompt, flags: flags, common: common);
  @override
  AttDefEntity withProps(TextProps p) => AttDefEntity(p, tag: tag, prompt: prompt, flags: flags, common: common);
  @override
  Map<String, String> describe() => {'tag': tag, 'prompt': prompt, 'default': props.value, ...props.describe()};
}

/// An attribute value (ATTRIB) attached to a block reference.
class AttribEntity extends TextLikeEntity {
  final String tag;
  final int flags;
  const AttribEntity(TextProps props, {required this.tag, this.flags = 0, EntityCommon common = const EntityCommon()})
      : super(props, common);

  bool get isInvisible => flags & AttFlags.invisible != 0;

  AttribEntity withValue(String v) => AttribEntity(props.copyWith(value: v), tag: tag, flags: flags, common: common);

  @override
  String get dxfType => 'ATTRIB';
  @override
  AttribEntity withCommon(EntityCommon common) => AttribEntity(props, tag: tag, flags: flags, common: common);
  @override
  AttribEntity withProps(TextProps p) => AttribEntity(p, tag: tag, flags: flags, common: common);
  @override
  Map<String, String> describe() => {'tag': tag, 'value': props.value, ...props.describe()};
}

/// Multiline text.
class MTextEntity extends Entity {
  final Vec3 insertion;
  final double height;

  /// Reference rectangle width (0 = no wrapping).
  final double width;

  /// Attachment point 1..9 (TL, TC, TR, ML, MC, MR, BL, BC, BR).
  final int attachment;
  final double rotation;

  /// Raw MTEXT content including inline formatting codes.
  final String text;
  final String style;
  final double lineSpacing;

  const MTextEntity({
    required this.insertion,
    required this.text,
    this.height = 2.5,
    this.width = 0,
    this.attachment = 1,
    this.rotation = 0,
    this.style = 'Standard',
    this.lineSpacing = 1,
    EntityCommon common = const EntityCommon(),
  }) : super(common);

  MTextEntity copyWith({Vec3? insertion, String? text, double? height, double? width, int? attachment, double? rotation, EntityCommon? common}) =>
      MTextEntity(
        insertion: insertion ?? this.insertion,
        text: text ?? this.text,
        height: height ?? this.height,
        width: width ?? this.width,
        attachment: attachment ?? this.attachment,
        rotation: rotation ?? this.rotation,
        style: style,
        lineSpacing: lineSpacing,
        common: common ?? this.common,
      );

  /// Plain text with paragraphs separated by newlines.
  String get plainText => mtextParagraphs(text).join('\n');

  TextLayout get layout {
    final h = height;
    final lines = <String>[for (final p in mtextParagraphs(text)) ...wrapText(p, h, width, 1)];
    final gap = h * 5 / 3 * (lineSpacing <= 0 ? 1 : lineSpacing);
    final widths = [for (final l in lines) TextMetrics.width(l, h)];
    final boxW = width > 0 ? width : widths.fold(0.0, math.max);
    final totalH = h + (lines.length - 1) * gap;
    final col = (attachment - 1) % 3, row = (attachment - 1) ~/ 3;
    final top = switch (row) { 0 => 0.0, 1 => totalH / 2, _ => totalH };
    final left = switch (col) { 0 => 0.0, 1 => -boxW / 2, _ => -boxW };
    final out = <TextLine>[];
    for (var i = 0; i < lines.length; i++) {
      final x = switch (col) { 0 => left, 1 => -widths[i] / 2, _ => -widths[i] };
      out.add(TextLine(lines[i], Vec2(x, top - h - i * gap), widths[i]));
    }
    final desc = TextMetrics.descent / TextMetrics.capHeight * h;
    return TextLayout(
      lines: out,
      anchor: insertion.xy,
      rotation: rotation,
      height: h,
      style: style,
      localBox: BBox2(left, top - totalH - desc, left + math.max(boxW, h * 0.1), top),
    );
  }

  @override
  String get dxfType => 'MTEXT';
  @override
  MTextEntity withCommon(EntityCommon common) => copyWith(common: common);
  @override
  List<Curve2> get curves => const [];
  @override
  List<Curve2> get outline => [layout.outline];
  @override
  BBox2 get bbox => layout.outline.bbox;
  @override
  List<Vec2> get gripPoints => [insertion.xy];
  @override
  Entity? moveGrip(int index, Vec2 to) => copyWith(insertion: to.toVec3(insertion.z));

  @override
  MTextEntity translate3(Vec3 delta) => copyWith(insertion: insertion + delta);

  @override
  MTextEntity transform(Matrix3 m) {
    final dir = Vec2.polar(1, rotation);
    var d = m.transformVector(dir).normalized;
    var att = attachment;
    if (m.isReflection) {
      final col = (att - 1) % 3, row = (att - 1) ~/ 3;
      if (d.dot(dir) < 0 || (d.dot(dir) == 0 && d.cross(dir) > 0)) {
        d = -d;
        att = row * 3 + (2 - col) + 1;
      } else {
        att = (2 - row) * 3 + col + 1;
      }
    }
    final s = m.uniformScale;
    return copyWith(
      insertion: m.transform(insertion.xy).toVec3(insertion.z),
      height: height * s,
      width: width * s,
      rotation: normalizeAngle(d.angle),
      attachment: att,
    );
  }

  @override
  Map<String, String> describe() => {
        'contents': plainText,
        'height': height.toStringAsFixed(4),
        'width': width.toStringAsFixed(4),
        'rotation': '${radToDeg(rotation).toStringAsFixed(4)}°',
      };
}

/// Keeps an [AttribEntity] owned by [insert], allocating handles as needed.
AttribEntity ownAttrib(AttribEntity a, Handle insert, Handle Function() next, {bool fresh = false}) {
  final h = fresh || a.handle.isNone ? next() : a.handle;
  return a.withCommon(a.common.copyWith(handle: h, owner: insert));
}

/// Raw SEQEND tags for a block reference with attributes.
List<RawTag> seqendTags(Handle handle, Handle owner, String layer) => [
      RawTag(5, handle.hex),
      RawTag(330, owner.hex),
      const RawTag(100, 'AcDbEntity'),
      RawTag(8, layer),
    ];
