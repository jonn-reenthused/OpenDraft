import 'package:flutter/material.dart';
import 'package:rover_commands/rover_commands.dart';

import '../app_state.dart';

/// Starts [name], cancelling any running command first.
Future<void> invokeCommand(DocumentState doc, String name) async {
  if (!doc.session.isIdle) await doc.session.escape();
  await doc.session.runCommand(name);
}

class _Tool {
  final String command;
  final String label;
  final IconData icon;
  const _Tool(this.command, this.label, this.icon);
}

const _draw = [
  _Tool('LINE', 'Line', Icons.horizontal_rule),
  _Tool('PLINE', 'Polyline', Icons.timeline),
  _Tool('CIRCLE', 'Circle', Icons.circle_outlined),
  _Tool('ARC', 'Arc', Icons.architecture),
  _Tool('RECTANG', 'Rectangle', Icons.crop_square),
  _Tool('ELLIPSE', 'Ellipse', Icons.egg_outlined),
  _Tool('POINT', 'Point', Icons.add),
];

const _modify = [
  _Tool('MOVE', 'Move', Icons.open_with),
  _Tool('COPY', 'Copy', Icons.copy),
  _Tool('ROTATE', 'Rotate', Icons.rotate_right),
  _Tool('SCALE', 'Scale', Icons.zoom_out_map),
  _Tool('MIRROR', 'Mirror', Icons.flip),
  _Tool('OFFSET', 'Offset', Icons.layers_outlined),
  _Tool('TRIM', 'Trim', Icons.content_cut),
  _Tool('EXTEND', 'Extend', Icons.start),
  _Tool('FILLET', 'Fillet', Icons.rounded_corner),
  _Tool('EXPLODE', 'Explode', Icons.scatter_plot_outlined),
  _Tool('ERASE', 'Erase', Icons.delete_outline),
];

const _annotate = [
  _Tool('TEXT', 'Text', Icons.text_fields),
  _Tool('MTEXT', 'Multiline text', Icons.notes),
  _Tool('DIMLINEAR', 'Linear dimension', Icons.straighten),
  _Tool('DIMALIGNED', 'Aligned dimension', Icons.square_foot),
  _Tool('DIMRADIUS', 'Radius dimension', Icons.radio_button_unchecked),
  _Tool('DIMANGULAR', 'Angular dimension', Icons.change_history),
  _Tool('HATCH', 'Hatch', Icons.texture),
];

const _insert = [
  _Tool('BLOCK', 'Create block', Icons.widgets_outlined),
  _Tool('INSERT', 'Insert block', Icons.input),
  _Tool('ATTDEF', 'Define attribute', Icons.label_outline),
  _Tool('MVIEW', 'Layout viewport', Icons.picture_in_picture_alt_outlined),
];

const _parametric = [
  _Tool('GCHORIZONTAL', 'Horizontal', Icons.horizontal_rule),
  _Tool('GCVERTICAL', 'Vertical', Icons.more_vert),
  _Tool('GCPERPENDICULAR', 'Perpendicular', Icons.turn_left),
  _Tool('GCPARALLEL', 'Parallel', Icons.drag_handle),
  _Tool('GCCOINCIDENT', 'Coincident', Icons.adjust),
  _Tool('GCTANGENT', 'Tangent', Icons.trip_origin),
  _Tool('GCEQUAL', 'Equal', Icons.balance),
  _Tool('GCFIX', 'Fix', Icons.lock_outline),
  _Tool('DCALIGNED', 'Dimensional', Icons.design_services_outlined),
  _Tool('AUTOCONSTRAIN', 'Auto constrain', Icons.auto_fix_high),
  _Tool('PARAMETERS', 'Parameters', Icons.functions),
];

const _utility = [
  _Tool('DIST', 'Distance', Icons.social_distance),
  _Tool('LIST', 'List', Icons.list_alt),
  _Tool('ID', 'ID Point', Icons.my_location),
];

/// Ribbon-style tool groups, including plugin commands.
class CadToolbar extends StatelessWidget {
  final DocumentState doc;
  const CadToolbar({super.key, required this.doc});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plugins = doc.session.registry.commands.where((c) => c.source != null).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    Widget group(String title, List<Widget> tools) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisSize: MainAxisSize.min, children: tools),
            Text(title, style: TextStyle(fontSize: 10, color: theme.colorScheme.outline)),
          ]),
        );
    Widget tool(String command, String label, IconData icon) {
      // MOVE/ROTATE toggle the transform gizmo rather than running a command.
      final gm = switch (command) {
        'MOVE' => GizmoMode.move,
        'ROTATE' => GizmoMode.rotate,
        _ => null,
      };
      return Tooltip(
        message: '$label ($command)',
        child: ListenableBuilder(
          listenable: doc.sessionChanges,
          builder: (context, _) {
            final on = gm != null && doc.session.gizmoMode == gm;
            return IconButton(
              key: Key('tool_$command'),
              visualDensity: VisualDensity.compact,
              iconSize: 20,
              icon: Icon(icon),
              style: on ? IconButton.styleFrom(backgroundColor: theme.colorScheme.primaryContainer) : null,
              onPressed: gm == null
                  ? () => invokeCommand(doc, command)
                  : () => doc.session.gizmoMode = on ? GizmoMode.none : gm,
            );
          },
        ),
      );
    }
    return Container(
      color: theme.colorScheme.surfaceContainer,
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          group('Draw', [for (final t in _draw) tool(t.command, t.label, t.icon)]),
          const VerticalDivider(width: 1),
          group('Modify', [for (final t in _modify) tool(t.command, t.label, t.icon)]),
          const VerticalDivider(width: 1),
          group('Annotate', [for (final t in _annotate) tool(t.command, t.label, t.icon)]),
          const VerticalDivider(width: 1),
          group('Insert', [for (final t in _insert) tool(t.command, t.label, t.icon)]),
          const VerticalDivider(width: 1),
          group('Parametric', [for (final t in _parametric) tool(t.command, t.label, t.icon)]),
          const VerticalDivider(width: 1),
          group('Utilities', [for (final t in _utility) tool(t.command, t.label, t.icon)]),
          if (plugins.isNotEmpty) ...[
            const VerticalDivider(width: 1),
            group('Plugins', [
              for (final c in plugins)
                Tooltip(
                  message: '${c.description} (${c.source})',
                  child: TextButton(onPressed: () => invokeCommand(doc, c.name), child: Text(c.name)),
                ),
            ]),
          ],
        ]),
      ),
    );
  }
}
