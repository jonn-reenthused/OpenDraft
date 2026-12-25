import 'dart:math' as math;

/// Default absolute geometric tolerance in world units.
const double kEpsilon = 1e-9;

/// Angular tolerance in radians.
const double kAngleEpsilon = 1e-12;

const double kTwoPi = 2 * math.pi;

bool nearlyEqual(double a, double b, [double tol = kEpsilon]) =>
    (a - b).abs() <= tol * math.max(1.0, math.max(a.abs(), b.abs()));

bool nearlyZero(double a, [double tol = kEpsilon]) => a.abs() <= tol;

/// Normalizes [a] into the range `[0, 2π)`.
double normalizeAngle(double a) {
  var r = a % kTwoPi;
  if (r < 0) r += kTwoPi;
  if (r >= kTwoPi - kAngleEpsilon) r = 0;
  return r;
}

/// Counter-clockwise sweep from [start] to [end] in `(0, 2π]`.
double ccwSweep(double start, double end) {
  final s = normalizeAngle(end - start);
  return s <= kAngleEpsilon ? kTwoPi : s;
}

/// Whether angle [a] lies on the CCW arc from [start] to [end].
bool angleInSweep(double a, double start, double end, [double tol = 1e-10]) {
  final sweep = ccwSweep(start, end);
  final d = normalizeAngle(a - start);
  return d <= sweep + tol || d >= kTwoPi - tol;
}

double degToRad(double d) => d * math.pi / 180.0;
double radToDeg(double r) => r * 180.0 / math.pi;
