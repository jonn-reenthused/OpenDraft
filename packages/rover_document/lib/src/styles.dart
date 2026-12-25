import 'drawing.dart';
import 'tables.dart';
import 'tags.dart';

/// Tags an entity was read from. Set by file readers on the exact instance
/// they load; any edit creates a new instance without it, so writers can emit
/// unmodified entities verbatim and regenerate edited ones.
final Expando<List<RawTag>> dxfSource = Expando('dxfSource');

double? _tagDouble(List<RawTag> tags, int code) {
  for (final t in tags) {
    if (t.code == code) return double.tryParse(t.value.trim());
  }
  return null;
}

String? _tagString(List<RawTag> tags, int code) {
  for (final t in tags) {
    if (t.code == code) return t.value;
  }
  return null;
}

/// Replaces (or appends) group [code] in [tags].
List<RawTag> setTag(List<RawTag> tags, int code, String value) {
  final out = List.of(tags);
  final i = out.indexWhere((t) => t.code == code);
  if (i >= 0) {
    out[i] = RawTag(code, value);
  } else {
    out.add(RawTag(code, value));
  }
  return out;
}

/// Text style properties (STYLE table record).
class TextStyleInfo {
  final String name;
  final double fixedHeight;
  final double widthFactor;
  final double obliqueDegrees;
  final String fontFile;
  const TextStyleInfo({this.name = 'Standard', this.fixedHeight = 0, this.widthFactor = 1, this.obliqueDegrees = 0, this.fontFile = 'txt'});

  /// Display font family for this style (TrueType fonts map to their family
  /// name; SHX fonts use a sans-serif substitute).
  String get fontFamily {
    final f = fontFile.toLowerCase();
    if (f.endsWith('.ttf') || f.endsWith('.otf') || f.endsWith('.ttc')) {
      final base = fontFile.split(RegExp(r'[\\/]')).last;
      final stem = base.substring(0, base.lastIndexOf('.'));
      return switch (stem.toLowerCase()) {
        'arial' => 'Arial',
        'times' => 'Times New Roman',
        'cour' => 'Courier New',
        'calibri' => 'Calibri',
        _ => stem,
      };
    }
    return 'Helvetica';
  }

  static TextStyleInfo fromRecord(TableRecord r) => TextStyleInfo(
        name: r.name,
        fixedHeight: _tagDouble(r.extra, 40) ?? 0,
        widthFactor: _tagDouble(r.extra, 41) ?? 1,
        obliqueDegrees: _tagDouble(r.extra, 50) ?? 0,
        fontFile: _tagString(r.extra, 3) ?? 'txt',
      );
}

/// A text style record from its properties.
GenericRecord textStyleRecord(String name, {String font = 'txt', double height = 0, double widthFactor = 1}) =>
    GenericRecord(
      type: TableType.style,
      name: name,
      extra: [
        RawTag(40, '$height'),
        RawTag(41, '$widthFactor'),
        const RawTag(50, '0.0'),
        const RawTag(71, '0'),
        RawTag(42, '${height == 0 ? 2.5 : height}'),
        RawTag(3, font),
        const RawTag(4, ''),
      ],
    );

extension DrawingStyles on Drawing {
  String get currentTextStyle => header.getString(r'$TEXTSTYLE') ?? 'Standard';

  TextStyleInfo textStyle(String name) {
    final r = table(TableType.style)[name];
    return r == null ? TextStyleInfo(name: name) : TextStyleInfo.fromRecord(r);
  }
}
