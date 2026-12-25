import 'arrangement.dart';
import 'curves.dart';
import 'vec.dart';

/// Finds the smallest closed region formed by [curves] that contains [p], and
/// the island loops inside it. Returns `null` if [p] is not enclosed.
///
/// Loops are returned counter-clockwise for the outer boundary; islands are
/// returned as found. Use even-odd filling.
List<Polyline2>? findBoundary(List<Curve2> curves, Vec2 p) {
  final segs = Arrangement.segmentsOf(curves);
  if (segs.isEmpty) return null;
  final arr = Arrangement.build(segs);
  final tol = arr.tolerance;
  final loops = [for (final f in arr.faces) Arrangement.loop(f)];
  final areas = [for (final l in loops) l.signedArea];
  Polyline2? outer;
  var outerArea = double.infinity;
  for (var i = 0; i < loops.length; i++) {
    if (areas[i] > tol && areas[i] < outerArea && curveContains(loops[i], p)) {
      outer = loops[i];
      outerArea = areas[i];
    }
  }
  if (outer == null) return null;
  final found = outer;

  // Islands: outer boundaries (negative faces) of other components inside.
  final islands = <Polyline2>[];
  for (var i = 0; i < loops.length; i++) {
    if (areas[i] >= -tol) continue;
    final l = loops[i];
    if (-areas[i] >= outerArea - tol) continue;
    final inside = l.vertices.every((v) => curveContains(found, v.point) || found.distanceTo(v.point) < tol * 1e3);
    final touches = l.vertices.any((v) => found.distanceTo(v.point) < tol * 1e3);
    if (inside && !touches && !curveContains(l, p)) islands.add(l.reversed());
  }
  return [found, ...islands];
}
