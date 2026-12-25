import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'ttf.dart';

final Map<String, TtfFont?> _fontCache = {};

TtfFont? _load(String path) => _fontCache.putIfAbsent(path, () => TtfFont.load(path));

/// Fallback fonts used when a style names an SHX font or a file that cannot
/// be found. In order of preference.
const _fallbackFonts = [
  'Arial.ttf',
  'arial.ttf',
  'Helvetica.ttc',
  'DejaVuSans.ttf',
  'LiberationSans-Regular.ttf',
];

/// Resolves the TrueType font for [style], or a fallback when the style's
/// font is SHX or missing. Returns `null` when no usable font exists.
TtfFont? fontForStyle(Drawing d, String style) {
  final rec = d.table(TableType.style)[style];
  final info = rec == null ? const TextStyleInfo() : TextStyleInfo.fromRecord(rec);
  final f = info.fontFile.toLowerCase();
  if (f.endsWith('.ttf') || f.endsWith('.ttc') || f.endsWith('.otf')) {
    final path = findFontFile(info.fontFile);
    if (path != null) {
      final font = _load(path);
      if (font != null) return font;
    }
  }
  for (final name in _fallbackFonts) {
    final path = findFontFile(name);
    if (path == null) continue;
    final font = _load(path);
    if (font != null) return font;
  }
  return null;
}

/// Closed outline loops of [layout]'s text in its world XY plane, using the
/// same Helvetica-compatible advances as the renderer. Outer loops are
/// counter-clockwise and holes clockwise, as `RegionEntity` expects.
/// Returns `null` when no usable TrueType font is found.
List<Polyline2>? textOutlines(Drawing d, TextLayout layout) {
  final font = fontForStyle(d, layout.style);
  if (font == null) return null;
  final fontSize = TextMetrics.fontSize(layout.height);
  final scale = fontSize / font.unitsPerEm;
  final wf = layout.widthFactor;
  final shear = layout.oblique == 0 ? 0.0 : math.tan(layout.oblique);
  final tolerance = font.unitsPerEm / 64;
  final contours = <Polyline2>[];
  for (final line in layout.lines) {
    var pen = line.origin.x;
    for (final rune in line.text.runes) {
      if (rune > 32) {
        final polys = font.glyphPolygons(font.glyphIndex(rune), tolerance: tolerance);
        if (polys != null) {
          for (final c in polys) {
            if (c.length < 3) continue;
            contours.add(Polyline2.fromPoints(
              [
                for (final p in c)
                  layout.toWorld(Vec2(pen + p.x * scale * wf + p.y * scale * shear, line.origin.y + p.y * scale)),
              ],
              closed: true,
            ));
          }
        }
      }
      pen += TextMetrics.charWidth(rune) / 1000 * fontSize * wf;
    }
  }
  // Normalize winding: a contour inside an even number of others is an
  // outer loop (positive area), inside an odd number a hole (negative).
  final result = <Polyline2>[];
  for (var i = 0; i < contours.length; i++) {
    var depth = 0;
    final probe = contours[i].vertices.first.point;
    for (var j = 0; j < contours.length; j++) {
      if (i != j && curveContains(contours[j], probe)) depth++;
    }
    final isOuter = depth.isEven;
    final area = contours[i].signedArea;
    result.add(isOuter == (area > 0) ? contours[i] : contours[i].reversed());
  }
  return result;
}

/// A region holding the outline of a text entity, or `null` when [e] is not
/// text or no usable font is found.
RegionEntity? textRegion(Drawing d, Entity e) {
  final (layout, z) = switch (e) {
    TextLikeEntity t => (t.layout, t.props.insertion.z),
    MTextEntity m => (m.layout, m.insertion.z),
    _ => (null, 0.0),
  };
  if (layout == null) return null;
  final loops = textOutlines(d, layout);
  if (loops == null || loops.isEmpty) return null;
  return RegionEntity(loops, frame: Frame3(Vec3(0, 0, z), Vec3.unitX, Vec3.unitY), common: e.common);
}
