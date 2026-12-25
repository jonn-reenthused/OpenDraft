import 'package:rover_document/rover_document.dart';

import '../registry.dart';
import '../session.dart';
import 'info.dart';

void registerLayerCommands(CommandRegistry r) {
  r.register(const CommandDef('LAYER', layer, description: 'Manages layers and layer properties', group: 'Layers'));
}

/// Sets the current layer (undoable).
void setCurrentLayer(Transaction tx, String name) => tx.setHeader(r'$CLAYER', [RawTag(8, name)]);

List<LayerRecord> _match(Drawing d, String pattern) {
  final names = pattern.split(',').map((s) => s.trim().toUpperCase()).toSet();
  if (names.contains('*')) return d.layers.toList();
  return d.layers.where((l) => names.contains(l.key)).toList();
}

Future<void> layer(CommandContext ctx) async {
  final d = ctx.drawing;
  while (true) {
    ctx.message('Current layer: "${d.header.currentLayer}"');
    final k = await ctx.getKeyword('Enter an option',
        ['?', 'Make', 'Set', 'New', 'ON', 'OFF', 'Color', 'Freeze', 'Thaw', 'LOck', 'Unlock']);
    if (k == null) return;
    switch (k) {
      case '?':
        for (final l in d.layers) {
          ctx.message('${l.name.padRight(24)} ${l.on ? 'On ' : 'Off'} ${l.frozen ? 'Frozen' : 'Thawed'} '
              '${l.locked ? 'Locked  ' : 'Unlocked'} ${l.color}  ${l.linetype}');
        }
      case 'Make':
        final name = await ctx.getString('Enter name for new layer (becomes the current layer)');
        if (name == null || name.isEmpty) continue;
        ctx.transaction((tx) {
          if (d.layer(name) == null) tx.putRecord(LayerRecord(name: name));
          setCurrentLayer(tx, d.layer(name)!.name);
        });
      case 'Set':
        final name = await ctx.getString('Enter layer name to make current');
        if (name == null || name.isEmpty) continue;
        final l = d.layer(name);
        if (l == null) {
          ctx.message('Cannot find layer "$name".');
        } else if (l.frozen) {
          ctx.message('Cannot set a frozen layer current.');
        } else {
          ctx.transaction((tx) => setCurrentLayer(tx, l.name));
        }
      case 'New':
        final names = await ctx.getString('Enter name list for new layer(s)');
        if (names == null) continue;
        ctx.transaction((tx) {
          for (final n in names.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty)) {
            if (d.layer(n) == null) tx.putRecord(LayerRecord(name: n));
          }
        });
      case 'Color':
        final c = await ctx.getString('New color [Truecolor/COlorbook]', defaultValue: '7');
        final aci = c == null ? null : parseAci(c);
        if (aci == null) {
          ctx.message('Invalid color.');
          continue;
        }
        final names = await ctx.getString('Enter name list of layer(s) for color $aci', defaultValue: d.header.currentLayer);
        if (names == null) continue;
        ctx.transaction((tx) {
          for (final l in _match(d, names)) {
            tx.putRecord(l.copyWith(color: AcColor(aci)));
          }
        });
      default:
        final names = await ctx.getString('Enter name list of layer(s) to ${k.toLowerCase()}');
        if (names == null) continue;
        final current = d.header.currentLayer.toUpperCase();
        ctx.transaction((tx) {
          for (final l in _match(d, names)) {
            final updated = switch (k) {
              'ON' => l.copyWith(on: true),
              'OFF' => l.copyWith(on: false),
              'Freeze' when l.key == current => null,
              'Freeze' => l.copyWith(frozen: true),
              'Thaw' => l.copyWith(frozen: false),
              'LOck' => l.copyWith(locked: true),
              _ => l.copyWith(locked: false),
            };
            if (updated == null) {
              ctx.message('Cannot freeze layer "${l.name}". It is the current layer.');
            } else {
              tx.putRecord(updated);
            }
          }
        });
    }
  }
}
