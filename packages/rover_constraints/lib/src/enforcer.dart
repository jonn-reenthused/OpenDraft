import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';

import 'binding.dart';
import 'model.dart';
import 'solver.dart';

final Expando<ConstraintEnforcer> _enforcers = Expando('constraintEnforcer');

/// Keeps a drawing's constraints satisfied: after any transaction that edits
/// constrained geometry, re-solves within the same undo step. Edits that make
/// the constraints unsatisfiable are rolled back with a [CommandError].
class ConstraintEnforcer {
  final Drawing drawing;
  bool _busy = false;

  /// Entities to treat as mobile in the next solve (set by commands).
  Set<Handle> nextMobile = const {};

  ConstraintEnforcer._(this.drawing) {
    drawing.transactionHooks.add(_hook);
  }

  /// The enforcer for [d], created (and hooked in) on first use.
  static ConstraintEnforcer of(Drawing d) => _enforcers[d] ??= ConstraintEnforcer._(d);

  void _hook(Transaction tx) {
    if (_busy) return;
    final raw = drawing.appData[constraintsKey];
    if (raw == null) return;
    var set = ConstraintSet.decode(raw);
    final touched = tx.touched;
    final constrained = set.handles;
    // Drop constraints whose entities were erased.
    final gone = {for (final h in constrained) if (drawing[h] == null) h};
    if (gone.isNotEmpty) {
      set = set.without((c) => c.refs.any((r) => gone.contains(r.handle)));
      tx.setConstraints(set);
    }
    final relevant = touched.any(constrained.contains);
    if (!relevant && !_pending) return;
    _pending = false;
    _busy = true;
    try {
      // Anchor exactly the coordinates the user changed in this transaction.
      final anchoredDofs = <Handle, List<bool>>{};
      for (final h in touched.intersection(constrained)) {
        final now = drawing[h], before = tx.originalOf(h);
        final a = now == null ? null : entityDofs(now), b = before == null ? null : entityDofs(before);
        if (a == null) continue;
        anchoredDofs[h] = [for (var i = 0; i < a.length; i++) b == null || b.length != a.length || (a[i] - b[i]).abs() > 1e-12];
      }
      final res = solveConstraints(drawing, set, anchoredDofs: anchoredDofs, mobile: nextMobile);
      nextMobile = const {};
      if (!res.ok) throw CommandError(res.error ?? 'Constraints cannot be satisfied.');
      for (final e in res.changed) {
        tx.replace(e);
      }
    } finally {
      _busy = false;
    }
  }

  bool _pending = false;

  /// Requests a solve at the end of the current transaction even if no
  /// constrained entity was touched (e.g. after changing a parameter).
  void requestSolve() => _pending = true;
}
