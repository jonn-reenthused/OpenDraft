import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../app_state.dart';

const model3dTypes = XTypeGroup(
    label: '3D models',
    extensions: ['step', 'stp', 'iges', 'igs', 'stl', '3mf', 'f3d', 'f3z', 'scad', 'csg'],
    uniformTypeIdentifiers: ['public.data']);

/// Imports a STEP/IGES/STL/3MF/F3D/SCAD file chosen in a dialog.
Future<void> import3dDialog(DocumentState doc) async {
  final file = await openFile(acceptedTypeGroups: [model3dTypes]);
  if (file == null) return;
  if (!doc.session.isIdle) await doc.session.escape();
  unawaited(doc.session.script(['IMPORT3D', file.path]));
}

/// Exports the selected (or all) solids and meshes to a chosen file.
Future<void> export3dDialog(DocumentState doc, {String extension = 'step'}) async {
  final loc = await getSaveLocation(
    suggestedName: '${doc.name.replaceFirst(RegExp(r'\.[^.]+$'), '')}.$extension',
    acceptedTypeGroups: [model3dTypes],
  );
  if (loc == null) return;
  final path = loc.path.contains('.') ? loc.path : '${loc.path}.$extension';
  if (!doc.session.isIdle) await doc.session.escape();
  final pickfirst = doc.session.selection.isNotEmpty;
  unawaited(doc.session.script(['EXPORT3D', if (!pickfirst) ...['ALL', ''], path]));
}

/// Floating 3D view controls: standard views, visual style, perspective.
class View3DBar extends StatelessWidget {
  final DocumentState doc;
  const View3DBar({super.key, required this.doc});

  @override
  Widget build(BuildContext context) {
    final c = doc.view;
    final theme = Theme.of(context);
    Widget btn(String label, NamedView? v, String tip) => Tooltip(
          message: tip,
          child: InkWell(
            key: Key('view_$label'),
            onTap: () => c.setNamedView(v),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4), child: Text(label, style: const TextStyle(fontSize: 11))),
          ),
        );
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => Material(
        color: theme.colorScheme.surfaceContainerHigh.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            btn('Plan', null, 'Plan view (2D)'),
            btn('Top', NamedView.top, 'Top'),
            btn('Front', NamedView.front, 'Front'),
            btn('Right', NamedView.right, 'Right'),
            btn('SW', NamedView.swIso, 'SW Isometric'),
            btn('SE', NamedView.seIso, 'SE Isometric'),
            btn('NE', NamedView.neIso, 'NE Isometric'),
            const SizedBox(width: 4),
            DropdownButton<VisualStyle>(
              key: const Key('visualStyle'),
              value: c.visualStyle,
              isDense: true,
              underline: const SizedBox.shrink(),
              style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurface),
              items: [for (final s in VisualStyle.values) DropdownMenuItem(value: s, child: Text(s.label))],
              onChanged: (s) {
                if (s == null) return;
                if (s != VisualStyle.wireframe2d && !c.is3D) c.setNamedView(NamedView.swIso);
                c.visualStyle = s;
              },
            ),
            Tooltip(
              message: 'Perspective',
              child: IconButton(
                iconSize: 16,
                isSelected: c.perspective,
                icon: const Icon(Icons.vrpano_outlined),
                onPressed: () => c.perspective = !c.perspective,
              ),
            ),
            if (c.is3D)
              Tooltip(
                message: 'Orbit: Shift + middle-drag or Shift + two-finger drag',
                child: Icon(Icons.threesixty, size: 14, color: theme.colorScheme.outline),
              ),
          ]),
        ),
      ),
    );
  }
}
