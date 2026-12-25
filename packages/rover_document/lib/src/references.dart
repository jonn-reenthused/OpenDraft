import 'dart:convert';

import 'package:rover_geometry/rover_geometry.dart';

import 'dimensions.dart';
import 'drawing.dart';
import 'entities.dart';
import 'entity.dart';
import 'handle.dart';
import 'tables.dart';
import 'xdata.dart';

/// Loaded content of an external reference, flattened into the referenced
/// drawing's model space coordinates. Layer and linetype names are already
/// prefixed (`NAME|Layer`) so the host's dependent table records control them.
class XrefContent {
  final List<Entity> entities;
  final BBox2 extents;
  final Vec3 basePoint;
  const XrefContent(this.entities, this.extents, [this.basePoint = Vec3.zero]);
}

/// Supplies the content of xref block definitions (set by the host app).
typedef XrefResolver = XrefContent? Function(BlockDef block);

/// Size of a PDF underlay page in drawing units at scale 1, if known.
typedef UnderlaySizeResolver = Vec2? Function(Handle definition);

String _dep(String xref, String name) => '$xref|$name';

/// Flattens [child]'s model space for use as xref [name] in a host. Nested
/// xrefs are resolved through [nested] (attachments only; overlays are
/// skipped by the caller).
XrefContent flattenXref(Drawing child, String name, {XrefResolver? nested}) {
  final out = <Entity>[];
  void emit(Entity e, Matrix3? m, int depth) {
    if (depth > 16) return;
    final t = m == null ? e : e.transform(m);
    if (t == null) return;
    switch (t) {
      case InsertEntity():
        final b = child.block(t.blockName);
        if (b != null && b.isXref) {
          if (b.flags & 8 != 0 || nested == null) return;
          final c = nested(b);
          if (c == null) return;
          final mm = t.matrix * Matrix3.translation(-c.basePoint.xy);
          for (final s in c.entities) {
            final tt = s.transform(mm);
            if (tt != null) out.add(tt);
          }
          return;
        }
        for (final s in child.renderParts(t)) {
          emit(_inherit(s, t), null, depth + 1);
        }
      case DimensionEntity():
        for (final s in child.dimensionParts(t)) {
          if (s is! PointEntity) emit(_inherit(s, t), null, depth + 1);
        }
      default:
        out.add(_rename(t, name));
    }
  }

  for (final e in child.modelSpaceEntities) {
    emit(e, null, 0);
  }
  final ext = out.fold(BBox2.empty, (b, e) => b.union(e.bbox));
  return XrefContent(out, ext, child.header.getPoint(r'$INSBASE') ?? Vec3.zero);
}

/// Resolves ByBlock and layer 0 of block content against its reference.
Entity _inherit(Entity s, Entity parent) {
  var c = s.common;
  if (c.layer == '0') c = c.copyWith(layer: parent.layer);
  if (c.color.isByBlock) c = c.copyWith(color: parent.color);
  if (c.linetype.toUpperCase() == 'BYBLOCK') c = c.copyWith(linetype: parent.common.linetype);
  return identical(c, s.common) ? s : s.withCommon(c);
}

Entity _rename(Entity e, String xref) {
  final c = e.common;
  final lt = c.linetype.toUpperCase();
  final layer = c.layer == '0' || c.layer.contains('|') ? c.layer : _dep(xref, c.layer);
  final linetype = lt == 'BYLAYER' || lt == 'BYBLOCK' || lt == 'CONTINUOUS' || c.linetype.contains('|') ? c.linetype : _dep(xref, c.linetype);
  if (layer == c.layer && linetype == c.linetype) return e;
  return e.withCommon(c.copyWith(layer: layer, linetype: linetype));
}

/// Dependent layer and linetype records a host needs for xref [name].
List<TableRecord> dependentRecords(Drawing child, String name) => [
      for (final l in child.linetypes)
        if (!{'BYLAYER', 'BYBLOCK', 'CONTINUOUS'}.contains(l.key))
          LinetypeRecord(name: _dep(name, l.name), flags: 48, description: l.description, pattern: l.pattern),
      for (final l in child.layers)
        if (l.name != '0')
          LayerRecord(
            name: _dep(name, l.name),
            flags: 48 | (l.flags & 5),
            color: l.color,
            on: l.on,
            linetype: {'BYLAYER', 'BYBLOCK', 'CONTINUOUS'}.contains(l.linetype.toUpperCase()) ? l.linetype : _dep(name, l.linetype),
            lineweight: l.lineweight,
            plot: l.plot,
          ),
    ];

/// An xref clip boundary in block coordinates.
class ClipBoundary {
  final List<Vec2> points;
  final bool enabled;
  const ClipBoundary(this.points, {this.enabled = true});

  /// The polygon (a two-point boundary is a rectangle).
  List<Vec2> get polygon {
    if (points.length != 2) return points;
    final b = BBox2.fromCorners(points[0], points[1]);
    return [b.min, Vec2(b.maxX, b.minY), b.max, Vec2(b.minX, b.maxY)];
  }

  String encode() => jsonEncode({'pts': [for (final p in points) [p.x, p.y]], 'on': enabled});
  static ClipBoundary? decode(String? s) {
    if (s == null) return null;
    final j = jsonDecode(s) as Map;
    return ClipBoundary([
      for (final p in j['pts'] as List) Vec2(((p as List)[0] as num).toDouble(), (p[1] as num).toDouble())
    ], enabled: j['on'] != false);
  }
}

extension DrawingReferences on Drawing {
  Iterable<BlockDef> get xrefs => blocks.where((b) => b.isXref);

  /// The clip boundary of block reference [ins], or `null`.
  ClipBoundary? clipOf(InsertEntity ins) => ClipBoundary.decode(roverXdata(ins.common)['clip']);

  /// The clip polygon of [ins] in world coordinates, if clipping is on.
  List<Vec2>? worldClip(InsertEntity ins) {
    final c = clipOf(ins);
    if (c == null || !c.enabled || c.points.length < 2) return null;
    final m = insertMatrix(ins);
    return [for (final p in c.polygon) m.transform(p)];
  }
}

/// [ins] with [clip] set (or removed when `null`).
InsertEntity withClip(InsertEntity ins, ClipBoundary? clip) {
  final x = Map<String, String>.from(roverXdata(ins.common));
  if (clip == null) {
    x.remove('clip');
  } else {
    x['clip'] = clip.encode();
  }
  return ins.copyWith(common: withRoverXdata(ins.common, x));
}

/// External reference operations provided by the host app (implemented by
/// `ReferenceManager` in rover_storage) and used by commands.
abstract interface class ReferenceService {
  /// Attaches a drawing as an xref block; returns the block name.
  Future<String> attachXref(String path, {bool overlay = false});

  /// Pixel size of an image file, or `null` if unreadable.
  Future<(int, int)?> imageSize(String path);

  /// Page size of a PDF in points, or `null`.
  Future<Vec2?> pdfPageSizePt(String path, int page);

  /// Path to store for [path] (relative to the host when possible).
  String storedPath(String path);

  /// Reloads all references (also loads newly attached images and PDFs).
  Future<void> reloadAll();
  Future<void> reloadNamed(String name);
  void unload(String blockName);
  void detach(String blockName);
  void bind(String blockName);
  Future<void> setPathNamed(String name, String path);

  /// One line per reference: name, kind, status, saved path.
  List<String> describe();
}
