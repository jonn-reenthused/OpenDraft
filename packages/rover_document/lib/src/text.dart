import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

/// Text metrics shared by layout, rendering, and plotting. OpenDraft lays out
/// text with Helvetica-compatible advance widths so that screen and plot
/// output agree. Text height is the cap height, as in AutoCAD.
abstract final class TextMetrics {
  static const capHeight = 0.718;
  static const descent = 0.207;

  /// Helvetica advance widths (1/1000 em) for ASCII 32..126.
  static const _widths = [
    278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, //
    556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556, //
    1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778, //
    667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556, //
    333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556, //
    556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
  ];

  static int charWidth(int rune) => rune >= 32 && rune <= 126 ? _widths[rune - 32] : 556;

  /// Font size (em) for a cap height.
  static double fontSize(double height) => height / capHeight;

  /// Advance width of [s] at cap height [height].
  static double width(String s, double height, [double widthFactor = 1]) {
    var w = 0;
    for (final r in s.runes) {
      w += charWidth(r);
    }
    return w / 1000 * fontSize(height) * widthFactor;
  }
}

/// Replaces TEXT control codes (`%%d`, `%%c`, `%%p`, `%%%`, `%%u`, `%%o`).
String decodeTextCodes(String s) => s.replaceAllMapped(RegExp(r'%%(\d{3}|[dDcCpPuUoO%])'), (m) {
      final c = m[1]!;
      if (RegExp(r'^\d{3}$').hasMatch(c)) return String.fromCharCode(int.parse(c));
      return switch (c.toLowerCase()) {
        'd' => '°',
        'c' => '⌀',
        'p' => '±',
        '%' => '%',
        _ => '',
      };
    });

/// Converts MTEXT content with inline formatting into plain paragraphs.
List<String> mtextParagraphs(String raw) {
  final out = StringBuffer();
  var i = 0;
  while (i < raw.length) {
    final ch = raw[i];
    if (ch == '\\' && i + 1 < raw.length) {
      final code = raw[i + 1];
      switch (code) {
        case 'P':
          out.write('\n');
          i += 2;
        case 'N':
          out.write('\n');
          i += 2;
        case '~':
          out.write('\u00A0');
          i += 2;
        case '\\' || '{' || '}':
          out.write(code);
          i += 2;
        case 'L' || 'l' || 'O' || 'o' || 'K' || 'k':
          i += 2;
        case 'U':
          final m = RegExp(r'^\\U\+([0-9A-Fa-f]{4})').firstMatch(raw.substring(i));
          if (m != null) {
            out.writeCharCode(int.parse(m[1]!, radix: 16));
            i += m[0]!.length;
          } else {
            i += 2;
          }
        case 'S':
          // Stacked fraction \Sa^b; or a/b; or a#b;
          final end = raw.indexOf(';', i);
          final body = end < 0 ? raw.substring(i + 2) : raw.substring(i + 2, end);
          out.write(body.replaceAll(RegExp(r'[\^#]'), '/'));
          i = end < 0 ? raw.length : end + 1;
        default:
          // \f...; \H...; \W...; \Q...; \T...; \A...; \C...; \c...; \p...;
          final end = raw.indexOf(';', i);
          i = end < 0 ? i + 2 : end + 1;
      }
    } else if (ch == '{' || ch == '}') {
      i++;
    } else {
      out.write(ch);
      i++;
    }
  }
  return decodeTextCodes(out.toString()).split('\n');
}

/// A laid-out line of text in the text's local frame (X along the baseline,
/// Y up, origin at the anchor point).
class TextLine {
  final String text;

  /// Baseline-left of the line in local coordinates.
  final Vec2 origin;
  final double width;
  const TextLine(this.text, this.origin, this.width);
}

/// Result of laying out a TEXT, MTEXT, or ATTRIB.
class TextLayout {
  final List<TextLine> lines;

  /// World position of the local origin.
  final Vec2 anchor;
  final double rotation;
  final double height;
  final double widthFactor;
  final double oblique;
  final String style;

  /// Local bounding rectangle.
  final BBox2 localBox;

  const TextLayout({
    required this.lines,
    required this.anchor,
    required this.rotation,
    required this.height,
    this.widthFactor = 1,
    this.oblique = 0,
    this.style = 'Standard',
    required this.localBox,
  });

  Vec2 toWorld(Vec2 local) => anchor + local.rotate(rotation);

  /// World-space outline polygon (closed).
  Polyline2 get outline {
    final b = localBox;
    return Polyline2.fromPoints([
      toWorld(b.min),
      toWorld(Vec2(b.maxX, b.minY)),
      toWorld(b.max),
      toWorld(Vec2(b.minX, b.maxY)),
    ], closed: true);
  }

  static TextLayout empty(Vec2 at) => TextLayout(lines: const [], anchor: at, rotation: 0, height: 0, localBox: BBox2.around(at, 0));
}

/// Wraps [paragraph] to [maxWidth] using [TextMetrics].
List<String> wrapText(String paragraph, double height, double maxWidth, double widthFactor) {
  if (maxWidth <= 0 || TextMetrics.width(paragraph, height, widthFactor) <= maxWidth) return [paragraph];
  final words = paragraph.split(' ');
  final lines = <String>[];
  var cur = '';
  for (final w in words) {
    final cand = cur.isEmpty ? w : '$cur $w';
    if (cur.isNotEmpty && TextMetrics.width(cand, height, widthFactor) > maxWidth) {
      lines.add(cur);
      cur = w;
    } else {
      cur = cand;
    }
  }
  if (cur.isNotEmpty || lines.isEmpty) lines.add(cur);
  return lines;
}

double clampWidthFactor(double f) => f <= 0 || !f.isFinite ? 1 : math.min(f, 100);
