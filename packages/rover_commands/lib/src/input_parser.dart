import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

double? _num(String s) {
  final t = s.trim();
  if (t.isEmpty) return null;
  return double.tryParse(t);
}

/// Parses a number, allowing simple fractions like `1/2` and `3 1/4`.
double? parseNumber(String s) {
  final t = s.trim();
  final direct = _num(t);
  if (direct != null) return direct;
  final mixed = RegExp(r'^(-?\d+)\s+(\d+)/(\d+)$').firstMatch(t);
  if (mixed != null) {
    final w = double.parse(mixed[1]!), n = double.parse(mixed[2]!), d = double.parse(mixed[3]!);
    if (d == 0) return null;
    return w < 0 ? w - n / d : w + n / d;
  }
  final frac = RegExp(r'^(-?\d+(?:\.\d+)?)/(\d+(?:\.\d+)?)$').firstMatch(t);
  if (frac != null) {
    final d = double.parse(frac[2]!);
    return d == 0 ? null : double.parse(frac[1]!) / d;
  }
  return null;
}

/// Parses an angle in degrees (decimal, or `d` / `°` suffix, or `r` radians)
/// into radians.
double? parseAngle(String s) {
  var t = s.trim().toLowerCase();
  if (t.endsWith('r')) {
    final v = parseNumber(t.substring(0, t.length - 1));
    return v;
  }
  if (t.endsWith('d') || t.endsWith('°')) t = t.substring(0, t.length - 1);
  final v = parseNumber(t);
  return v == null ? null : degToRad(v);
}

/// Parses AutoCAD coordinate entry in the current construction (UCS) frame:
/// - `x,y` or `x,y,z` absolute
/// - `#x,y[,z]` absolute in world coordinates (UCS bypass)
/// - `@dx,dy[,dz]` relative to [last]
/// - `d<a` absolute polar, `@d<a` relative polar (degrees, UCS XY plane)
/// - `@` alone is the last point
///
/// Returns `(point, isWorld)` — `isWorld` marks `#` input which skips the
/// UCS transform. Returns `null` when [text] is not a coordinate.
(Vec3, bool)? parseCoordinate(String text, {Vec3? last}) {
  var t = text.trim().replaceAll(' ', '');
  if (t.isEmpty) return null;
  var world = false;
  var relative = false;
  if (t.startsWith('@')) {
    relative = true;
    t = t.substring(1);
    if (t.isEmpty) return last == null ? null : (last, false);
  } else if (t.startsWith('#')) {
    world = true;
    t = t.substring(1);
  }
  final base = relative ? (last ?? Vec3.zero) : Vec3.zero;
  if (t.contains('<')) {
    final parts = t.split('<');
    if (parts.length != 2) return null;
    final d = parseNumber(parts[0]);
    final a = parseAngle(parts[1]);
    if (d == null || a == null) return null;
    return (base + Vec3(d * math.cos(a), d * math.sin(a), 0), world);
  }
  final parts = t.split(',');
  if (parts.length < 2 || parts.length > 3) return null;
  final x = parseNumber(parts[0]), y = parseNumber(parts[1]);
  if (x == null || y == null) return null;
  final z = parts.length == 3 ? parseNumber(parts[2]) : 0.0;
  if (z == null) return null;
  return (base + Vec3(x, y, z), world);
}
