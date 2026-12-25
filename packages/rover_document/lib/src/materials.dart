// DXF MATERIAL objects (AcDbMaterial), the rendering-material subset: diffuse
// and specular colors, opacity, and glossiness. Texture-map and photometric
// channels are preserved verbatim in [extra] but not interpreted.

import 'color.dart';
import 'handle.dart';
import 'tags.dart';

/// AcCmEntityColor packing used by material color fields (group 90/91/92):
/// the high byte is the color method, the low three bytes are the payload.
abstract final class MaterialColor {
  static const int byLayer = 0xC0;
  static const int byBlock = 0xC1;
  static const int byColor = 0xC2;
  static const int byAci = 0xC3;

  /// Packs a 0xRRGGBB true color.
  static int rgb(int rgb) => (byColor << 24) | (rgb & 0xFFFFFF);

  /// Decodes the RGB of a packed color (true-color or ACI), or `null` for
  /// ByLayer/ByBlock/other methods.
  static int? unpackRgb(int v) => switch ((v & 0xFFFFFFFF) >> 24) {
        byColor => v & 0xFFFFFF,
        byAci => aciToRgb(v & 0xFF),
        _ => null,
      };
}

/// A parsed MATERIAL object. Every drawing has three special materials:
/// `Global` (the default), `ByLayer`, and `ByBlock`, distinguished by name.
final class MaterialDef {
  final Handle handle;
  final String name;
  final String description;

  /// 0 = the material's diffuse channel follows the entity color;
  /// 1 = override with [diffuseColor].
  final int diffuseMethod;
  final double diffuseFactor;

  /// AcCmEntityColor-packed diffuse color (see [MaterialColor]).
  final int diffuseColor;

  /// 0..1.
  final double opacity;

  /// Specular highlight glossiness 0..1 (higher = tighter highlights).
  final double specularGlossFactor;
  final int specularMethod;
  final double specularFactor;
  final int specularColor;

  /// Which channels are active (bit 0 = diffuse …; 63 = all).
  final int channelFlags;

  /// Tags not modeled above, kept verbatim for round-tripping.
  final List<RawTag> extra;

  const MaterialDef({
    this.handle = Handle.none,
    this.name = '',
    this.description = '',
    this.diffuseMethod = 0,
    this.diffuseFactor = 1,
    this.diffuseColor = 0,
    this.opacity = 1,
    this.specularGlossFactor = 0.5,
    this.specularMethod = 0,
    this.specularFactor = 1,
    this.specularColor = 0,
    this.channelFlags = 127,
    this.extra = const [],
  });

  /// RGB override of the diffuse channel, or `null` when the material follows
  /// the entity color.
  int? get diffuseRgb => diffuseMethod == 1 ? MaterialColor.unpackRgb(diffuseColor) : null;

  MaterialDef copyWith({
    Handle? handle,
    String? name,
    String? description,
    int? diffuseMethod,
    double? diffuseFactor,
    int? diffuseColor,
    double? opacity,
    double? specularGlossFactor,
    int? specularMethod,
    double? specularFactor,
    int? specularColor,
    int? channelFlags,
    List<RawTag>? extra,
  }) =>
      MaterialDef(
        handle: handle ?? this.handle,
        name: name ?? this.name,
        description: description ?? this.description,
        diffuseMethod: diffuseMethod ?? this.diffuseMethod,
        diffuseFactor: diffuseFactor ?? this.diffuseFactor,
        diffuseColor: diffuseColor ?? this.diffuseColor,
        opacity: opacity ?? this.opacity,
        specularGlossFactor: specularGlossFactor ?? this.specularGlossFactor,
        specularMethod: specularMethod ?? this.specularMethod,
        specularFactor: specularFactor ?? this.specularFactor,
        specularColor: specularColor ?? this.specularColor,
        channelFlags: channelFlags ?? this.channelFlags,
        extra: extra ?? this.extra,
      );

  static double _f(Map<int, String> v, int c, double d) => double.tryParse(v[c] ?? '') ?? d;
  static int _i(Map<int, String> v, int c, int d) => int.tryParse(v[c] ?? '') ?? d;

  /// Parses the AcDbMaterial tag list (handle, reactors, and subclass markers
  /// are skipped). Some group codes are positionally reused (73 = diffuse-map
  /// projection AND specular color method), so repeats after the modeled
  /// slots are kept in [extra].
  static MaterialDef fromTags(Iterable<RawTag> tags) {
    final first = <int, String>{};
    final extra = <RawTag>[];
    var name = '', desc = '';
    var seen73 = 0;
    for (final t in tags) {
      switch (t.code) {
        case 5 || 100 || 102 || 330:
          break;
        case 1:
          name = t.value;
        case 2:
          desc = t.value;
        case 73:
          if (seen73++ == 1) {
            first.putIfAbsent(73, () => t.value); // specular color method
          } else {
            extra.add(t);
          }
        case 90:
          extra.add(t); // ambient color / self-illumination: not modeled
        case 40 || 41 || 44 || 45 || 70 || 71 || 91 || 92 || 94 || 140 || 148:
          first.putIfAbsent(t.code, () => t.value);
        default:
          extra.add(t);
      }
    }
    return MaterialDef(
      name: name,
      description: desc,
      diffuseMethod: _i(first, 71, 0),
      diffuseFactor: _f(first, 41, 1),
      diffuseColor: _i(first, 91, 0),
      opacity: _f(first, 140, 1),
      specularGlossFactor: _f(first, 44, 0.5),
      specularMethod: _i(first, 73, 0),
      specularFactor: _f(first, 45, 1),
      specularColor: _i(first, 92, 0),
      channelFlags: _i(first, 94, 127),
      extra: extra,
    );
  }

  /// AcDbMaterial body tags (subclass marker excluded).
  List<RawTag> toTags() => [
        RawTag(1, name),
        if (description.isNotEmpty) RawTag(2, description),
        const RawTag(70, '0'),
        RawTag(40, '$diffuseFactor'),
        RawTag(71, '$diffuseMethod'),
        RawTag(41, '$diffuseFactor'),
        RawTag(91, '$diffuseColor'),
        const RawTag(42, '1'),
        const RawTag(72, '1'),
        const RawTag(3, ''),
        const RawTag(73, '1'), // diffuse-map projection method
        const RawTag(74, '1'),
        const RawTag(75, '1'),
        RawTag(44, '$specularGlossFactor'),
        RawTag(73, '$specularMethod'),
        RawTag(45, '$specularFactor'),
        RawTag(92, '$specularColor'),
        const RawTag(46, '1'),
        const RawTag(77, '1'),
        const RawTag(4, ''),
        const RawTag(78, '1'),
        const RawTag(79, '1'),
        const RawTag(170, '1'),
        RawTag(140, '$opacity'),
        const RawTag(175, '1'),
        const RawTag(7, ''),
        const RawTag(176, '1'),
        const RawTag(177, '1'),
        const RawTag(178, '1'),
        ...extra,
        RawTag(94, '$channelFlags'),
      ];
}
