/// Minimal listener support (the core packages do not depend on Flutter).
mixin Observable {
  final List<void Function()> _listeners = [];

  void addListener(void Function() l) => _listeners.add(l);
  void removeListener(void Function() l) => _listeners.remove(l);

  void notifyListeners() {
    for (final l in List.of(_listeners)) {
      l();
    }
  }
}
