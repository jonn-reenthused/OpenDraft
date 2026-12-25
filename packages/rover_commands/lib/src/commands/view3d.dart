import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../registry.dart';
import '../session.dart';

const view3dServiceKey = 'view3d';

void registerView3DCommands(CommandRegistry r) {
  r
    ..register(const CommandDef('VIEW', view, description: 'Sets a standard 3D or plan view', group: 'View'))
    ..register(const CommandDef('PLAN', plan, description: 'Returns to the plan (top) view', group: 'View'))
    ..register(const CommandDef('VSCURRENT', vscurrent, description: 'Sets the visual style', group: 'View'))
    ..register(const CommandDef('PERSPECTIVE', perspective, description: 'Turns perspective projection on or off', group: 'View'))
    ..register(const CommandDef('UCS', ucs, description: 'Manages the user coordinate system', group: 'View'))
    ..alias('-VIEW', 'VIEW')
    ..alias('VS', 'VSCURRENT');
}

View3DHost _host(CommandContext ctx) =>
    ctx.session.services[view3dServiceKey] as View3DHost? ?? (throw const CommandError('3D views are not available.'));

const _views = {
  'Top': NamedView.top,
  'Bottom': NamedView.bottom,
  'Front': NamedView.front,
  'BAck': NamedView.back,
  'Left': NamedView.left,
  'Right': NamedView.right,
  'SWiso': NamedView.swIso,
  'SEiso': NamedView.seIso,
  'NEiso': NamedView.neIso,
  'NWiso': NamedView.nwIso,
};

Future<void> view(CommandContext ctx) async {
  final host = _host(ctx);
  final d = ctx.drawing;
  final k = await ctx.getKeyword('Enter a view',
      ['?', 'Delete', 'Restore', 'Save', ..._views.keys, 'Plan'],
      defaultKeyword: 'SWiso');
  if (k == null) return;
  switch (k) {
    case '?':
      final vs = d.savedViews.toList();
      if (vs.isEmpty) ctx.message('No saved views.');
      for (final (name, c) in vs) {
        final dir = '${_fmt(c.direction.x)},${_fmt(c.direction.y)},${_fmt(c.direction.z)}';
        ctx.message('${name.padRight(24)} ${c.perspective ? 'perspective' : 'parallel'}  direction $dir');
      }
    case 'Delete':
      final names = await ctx.getString('Enter name(s) of view(s) to delete');
      if (names == null || names.isEmpty) return;
      ctx.transaction((tx) {
        for (final n in names.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty)) {
          if (d.table(TableType.view).contains(n)) {
            tx.removeRecord(TableType.view, n);
          } else {
            ctx.message('Cannot find view "$n".');
          }
        }
      });
    case 'Restore':
      final name = await ctx.getString('Enter view name to restore');
      if (name == null || name.isEmpty) return;
      final c = d.savedView(name);
      if (c == null) {
        ctx.message('Cannot find view "$name".');
      } else {
        host.camera = c.isPlan ? null : c;
      }
    case 'Save':
      final name = await ctx.getString('Enter name for new view');
      if (name == null || name.isEmpty) return;
      final c = host.camera;
      if (c == null) {
        ctx.message('Save needs a 3D view; set one first.');
      } else {
        ctx.transaction((tx) => d.putSavedView(tx, name, c));
      }
    default:
      host.setNamedView(k == 'Plan' ? null : _views[k]);
  }
}

Future<void> plan(CommandContext ctx) async {
  final u = ctx.session.ucs;
  if (u.isWorld) {
    _host(ctx).setNamedView(null);
  } else {
    _host(ctx).setPlanView(u);
  }
}

/// UCS: World default, 3-point (origin, +X, +Y), Face, View, ZAxis, Previous.
Future<void> ucs(CommandContext ctx) async {
  final s = ctx.session;
  s.loadSavedUcs();
  final r = await ctx.getPoint('Specify origin of UCS or [Face/Previous/View/World/ZAxis]',
      keywords: const ['Face', 'Previous', 'View', 'World', 'ZAxis']);
  switch (r) {
    case PointResult(:final point):
      final x = await ctx.point('Specify point on positive portion of X-axis', base: point);
      if (x == null) return;
      if (x.equals(point)) throw const CommandError('The X-axis point must differ from the origin.');
      final y = await ctx.point('Specify point on positive-Y portion of the UCS XY plane', base: point);
      if (y == null) return;
      if (y.equals(point)) throw const CommandError('The Y-axis point must differ from the origin.');
      final f = Frame3(point, x - point, y - point);
      if (f.yAxis.lengthSquared < 1e-12) throw const CommandError('The X and Y points are collinear with the origin.');
      s.setUcs(f);
    case KeywordResult(keyword: 'World'):
      s.setUcs(Frame3.world);
    case KeywordResult(keyword: 'Previous'):
      if (s.popUcs() == null) ctx.message('No previous UCS.');
    case KeywordResult(keyword: 'ZAxis'):
      final o = await ctx.point('Specify new origin point');
      if (o == null) return;
      final p = await ctx.point('Specify point on positive portion of Z-axis', base: o);
      if (p == null) return;
      if (p.equals(o)) throw const CommandError('The Z-axis point must differ from the origin.');
      s.setUcs(Frame3.fromNormal(p - o, o));
    case KeywordResult(keyword: 'View'):
      final host = s.services[view3dServiceKey] as View3DHost?;
      final vf = host?.viewFrame;
      if (vf == null) throw const CommandError('UCS View needs a 3D view; pick a view first.');
      final o = await ctx.point('Specify new origin point');
      if (o == null) return;
      s.setUcs(Frame3(o, vf.xAxis, vf.yAxis));
    case KeywordResult(keyword: 'Face'):
      final f = await _faceFrame(ctx);
      if (f == null) return;
      s.setUcs(f);
    default:
      return;
  }
  final u = s.ucs;
  ctx.message('UCS origin: ${_fmt(u.origin.x)}, ${_fmt(u.origin.y)}, ${_fmt(u.origin.z)}');
}

Future<Frame3?> _faceFrame(CommandContext ctx) async {
  double tol() => ctx.settings.pickboxPixels * ctx.session.pixelSize;
  while (true) {
    final r = await ctx.getPoint('Select face of solid or mesh', keywords: const ['Flip', 'Next']);
    switch (r) {
      case PointResult(:final point):
        final f = ctx.session.featureAt(point.xy, tol());
        if (f == null || f.$2.direction == null) {
          ctx.message('No face found.');
          continue;
        }
        return Frame3.fromNormal(f.$2.direction!, f.$2.point);
      case KeywordResult(keyword: 'Next' || 'Flip'):
        continue;
      default:
        return null;
    }
  }
}

String _fmt(double v) => v.toStringAsFixed(4).replaceFirst(RegExp(r'\.?0+$'), '');

Future<void> vscurrent(CommandContext ctx) async {
  final host = _host(ctx);
  const keys = {
    '2dwireframe': VisualStyle.wireframe2d,
    'Wireframe': VisualStyle.wireframe,
    'Hidden': VisualStyle.hidden,
    'Shaded': VisualStyle.shaded,
    'shadedwithEdges': VisualStyle.shadedEdges,
    'Conceptual': VisualStyle.conceptual,
  };
  final k = await ctx.getKeyword('Enter a visual style', keys.keys.toList(), defaultKeyword: 'Conceptual');
  if (k != null) host.visualStyle = keys[k]!;
}

Future<void> perspective(CommandContext ctx) async {
  final host = _host(ctx);
  final k = await ctx.getKeyword('Perspective', ['On', 'Off'], defaultKeyword: host.perspective ? 'Off' : 'On');
  if (k != null) host.perspective = k == 'On';
}
