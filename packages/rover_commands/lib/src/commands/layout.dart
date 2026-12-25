import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../input_parser.dart';
import '../registry.dart';
import '../session.dart';

void registerLayoutCommands(CommandRegistry r) {
  for (final (name, body, desc) in [
    ('LAYOUT', layout, 'Creates, renames, deletes, and switches layouts'),
    ('MVIEW', mview, 'Creates a layout viewport'),
    ('VPSCALE', vpscale, 'Sets the scale of a layout viewport'),
  ]) {
    r.register(CommandDef(name, body, description: desc, group: 'Layout'));
  }
}

/// Parses "1:50", "1/50", "2", or "1=100" into paper units per model unit.
double? parseScale(String s) {
  final t = s.trim();
  final m = RegExp(r'^([\d.]+)\s*[:/=]\s*([\d.]+)$').firstMatch(t);
  if (m != null) {
    final a = double.tryParse(m[1]!), b = double.tryParse(m[2]!);
    return a == null || b == null || b == 0 ? null : a / b;
  }
  final v = parseNumber(t);
  return v != null && v > 0 ? v : null;
}

Future<void> layout(CommandContext ctx) async {
  final d = ctx.drawing;
  final k = await ctx.getKeyword('Enter layout option', ['New', 'Rename', 'Delete', 'Set', '?'], defaultKeyword: 'Set');
  switch (k) {
    case 'New':
      var n = 1;
      while (d.layoutNamed('Layout$n') != null) {
        n++;
      }
      final name = await ctx.getString('Enter name of new layout', defaultValue: 'Layout$n');
      if (name == null || name.isEmpty) return;
      if (d.layoutNamed(name) != null) throw CommandError('Layout "$name" already exists.');
      final l = ctx.transaction((tx) => tx.addLayout(name));
      ctx.session.setSpace(l.blockRecord);
      ctx.message('Layout "$name" created.');
    case 'Rename':
      final from = await ctx.getString('Enter layout to rename', defaultValue: d.layoutForSpace(ctx.session.space)?.name);
      final l = from == null ? null : d.layoutNamed(from);
      if (l == null) throw CommandError('Layout "$from" not found.');
      final to = await ctx.getString('Enter new layout name', defaultValue: l.name);
      if (to == null || to.isEmpty || to == l.name) return;
      try {
        ctx.transaction((tx) => tx.renameLayout(l, to));
      } on StateError catch (e) {
        throw CommandError(e.message);
      }
    case 'Delete':
      final name = await ctx.getString('Enter name of layout to delete', defaultValue: d.layoutForSpace(ctx.session.space)?.name);
      final l = name == null ? null : d.layoutNamed(name);
      if (l == null) throw CommandError('Layout "$name" not found.');
      if (ctx.session.space == l.blockRecord) ctx.session.setSpace(d.modelSpace);
      try {
        ctx.transaction((tx) => tx.deleteLayout(l));
      } on StateError catch (e) {
        throw CommandError(e.message);
      }
    case 'Set':
      final name = await ctx.getString('Enter layout to make current', defaultValue: d.layoutForSpace(ctx.session.space)?.name ?? 'Model');
      final l = name == null ? null : d.layoutNamed(name);
      if (l == null) throw CommandError('Layout "$name" not found.');
      ctx.session.setSpace(l.isModel ? d.modelSpace : l.blockRecord);
    case '?':
      ctx.message('Layouts: ${d.layouts.map((l) => l.name).join(', ')}');
    default:
      return;
  }
}

int _nextViewportId(Drawing d) {
  var id = 1;
  for (final e in d.allEntities) {
    if (e is ViewportEntity && e.id > id) id = e.id;
  }
  return id + 1;
}

/// A viewport covering [box] on paper that shows the model extents.
ViewportEntity newViewport(Drawing d, BBox2 box, EntityCommon common) {
  final ext = d.extents.isEmpty ? BBox2(0, 0, d.header.getPoint(r'$LIMMAX')?.x ?? 420, d.header.getPoint(r'$LIMMAX')?.y ?? 297) : d.extents;
  return ViewportEntity(
    center: box.center.toVec3(),
    width: box.width,
    height: box.height,
    id: _nextViewportId(d),
    status: 1,
    common: common,
  ).fitTo(ext.inflate((ext.width + ext.height) * 0.02));
}

Future<void> mview(CommandContext ctx) async {
  final d = ctx.drawing;
  final l = d.layoutForSpace(ctx.session.space);
  if (l == null || l.isModel) throw const CommandError('MVIEW works only in a layout. Switch to a layout tab first.');
  final r = await ctx.getPoint('Specify corner of viewport', keywords: ['Fit']);
  BBox2 box;
  switch (r) {
    case PointResult(:final point):
      final b = await ctx.point('Specify opposite corner',
          base: point,
          preview: (c) => [Polyline2.fromPoints(
              [point.xy, Vec2(c.x, point.y), c.xy, Vec2(point.x, c.y)], closed: true)]);
      if (b == null) return;
      box = BBox2.fromCorners(point.xy, b.xy);
    case KeywordResult():
      box = l.printableArea;
    default:
      return;
  }
  if (box.width <= 0 || box.height <= 0) throw const CommandError('Viewport must have a width and height.');
  ctx.add(newViewport(d, box, ctx.newCommon()));
}

Future<void> vpscale(CommandContext ctx) async {
  final picked = await ctx.getEntity('Select viewport');
  if (picked == null) return;
  final vp = picked.$1;
  if (vp is! ViewportEntity || vp.isSheet) throw const CommandError('That is not a layout viewport.');
  final s = await ctx.getString('Enter scale (e.g. 1:50) or Fit', defaultValue: '1:${(1 / vp.scale).toStringAsFixed(4)}');
  if (s == null) return;
  if (s.trim().toUpperCase() == 'FIT') {
    ctx.transaction((tx) => tx.replace(vp.fitTo(ctx.drawing.extents)));
    return;
  }
  final k = parseScale(s);
  if (k == null) throw CommandError('Invalid scale "$s".');
  ctx.transaction((tx) => tx.replace(vp.withScale(k)));
}
