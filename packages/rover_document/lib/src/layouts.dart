import 'package:rover_geometry/rover_geometry.dart';

import 'drawing.dart';
import 'handle.dart';
import 'standard_objects.dart';
import 'tables.dart';
import 'tags.dart';

/// A read-only view of a LAYOUT object.
class Layout {
  final RawObject object;
  final int _marker;
  Layout(this.object) : _marker = object.tags.indexWhere((t) => t.code == 100 && t.value == 'AcDbLayout');

  List<RawTag> get _plot => _marker < 0 ? object.tags : object.tags.sublist(0, _marker);
  List<RawTag> get _layout => _marker < 0 ? const [] : object.tags.sublist(_marker + 1);

  String? _str(List<RawTag> tags, int code) {
    for (final t in tags) {
      if (t.code == code) return t.value;
    }
    return null;
  }

  double _num(List<RawTag> tags, int code, double def) => double.tryParse(_str(tags, code)?.trim() ?? '') ?? def;

  Handle get handle => object.handle;
  String get name => _str(_layout, 1) ?? 'Layout';
  int get tabOrder => int.tryParse(_str(_layout, 71)?.trim() ?? '') ?? 0;
  Handle get blockRecord => Handle.tryParse(_str(_layout, 330)) ?? Handle.none;
  bool get isModel => name.toUpperCase() == 'MODEL';

  /// Paper size in millimetres (unrotated).
  double get paperWidthMm => _num(_plot, 44, 420);
  double get paperHeightMm => _num(_plot, 45, 297);

  /// Unprintable margins in millimetres: left, bottom, right, top.
  (double, double, double, double) get marginsMm =>
      (_num(_plot, 40, 7.5), _num(_plot, 41, 20), _num(_plot, 42, 7.5), _num(_plot, 43, 20));

  /// Plot rotation in quarter turns (0..3).
  int get plotRotation => int.tryParse(_str(_plot, 73)?.trim() ?? '') ?? 0;

  /// Whether paper space units are millimetres (else inches).
  bool get paperUnitsMm => (_str(_plot, 72)?.trim() ?? '1') == '1';

  String get paperName => _str(_plot, 4) ?? '';

  /// Paper size in paper-space drawing units, accounting for rotation.
  Vec2 get paperSize {
    final f = paperUnitsMm ? 1.0 : 1 / 25.4;
    var w = paperWidthMm * f, h = paperHeightMm * f;
    if (plotRotation.isOdd) (w, h) = (h, w);
    return Vec2(w, h);
  }

  /// Printable area in paper-space units.
  BBox2 get printableArea {
    final f = paperUnitsMm ? 1.0 : 1 / 25.4;
    final (l, b, r, t) = marginsMm;
    final s = paperSize;
    return plotRotation.isOdd
        ? BBox2(b * f, l * f, s.x - t * f, s.y - r * f)
        : BBox2(l * f, b * f, s.x - r * f, s.y - t * f);
  }

  /// A copy with plot-setting group [code] replaced.
  RawObject withPlotValue(int code, String value) {
    final tags = List.of(object.tags);
    final i = tags.indexWhere((t) => t.code == code);
    if (i >= 0 && (_marker < 0 || i < _marker)) tags[i] = RawTag(code, value);
    return RawObject(object.type, tags);
  }
}

extension DrawingLayouts on Drawing {
  /// Layouts in tab order (Model first).
  List<Layout> get layouts {
    final out = [for (final o in objects) if (o.type == 'LAYOUT') Layout(o)];
    out.sort((a, b) => a.isModel ? -1 : b.isModel ? 1 : a.tabOrder.compareTo(b.tabOrder));
    return out;
  }

  Layout? layoutForSpace(Handle record) {
    for (final l in layouts) {
      if (l.blockRecord == record) return l;
    }
    return null;
  }

  Layout? layoutNamed(String name) {
    for (final l in layouts) {
      if (l.name.toUpperCase() == name.toUpperCase()) return l;
    }
    return null;
  }

  /// Whether [space] is model space or a layout's paper space.
  bool isPaperSpace(Handle space) => space != modelSpace && layoutForSpace(space) != null;

  RawObject? get layoutDictionary {
    final root = objects.where((o) => o.type == 'DICTIONARY').firstOrNull;
    if (root == null) return null;
    for (var i = 0; i + 1 < root.tags.length; i++) {
      if (root.tags[i].code == 3 && root.tags[i].value == 'ACAD_LAYOUT') {
        final h = Handle.tryParse(root.tags[i + 1].value);
        return objects.where((o) => o.handle == h).firstOrNull;
      }
    }
    return null;
  }
}

extension LayoutEditing on Transaction {
  /// Creates a paper space layout named [name] and returns it.
  Layout addLayout(String name) {
    final d = drawing;
    if (d.layoutNamed(name) != null) throw StateError('Layout "$name" already exists');
    final dict = d.layoutDictionary;
    if (dict == null) throw StateError('Drawing has no layout dictionary');
    var n = 0;
    while (d.table(TableType.blockRecord).contains('*Paper_Space$n')) {
      n++;
    }
    final layoutHandle = d.handles.next();
    final rec = putRecord(BlockRecord(name: '*Paper_Space$n', layout: layoutHandle));
    putBlock(BlockDef(name: rec.name, recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next()));
    final tab = d.layouts.fold(0, (m, l) => l.tabOrder > m ? l.tabOrder : m) + 1;
    final template = d.layouts.where((l) => !l.isModel).firstOrNull;
    List<RawTag> tags;
    if (template != null) {
      final m = template.object.tags.indexWhere((t) => t.code == 100 && t.value == 'AcDbLayout');
      tags = [
        RawTag(5, layoutHandle.hex),
        const RawTag(102, '{ACAD_REACTORS'),
        RawTag(330, dict.handle.hex),
        const RawTag(102, '}'),
        RawTag(330, dict.handle.hex),
        ...template.object.tags.sublist(template.object.tags.indexWhere((t) => t.code == 100), m).where((t) => t.code != 330),
        const RawTag(100, 'AcDbLayout'),
      ];
      var nameDone = false, tabDone = false;
      for (final t in template.object.tags.sublist(m + 1)) {
        if (t.code == 1 && !nameDone) {
          tags.add(RawTag(1, name));
          nameDone = true;
        } else if (t.code == 71 && !tabDone) {
          tags.add(RawTag(71, '$tab'));
          tabDone = true;
        } else if (t.code == 330) {
          tags.add(RawTag(330, rec.handle.hex));
        } else if (t.code != 331 && t.code != 345 && t.code != 346) {
          tags.add(t);
        }
      }
    } else {
      tags = layoutTags(layoutHandle, dict.handle, name, tab, rec.handle, false, d.header.getInt(r'$MEASUREMENT') != 0);
    }
    final layout = RawObject('LAYOUT', tags);
    putObject(layout);
    putObject(RawObject(dict.type, [...dict.tags, RawTag(3, name), RawTag(350, layoutHandle.hex)]));
    return Layout(layout);
  }

  void renameLayout(Layout layout, String newName) {
    final d = drawing;
    if (layout.isModel) throw StateError('The Model layout cannot be renamed');
    if (d.layoutNamed(newName) != null) throw StateError('Layout "$newName" already exists');
    final m = layout.object.tags.indexWhere((t) => t.code == 100 && t.value == 'AcDbLayout');
    final tags = List.of(layout.object.tags);
    final i = tags.indexWhere((t) => t.code == 1, m);
    tags[i] = RawTag(1, newName);
    putObject(RawObject(layout.object.type, tags));
    final dict = d.layoutDictionary!;
    final dt = List.of(dict.tags);
    for (var k = 0; k + 1 < dt.length; k++) {
      if (dt[k].code == 3 && Handle.tryParse(dt[k + 1].value) == layout.handle) dt[k] = RawTag(3, newName);
    }
    putObject(RawObject(dict.type, dt));
  }

  void deleteLayout(Layout layout) {
    final d = drawing;
    if (layout.isModel) throw StateError('The Model layout cannot be deleted');
    if (d.layouts.where((l) => !l.isModel).length <= 1) throw StateError('A drawing needs at least one layout');
    final rec = d.table(TableType.blockRecord).records.whereType<BlockRecord>().where((r) => r.handle == layout.blockRecord).firstOrNull;
    if (rec != null && rec.key == '*PAPER_SPACE') throw StateError('The active paper space layout cannot be deleted');
    for (final e in d.entitiesOf(layout.blockRecord).toList()) {
      erase(e.handle);
    }
    if (rec != null) {
      removeBlock(rec.name);
      removeRecord(TableType.blockRecord, rec.name);
    }
    removeObject(layout.handle);
    final dict = d.layoutDictionary!;
    final dt = <RawTag>[];
    for (var k = 0; k < dict.tags.length; k++) {
      final t = dict.tags[k];
      if (t.code == 3 && k + 1 < dict.tags.length && Handle.tryParse(dict.tags[k + 1].value) == layout.handle) {
        k++;
        continue;
      }
      dt.add(t);
    }
    putObject(RawObject(dict.type, dt));
  }
}
