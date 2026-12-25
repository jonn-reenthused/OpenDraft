import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:rover_geometry/rover_geometry.dart';
import 'package:xml/xml.dart';

import 'color.dart';
import 'entities.dart';
import 'entity.dart';

/// Entities parsed from an SVG document, in SVG user units with the Y axis
/// already flipped to CAD orientation (origin at the lower-left).
class SvgImport {
  final List<Entity> entities;

  /// Content size in user units (viewBox or width/height); zero when unknown.
  final Vec2 size;

  /// Elements that were skipped (defs, text, images, unsupported shapes).
  final int skipped;

  const SvgImport(this.entities, this.size, this.skipped);
}

/// Parses an SVG document into drawing entities. Paths and shapes become
/// polylines (curves are flattened); circles without shear stay circles.
/// Stroke (or, failing that, fill) color becomes the entity true color.
SvgImport parseSvg(Uint8List bytes) {
  final doc = XmlDocument.parse(utf8.decode(bytes));
  var skipped = 0;
  void count(int n) => skipped += n;

  final root = doc.rootElement;
  if (root.name.local.toLowerCase() != 'svg') {
    throw const FormatException('Not an SVG document.');
  }

  Vec2 size = Vec2.zero;
  final vb = _viewBox(root.getAttribute('viewBox'));
  if (vb != null) {
    size = Vec2(vb[2], vb[3]);
  } else {
    final w = _length(root.getAttribute('width')), h = _length(root.getAttribute('height'));
    if (w != null && h != null) size = Vec2(w, h);
  }

  final entities = <Entity>[];
  const flip = Matrix3(1, 0, 0, -1, 0, 0); // SVG y-down -> CAD y-up
  for (final el in root.children.whereType<XmlElement>()) {
    entities.addAll(_element(el, flip, const EntityCommon(), count));
  }
  return SvgImport(entities, size, skipped);
}

List<double>? _viewBox(String? s) {
  if (s == null) return null;
  final v = [for (final p in s.trim().split(RegExp(r'[ ,]+'))) double.tryParse(p)];
  if (v.length == 4 && v.every((x) => x != null)) return v.cast<double>();
  return null;
}

double? _length(String? s) {
  if (s == null) return null;
  return double.tryParse(s.trim().replaceAll(RegExp(r'(px|pt|mm|cm|in|pc|%)$'), ''));
}

/// Style lookup that inherits down the tree (only the attributes we use).
EntityCommon _styleOf(XmlElement el, EntityCommon parent) {
  final style = <String, String>{};
  for (final part in (el.getAttribute('style') ?? '').split(';')) {
    final i = part.indexOf(':');
    if (i > 0) style[part.substring(0, i).trim()] = part.substring(i + 1).trim();
  }
  String? at(String n) => el.getAttribute(n) ?? style[n];
  final stroke = at('stroke'), fill = at('fill');
  final paint = (stroke != null && stroke != 'none') ? stroke : (fill != 'none' ? fill : null);
  final color = paint == null ? parent.color : (_svgColor(paint) ?? parent.color);
  return EntityCommon(layer: parent.layer, color: color);
}

AcColor? _svgColor(String s) {
  s = s.trim().toLowerCase();
  if (s == 'none' || s.startsWith('url(')) return null;
  if (s.startsWith('#')) {
    final h = s.substring(1);
    if (h.length == 3) return AcColor.rgb(int.parse(h.split('').map((c) => '$c$c').join(), radix: 16));
    if (h.length == 6) return AcColor.rgb(int.parse(h, radix: 16));
    return null;
  }
  final rgb = RegExp(r'rgb\(\s*(\d+)[,\s]+(\d+)[,\s]+(\d+)').firstMatch(s);
  if (rgb != null) {
    return AcColor.rgb((int.parse(rgb[1]!) << 16) | (int.parse(rgb[2]!) << 8) | int.parse(rgb[3]!));
  }
  const named = {
    'black': 0x000000, 'white': 0xFFFFFF, 'red': 0xFF0000, 'lime': 0x00FF00,
    'green': 0x008000, 'blue': 0x0000FF, 'yellow': 0xFFFF00, 'cyan': 0x00FFFF,
    'aqua': 0x00FFFF, 'magenta': 0xFF00FF, 'fuchsia': 0xFF00FF, 'gray': 0x808080,
    'grey': 0x808080, 'orange': 0xFFA500, 'purple': 0x800080, 'navy': 0x000080,
    'teal': 0x008080, 'olive': 0x808000, 'maroon': 0x800000, 'silver': 0xC0C0C0,
  };
  final v = named[s];
  return v == null ? null : AcColor.rgb(v);
}

Matrix3 _svgTransform(String? s) {
  if (s == null || s.trim().isEmpty) return Matrix3.identity;
  var m = Matrix3.identity;
  for (final mm in RegExp(r'(matrix|translate|scale|rotate|skewX|skewY)\s*\(([^)]*)\)').allMatches(s)) {
    final a = [for (final p in mm[2]!.trim().split(RegExp(r'[ ,]+'))) double.tryParse(p) ?? 0];
    final t = switch (mm[1]) {
      'matrix' when a.length >= 6 => Matrix3(a[0], a[1], a[2], a[3], a[4], a[5]),
      'translate' => Matrix3.translation(Vec2(a[0], a.length > 1 ? a[1] : 0)),
      'scale' => Matrix3.scaling(a[0], a.length > 1 ? a[1] : a[0]),
      'rotate' when a.length > 2 => Matrix3.rotationAbout(Vec2(a[1], a[2]), a[0] * math.pi / 180),
      'rotate' => Matrix3.rotation(a[0] * math.pi / 180),
      'skewX' => Matrix3(1, 0, math.tan(a[0] * math.pi / 180), 1, 0, 0),
      'skewY' => Matrix3(1, math.tan(a[0] * math.pi / 180), 0, 1, 0, 0),
      _ => Matrix3.identity,
    };
    m = m * t;
  }
  return m;
}

/// True when [m] preserves circles (rotation/translation/uniform scale,
/// reflection allowed — circles are symmetric).
bool _similarity(Matrix3 m) {
  final s1 = m.a * m.a + m.b * m.b, s2 = m.c * m.c + m.d * m.d;
  return s1 > 1e-12 && (s1 - s2).abs() <= 1e-9 * s1 && (m.a * m.c + m.b * m.d).abs() <= 1e-9 * s1;
}

List<Entity> _element(XmlElement el, Matrix3 m, EntityCommon parent, void Function(int) skip) {
  final mm = m * _svgTransform(el.getAttribute('transform'));
  final common = _styleOf(el, parent);
  List<Vec2> tx(Iterable<Vec2> pts) => [for (final p in pts) mm.transform(p)];
  Entity poly(List<Vec2> pts, {bool closed = false}) =>
      LwPolylineEntity([for (final p in pts) LwVertex(p)], closed: closed, common: common);

  switch (el.name.local.toLowerCase()) {
    case 'svg' || 'g' || 'a' || 'switch' || 'symbol':
      return [for (final c in el.children.whereType<XmlElement>()) ..._element(c, mm, common, skip)];
    case 'line':
      return [
        LineEntity(
            mm.transform(Vec2(_attr(el, 'x1'), _attr(el, 'y1'))).toVec3(),
            mm.transform(Vec2(_attr(el, 'x2'), _attr(el, 'y2'))).toVec3(),
            common)
      ];
    case 'polyline' || 'polygon':
      final pts = _pointList(el.getAttribute('points'));
      return pts.isEmpty ? const [] : [poly(tx(pts), closed: el.name.local == 'polygon')];
    case 'rect':
      final x = _attr(el, 'x'), y = _attr(el, 'y'), w = _attr(el, 'width'), h = _attr(el, 'height');
      if (w <= 0 || h <= 0) return const [];
      final rx = _attr(el, 'rx', or: _attr(el, 'ry')).clamp(0, w / 2).toDouble(),
          ry = _attr(el, 'ry', or: _attr(el, 'rx')).clamp(0, h / 2).toDouble();
      if (rx <= 0 || ry <= 0) {
        return [poly(tx([Vec2(x, y), Vec2(x + w, y), Vec2(x + w, y + h), Vec2(x, y + h)]), closed: true)];
      }
      // Rounded corners: flatten each quarter-ellipse.
      final pts = <Vec2>[];
      for (final (cx, cy, a0) in [
        (x + w - rx, y + ry, -math.pi / 2), (x + w - rx, y + h - ry, 0.0),
        (x + rx, y + h - ry, math.pi / 2), (x + rx, y + ry, math.pi),
      ]) {
        for (var i = 0; i <= 8; i++) {
          final a = a0 + i / 8 * math.pi / 2;
          pts.add(Vec2(cx + rx * math.cos(a), cy + ry * math.sin(a)));
        }
      }
      return [poly(tx(pts), closed: true)];
    case 'circle':
      final c = Vec2(_attr(el, 'cx'), _attr(el, 'cy')), r = _attr(el, 'r');
      if (r <= 0) return const [];
      if (_similarity(mm)) return [CircleEntity(mm.transform(c).toVec3(), r * mm.uniformScale.abs(), common)];
      return [poly(tx(_ellipse(c, r, r)), closed: true)];
    case 'ellipse':
      final c = Vec2(_attr(el, 'cx'), _attr(el, 'cy')), rx = _attr(el, 'rx'), ry = _attr(el, 'ry');
      if (rx <= 0 || ry <= 0) return const [];
      return [poly(tx(_ellipse(c, rx, ry)), closed: true)];
    case 'path':
      final d = el.getAttribute('d');
      if (d == null) return const [];
      return [for (final (pts, closed) in _path(d)) if (pts.length > 1) poly(tx(pts), closed: closed)];
    default:
      if (!{'defs', 'metadata', 'title', 'desc', 'style'}.contains(el.name.local.toLowerCase())) skip(1);
      return const [];
  }
}

double _attr(XmlElement el, String n, {double or = 0}) => double.tryParse(el.getAttribute(n) ?? '') ?? or;

List<Vec2> _pointList(String? s) {
  if (s == null) return const [];
  final v = [for (final p in s.trim().split(RegExp(r'[ ,]+'))) double.tryParse(p) ?? 0];
  return [for (var i = 0; i + 1 < v.length; i += 2) Vec2(v[i], v[i + 1])];
}

/// Points around an ellipse centered at [c], starting on the +x axis.
List<Vec2> _ellipse(Vec2 c, double rx, double ry, [double a0 = 0, double a1 = 2 * math.pi]) => [
      for (var i = 0; i <= 64; i++)
        Vec2(c.x + rx * math.cos(a0 + i / 64 * (a1 - a0)), c.y + ry * math.sin(a0 + i / 64 * (a1 - a0)))
    ];

/// Parses an SVG path `d` attribute into flattened subpaths (points, closed).
List<(List<Vec2>, bool)> _path(String d) {
  final tokens = RegExp(r'[MmLlHhVvCcSsQqTtAaZz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?')
      .allMatches(d)
      .map((m) => m[0]!)
      .toList();
  final out = <(List<Vec2>, bool)>[];
  var pts = <Vec2>[];
  var cur = Vec2.zero, start = Vec2.zero, ctrl = Vec2.zero;
  var i = 0;
  String? cmd;
  double num() => double.parse(tokens[i++]);
  Vec2 pt({bool rel = false}) {
    final p = Vec2(num(), num());
    return rel ? cur + p : p;
  }

  void close() {
    if (pts.length > 1) {
      out.add((pts, true));
      pts = [];
    }
  }

  while (i < tokens.length) {
    if (RegExp(r'^[A-Za-z]$').hasMatch(tokens[i])) cmd = tokens[i++];
    if (cmd == null) break;
    final rel = cmd.toLowerCase() == cmd;
    switch (cmd.toUpperCase()) {
      case 'M':
        if (pts.length > 1) out.add((pts, false));
        pts = [];
        cur = start = pt(rel: rel);
        pts.add(cur);
        cmd = rel ? 'l' : 'L'; // implicit lineto follows
      case 'L':
        cur = pt(rel: rel);
        pts.add(cur);
      case 'H':
        final x = num();
        cur = Vec2(rel ? cur.x + x : x, cur.y);
        pts.add(cur);
      case 'V':
        final y = num();
        cur = Vec2(cur.x, rel ? cur.y + y : y);
        pts.add(cur);
      case 'C':
        final p1 = pt(rel: rel), p2 = pt(rel: rel), p3 = pt(rel: rel);
        pts.addAll(_cubic(cur, p1, p2, p3));
        ctrl = p2;
        cur = p3;
      case 'S':
        final p1 = cur * 2 - ctrl, p2 = pt(rel: rel), p3 = pt(rel: rel);
        pts.addAll(_cubic(cur, p1, p2, p3));
        ctrl = p2;
        cur = p3;
      case 'Q':
        final p1 = pt(rel: rel), p2 = pt(rel: rel);
        pts.addAll(_quad(cur, p1, p2));
        ctrl = p1;
        cur = p2;
      case 'T':
        final p1 = cur * 2 - ctrl, p2 = pt(rel: rel);
        pts.addAll(_quad(cur, p1, p2));
        ctrl = p1;
        cur = p2;
      case 'A':
        final rx = num(), ry = num(), rot = num() * math.pi / 180;
        final laf = num() != 0, sf = num() != 0;
        final p = pt(rel: rel);
        pts.addAll(_arc(cur, p, rx, ry, rot, laf, sf));
        cur = p;
      case 'Z':
        close();
        cur = start;
      default:
        i = tokens.length; // unrecognized: bail
    }
  }
  if (pts.length > 1) out.add((pts, false));
  return out;
}

List<Vec2> _cubic(Vec2 p0, Vec2 p1, Vec2 p2, Vec2 p3, [int n = 16]) => [
      for (var i = 1; i <= n; i++)
        () {
          final t = i / n, u = 1 - t;
          return p0 * (u * u * u) + p1 * (3 * u * u * t) + p2 * (3 * u * t * t) + p3 * (t * t * t);
        }()
    ];

List<Vec2> _quad(Vec2 p0, Vec2 p1, Vec2 p2, [int n = 8]) => [
      for (var i = 1; i <= n; i++)
        () {
          final t = i / n, u = 1 - t;
          return p0 * (u * u) + p1 * (2 * u * t) + p2 * (t * t);
        }()
    ];

/// Endpoint-to-center arc conversion (SVG implementation notes F.6.5),
/// flattened to ~8-degree chords.
List<Vec2> _arc(Vec2 p0, Vec2 p1, double rx, double ry, double phi, bool largeArc, bool sweep) {
  rx = rx.abs();
  ry = ry.abs();
  if (rx < 1e-12 || ry < 1e-12 || p0.equals(p1)) return [p1];
  final cs = math.cos(phi), sn = math.sin(phi);
  final dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2;
  final x1p = cs * dx + sn * dy, y1p = -sn * dx + cs * dy;
  final lam = x1p * x1p / (rx * rx) + y1p * y1p / (ry * ry);
  if (lam > 1) {
    final s = math.sqrt(lam);
    rx *= s;
    ry *= s;
  }
  final num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p;
  var coef = math.sqrt((num / (rx * rx * y1p * y1p + ry * ry * x1p * x1p)).clamp(0, double.infinity));
  if (largeArc == sweep) coef = -coef;
  final cxp = coef * rx * y1p / ry, cyp = -coef * ry * x1p / rx;
  final cx = cs * cxp - sn * cyp + (p0.x + p1.x) / 2;
  final cy = sn * cxp + cs * cyp + (p0.y + p1.y) / 2;

  final ux = (x1p - cxp) / rx, uy = (y1p - cyp) / ry;
  final vx = (-x1p - cxp) / rx, vy = (-y1p - cyp) / ry;
  final a1 = math.atan2(uy, ux);
  var da = math.atan2(vy, vx) - a1;
  if (!sweep && da > 0) da -= 2 * math.pi;
  if (sweep && da < 0) da += 2 * math.pi;
  final steps = (da.abs() / (8 * math.pi / 180)).ceil().clamp(1, 360);
  return [
    for (var i = 1; i <= steps; i++)
      () {
        final t = a1 + da * i / steps;
        return Vec2(cx + rx * cs * math.cos(t) - ry * sn * math.sin(t),
            cy + rx * sn * math.cos(t) + ry * cs * math.sin(t));
      }()
  ];
}
