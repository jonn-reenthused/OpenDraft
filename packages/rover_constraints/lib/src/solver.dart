import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';

import 'binding.dart';
import 'model.dart';

/// Outcome of a solve.
class SolveResult {
  final bool ok;

  /// Updated entities (only those that moved).
  final List<Entity> changed;
  final double residual;
  final String? error;
  const SolveResult(this.ok, this.changed, this.residual, [this.error]);
}

/// Solves [set] against the entities of [d].
///
/// Uses weighted minimum-norm Gauss–Newton steps: each iteration moves the
/// geometry by the smallest weighted change that satisfies the linearized
/// constraints. Entities in [anchored] (just edited by the user) get a high
/// weight so they stay where the user put them; [mobile] entities get a low
/// weight so they move first.
SolveResult solveConstraints(Drawing d, ConstraintSet set,
    {Set<Handle> anchored = const {},
    Map<Handle, List<bool>> anchoredDofs = const {},
    Set<Handle> mobile = const {},
    double tolerance = 1e-10,
    int maxIterations = 80}) {
  final entities = <Handle, Entity>{};
  for (final h in set.handles) {
    final e = d[h];
    if (e != null && entityDofs(e) != null) entities[h] = e;
  }
  if (entities.isEmpty) return const SolveResult(true, [], 0);
  final offsets = <Handle, int>{};
  final x0 = <double>[];
  final weights = <double>[];
  for (final e in entities.values) {
    offsets[e.handle] = x0.length;
    final dofs = entityDofs(e)!;
    final perDof = anchoredDofs[e.handle];
    final base = anchored.contains(e.handle) ? 1e6 : mobile.contains(e.handle) ? 1e-2 : 1.0;
    // Angles are in radians; give them a length-like scale.
    final scale = e is ArcEntity ? math.max(e.radius, 1e-6) : 1.0;
    for (var i = 0; i < dofs.length; i++) {
      final w = perDof != null && i < perDof.length ? (perDof[i] ? 1e6 : 1.0) : base;
      x0.add(dofs[i]);
      weights.add(e is ArcEntity && i >= 3 ? w * scale * scale : w);
    }
  }
  Map<String, double> params;
  try {
    params = set.parameters.evaluate();
  } on ExpressionError catch (e) {
    return SolveResult(false, const [], double.infinity, e.message);
  }
  final active = [
    for (final c in set.constraints)
      if (c.refs.every((r) => entities.containsKey(r.handle))) c
  ];
  List<double> eval(List<double> x) {
    final g = Geometry(entities, offsets, x);
    return [for (final c in active) ...?residuals(c, g, params)];
  }

  final x = List.of(x0);
  var f = eval(x);
  double norm(List<double> v) => v.fold(0.0, (m, a) => math.max(m, a.abs()));
  final scale = math.max(1.0, x0.fold(0.0, (m, a) => math.max(m, a.abs())));
  final tol = tolerance * scale;
  var fn = norm(f);
  final n = x.length;
  for (var it = 0; it < maxIterations && fn > tol; it++) {
    final m = f.length;
    // Numeric Jacobian (m x n).
    final jac = List.generate(m, (_) => List<double>.filled(n, 0));
    for (var j = 0; j < n; j++) {
      final h = 1e-7 * math.max(1.0, x[j].abs());
      final old = x[j];
      x[j] = old + h;
      final fp = eval(x);
      x[j] = old - h;
      final fm = eval(x);
      x[j] = old;
      for (var i = 0; i < m; i++) {
        jac[i][j] = (fp[i] - fm[i]) / (2 * h);
      }
    }
    // A = J W^-1 J^T + mu I ; solve A y = f ; dx = -W^-1 J^T y.
    final a = List.generate(m, (_) => List<double>.filled(m, 0));
    for (var i = 0; i < m; i++) {
      for (var k = i; k < m; k++) {
        var sum = 0.0;
        for (var j = 0; j < n; j++) {
          sum += jac[i][j] * jac[k][j] / weights[j];
        }
        a[i][k] = sum;
        a[k][i] = sum;
      }
    }
    var trace = 0.0;
    for (var i = 0; i < m; i++) {
      trace += a[i][i];
    }
    final mu = 1e-12 * math.max(trace / math.max(m, 1), 1e-30) + 1e-14;
    for (var i = 0; i < m; i++) {
      a[i][i] += mu;
    }
    final y = _solve(a, List.of(f));
    if (y == null) break;
    final dx = List<double>.filled(n, 0);
    for (var j = 0; j < n; j++) {
      var sum = 0.0;
      for (var i = 0; i < m; i++) {
        sum += jac[i][j] * y[i];
      }
      dx[j] = -sum / weights[j];
    }
    // Backtracking line search on the residual norm.
    var step = 1.0;
    var improved = false;
    for (var tries = 0; tries < 20; tries++) {
      final xt = [for (var j = 0; j < n; j++) x[j] + step * dx[j]];
      final ft = eval(xt);
      final ftn = norm(ft);
      if (ftn < fn || ftn <= tol) {
        for (var j = 0; j < n; j++) {
          x[j] = xt[j];
        }
        f = ft;
        fn = ftn;
        improved = true;
        break;
      }
      step /= 2;
    }
    if (!improved) break;
  }
  if (fn > tol * 10) {
    return SolveResult(false, const [], fn, 'Constraints cannot be satisfied (over-constrained or conflicting).');
  }
  final changed = <Entity>[];
  for (final e in entities.values) {
    final off = offsets[e.handle]!;
    final dofs = entityDofs(e)!;
    var moved = false;
    for (var i = 0; i < dofs.length; i++) {
      if ((x[off + i] - dofs[i]).abs() > 1e-12 * scale) moved = true;
    }
    if (moved) changed.add(withDofs(e, x.sublist(off, off + dofs.length)));
  }
  return SolveResult(true, changed, fn);
}

/// Gaussian elimination with partial pivoting; `null` if singular.
List<double>? _solve(List<List<double>> a, List<double> b) {
  final n = b.length;
  for (var c = 0; c < n; c++) {
    var p = c;
    for (var r = c + 1; r < n; r++) {
      if (a[r][c].abs() > a[p][c].abs()) p = r;
    }
    if (a[p][c].abs() < 1e-300) return null;
    if (p != c) {
      final t = a[p];
      a[p] = a[c];
      a[c] = t;
      final tb = b[p];
      b[p] = b[c];
      b[c] = tb;
    }
    for (var r = c + 1; r < n; r++) {
      final f = a[r][c] / a[c][c];
      if (f == 0) continue;
      for (var k = c; k < n; k++) {
        a[r][k] -= f * a[c][k];
      }
      b[r] -= f * b[c];
    }
  }
  final x = List<double>.filled(n, 0);
  for (var r = n - 1; r >= 0; r--) {
    var s = b[r];
    for (var k = r + 1; k < n; k++) {
      s -= a[r][k] * x[k];
    }
    x[r] = s / a[r][r];
  }
  return x;
}
