import 'dart:io';
import 'dart:typed_data';

import 'package:rover_geometry/rover_geometry.dart';

/// Minimal TrueType outline reader: cmap, loca/glyf (simple and composite
/// glyphs), hmtx, and TrueType collections. CFF/OpenType fonts report no
/// outlines — glyph extraction returns `null` for them.
class TtfFont {
  final ByteData _d;
  final int unitsPerEm;
  final int _numGlyphs;
  final Uint32List _loca;
  final int _glyf;
  final List<int> _advances;
  final int Function(int rune) _cmap;

  TtfFont._(this._d, this.unitsPerEm, this._numGlyphs, this._loca, this._glyf, this._advances, this._cmap);

  /// Loads font [index] of a TTF or TTC file.
  static TtfFont? load(String path, {int index = 0}) {
    try {
      return parse(File(path).readAsBytesSync(), index: index);
    } catch (_) {
      return null;
    }
  }

  /// Parses font [index] of TTF/TTC bytes, or `null` for non-TrueType data.
  static TtfFont? parse(List<int> bytes, {int index = 0}) {
    final d = ByteData.sublistView(Uint8List.fromList(bytes));
    if (d.lengthInBytes < 12) return null;
    var base = 0;
    if (d.getUint32(0) == 0x74746366) {
      // 'ttcf' collection: version, numFonts, offsets.
      final n = d.getUint32(8);
      if (index < 0 || index >= n) return null;
      base = d.getUint32(12 + index * 4);
    }
    final numTables = d.getUint16(base + 4);
    final tables = <String, int>{};
    for (var i = 0; i < numTables; i++) {
      final e = base + 12 + i * 16;
      tables[String.fromCharCodes([for (var j = 0; j < 4; j++) d.getUint8(e + j)])] = d.getUint32(e + 8);
    }
    final head = tables['head'], maxp = tables['maxp'], loca = tables['loca'];
    final glyf = tables['glyf'], hhea = tables['hhea'], hmtx = tables['hmtx'], cmap = tables['cmap'];
    if ([head, maxp, loca, glyf, hhea, hmtx, cmap].contains(null)) return null;
    final unitsPerEm = d.getUint16(head! + 18);
    final numGlyphs = d.getUint16(maxp! + 4);
    final longLoca = d.getInt16(head + 50) != 0;
    final lo = Uint32List(numGlyphs + 1);
    for (var i = 0; i <= numGlyphs; i++) {
      lo[i] = longLoca ? d.getUint32(loca! + i * 4) : d.getUint16(loca! + i * 2) * 2;
    }
    final nMetrics = d.getUint16(hhea! + 34);
    final adv = List<int>.filled(numGlyphs, 0);
    for (var i = 0; i < numGlyphs; i++) {
      adv[i] = d.getUint16(hmtx! + (i < nMetrics ? i * 4 : (nMetrics - 1) * 4));
    }
    final map = _readCmap(d, cmap!);
    if (unitsPerEm <= 0 || numGlyphs <= 0 || map == null) return null;
    return TtfFont._(d, unitsPerEm, numGlyphs, lo, glyf!, adv, map);
  }

  /// Glyph index for [rune], or 0 (`.notdef`) when unmapped.
  int glyphIndex(int rune) => _cmap(rune);

  /// Advance width in font units.
  int advanceWidth(int gid) => gid >= 0 && gid < _advances.length ? _advances[gid] : 0;

  /// Contours of glyph [gid] as point lists in font units (Y up),
  /// lines and quadratic curves encoded as (x, y, onCurve).
  List<List<(double, double, bool)>>? glyphContours(int gid) {
    if (gid < 0 || gid >= _numGlyphs) return null;
    final start = _glyf + _loca[gid];
    if (_loca[gid] == _loca[gid + 1]) return const [];
    return _glyph(start, 0);
  }

  /// Polygonized contours of glyph [gid] in font units (Y up).
  List<List<Vec2>>? glyphPolygons(int gid, {double tolerance = 4}) {
    final c = glyphContours(gid);
    if (c == null) return null;
    return [for (final pts in c) _flatten(pts, tolerance)];
  }

  List<List<(double, double, bool)>>? _glyph(int at, int depth) {
    if (depth > 8) return null;
    final n = _d.getInt16(at);
    if (n >= 0) {
      // Simple glyph.
      final endPts = [for (var i = 0; i < n; i++) _d.getUint16(at + 10 + i * 2)];
      var p = at + 10 + n * 2;
      final instrLen = _d.getUint16(p);
      p += 2 + instrLen;
      final count = endPts.isEmpty ? 0 : endPts.last + 1;
      final flags = <int>[];
      while (flags.length < count) {
        final f = _d.getUint8(p++);
        flags.add(f);
        if (f & 8 != 0) {
          final rep = _d.getUint8(p++);
          for (var i = 0; i < rep; i++) {
            flags.add(f);
          }
        }
      }
      final xs = <double>[];
      var x = 0;
      for (final f in flags) {
        if (f & 2 != 0) {
          final v = _d.getUint8(p++);
          x += f & 16 != 0 ? v : -v;
        } else {
          x += f & 16 != 0 ? 0 : _d.getInt16(p);
          p += f & 16 != 0 ? 0 : 2;
        }
        xs.add(x.toDouble());
      }
      final ys = <double>[];
      var y = 0;
      for (final f in flags) {
        if (f & 4 != 0) {
          final v = _d.getUint8(p++);
          y += f & 32 != 0 ? v : -v;
        } else {
          y += f & 32 != 0 ? 0 : _d.getInt16(p);
          p += f & 32 != 0 ? 0 : 2;
        }
        ys.add(y.toDouble());
      }
      final out = <List<(double, double, bool)>>[];
      var s = 0;
      for (final e in endPts) {
        out.add([for (var i = s; i <= e; i++) (xs[i], ys[i], flags[i] & 1 != 0)]);
        s = e + 1;
      }
      return out;
    }
    // Composite glyph.
    const argWords = 1, argXy = 2, roundXy = 4, hasScale = 8, more = 32, hasXyScale = 64, hasMatrix = 128;
    final out = <List<(double, double, bool)>>[];
    var p = at + 10;
    while (true) {
      final f = _d.getUint16(p), cg = _d.getUint16(p + 2);
      p += 4;
      double a1 = 0, a2 = 0;
      if (f & argWords != 0) {
        a1 = _d.getInt16(p).toDouble();
        a2 = _d.getInt16(p + 2).toDouble();
        p += 4;
      } else {
        a1 = _d.getInt8(p).toDouble();
        a2 = _d.getInt8(p + 1).toDouble();
        p += 2;
      }
      double dx = 0, dy = 0;
      if (f & argXy != 0) {
        dx = a1;
        dy = a2;
      }
      double sx = 1, sy = 1, m01 = 0, m10 = 0;
      if (f & hasScale != 0) {
        sx = sy = _f2dot14(_d.getInt16(p));
        p += 2;
      } else if (f & hasXyScale != 0) {
        sx = _f2dot14(_d.getInt16(p));
        sy = _f2dot14(_d.getInt16(p + 2));
        p += 4;
      } else if (f & hasMatrix != 0) {
        sx = _f2dot14(_d.getInt16(p));
        m01 = _f2dot14(_d.getInt16(p + 2));
        m10 = _f2dot14(_d.getInt16(p + 4));
        sy = _f2dot14(_d.getInt16(p + 6));
        p += 8;
      }
      final inner = _glyph(_glyf + _loca[cg], depth + 1);
      if (inner != null) {
        for (final c in inner) {
          out.add([
            for (final (px, py, on) in c)
              (
                (px * sx + py * m10 + dx) * (f & roundXy != 0 ? 1 : 1).toDouble(),
                (px * m01 + py * sy + dy).toDouble(),
                on
              )
          ]);
        }
      }
      if (f & more == 0) break;
    }
    return out;
  }

  static double _f2dot14(int v) => v / 16384;

  /// Turns a contour's on/off-curve points into a polygon. Consecutive
  /// off-curve points imply on-curve midpoints (TrueType rule).
  static List<Vec2> _flatten(List<(double, double, bool)> pts, double tolerance) {
    // Expand to a control list of alternating on/off points.
    final n = pts.length;
    if (n == 0) return const [];
    final exp = <(double, double, bool)>[];
    for (var i = 0; i < n; i++) {
      final a = pts[i], b = pts[(i + 1) % n];
      exp.add(a);
      if (!a.$3 && !b.$3) exp.add(((a.$1 + b.$1) / 2, (a.$2 + b.$2) / 2, true));
    }
    final out = <Vec2>[];
    final m = exp.length;
    // Start at an on-curve point.
    var start = 0;
    while (start < m && !exp[start].$3) {
      start++;
    }
    for (var i = 0; i < m; i++) {
      final cur = exp[(start + i) % m];
      final nxt = exp[(start + i + 1) % m];
      if (cur.$3) {
        if (nxt.$3) {
          out.add(Vec2(cur.$1, cur.$2));
        } else {
          final end = exp[(start + i + 2) % m];
          // Quadratic Bezier cur -> nxt -> end.
          final dx = end.$1 - cur.$1, dy = end.$2 - cur.$2;
          final steps = ((dx * dx + dy * dy) / (tolerance * tolerance * 64)).clamp(2.0, 32.0).ceil();
          for (var k = 0; k <= steps; k++) {
            final t = k / steps, u = 1 - t;
            out.add(Vec2(u * u * cur.$1 + 2 * t * u * nxt.$1 + t * t * end.$1,
                u * u * cur.$2 + 2 * t * u * nxt.$2 + t * t * end.$2));
          }
          i++;
        }
      }
    }
    return out;
  }

  /// Builds a cmap lookup, preferring full-Unicode subtables.
  static int Function(int rune)? _readCmap(ByteData d, int at) {
    final num = d.getUint16(at + 2);
    (int, int Function(int))? best;
    var bestScore = -1;
    for (var i = 0; i < num; i++) {
      final platform = d.getUint16(at + 4 + i * 8);
      final off = at + d.getUint32(at + 8 + i * 8);
      final fmt = d.getUint16(off);
      int Function(int)? fn;
      var score = 0;
      if (fmt == 4) {
        fn = _cmap4(d, off);
        score = platform == 3 ? 2 : (platform == 0 ? 1 : 0);
      } else if (fmt == 12) {
        fn = _cmap12(d, off);
        score = 3;
      }
      if (fn != null && score > bestScore) {
        best = (score, fn);
        bestScore = score;
      }
    }
    return best?.$2;
  }

  static int Function(int) _cmap12(ByteData d, int at) {
    final n = d.getUint32(at + 12);
    int find(int rune) {
      var lo = 0, hi = n - 1;
      while (lo <= hi) {
        final mid = (lo + hi) >> 1;
        final e = at + 16 + mid * 12;
        final a = d.getUint32(e), b = d.getUint32(e + 4);
        if (rune < a) {
          hi = mid - 1;
        } else if (rune > b) {
          lo = mid + 1;
        } else {
          return d.getUint32(e + 8) + rune - a;
        }
      }
      return 0;
    }

    return find;
  }

  static int Function(int) _cmap4(ByteData d, int at) {
    final segCount = d.getUint16(at + 6) ~/ 2;
    final endBase = at + 14;
    final startBase = endBase + segCount * 2 + 2;
    final deltaBase = startBase + segCount * 2;
    final rangeBase = deltaBase + segCount * 2;
    int find(int rune) {
      for (var i = 0; i < segCount; i++) {
        final end = d.getUint16(endBase + i * 2);
        if (rune > end) continue;
        final start = d.getUint16(startBase + i * 2);
        if (rune < start) return 0;
        final rangeOff = d.getUint16(rangeBase + i * 2);
        if (rangeOff == 0) return (rune + d.getInt16(deltaBase + i * 2)) & 0xFFFF;
        final g = rangeBase + i * 2 + rangeOff + (rune - start) * 2;
        final glyph = d.getUint16(g);
        return glyph == 0 ? 0 : (glyph + d.getInt16(deltaBase + i * 2)) & 0xFFFF;
      }
      return 0;
    }

    return find;
  }
}

/// Candidate directories that hold TrueType fonts, per platform.
List<String> fontSearchDirs() {
  if (Platform.isMacOS) {
    return ['/System/Library/Fonts', '/System/Library/Fonts/Supplemental', '/Library/Fonts', '${Platform.environment['HOME']}/Library/Fonts'];
  }
  if (Platform.isWindows) {
    return ['${Platform.environment['WINDIR'] ?? r'C:\Windows'}\\Fonts'];
  }
  return ['/usr/share/fonts', '/usr/local/share/fonts', '${Platform.environment['HOME']}/.local/share/fonts', '${Platform.environment['HOME']}/.fonts'];
}

/// Finds a font file by file name (e.g. `arial.ttf`), searching each
/// directory recursively.
String? findFontFile(String name, {List<String>? dirs}) {
  final want = name.split(RegExp(r'[\\/]')).last.toLowerCase();
  for (final dir in dirs ?? fontSearchDirs()) {
    final d = Directory(dir);
    if (!d.existsSync()) continue;
    try {
      for (final f in d.listSync(recursive: true, followLinks: false)) {
        if (f is File && f.path.split(RegExp(r'[\\/]')).last.toLowerCase() == want) return f.path;
      }
    } catch (_) {}
  }
  return null;
}
