import 'package:flutter/material.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_render/rover_render.dart';

import '../app_state.dart';

/// Coordinates and drafting-aid toggles.
class StatusBar extends StatefulWidget {
  final DocumentState doc;
  const StatusBar({super.key, required this.doc});

  @override
  State<StatusBar> createState() => _StatusBarState();
}

class _StatusBarState extends State<StatusBar> {
  late ObservableListenable _settings = ObservableListenable(widget.doc.session.settings);

  @override
  void didUpdateWidget(StatusBar old) {
    super.didUpdateWidget(old);
    if (!identical(old.doc.session.settings, widget.doc.session.settings)) {
      _settings.dispose();
      _settings = ObservableListenable(widget.doc.session.settings);
    }
  }

  @override
  void dispose() {
    _settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.doc.session;
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([widget.doc.sessionChanges, _settings, widget.doc.view]),
      builder: (context, _) {
        final p = s.snap?.point ?? s.cursor;
        final st = s.settings;
        Widget toggle(String label, bool on, VoidCallback f, String tip) => Tooltip(
              message: tip,
              child: InkWell(
                onTap: f,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  decoration: BoxDecoration(
                    color: on ? theme.colorScheme.primaryContainer : null,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(label,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: on ? theme.colorScheme.onPrimaryContainer : theme.colorScheme.outline)),
                ),
              ),
            );
        return Container(
          height: 28,
          color: theme.colorScheme.surfaceContainer,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 120, maxWidth: 260),
              child: Text(
                p == null ? '' : '${p.x.toStringAsFixed(4)}, ${p.y.toStringAsFixed(4)}, 0.0000',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]),
              ),
            ),
            Expanded(
              child: Text(
                  '${widget.doc.view.isPaper ? 'PAPER' : 'MODEL'}  ·  ${widget.doc.drawing.header.units.name}  ·  Layer: ${widget.doc.drawing.header.currentLayer}',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: theme.colorScheme.outline)),
            ),
            toggle('GRID', st.grid, () => st.grid = !st.grid, 'Grid display (F7)'),
            toggle('SNAP', st.gridSnap, () => st.gridSnap = !st.gridSnap, 'Snap mode (F9)'),
            toggle('ORTHO', st.ortho, () => st.ortho = !st.ortho, 'Ortho mode (F8)'),
            toggle('POLAR', st.polar, () => st.polar = !st.polar, 'Polar tracking (F10)'),
            toggle('OSNAP', st.osnap, () => st.osnap = !st.osnap, 'Object snap (F3)'),
            toggle('CONS', st.showConstraints, () => st.showConstraints = !st.showConstraints, 'Show constraints'),
            _OsnapMenu(settings: st),
            toggle('LWT', widget.doc.view.showLineweights, () {
              widget.doc.view.showLineweights = !widget.doc.view.showLineweights;
              widget.doc.view.view = widget.doc.view.view;
            }, 'Show lineweights'),
          ]),
        );
      },
    );
  }
}

class _OsnapMenu extends StatelessWidget {
  final DraftingSettings settings;
  const _OsnapMenu({required this.settings});

  @override
  Widget build(BuildContext context) => MenuAnchor(
        menuChildren: [
          for (final m in OsnapMode.values)
            CheckboxMenuButton(
              value: settings.modes.contains(m),
              onChanged: (_) => settings.toggleMode(m),
              closeOnActivate: false,
              child: Text(m.label),
            ),
        ],
        builder: (context, controller, _) => IconButton(
          tooltip: 'Object snap modes',
          iconSize: 16,
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.arrow_drop_up),
          onPressed: () => controller.isOpen ? controller.close() : controller.open(),
        ),
      );
}
