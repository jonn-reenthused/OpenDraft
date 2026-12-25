/// A DXF/DWG object handle (a 64-bit hex identifier).
extension type const Handle(int value) implements Object {
  static const Handle none = Handle(0);

  static Handle parse(String hex) => Handle(int.parse(hex.trim(), radix: 16));
  static Handle? tryParse(String? hex) {
    if (hex == null || hex.trim().isEmpty) return null;
    final v = int.tryParse(hex.trim(), radix: 16);
    return v == null ? null : Handle(v);
  }

  bool get isNone => value == 0;
  String get hex => value.toRadixString(16).toUpperCase();
}

/// Allocates unique handles, seeded from `$HANDSEED`.
class HandleAllocator {
  int _next;
  HandleAllocator([int next = 1]) : _next = next < 1 ? 1 : next;

  Handle next() => Handle(_next++);

  /// Ensures future handles are greater than [h].
  void reserve(Handle h) {
    if (h.value >= _next) _next = h.value + 1;
  }

  /// The `$HANDSEED` value: the next handle to be allocated.
  Handle get seed => Handle(_next);
}
