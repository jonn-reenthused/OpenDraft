import 'dart:async';

import 'package:flutter/material.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../app_state.dart';

/// Feature timeline: every solid feature in creation order — op, parameters,
/// consumed status, and regeneration errors — with select/edit/show/delete
/// actions. The recipe graph on entities is the tree; the panel just shows it.
class FeaturesPanel extends StatelessWidget {
  final DocumentState doc;
  const FeaturesPanel({super.key, required this.doc});

  Drawing get d => doc.drawing;

  /// Featured entities (have a recipe) in creation order — the timeline.
  /// Array members collapse into their first member's tile.
  List<Entity> get _features => [
        for (final e in d.modelSpaceEntities)
          if (featureRecipe(e) != null &&
              (e is Solid3dEntity || featureRecipe(e)!.op == 'array') &&
              (featureRecipe(e)!.op != 'array' ||
                  featureRecipe(e)!.params.length < 2 ||
                  featureRecipe(e)!.params[1] == 0))
            e
      ]..sort((a, b) => a.handle.value.compareTo(b.handle.value));

  Future<void> _edit(Entity e) async {
    if (!doc.session.isIdle) await doc.session.escape();
    unawaited(doc.session.script(['EDITFEATURE', 'Handle', e.handle.hex]));
  }

  void _delete(Entity e) {
    doc.session.clearSelection();
    d.transaction((tx) => tx.erase(e.handle), name: 'ERASE');
  }

  void _toggleConsumed(Entity e) {
    d.transaction((tx) => tx.replace(e.withCommon(withFeatureConsumed(e.common, !isFeatureConsumed(e)))),
        name: 'VISIBILITY');
  }

  void _select(Entity e) {
    doc.session.clearSelection();
    doc.session.select([e.handle]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: doc.changes,
      builder: (context, _) {
        final list = _features;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
            child: Row(children: [
              Text('Features', style: theme.textTheme.titleSmall),
              const Spacer(),
              if (list.isNotEmpty)
                Text('${list.length}', style: TextStyle(fontSize: 11, color: theme.colorScheme.outline)),
            ]),
          ),
          const Divider(height: 1),
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Text('No features yet',
                        style: TextStyle(color: theme.colorScheme.outline)))
                : ListView(children: [for (final e in list) _tile(context, e)]),
          ),
        ]);
      },
    );
  }

  Widget _tile(BuildContext context, Entity e) {
    final theme = Theme.of(context);
    final recipe = featureRecipe(e)!;
    final consumed = isFeatureConsumed(e);
    final error = featureError(e);
    final selected = doc.session.selection.contains(e.handle);
    return ListTile(
      key: Key('feat_${e.handle.hex}'),
      dense: true,
      selected: selected,
      enabled: !consumed,
      leading: Icon(_icon(recipe.op), size: 18,
          color: error != null ? theme.colorScheme.error : null),
      title: Text('${_name(recipe.op)}  ${_params(recipe)}',
          overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
      subtitle: Text(
        [
          e.handle.hex,
          if (consumed) 'consumed',
          if (error != null) 'failed',
        ].join(' · '),
        style: TextStyle(fontSize: 11, color: error != null ? theme.colorScheme.error : theme.colorScheme.outline),
      ),
      onTap: consumed ? null : () => _select(e),
      onLongPress: () => _edit(e),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (consumed)
          IconButton(
            tooltip: 'Show consumed body',
            icon: const Icon(Icons.visibility_off_outlined, size: 16),
            onPressed: () => _toggleConsumed(e),
          ),
        IconButton(
          tooltip: 'Edit feature (double-click)',
          icon: const Icon(Icons.tune, size: 16),
          onPressed: () => _edit(e),
        ),
        IconButton(
          tooltip: 'Delete feature',
          icon: const Icon(Icons.delete_outline, size: 16),
          onPressed: () => _delete(e),
        ),
      ]),
    );
  }

  static IconData _icon(String op) => switch (op) {
        'extrude' => Icons.unfold_more,
        'revolve' => Icons.rotate_right,
        'sweep' => Icons.route,
        'loft' => Icons.layers_outlined,
        'box' => Icons.square_outlined,
        'cylinder' => Icons.circle,
        'cone' => Icons.change_history,
        'sphere' => Icons.circle_outlined,
        'torus' => Icons.donut_large,
        'wedge' => Icons.signal_cellular_4_bar,
        'union' => Icons.add_circle_outline,
        'subtract' => Icons.remove_circle_outline,
        'intersect' => Icons.join_inner,
        'shell' => Icons.border_outer,
        'slice' => Icons.content_cut,
        'fillet' => Icons.rounded_corner,
        'chamfer' => Icons.cut,
        'moveface' => Icons.open_with,
        'draft' => Icons.architecture,
        'mitre' => Icons.carpenter,
        'drill' => Icons.precision_manufacturing,
        'route' => Icons.handyman,
        'joinfaces' => Icons.join_full,
        'splitbody' || 'splitface' => Icons.call_split,
        'array' => Icons.grid_on,
        _ => Icons.view_in_ar,
      };

  static String _name(String op) =>
      const {'joinfaces': 'JoinFaces', 'moveface': 'MoveFace'}[op] ?? '${op[0].toUpperCase()}${op.substring(1)}';

  static String _params(FeatureRecipe r) {
    String f(double v) => v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2);
    final p = r.params;
    return switch (r.op) {
      'box' || 'wedge' => '${f(p[0])}×${f(p[1])}×${f(p[2])}',
      'cylinder' => 'r${f(p[0])} h${f(p[1])}',
      'cone' => 'r${f(p[0])}→${f(p[1])} h${f(p[2])}',
      'sphere' => 'r${f(p[0])}',
      'torus' => 'r${f(p[0])} t${f(p[1])}',
      'extrude' => 'h${f(Vec3(p[0], p[1], p[2]).length)}${p[3] != 0 ? ' taper' : ''}',
      'revolve' => '${f(p[6] * 57.2958)}°',
      'loft' => '${r.sources.length} sections${p.isNotEmpty && p[0] != 0 ? ' ruled' : ''}',
      'sweep' => '',
      'subtract' => '${r.sources.length} bodies',
      'union' || 'intersect' => '${r.sources.length} bodies',
      'shell' => 'w${f(p[0])}',
      'slice' => 'z${f(p[2])}${p[6] < 0 ? ' −' : ' +'}',
      'fillet' => 'r${f(p[0])}',
      'chamfer' => 'd${f(p[0])}',
      'moveface' => 'Δ${f(Vec3(p[0], p[1], p[2]).length)}',
      'draft' => '${f(p[0] * 57.2958)}° ×${p[5].round()}',
      'mitre' => '${f(p[7])}°',
      'drill' => 'Ø${f(p[0])}${p[1] > 0 ? ' ×${f(p[1])}' : ' thru'}${p[2] > 0 ? ' M${f(p[2])}' : ''}',
      'route' => 'Ø${f(p[0])} d${f(p[1])}',
      'joinfaces' => '${p[1].round()} faces',
      'array' => switch (p[0].round()) {
          0 => 'rect ${p[3].round()}×${p[4].round()}${p[5] > 1 ? '×${p[5].round()}' : ''}',
          1 => 'polar ×${p[3].round()}',
          _ => 'path ×${p[3].round()}',
        },
      _ => '',
    };
  }
}
