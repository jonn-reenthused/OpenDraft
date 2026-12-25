import 'dart:convert';
import 'dart:typed_data';

import 'package:rover_geometry/rover_geometry.dart';

/// Pixel dimensions of a PNG, JPEG, GIF, BMP, or WebP image from its header.
(int, int)? imageDimensions(Uint8List b) {
  int u16be(int o) => (b[o] << 8) | b[o + 1];
  int u16le(int o) => b[o] | (b[o + 1] << 8);
  int u32be(int o) => (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
  int u32le(int o) => b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);
  if (b.length >= 24 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return (u32be(16), u32be(20));
  if (b.length >= 10 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return (u16le(6), u16le(8));
  if (b.length >= 26 && b[0] == 0x42 && b[1] == 0x4D) return (u32le(18), u32le(22).toSigned(32).abs());
  if (b.length >= 30 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 && b[8] == 0x57 && b[9] == 0x45) {
    final chunk = String.fromCharCodes(b.sublist(12, 16));
    if (chunk == 'VP8X') return (1 + (b[24] | b[25] << 8 | b[26] << 16), 1 + (b[27] | b[28] << 8 | b[29] << 16));
    if (chunk == 'VP8L') {
      final bits = u32le(21);
      return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
    }
    if (chunk == 'VP8 ') return (u16le(26) & 0x3FFF, u16le(28) & 0x3FFF);
  }
  if (b.length >= 4 && b[0] == 0xFF && b[1] == 0xD8) {
    var i = 2;
    while (i + 9 < b.length) {
      if (b[i] != 0xFF) {
        i++;
        continue;
      }
      final marker = b[i + 1];
      if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
        return (u16be(i + 7), u16be(i + 5));
      }
      i += 2 + u16be(i + 2);
    }
  }
  return null;
}

/// Page sizes in PDF points (1/72 inch) from uncompressed page dictionaries.
/// A fallback for when a PDF engine is unavailable; returns an empty list
/// for PDFs that store pages in compressed object streams.
List<Vec2> pdfPageSizes(Uint8List bytes) {
  final text = latin1.decode(bytes, allowInvalid: true);
  final out = <Vec2>[];
  final num = r'(-?[\d.]+)';
  final box = RegExp('/MediaBox\\s*\\[\\s*$num\\s+$num\\s+$num\\s+$num\\s*\\]');
  final page = RegExp(r'/Type\s*/Page(?!s)');
  String? inherited;
  final pagesBox = RegExp(r'/Type\s*/Pages[^>]*?/MediaBox\s*\[[^\]]*\]|/MediaBox\s*\[[^\]]*\][^>]*?/Type\s*/Pages').firstMatch(text);
  if (pagesBox != null) inherited = box.firstMatch(pagesBox[0]!)?[0];
  for (final m in page.allMatches(text)) {
    final start = text.lastIndexOf('obj', m.start);
    final end = text.indexOf('endobj', m.end);
    final dict = text.substring(start < 0 ? m.start : start, end < 0 ? text.length : end);
    final mb = box.firstMatch(dict) ?? (inherited == null ? null : box.firstMatch(inherited));
    if (mb == null) continue;
    final v = [for (var k = 1; k <= 4; k++) double.parse(mb[k]!)];
    var w = (v[2] - v[0]).abs(), h = (v[3] - v[1]).abs();
    final rot = RegExp(r'/Rotate\s+(-?\d+)').firstMatch(dict);
    if (rot != null && (int.parse(rot[1]!) ~/ 90).isOdd) (w, h) = (h, w);
    out.add(Vec2(w, h));
  }
  return out;
}
