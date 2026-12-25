import 'dart:math' as math;

import 'bbox.dart';
import 'vec.dart';

class _Entry<T> {
  BBox2 box;
  final T? item;
  final _Node<T>? child;
  _Entry.leaf(this.box, T this.item) : child = null;
  _Entry.node(this.box, _Node<T> this.child) : item = null;
}

class _Node<T> {
  final bool leaf;
  final List<_Entry<T>> entries = [];
  _Node<T>? parent;
  _Node(this.leaf);

  BBox2 get box => entries.fold(BBox2.empty, (b, e) => b.union(e.box));
}

/// R-tree spatial index keyed by item identity.
class RTree<T extends Object> {
  final int maxEntries;
  final int minEntries;
  _Node<T> _root = _Node(true);
  final Map<T, (_Node<T>, BBox2)> _index = {};

  RTree({this.maxEntries = 16}) : minEntries = math.max(2, (maxEntries * 0.4).floor());

  int get length => _index.length;
  bool get isEmpty => _index.isEmpty;
  BBox2 get bounds => _root.box;
  Iterable<T> get items => _index.keys;
  bool contains(T item) => _index.containsKey(item);
  BBox2? boxOf(T item) => _index[item]?.$2;

  void clear() {
    _root = _Node(true);
    _index.clear();
  }

  void insert(T item, BBox2 box) {
    if (_index.containsKey(item)) remove(item);
    final leaf = _chooseLeaf(_root, box);
    leaf.entries.add(_Entry.leaf(box, item));
    _index[item] = (leaf, box);
    _adjust(leaf);
  }

  void update(T item, BBox2 box) => insert(item, box);

  bool remove(T item) {
    final rec = _index.remove(item);
    if (rec == null) return false;
    final leaf = rec.$1;
    leaf.entries.removeWhere((e) => identical(e.item, item) || e.item == item);
    _condense(leaf);
    return true;
  }

  /// Items whose boxes intersect [query].
  List<T> search(BBox2 query) {
    final out = <T>[];
    void visit(_Node<T> n) {
      for (final e in n.entries) {
        if (!e.box.intersects(query)) continue;
        if (n.leaf) {
          out.add(e.item as T);
        } else {
          visit(e.child!);
        }
      }
    }

    visit(_root);
    return out;
  }

  /// Items near [p] within [radius] (by bounding box).
  List<T> searchPoint(Vec2 p, double radius) => search(BBox2.around(p, radius));

  _Node<T> _chooseLeaf(_Node<T> n, BBox2 box) {
    while (!n.leaf) {
      _Entry<T>? best;
      var bestEnl = double.infinity, bestArea = double.infinity;
      for (final e in n.entries) {
        final enl = e.box.enlargement(box);
        if (enl < bestEnl || (enl == bestEnl && e.box.area < bestArea)) {
          best = e;
          bestEnl = enl;
          bestArea = e.box.area;
        }
      }
      n = best!.child!;
    }
    return n;
  }

  void _adjust(_Node<T> n) {
    _Node<T>? node = n;
    while (node != null) {
      if (node.entries.length > maxEntries) _split(node);
      final parent = node.parent;
      if (parent != null) {
        for (final e in parent.entries) {
          if (identical(e.child, node)) e.box = node.box;
        }
      }
      node = parent;
    }
  }

  void _split(_Node<T> n) {
    final entries = List.of(n.entries);
    // Linear split: sort along the axis with the largest spread.
    final box = n.box;
    final byX = box.width >= box.height;
    entries.sort((a, b) => byX
        ? a.box.center.x.compareTo(b.box.center.x)
        : a.box.center.y.compareTo(b.box.center.y));
    final half = entries.length ~/ 2;
    final sibling = _Node<T>(n.leaf);
    n.entries
      ..clear()
      ..addAll(entries.sublist(0, half));
    sibling.entries.addAll(entries.sublist(half));
    for (final e in sibling.entries) {
      if (n.leaf) {
        _index[e.item as T] = (sibling, e.box);
      } else {
        e.child!.parent = sibling;
      }
    }
    if (n.parent == null) {
      final root = _Node<T>(false);
      root.entries
        ..add(_Entry.node(n.box, n))
        ..add(_Entry.node(sibling.box, sibling));
      n.parent = root;
      sibling.parent = root;
      _root = root;
    } else {
      sibling.parent = n.parent;
      n.parent!.entries.add(_Entry.node(sibling.box, sibling));
    }
  }

  void _condense(_Node<T> n) {
    final orphans = <_Entry<T>>[];
    var node = n;
    while (node.parent != null) {
      final parent = node.parent!;
      if (node.entries.length < minEntries) {
        parent.entries.removeWhere((e) => identical(e.child, node));
        _collect(node, orphans);
      } else {
        for (final e in parent.entries) {
          if (identical(e.child, node)) e.box = node.box;
        }
      }
      node = parent;
    }
    if (!_root.leaf && _root.entries.length == 1) {
      _root = _root.entries.first.child!..parent = null;
    } else if (!_root.leaf && _root.entries.isEmpty) {
      _root = _Node(true);
    }
    for (final e in orphans) {
      _index.remove(e.item as T);
      insert(e.item as T, e.box);
    }
  }

  void _collect(_Node<T> n, List<_Entry<T>> out) {
    if (n.leaf) {
      out.addAll(n.entries);
    } else {
      for (final e in n.entries) {
        _collect(e.child!, out);
      }
    }
  }
}
