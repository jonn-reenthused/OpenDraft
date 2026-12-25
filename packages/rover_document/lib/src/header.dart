import 'package:rover_geometry/rover_geometry.dart';

import 'tags.dart';

/// Drawing units (`$INSUNITS`).
enum Units {
  unitless(0),
  inches(1),
  feet(2),
  millimeters(4),
  centimeters(5),
  meters(6);

  final int code;
  const Units(this.code);
  static Units fromCode(int c) => values.firstWhere((u) => u.code == c, orElse: () => unitless);
}

/// HEADER section variables in their original order.
class Header {
  final Map<String, List<RawTag>> _vars = {};

  Iterable<String> get names => _vars.keys;
  List<RawTag>? operator [](String name) => _vars[name];
  void operator []=(String name, List<RawTag> tags) => _vars[name] = List.unmodifiable(tags);
  bool contains(String name) => _vars.containsKey(name);
  void remove(String name) => _vars.remove(name);

  String? getString(String name) => _vars[name]?.firstOrNull?.value.trim();
  int? getInt(String name) => int.tryParse(getString(name) ?? '');
  double? getDouble(String name) => double.tryParse(getString(name) ?? '');
  Vec3? getPoint(String name) {
    final t = _vars[name];
    if (t == null || t.length < 2) return null;
    double c(int code) => t.firstWhere((x) => x.code == code, orElse: () => const RawTag(0, '0')).asDouble;
    return Vec3(c(10), c(20), c(30));
  }

  void setString(String name, String v, [int code = 1]) => this[name] = [RawTag(code, v)];
  void setInt(String name, int v, [int code = 70]) => this[name] = [RawTag(code, '$v')];
  void setDouble(String name, double v, [int code = 40]) => this[name] = [RawTag(code, '$v')];
  void setPoint(String name, Vec3 p, {bool is2d = false}) => this[name] = [
        RawTag(10, '${p.x}'),
        RawTag(20, '${p.y}'),
        if (!is2d) RawTag(30, '${p.z}'),
      ];

  String get acadVersion => getString(r'$ACADVER') ?? 'AC1027';
  Units get units => Units.fromCode(getInt(r'$INSUNITS') ?? 0);
  set units(Units u) => setInt(r'$INSUNITS', u.code);
  double get ltscale => getDouble(r'$LTSCALE') ?? 1.0;
  String get currentLayer => getString(r'$CLAYER') ?? '0';
}
