import 'package:rover_geometry/rover_geometry.dart';

import 'observable.dart';

enum OsnapMode {
  endpoint('END', 'Endpoint'),
  midpoint('MID', 'Midpoint'),
  center('CEN', 'Center'),
  node('NOD', 'Node'),
  quadrant('QUA', 'Quadrant'),
  intersection('INT', 'Intersection'),
  insertion('INS', 'Insertion'),
  perpendicular('PER', 'Perpendicular'),
  tangent('TAN', 'Tangent'),
  nearest('NEA', 'Nearest');

  final String abbreviation;
  final String label;
  const OsnapMode(this.abbreviation, this.label);

  static OsnapMode? fromAbbreviation(String s) {
    final u = s.toUpperCase();
    for (final m in values) {
      if (u.startsWith(m.abbreviation)) return m;
    }
    return null;
  }
}

/// Drafting aids (the status-bar toggles).
class DraftingSettings with Observable {
  bool _osnap = true;
  bool _ortho = false;
  bool _polar = false;
  bool _gridSnap = false;
  bool _grid = true;
  bool _showConstraints = true;
  Set<OsnapMode> _modes = {
    OsnapMode.endpoint,
    OsnapMode.midpoint,
    OsnapMode.center,
    OsnapMode.intersection,
    OsnapMode.node,
    OsnapMode.insertion,
  };
  double polarIncrement = degToRad(45);
  double snapSpacing = 10;
  double gridSpacing = 10;

  /// Osnap aperture in screen pixels.
  double aperturePixels = 12;

  /// Pick box in screen pixels.
  double pickboxPixels = 5;

  bool get osnap => _osnap;
  set osnap(bool v) => _set(() => _osnap = v);
  bool get ortho => _ortho;
  set ortho(bool v) => _set(() {
        _ortho = v;
        if (v) _polar = false;
      });
  bool get polar => _polar;
  set polar(bool v) => _set(() {
        _polar = v;
        if (v) _ortho = false;
      });
  bool get gridSnap => _gridSnap;
  set gridSnap(bool v) => _set(() => _gridSnap = v);
  bool get showConstraints => _showConstraints;
  set showConstraints(bool v) => _set(() => _showConstraints = v);
  bool get grid => _grid;
  set grid(bool v) => _set(() => _grid = v);
  Set<OsnapMode> get modes => Set.unmodifiable(_modes);
  set modes(Set<OsnapMode> v) => _set(() => _modes = Set.of(v));

  void toggleMode(OsnapMode m) => _set(() => _modes.contains(m) ? _modes.remove(m) : _modes.add(m));

  void _set(void Function() f) {
    f();
    notifyListeners();
  }
}
