import 'package:rover_geometry/rover_geometry.dart';

import '../input_parser.dart';
import '../registry.dart';
import '../session.dart';
import '../settings.dart';

String _f(double v) => v.toStringAsFixed(4);

void registerInfoCommands(CommandRegistry r) {
  for (final (name, body, desc, group) in [
    ('DIST', dist, 'Measures the distance and angle between two points', 'Inquiry'),
    ('ID', id, 'Displays the coordinates of a location', 'Inquiry'),
    ('LIST', list, 'Displays property data for selected objects', 'Inquiry'),
    ('UNDO', undo, 'Reverses the effect of commands', 'Edit'),
    ('U', u, 'Reverses the most recent operation', 'Edit'),
    ('REDO', redo, 'Reverses the effects of a previous UNDO', 'Edit'),
    ('ZOOM', zoom, 'Changes the view magnification', 'View'),
    ('ORTHO', ortho, 'Constrains cursor movement to horizontal or vertical', 'Settings'),
    ('OSNAP', osnap, 'Sets running object snap modes', 'Settings'),
    ('SNAP', snap, 'Restricts cursor movement to specified intervals', 'Settings'),
    ('GRID', grid, 'Displays a grid pattern', 'Settings'),
  ]) {
    r.register(CommandDef(name, body, description: desc, group: group));
  }
}

Future<void> dist(CommandContext ctx) async {
  final a = await ctx.point('Specify first point');
  if (a == null) return;
  final b = await ctx.point('Specify second point', base: a, preview: (p) => [Line2(a.xy, p.xy)]);
  if (b == null) return;
  final d = b - a;
  final du = ctx.uv(b) - ctx.uv(a);
  ctx.message('Distance = ${_f(d.length)},  Angle in UCS XY Plane = ${_f(radToDeg(normalizeAngle(du.angle)))}°');
  ctx.message('Delta X = ${_f(d.x)},  Delta Y = ${_f(d.y)},  Delta Z = ${_f(d.z)}');
}

Future<void> id(CommandContext ctx) async {
  final p = await ctx.point('Specify point');
  if (p == null) return;
  ctx.message('X = ${_f(p.x)}     Y = ${_f(p.y)}     Z = ${_f(0)}');
}

Future<void> list(CommandContext ctx) async {
  final sel = await ctx.getSelection();
  for (final e in sel) {
    ctx.message('${e.dxfType.padRight(12)} Layer: "${e.layer}"   Handle = ${e.handle.hex}');
    ctx.message('    Color: ${e.color}   Linetype: ${e.common.linetype}');
    e.describe().forEach((k, v) => ctx.message('    $k: $v'));
  }
}

Future<void> undo(CommandContext ctx) async {
  final n = await ctx.getNumber('Enter the number of operations to undo', defaultValue: '1');
  for (var i = 0; i < (n ?? 1).round(); i++) {
    final name = ctx.drawing.undoName;
    if (!ctx.drawing.undo()) {
      ctx.message('Everything has been undone.');
      return;
    }
    ctx.message('Undo: $name');
  }
}

Future<void> u(CommandContext ctx) async {
  final name = ctx.drawing.undoName;
  ctx.message(ctx.drawing.undo() ? 'Undo: $name' : 'Everything has been undone.');
}

Future<void> redo(CommandContext ctx) async {
  final name = ctx.drawing.redoName;
  ctx.message(ctx.drawing.redo() ? 'Redo: $name' : 'Nothing to redo.');
}

Future<void> zoom(CommandContext ctx) async {
  final host = ctx.session.viewHost;
  final r = await ctx.getPoint('Specify corner of window, enter a scale factor (nX), or',
      keywords: ['Extents', 'Window'], defaultValue: null);
  switch (r) {
    case KeywordResult(keyword: 'Extents'):
      host?.zoomExtents();
    case KeywordResult(keyword: 'Window'):
      final a = await ctx.point('Specify first corner');
      if (a == null) return;
      final b = await ctx.point('Specify opposite corner');
      if (b != null) host?.zoomWindow(BBox2.fromCorners(a.xy, b.xy));
    case PointResult(:final point):
      final b = await ctx.point('Specify opposite corner');
      if (b != null) host?.zoomWindow(BBox2.fromCorners(point.xy, b.xy));
    default:
      break;
  }
}

Future<bool?> _onOff(CommandContext ctx, String what, bool current) async {
  final k = await ctx.getKeyword('Enter mode', ['ON', 'OFF'], defaultKeyword: current ? 'ON' : 'OFF');
  return k == null ? null : k == 'ON';
}

Future<void> ortho(CommandContext ctx) async {
  final v = await _onOff(ctx, 'ORTHO', ctx.settings.ortho);
  if (v != null) ctx.settings.ortho = v;
}

Future<void> grid(CommandContext ctx) async {
  final v = await _onOff(ctx, 'GRID', ctx.settings.grid);
  if (v != null) ctx.settings.grid = v;
}

Future<void> snap(CommandContext ctx) async {
  final r = await ctx.getDistanceOrKeyword('Specify snap spacing or',
      keywords: ['ON', 'OFF'], defaultValue: '${ctx.settings.snapSpacing}');
  switch (r) {
    case ValueResult(:final value) when value > 0:
      ctx.settings
        ..snapSpacing = value
        ..gridSpacing = value
        ..gridSnap = true;
    case KeywordResult(:final keyword):
      ctx.settings.gridSnap = keyword == 'ON';
    default:
      break;
  }
}

Future<void> osnap(CommandContext ctx) async {
  final current = ctx.settings.modes.map((m) => m.abbreviation).join(',');
  final s = await ctx.getString('Enter list of object snap modes (e.g. END,MID,CEN) or OFF/ON',
      defaultValue: current.isEmpty ? 'NONE' : current);
  if (s == null) return;
  final t = s.trim().toUpperCase();
  if (t == 'OFF' || t == 'ON') {
    ctx.settings.osnap = t == 'ON';
    return;
  }
  if (t == 'NONE') {
    ctx.settings.modes = {};
    return;
  }
  final modes = <OsnapMode>{};
  for (final part in t.split(',')) {
    final m = OsnapMode.fromAbbreviation(part.trim());
    if (m == null) throw CommandError('Unknown object snap mode "$part".');
    modes.add(m);
  }
  ctx.settings
    ..modes = modes
    ..osnap = true;
}

/// Parses an ACI color number or name.
int? parseAci(String s) {
  const names = {'RED': 1, 'YELLOW': 2, 'GREEN': 3, 'CYAN': 4, 'BLUE': 5, 'MAGENTA': 6, 'WHITE': 7};
  final t = s.trim().toUpperCase();
  if (names[t] case final n?) return n;
  final n = parseNumber(t)?.round();
  return n != null && n >= 1 && n <= 255 ? n : null;
}
