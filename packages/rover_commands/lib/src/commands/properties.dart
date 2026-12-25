import 'package:rover_document/rover_document.dart';

import '../input_parser.dart';
import '../registry.dart';
import '../session.dart';
import 'info.dart';

void registerPropertyCommands(CommandRegistry r) {
  for (final (name, body, desc) in [
    ('LINETYPE', linetype, 'Loads linetypes and sets the current linetype'),
    ('LTSCALE', ltscale, 'Sets the global linetype scale factor'),
    ('COLOR', color, 'Sets the color for new objects'),
    ('LWEIGHT', lweight, 'Sets the lineweight for new objects'),
  ]) {
    r.register(CommandDef(name, body, description: desc, group: 'Properties'));
  }
}

Future<void> linetype(CommandContext ctx) async {
  final d = ctx.drawing;
  while (true) {
    final k = await ctx.getKeyword('Enter an option', ['?', 'Load', 'Set']);
    switch (k) {
      case '?':
        for (final lt in d.linetypes) {
          ctx.message('${lt.name.padRight(16)} ${lt.description}');
        }
        ctx.message('Available to load: ${standardLinetypes.keys.join(', ')}');
      case 'Load':
        final names = await ctx.getString('Enter linetype(s) to load (* for all)');
        if (names == null || names.isEmpty) continue;
        final wanted = names.trim() == '*'
            ? standardLinetypes.keys.toList()
            : names.split(',').map((n) => n.trim().toUpperCase()).toList();
        ctx.transaction((tx) {
          for (final n in wanted) {
            final def = standardLinetypes[n];
            if (def == null) {
              ctx.message('Linetype "$n" not found.');
            } else if (d.linetype(n) == null) {
              tx.putRecord(LinetypeRecord(name: n, description: def.$1, pattern: def.$2));
              ctx.message('Linetype "$n" loaded.');
            }
          }
        });
      case 'Set':
        final n = await ctx.getString('Specify linetype name or [ByLayer/ByBlock]', defaultValue: d.header.getString(r'$CELTYPE') ?? 'ByLayer');
        if (n == null) continue;
        final upper = n.toUpperCase();
        final name = upper == 'BYLAYER' ? 'ByLayer' : upper == 'BYBLOCK' ? 'ByBlock' : d.linetype(n)?.name;
        if (name == null) {
          ctx.message('Linetype "$n" is not loaded.');
        } else {
          ctx.transaction((tx) => tx.setHeader(r'$CELTYPE', [RawTag(6, name)]));
        }
      default:
        return;
    }
  }
}

Future<void> ltscale(CommandContext ctx) async {
  final v = await ctx.getNumber('Enter new linetype scale factor', defaultValue: '${ctx.drawing.header.ltscale}');
  if (v == null) return;
  if (v <= 0) throw const CommandError('Value must be positive.');
  ctx.transaction((tx) => tx.setHeader(r'$LTSCALE', [RawTag(40, '$v')]));
}

Future<void> color(CommandContext ctx) async {
  final cur = ctx.drawing.header.getInt(r'$CECOLOR') ?? 256;
  final s = await ctx.getString('Enter default object color [ByLayer/ByBlock/1-255]',
      defaultValue: cur == 256 ? 'ByLayer' : cur == 0 ? 'ByBlock' : '$cur');
  if (s == null) return;
  final u = s.trim().toUpperCase();
  final aci = u == 'BYLAYER' ? 256 : u == 'BYBLOCK' ? 0 : parseAci(u);
  if (aci == null) throw CommandError('Invalid color "$s".');
  ctx.transaction((tx) => tx.setHeader(r'$CECOLOR', [RawTag(62, '$aci')]));
}

/// Standard lineweights in hundredths of a millimetre.
const standardLineweights = [0, 5, 9, 13, 15, 18, 20, 25, 30, 35, 40, 50, 53, 60, 70, 80, 90, 100, 106, 120, 140, 158, 200, 211];

Future<void> lweight(CommandContext ctx) async {
  final s = await ctx.getString('Enter lineweight in mm [ByLayer/ByBlock/Default]', defaultValue: 'ByLayer');
  if (s == null) return;
  final u = s.trim().toUpperCase();
  int? lw = switch (u) { 'BYLAYER' => Lineweight.byLayer, 'BYBLOCK' => Lineweight.byBlock, 'DEFAULT' => Lineweight.byDefault, _ => null };
  if (lw == null) {
    final mm = parseNumber(u);
    if (mm == null) throw CommandError('Invalid lineweight "$s".');
    final target = (mm * 100).round();
    lw = standardLineweights.reduce((a, b) => (a - target).abs() <= (b - target).abs() ? a : b);
  }
  ctx.transaction((tx) => tx.setHeader(r'$CELWEIGHT', [RawTag(370, '$lw')]));
}
