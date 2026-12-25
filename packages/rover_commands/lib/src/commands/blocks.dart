import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../entity_utils.dart';
import '../registry.dart';
import '../session.dart';
import 'annotate.dart';

void registerBlockCommands(CommandRegistry r) {
  for (final (name, body, desc) in [
    ('BLOCK', block, 'Creates a block definition from selected objects'),
    ('INSERT', insert, 'Inserts a block'),
    ('ATTDEF', attdef, 'Creates an attribute definition'),
    ('ATTEDIT', attedit, 'Changes attribute values of a block reference'),
  ]) {
    r.register(CommandDef(name, body, description: desc, group: 'Insert'));
  }
}

final _nameRe = RegExp(r'^[^<>/\\":;?*|,=`]{1,255}$');

/// Creates (or redefines) block [name] from [entities] with [base] point.
BlockDef defineBlock(Transaction tx, String name, Vec3 base, List<Entity> entities) {
  final d = tx.drawing;
  final existing = d.block(name);
  final rec = (d.table(TableType.blockRecord)[name] as BlockRecord?) ?? tx.putRecord(BlockRecord(name: name));
  if (existing != null) {
    for (final e in d.blockEntities(existing).toList()) {
      tx.erase(e.handle);
    }
  }
  final def = BlockDef(
    name: existing?.name ?? name,
    recordHandle: rec.handle,
    beginHandle: existing?.beginHandle ?? d.handles.next(),
    endHandle: existing?.endHandle ?? d.handles.next(),
    basePoint: base,
    flags: entities.any((e) => e is AttDefEntity) ? 2 : 0,
  );
  tx.putBlock(def);
  for (final e in entities) {
    final copy = e is InsertEntity ? e.copyWith(attributes: const [], seqend: Handle.none) : e;
    tx.add(copy.withCommon(freshCommon(copy.common)), owner: rec.handle);
    if (e is InsertEntity) {
      // Keep attribute values visible as constant text inside the new block.
      for (final a in e.attributes) {
        tx.add(TextEntity(a.props, freshCommon(a.common)), owner: rec.handle);
      }
    }
  }
  return def;
}

Future<void> block(CommandContext ctx) async {
  final d = ctx.drawing;
  final name = (await ctx.getString('Enter block name'))?.trim();
  if (name == null || name.isEmpty) return;
  if (!_nameRe.hasMatch(name) || name.startsWith('*')) throw CommandError('Invalid block name "$name".');
  if (d.block(name) != null) {
    final k = await ctx.getKeyword('Block "$name" already exists. Redefine it?', ['Yes', 'No'], defaultKeyword: 'No');
    if (k != 'Yes') return;
  }
  final base = await ctx.point('Specify insertion base point');
  if (base == null) return;
  final sel = await ctx.getSelection();
  if (sel.isEmpty) {
    ctx.message('Nothing selected.');
    return;
  }
  final mode = await ctx.getKeyword('Specify what to do with the objects', ['Retain', 'Convert', 'Delete'], defaultKeyword: 'Convert');
  if (mode == null) return;
  ctx.transaction((tx) {
    defineBlock(tx, name, base, sel);
    if (mode != 'Retain') {
      for (final e in sel) {
        tx.erase(e.handle);
      }
    }
    if (mode == 'Convert') {
      final ins = InsertEntity(d.block(name)!.name, base, common: ctx.newCommon());
      ctx.session.lastCreated = tx.add(ins.copyWith(attributes: d.buildAttributes(ins, const {})), owner: ctx.session.space).handle;
    }
  });
  ctx.message('Block "$name" defined with ${sel.length} object(s).');
}

String? _lastBlock;

Future<void> insert(CommandContext ctx) async {
  final d = ctx.drawing;
  final user = d.blocks.where((b) => !b.isLayout && !b.name.startsWith('*') && !b.isXref).toList();
  if (user.isEmpty) throw const CommandError('No blocks are defined in this drawing.');
  String? name;
  while (name == null) {
    final n = await ctx.getString('Enter block name or [?]', defaultValue: _lastBlock ?? user.first.name);
    if (n == null || n.isEmpty) return;
    if (n == '?') {
      ctx.message('Defined blocks: ${user.map((b) => b.name).join(', ')}');
      continue;
    }
    if (d.block(n) == null || d.block(n)!.isLayout) {
      ctx.message('Block "$n" not found.');
      continue;
    }
    name = d.block(n)!.name;
  }
  _lastBlock = name;
  var scale = 1.0, rotation = 0.0;
  InsertEntity at(Vec3 p) => InsertEntity(name!, p, scale: Vec3(scale, scale, 1), rotation: rotation, common: ctx.newCommon());
  Vec3? point;
  while (point == null) {
    final r = await ctx.getPoint('Specify insertion point',
        keywords: ['Scale', 'Rotate'], preview: (c) => d.curvesOf(at(c)));
    switch (r) {
      case PointResult(point: final p):
        point = p;
      case KeywordResult(keyword: 'Scale'):
        final s = await ctx.getNumber('Specify scale factor', defaultValue: '$scale');
        if (s != null && s != 0) scale = s;
      case KeywordResult(keyword: 'Rotate'):
        rotation = await ctx.getAngle('Specify rotation angle', defaultValue: '0') ?? rotation;
      default:
        return;
    }
  }
  final p = point;
  final s = await ctx.getNumber('Enter scale factor', defaultValue: '$scale');
  if (s != null && s != 0) scale = s;
  final rot = await ctx.getAngle('Specify rotation angle', base: p, defaultValue: '${radToDeg(rotation)}',
      preview: (c) {
    rotation = (ctx.uv(c) - ctx.uv(p)).angle;
    return d.curvesOf(at(p));
  });
  rotation = rot ?? rotation;
  final ins = at(p);
  final values = <String, String>{};
  for (final def in d.attributeDefinitions(name)) {
    if (def.flags & AttFlags.preset != 0) continue;
    final v = await ctx.getString(def.prompt.isEmpty ? 'Enter ${def.tag}' : def.prompt, defaultValue: def.defaultValue);
    values[def.tag.toUpperCase()] = v ?? def.defaultValue;
  }
  ctx.add(ins.copyWith(attributes: d.buildAttributes(ins, values)));
}

Future<void> attdef(CommandContext ctx) async {
  var flags = 0;
  while (true) {
    final modes = [
      if (flags & AttFlags.invisible != 0) 'Invisible',
      if (flags & AttFlags.constant != 0) 'Constant',
      if (flags & AttFlags.verify != 0) 'Verify',
      if (flags & AttFlags.preset != 0) 'Preset',
    ];
    final k = await ctx.getKeyword('Current modes: ${modes.isEmpty ? 'none' : modes.join(', ')}. Toggle a mode',
        ['Invisible', 'Constant', 'Verify', 'Preset', 'Done'], defaultKeyword: 'Done');
    if (k == null || k == 'Done') break;
    flags ^= switch (k) { 'Invisible' => AttFlags.invisible, 'Constant' => AttFlags.constant, 'Verify' => AttFlags.verify, _ => AttFlags.preset };
  }
  final tag = (await ctx.getString('Enter attribute tag name'))?.trim().replaceAll(' ', '_').toUpperCase();
  if (tag == null || tag.isEmpty) return;
  final prompt = flags & AttFlags.constant != 0 ? '' : (await ctx.getString('Enter attribute prompt', defaultValue: tag) ?? tag);
  final value = await ctx.getString(flags & AttFlags.constant != 0 ? 'Enter attribute value' : 'Enter default attribute value', defaultValue: '') ?? '';
  final p = await ctx.point('Specify start point of text');
  if (p == null) return;
  final h = await ctx.getDistance('Specify text height', base: p, defaultValue: '${currentTextSize(ctx.drawing)}');
  if (h == null || h <= 0) return;
  final rot = await ctx.getAngle('Specify rotation angle of text', base: p, defaultValue: '0') ?? 0;
  ctx.add(AttDefEntity(
    TextProps(insertion: p, height: h, value: value, rotation: rot, style: ctx.drawing.currentTextStyle),
    tag: tag,
    prompt: prompt,
    flags: flags,
    common: ctx.newCommon(),
  ));
}

Future<void> attedit(CommandContext ctx) async {
  final picked = await ctx.getEntity('Select block reference');
  if (picked == null) return;
  final e = picked.$1;
  if (e is! InsertEntity || e.attributes.isEmpty) throw const CommandError('That block has no attributes.');
  await editAttributes(ctx, e);
}
