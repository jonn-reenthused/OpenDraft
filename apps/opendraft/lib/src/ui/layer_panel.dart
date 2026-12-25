import 'package:flutter/material.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';

import '../app_state.dart';
import 'colors.dart';

/// Layer manager: visibility, freeze, lock, color, current layer.
class LayerPanel extends StatelessWidget {
  final DocumentState doc;
  const LayerPanel({super.key, required this.doc});

  Drawing get d => doc.drawing;

  void _update(LayerRecord l) => d.transaction((tx) => tx.putRecord(l), name: 'LAYER');

  Future<void> _newLayer(BuildContext context) async {
    var i = 1;
    while (d.layer('Layer$i') != null) {
      i++;
    }
    final name = await _askName(context, 'New layer', 'Layer$i');
    if (name == null || name.isEmpty) return;
    if (d.layer(name) != null) {
      doc.session.message('Layer "$name" already exists.');
      return;
    }
    d.transaction((tx) => tx.putRecord(LayerRecord(name: name)), name: 'LAYER');
  }

  Future<void> _rename(BuildContext context, LayerRecord l) async {
    if (l.name == '0') return;
    final name = await _askName(context, 'Rename layer', l.name);
    if (name == null || name.isEmpty || name == l.name) return;
    if (d.layer(name) != null) {
      doc.session.message('Layer "$name" already exists.');
      return;
    }
    d.transaction((tx) {
      final wasCurrent = d.header.currentLayer.toUpperCase() == l.key;
      tx.renameLayer(l.name, name);
      if (wasCurrent) setCurrentLayer(tx, name);
    }, name: 'RENAME');
  }

  void _delete(LayerRecord l) {
    if (l.name == '0' || d.header.currentLayer.toUpperCase() == l.key) {
      doc.session.message('Cannot delete layer 0 or the current layer.');
      return;
    }
    if (d.allEntities.any((e) => e.layer.toUpperCase() == l.key)) {
      doc.session.message('Layer "${l.name}" contains objects and cannot be deleted.');
      return;
    }
    d.transaction((tx) => tx.removeRecord(TableType.layer, l.name), name: 'LAYDEL');
  }

  Future<String?> _askName(BuildContext context, String title, String initial) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: c, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v.trim())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('OK')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: doc.changes,
      builder: (context, _) {
        final current = d.header.currentLayer.toUpperCase();
        final layers = d.layers.toList();
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
            child: Row(children: [
              Text('Layers', style: theme.textTheme.titleSmall),
              const Spacer(),
              IconButton(
                tooltip: 'New layer',
                icon: const Icon(Icons.add, size: 18),
                onPressed: () => _newLayer(context),
              ),
            ]),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              itemCount: layers.length,
              itemBuilder: (context, i) {
                final l = layers[i];
                final isCurrent = l.key == current;
                Widget iconBtn(IconData on, IconData off, bool state, String tip, VoidCallback f) => IconButton(
                      tooltip: tip,
                      visualDensity: VisualDensity.compact,
                      iconSize: 16,
                      icon: Icon(state ? on : off, color: state ? null : theme.colorScheme.outline),
                      onPressed: f,
                    );
                return Material(
                  color: isCurrent ? theme.colorScheme.secondaryContainer.withValues(alpha: 0.5) : Colors.transparent,
                  child: InkWell(
                    onDoubleTap: () {
                      if (l.frozen) {
                        doc.session.message('Cannot set a frozen layer current.');
                      } else {
                        d.transaction((tx) => setCurrentLayer(tx, l.name), name: 'CLAYER');
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(children: [
                        Icon(isCurrent ? Icons.check : null, size: 14, color: theme.colorScheme.primary),
                        const SizedBox(width: 6),
                        ColorSwatchButton(color: l.color, onChanged: (c) => _update(l.copyWith(color: c))),
                        const SizedBox(width: 8),
                        Expanded(
                          child: GestureDetector(
                            onSecondaryTapUp: (details) => _showMenu(context, details.globalPosition, l),
                            child: Text(l.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                          ),
                        ),
                        iconBtn(Icons.lightbulb, Icons.lightbulb_outline, l.on, l.on ? 'Turn off' : 'Turn on',
                            () => _update(l.copyWith(on: !l.on))),
                        iconBtn(Icons.wb_sunny_outlined, Icons.ac_unit, !l.frozen, l.frozen ? 'Thaw' : 'Freeze', () {
                          if (!l.frozen && isCurrent) {
                            doc.session.message('Cannot freeze the current layer.');
                          } else {
                            _update(l.copyWith(frozen: !l.frozen));
                          }
                        }),
                        iconBtn(Icons.lock_open, Icons.lock, !l.locked, l.locked ? 'Unlock' : 'Lock',
                            () => _update(l.copyWith(locked: !l.locked))),
                      ]),
                    ),
                  ),
                );
              },
            ),
          ),
        ]);
      },
    );
  }

  void _showMenu(BuildContext context, Offset pos, LayerRecord l) {
    showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
      items: const [
        PopupMenuItem(value: 'current', child: Text('Set current')),
        PopupMenuItem(value: 'rename', child: Text('Rename…')),
        PopupMenuItem(value: 'delete', child: Text('Delete')),
      ],
    ).then((v) {
      if (!context.mounted) return;
      switch (v) {
        case 'current':
          d.transaction((tx) => setCurrentLayer(tx, l.name), name: 'CLAYER');
        case 'rename':
          _rename(context, l);
        case 'delete':
          _delete(l);
      }
    });
  }
}
