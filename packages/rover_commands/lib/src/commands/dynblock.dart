import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../input_parser.dart';
import '../registry.dart';
import '../session.dart';

void registerDynamicBlockCommands(CommandRegistry r) {
  for (final (name, body, desc) in [
    ('BEDIT', bedit, 'Opens a block definition in the block editor'),
    ('BCLOSE', bclose, 'Closes the block editor and updates references'),
    ('BPARAMETER', bparameter, 'Adds a dynamic parameter to the block being edited'),
    ('BACTION', baction, 'Adds an action to a dynamic parameter'),
    ('BVSTATE', bvstate, 'Manages visibility states'),
    ('BLOOKUP', blookup, 'Manages lookup table rows'),
    ('BPARAMS', bparams, 'Lists parameters and actions of the block being edited'),
  ]) {
    r.register(CommandDef(name, body, description: desc, group: 'Block Editor'));
  }
}

/// A dynamic grip in world coordinates.
class WorldDynGrip {
  final DynParam param;
  final Vec2 world;
  const WorldDynGrip(this.param, this.world);
}

/// Dynamic grips of [ins] in world coordinates.
List<WorldDynGrip> dynamicGrips(Drawing d, InsertEntity ins) {
  final ev = d.evaluateDynamic(ins);
  if (ev == null) return const [];
  final m = d.dynamicMatrix(ins);
  return [for (final g in ev.grips) WorldDynGrip(g.param, m.transform(g.position))];
}

/// Sets one parameter of a dynamic reference (undoable). Changing a
/// parameter other than the lookup switches the lookup to "custom".
InsertEntity setDynamicValue(Drawing d, InsertEntity ins, String name, Object value) {
  final base = d.dynamicBase(ins)!;
  final def = d.dynamicDef(base)!;
  final vals = Map<String, Object>.from(d.dynamicValues(ins));
  final p = def.param(name);
  if (p == null) throw StateError('No parameter "$name"');
  vals[p.name] = value;
  final lk = def.lookup;
  if (lk != null && p is! LookupParam) vals[lk.name] = '';
  return d.transaction((tx) => tx.updateDynamic(ins, vals), name: 'DYNAMIC');
}

/// Interactive edit of a dynamic grip.
Future<void> editDynamicGrip(CommandContext ctx, InsertEntity ins, WorldDynGrip grip) async {
  final d = ctx.drawing;
  final m = d.dynamicMatrix(ins);
  final inv = m.inverted();
  final p = grip.param;
  Object? valueAt(Vec2 world) {
    final local = inv.transform(world);
    return switch (p) {
      LinearParam() => (local - p.p1).dot(p.dir),
      RotationParam() => normalizeAngle((local - p.base).angle),
      _ => null,
    };
  }

  List<Curve2> preview(Vec3 world) {
    final v = valueAt(world.xy);
    if (v == null) return const [];
    final vals = Map<String, Object>.from(d.dynamicValues(ins))..[p.name] = v;
    final ev = d.evaluateDynamic(ins, vals)!;
    return [for (final e in ev.entities) if (e.transform(m) case final t?) ...d.curvesOf(t)];
  }

  switch (p) {
    case LinearParam() || RotationParam():
      final r = await ctx.getPoint('Specify ${p.name}', base: grip.world.toVec3(), preview: preview);
      if (r is PointResult) setDynamicValue(d, ins, p.name, valueAt(r.point.xy)!);
    case FlipParam():
      setDynamicValue(d, ins, p.name, d.dynamicValues(ins)[p.name] != true);
    case VisibilityParam(:final states):
      final k = await ctx.getKeyword('Select visibility state', states, defaultKeyword: d.dynamicValues(ins)[p.name] as String?);
      if (k != null) setDynamicValue(d, ins, p.name, k);
    case LookupParam(:final rows):
      if (rows.isEmpty) throw const CommandError('The lookup table has no rows.');
      final k = await ctx.getKeyword('Select ${p.name}', [for (final r in rows) r.label]);
      if (k != null) setDynamicValue(d, ins, p.name, k);
  }
}

BlockDef _editing(CommandContext ctx) =>
    ctx.session.editingBlock ?? (throw const CommandError('Open a block with BEDIT first.'));

DynamicBlockDef _def(CommandContext ctx, BlockDef b) => ctx.drawing.dynamicDef(b) ?? const DynamicBlockDef();

void _save(CommandContext ctx, BlockDef b, DynamicBlockDef def) => ctx.transaction((tx) => tx.setDynamicDef(b, def));

String _uniqueName(DynamicBlockDef def, String base) {
  var n = 1;
  while (def.param('$base$n') != null) {
    n++;
  }
  return '$base$n';
}

Future<void> bedit(CommandContext ctx) async {
  final d = ctx.drawing;
  final sel = ctx.session.selection;
  String? suggestion;
  final picked = sel.length == 1 ? d[sel.first] : null;
  if (picked is InsertEntity) suggestion = (d.dynamicBase(picked) ?? d.block(picked.blockName))?.name;
  final names = [for (final b in d.blocks) if (!b.isLayout && !b.name.startsWith('*') && !b.isXref) b.name];
  final name = await ctx.getString('Enter block name to edit${names.isEmpty ? '' : ' (${names.join(', ')})'}', defaultValue: suggestion);
  if (name == null || name.isEmpty) return;
  final b = d.block(name);
  if (b == null || b.isLayout || b.name.startsWith('*')) throw CommandError('Block "$name" not found.');
  ctx.session.blockEditorReturn ??= ctx.session.space;
  ctx.session.setSpace(b.recordHandle);
  ctx.message('Block editor: ${b.name}. Use BPARAMETER, BACTION, BVSTATE, BLOOKUP; BCLOSE when done.');
}

/// Regenerates every dynamic reference of [b] (after editing it).
int refreshDynamicReferences(Drawing d, BlockDef b) {
  final refs = [
    for (final e in d.allEntities)
      if (e is InsertEntity && d.dynamicBase(e)?.key == b.key) e
  ];
  if (refs.isEmpty) return 0;
  d.transaction((tx) {
    for (final ins in refs) {
      tx.updateDynamic(ins, d.dynamicValues(ins));
    }
  }, name: 'BCLOSE');
  return refs.length;
}

Future<void> bclose(CommandContext ctx) async {
  final b = _editing(ctx);
  final n = ctx.drawing.dynamicDef(b) == null ? 0 : refreshDynamicReferences(ctx.drawing, b);
  ctx.session.setSpace(ctx.session.blockEditorReturn ?? ctx.drawing.modelSpace);
  ctx.session.blockEditorReturn = null;
  ctx.message('Closed block editor for ${b.name}${n > 0 ? '; updated $n reference(s)' : ''}.');
}

Future<ValueSet> _valueSet(CommandContext ctx) async {
  final k = await ctx.getKeyword('Value set', ['None', 'Increment', 'List'], defaultKeyword: 'None');
  switch (k) {
    case 'Increment':
      final inc = await ctx.getDistance('Enter distance increment');
      final min = await ctx.getDistance('Enter minimum distance', defaultValue: '0');
      final max = await ctx.getDistance('Enter maximum distance (0 for none)', defaultValue: '0');
      return ValueSet(increment: inc, min: min, max: (max ?? 0) > 0 ? max : null);
    case 'List':
      final s = await ctx.getString('Enter values separated by commas');
      final list = [for (final v in (s ?? '').split(',')) ?parseNumber(v)];
      return ValueSet(list: list);
    default:
      return const ValueSet();
  }
}

Future<void> bparameter(CommandContext ctx) async {
  final b = _editing(ctx);
  var def = _def(ctx, b);
  final k = await ctx.getKeyword('Enter parameter type', ['Linear', 'Rotation', 'Flip', 'Visibility', 'Lookup']);
  switch (k) {
    case 'Linear':
      final name = await ctx.getString('Enter parameter name', defaultValue: _uniqueName(def, 'Distance')) ?? '';
      final p1 = await ctx.point('Specify start point');
      if (p1 == null) return;
      final p2 = await ctx.point('Specify endpoint', base: p1, preview: (c) => ctx.previewFromUcs([Line2(ctx.uv(p1), ctx.uv(c))]));
      if (p2 == null || ctx.uv(p2).equals(ctx.uv(p1))) return;
      def = def.withParam(LinearParam(name, ctx.uv(p1), ctx.uv(p2), values: await _valueSet(ctx)));
    case 'Rotation':
      final name = await ctx.getString('Enter parameter name', defaultValue: _uniqueName(def, 'Angle')) ?? '';
      final base = await ctx.point('Specify base point');
      if (base == null) return;
      final ub = ctx.uv(base);
      final r = await ctx.point('Specify radius of parameter',
          base: base, preview: (c) => ctx.previewFromUcs([Circle2(ub, ctx.uv(c).distanceTo(ub))]));
      if (r == null || ctx.uv(r).equals(ub)) return;
      def = def.withParam(RotationParam(name, ub, ctx.uv(r).distanceTo(ub), normalizeAngle((ctx.uv(r) - ub).angle)));
    case 'Flip':
      final name = await ctx.getString('Enter parameter name', defaultValue: _uniqueName(def, 'Flip')) ?? '';
      final p1 = await ctx.point('Specify base point of reflection line');
      if (p1 == null) return;
      final p2 = await ctx.point('Specify endpoint of reflection line',
          base: p1, preview: (c) => ctx.previewFromUcs([Line2(ctx.uv(p1), ctx.uv(c))]));
      if (p2 == null || ctx.uv(p2).equals(ctx.uv(p1))) return;
      def = def.withParam(FlipParam(name, ctx.uv(p1), ctx.uv(p2)));
    case 'Visibility':
      if (def.visibility != null) throw const CommandError('A block can have only one visibility parameter.');
      final name = await ctx.getString('Enter parameter name', defaultValue: 'Visibility1') ?? '';
      final at = await ctx.point('Specify parameter location');
      if (at == null) return;
      def = def.withParam(VisibilityParam(name, ctx.uv(at))).copyWith(editingState: () => 'VisibilityState0');
    case 'Lookup':
      if (def.lookup != null) throw const CommandError('A block can have only one lookup parameter.');
      final name = await ctx.getString('Enter parameter name', defaultValue: 'Lookup1') ?? '';
      final at = await ctx.point('Specify parameter location');
      if (at == null) return;
      def = def.withParam(LookupParam(name, ctx.uv(at)));
    default:
      return;
  }
  _save(ctx, b, def);
  ctx.message('Parameter "${def.params.last.name}" added.');
}

Future<void> baction(CommandContext ctx) async {
  final b = _editing(ctx);
  final def = _def(ctx, b);
  final drivable = [for (final p in def.params) if (p is LinearParam || p is RotationParam || p is FlipParam) p.name];
  if (drivable.isEmpty) throw const CommandError('Add a linear, rotation, or flip parameter first.');
  final pname = await ctx.getKeyword('Select parameter', drivable);
  if (pname == null) return;
  final p = def.param(pname)!;
  final types = switch (p) {
    LinearParam() => ['Stretch', 'Move', 'Scale', 'Array'],
    RotationParam() => ['Rotate'],
    _ => ['Flip'],
  };
  final t = types.length == 1 ? types.first : await ctx.getKeyword('Select action type', types, defaultKeyword: types.first);
  if (t == null) return;
  BBox2? frame;
  if (t == 'Stretch') {
    final a = await ctx.point('Specify first corner of stretch frame');
    if (a == null) return;
    final ua = ctx.uv(a);
    final c = await ctx.point('Specify opposite corner',
        base: a,
        preview: (q) => ctx.previewFromUcs(
            [Polyline2.fromPoints([ua, Vec2(ctx.uv(q).x, ua.y), ctx.uv(q), Vec2(ua.x, ctx.uv(q).y)], closed: true)]));
    if (c == null) return;
    frame = BBox2.fromCorners(ua, ctx.uv(c));
  }
  final sel = await ctx.getSelection(message: 'Select objects for action', usePickfirst: false);
  if (sel.isEmpty) throw const CommandError('No objects selected.');
  var offset = 0.0;
  if (t == 'Array') {
    offset = await ctx.getDistance('Enter column offset') ?? 0;
    if (offset <= 0) throw const CommandError('Offset must be positive.');
  }
  final action = DynAction(DynActionType.values.byName(t.toLowerCase()), p.name, {for (final e in sel) e.handle.hex},
      frame: frame, offset: offset);
  _save(ctx, b, def.copyWith(actions: [...def.actions, action]));
  ctx.message('$t action added to ${p.name} with ${sel.length} object(s).');
}

Future<void> bvstate(CommandContext ctx) async {
  final b = _editing(ctx);
  var def = _def(ctx, b);
  var vis = def.visibility ?? (throw const CommandError('Add a visibility parameter first (BPARAMETER Visibility).'));
  final current = def.editingState ?? vis.states.first;
  ctx.message('Current visibility state: $current. States: ${vis.states.join(', ')}');
  final k = await ctx.getKeyword('Enter an option', ['New', 'Set', 'Rename', 'Delete', 'Hide', 'Show']);
  switch (k) {
    case 'New':
      final name = await ctx.getString('Enter new state name', defaultValue: 'VisibilityState${vis.states.length}');
      if (name == null || name.isEmpty || vis.states.contains(name)) return;
      vis = vis.copyWith(states: [...vis.states, name], hidden: {...vis.hidden, name: {...?vis.hidden[current]}});
      def = def.withParam(vis).copyWith(editingState: () => name);
    case 'Set':
      final s = await ctx.getKeyword('Select state', vis.states, defaultKeyword: current);
      if (s == null) return;
      def = def.copyWith(editingState: () => s);
    case 'Rename':
      final to = await ctx.getString('Enter new name for "$current"');
      if (to == null || to.isEmpty || vis.states.contains(to)) return;
      vis = vis.copyWith(
        states: [for (final s in vis.states) s == current ? to : s],
        hidden: {for (final e in vis.hidden.entries) e.key == current ? to : e.key: e.value},
      );
      def = def.withParam(vis).copyWith(editingState: () => to);
    case 'Delete':
      if (vis.states.length == 1) throw const CommandError('A visibility parameter needs at least one state.');
      final states = [...vis.states]..remove(current);
      vis = vis.copyWith(states: states, hidden: {...vis.hidden}..remove(current));
      def = def.withParam(vis).copyWith(editingState: () => states.first);
    case 'Hide' || 'Show':
      final sel = await ctx.getSelection(message: 'Select objects to ${k!.toLowerCase()}', usePickfirst: true);
      final hs = {for (final e in sel) e.handle.hex};
      final now = {...?vis.hidden[current]};
      k == 'Hide' ? now.addAll(hs) : now.removeAll(hs);
      vis = vis.copyWith(hidden: {...vis.hidden, current: now});
      def = def.withParam(vis);
    default:
      return;
  }
  _save(ctx, b, def);
}

Future<void> blookup(CommandContext ctx) async {
  final b = _editing(ctx);
  final def = _def(ctx, b);
  var lk = def.lookup ?? (throw const CommandError('Add a lookup parameter first (BPARAMETER Lookup).'));
  final k = await ctx.getKeyword('Enter an option', ['Add', 'Delete', 'List']);
  switch (k) {
    case 'Add':
      final label = await ctx.getString('Enter row label');
      if (label == null || label.isEmpty) return;
      final values = <String, Object>{};
      for (final p in def.params) {
        final v = def.defaults[p.name];
        switch (p) {
          case LinearParam():
            final x = await ctx.getDistance('Value for ${p.name}', defaultValue: '$v');
            if (x != null) values[p.name] = x;
          case RotationParam():
            final x = await ctx.getAngle('Value for ${p.name}', defaultValue: '${radToDeg(v! as double)}');
            if (x != null) values[p.name] = x;
          case FlipParam():
            final x = await ctx.getKeyword('${p.name} flipped?', ['Yes', 'No'], defaultKeyword: 'No');
            values[p.name] = x == 'Yes';
          case VisibilityParam(:final states):
            final x = await ctx.getKeyword('Visibility state for ${p.name}', states, defaultKeyword: states.first);
            if (x != null) values[p.name] = x;
          case LookupParam():
            break;
        }
      }
      lk = lk.withRows([...lk.rows.where((r) => r.label != label), LookupRow(label, values)]);
    case 'Delete':
      final label = await ctx.getKeyword('Row to delete', [for (final r in lk.rows) r.label]);
      if (label == null) return;
      lk = lk.withRows([for (final r in lk.rows) if (r.label != label) r]);
    case 'List':
      for (final r in lk.rows) {
        ctx.message('${r.label}: ${r.values.entries.map((e) => '${e.key}=${e.value}').join(', ')}');
      }
      return;
    default:
      return;
  }
  _save(ctx, b, def.withParam(lk));
}

Future<void> bparams(CommandContext ctx) async {
  final b = _editing(ctx);
  final def = _def(ctx, b);
  for (final p in def.params) {
    ctx.message('${p.runtimeType.toString().replaceAll('Param', '')} "${p.name}" default ${p.defaultValue}');
  }
  for (final a in def.actions) {
    ctx.message('${a.type.name} action on ${a.param}: ${a.selection.length} object(s)');
  }
  if (def.params.isEmpty) ctx.message('No parameters defined.');
}
