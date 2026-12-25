import 'package:rover_document/rover_document.dart';

import '../input_parser.dart';
import '../registry.dart';
import '../session.dart';
import 'info.dart';

void registerMaterialCommands(CommandRegistry r) {
  r.register(const CommandDef('MATERIAL', material,
      description: 'Creates, assigns, and removes rendering materials', group: 'Materials'));
}

/// Parses `r,g,b` true color, an ACI number, or a color name.
int? _parseRgb(String s) {
  final parts = s.split(',');
  if (parts.length == 3) {
    final c = [for (final p in parts) parseNumber(p.trim())?.round()];
    if (c.every((v) => v != null && v >= 0 && v <= 255)) return (c[0]! << 16) | (c[1]! << 8) | c[2]!;
    return null;
  }
  final aci = parseAci(s);
  return aci == null ? null : aciToRgb(aci);
}

Future<void> material(CommandContext ctx) async {
  final d = ctx.drawing;
  while (true) {
    final k = await ctx.getKeyword('Enter an option', ['?', 'New', 'Assign', 'Remove']);
    if (k == null) return;
    switch (k) {
      case '?':
        final mats = d.materials.toList();
        if (mats.isEmpty) {
          ctx.message('No materials defined.');
        }
        for (final m in mats) {
          final rgb = m.diffuseRgb;
          final col = rgb == null ? 'entity color' : 'RGB:${rgb.toRadixString(16).padLeft(6, '0')}';
          ctx.message('${m.name.padRight(24)} $col  opacity ${m.opacity}  gloss ${m.specularGlossFactor}');
        }
      case 'New':
        final name = await ctx.getString('Enter new material name');
        if (name == null || name.isEmpty) continue;
        if (d.materialByName(name) != null) {
          ctx.message('Material "$name" already exists.');
          continue;
        }
        final c = await ctx.getString('Diffuse color (r,g,b, ACI, or name) [Byentity]', defaultValue: '');
        int method = 0, color = 0;
        if (c != null && c.isNotEmpty) {
          final rgb = _parseRgb(c);
          if (rgb == null) {
            ctx.message('Invalid color.');
            continue;
          }
          method = 1;
          color = MaterialColor.rgb(rgb);
        }
        final opacity = await ctx.getNumber('Opacity 0-1', defaultValue: '1');
        if (opacity == null || opacity < 0 || opacity > 1) {
          ctx.message('Invalid opacity.');
          continue;
        }
        final gloss = await ctx.getNumber('Specular glossiness 0-1', defaultValue: '0.5');
        if (gloss == null || gloss < 0 || gloss > 1) {
          ctx.message('Invalid glossiness.');
          continue;
        }
        ctx.transaction((tx) => d.putMaterial(
            tx,
            MaterialDef(
                name: name,
                diffuseMethod: method,
                diffuseColor: color,
                opacity: opacity,
                specularGlossFactor: gloss)));
        ctx.message('Material "$name" created.');
      case 'Assign':
        final es = await ctx.getSelection();
        if (es.isEmpty) continue;
        final name = await ctx.getString('Enter material name or . for none', defaultValue: 'GLOBAL');
        if (name == null) continue;
        var h = Handle.none;
        if (name != '.') {
          final m = d.materialByName(name);
          if (m == null) {
            ctx.message('Cannot find material "$name".');
            continue;
          }
          h = m.handle;
        }
        ctx.transaction((tx) {
          for (final e in es) {
            tx.replace(e.withCommon(e.common.copyWith(material: h)));
          }
        });
        ctx.message('Material assigned to ${es.length} object(s).');
      case 'Remove':
        final name = await ctx.getString('Enter name of material to delete');
        if (name == null || name.isEmpty) continue;
        if (name.toUpperCase() == 'GLOBAL' || name.toUpperCase() == 'BYLAYER' || name.toUpperCase() == 'BYBLOCK') {
          ctx.message('Cannot delete material "$name".');
          continue;
        }
        final m = d.materialByName(name);
        if (m == null) {
          ctx.message('Cannot find material "$name".');
          continue;
        }
        ctx.transaction((tx) {
          tx.removeObject(m.handle);
          // Drop the dictionary entry too.
          for (final o in d.objects.where((o) => o.type == 'DICTIONARY')) {
            final t = [...o.tags];
            var changed = false;
            for (var i = t.length - 2; i >= 0; i--) {
              if (t[i].code == 3 && t[i + 1].code == 350 && Handle.tryParse(t[i + 1].value) == m.handle) {
                t.removeRange(i, i + 2);
                changed = true;
              }
            }
            if (changed) tx.putObject(RawObject(o.type, t));
          }
        });
        ctx.message('Material "$name" deleted.');
    }
  }
}
