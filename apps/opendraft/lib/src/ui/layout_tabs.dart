import 'package:flutter/material.dart';
import 'package:rover_document/rover_document.dart';

import '../app_state.dart';

/// Model / layout tabs below the drawing area.
class LayoutTabs extends StatelessWidget {
  final DocumentState doc;
  const LayoutTabs({super.key, required this.doc});

  Drawing get d => doc.drawing;

  Future<String?> _ask(BuildContext context, String title, String initial) {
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

  void _run(void Function(Transaction tx) f, String name) {
    try {
      d.transaction(f, name: name);
    } on StateError catch (e) {
      doc.session.message(e.message);
    }
  }

  Future<void> _newLayout(BuildContext context) async {
    var n = 1;
    while (d.layoutNamed('Layout$n') != null) {
      n++;
    }
    final name = await _ask(context, 'New layout', 'Layout$n');
    if (name == null || name.isEmpty) return;
    Layout? created;
    _run((tx) => created = tx.addLayout(name), 'LAYOUT');
    if (created != null) doc.session.setSpace(created!.blockRecord);
  }

  void _menu(BuildContext context, Offset at, Layout l) {
    showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: const [
        PopupMenuItem(value: 'rename', child: Text('Rename…')),
        PopupMenuItem(value: 'delete', child: Text('Delete')),
      ],
    ).then((v) async {
      if (!context.mounted) return;
      if (v == 'rename') {
        final name = await _ask(context, 'Rename layout', l.name);
        if (name != null && name.isNotEmpty && name != l.name) _run((tx) => tx.renameLayout(l, name), 'RENAME');
      } else if (v == 'delete') {
        if (doc.session.space == l.blockRecord) doc.session.setSpace(d.modelSpace);
        _run((tx) => tx.deleteLayout(l), 'LAYOUT');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([doc.changes, doc.sessionChanges]),
      builder: (context, _) {
        final current = doc.session.space;
        return Container(
          height: 28,
          color: theme.colorScheme.surfaceContainerLowest,
          child: Row(children: [
            for (final l in d.layouts)
              Builder(builder: (context) {
                final space = l.isModel ? d.modelSpace : l.blockRecord;
                final active = space == current;
                return GestureDetector(
                  onSecondaryTapUp: l.isModel ? null : (e) => _menu(context, e.globalPosition, l),
                  child: InkWell(
                    key: Key('layout_${l.name}'),
                    onTap: () async {
                      if (!doc.session.isIdle) await doc.session.escape();
                      doc.session.setSpace(space);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: active ? theme.colorScheme.surfaceContainerHigh : null,
                        border: Border(top: BorderSide(color: active ? theme.colorScheme.primary : Colors.transparent, width: 2)),
                      ),
                      child: Text(l.name, style: const TextStyle(fontSize: 12)),
                    ),
                  ),
                );
              }),
            IconButton(iconSize: 14, tooltip: 'New layout', icon: const Icon(Icons.add), onPressed: () => _newLayout(context)),
            if (doc.session.editingBlock case final b?) ...[
              const Spacer(),
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                padding: const EdgeInsets.only(left: 10),
                decoration: BoxDecoration(color: const Color(0xFF8A5A12), borderRadius: BorderRadius.circular(4)),
                child: Row(children: [
                  Text('Block editor: ${b.name}', style: const TextStyle(fontSize: 12, color: Colors.white)),
                  IconButton(
                    key: const Key('closeBlockEditor'),
                    iconSize: 14,
                    tooltip: 'Close block editor (BCLOSE)',
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () async {
                      if (!doc.session.isIdle) await doc.session.escape();
                      await doc.session.runCommand('BCLOSE');
                    },
                  ),
                ]),
              ),
            ],
          ]),
        );
      },
    );
  }
}
