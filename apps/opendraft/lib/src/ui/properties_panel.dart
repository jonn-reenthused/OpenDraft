import 'package:flutter/material.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';

import '../app_state.dart';
import 'colors.dart';

/// Shows and edits properties of the current selection.
class PropertiesPanel extends StatelessWidget {
  final DocumentState doc;
  const PropertiesPanel({super.key, required this.doc});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([doc.sessionChanges, doc.changes]),
      builder: (context, _) {
        final d = doc.drawing;
        final sel = [for (final h in doc.session.selection) ?d[h]];
        final types = <String, int>{};
        for (final e in sel) {
          types[e.dxfType] = (types[e.dxfType] ?? 0) + 1;
        }
        String? common<T>(T Function(Entity) f, String Function(T) show) {
          if (sel.isEmpty) return null;
          final first = f(sel.first);
          return sel.every((e) => f(e) == first) ? show(first) : '*VARIES*';
        }

        void apply(EntityCommon Function(EntityCommon) f) => d.transaction((tx) {
              for (final e in sel) {
                tx.replace(e.withCommon(f(e.common)));
              }
            }, name: 'PROPERTIES');

        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Text(
              sel.isEmpty ? 'No selection' : '${sel.length} selected  (${types.entries.map((e) => '${e.value} ${e.key}').join(', ')})',
              style: theme.textTheme.titleSmall,
            ),
          ),
          const Divider(height: 1),
          if (sel.isNotEmpty)
            Expanded(
              child: ListView(padding: const EdgeInsets.all(12), children: [
                _row('Layer', DropdownButton<String>(
                  isDense: true,
                  isExpanded: true,
                  value: common((e) => e.layer.toUpperCase(), (v) => v) == '*VARIES*'
                      ? null
                      : d.layer(sel.first.layer)?.name,
                  hint: const Text('*VARIES*'),
                  items: [for (final l in d.layers) DropdownMenuItem(value: l.name, child: Text(l.name))],
                  onChanged: (v) => v == null ? null : apply((c) => c.copyWith(layer: v)),
                )),
                _row('Color', Row(children: [
                  ColorSwatchButton(
                    color: sel.first.color,
                    allowByLayer: true,
                    onChanged: (c) => apply((cm) => cm.copyWith(color: c)),
                  ),
                  const SizedBox(width: 8),
                  Text(common((e) => e.color, (c) => '$c') ?? ''),
                ])),
                _row('Linetype', DropdownButton<String>(
                  isDense: true,
                  isExpanded: true,
                  value: common((e) => e.common.linetype.toUpperCase(), (v) => v) == '*VARIES*'
                      ? null
                      : d.linetypes.where((l) => l.key == sel.first.common.linetype.toUpperCase()).firstOrNull?.name,
                  hint: const Text('*VARIES*'),
                  items: [for (final l in d.linetypes) DropdownMenuItem(value: l.name, child: Text(l.name))],
                  onChanged: (v) => v == null ? null : apply((c) => c.copyWith(linetype: v)),
                )),
                if (sel.length == 1 && sel.first is ViewportEntity && !(sel.first as ViewportEntity).isSheet)
                  _row('Scale', _ViewportScale(doc: doc, vp: sel.first as ViewportEntity)),
                if (sel.length == 1 && sel.first is InsertEntity && d.isDynamic(sel.first as InsertEntity)) ...[
                  const SizedBox(height: 12),
                  Text('Dynamic block: ${d.dynamicBase(sel.first as InsertEntity)!.name}', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 4),
                  ..._DynamicParams.rows(doc, sel.first as InsertEntity, _row),
                ],
                if (sel.every((e) => e.dxfType == sel.first.dxfType)) ...[
                  const SizedBox(height: 12),
                  Text('Geometry', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 4),
                  if (sel.length == 1) _row('Handle', Text(sel.first.handle.hex)),
                  ..._geomRows(doc, sel, _row),
                ],
              ]),
            ),
        ]);
      },
    );
  }

  Widget _row(String label, Widget child) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          SizedBox(width: 92, child: Text(label, style: const TextStyle(fontSize: 12, color: Colors.white70))),
          Expanded(child: child),
        ]),
      );
}

/// Editable geometry rows for a selection whose entities share a type. When
/// values differ the row shows `*VARIES*`; submitting applies to every entity.
List<Widget> _geomRows(DocumentState doc, List<Entity> sel, Widget Function(String, Widget) row) {
  final lists = [for (final e in sel) geometryProps(e)];
  if (lists.every((l) => l.isEmpty)) {
    return [
      if (sel.length == 1)
        for (final d in sel.first.describe().entries)
          row(d.key, SelectableText(d.value, style: const TextStyle(fontSize: 12))),
    ];
  }
  final rows = <Widget>[];
  for (var i = 0; i < lists.first.length; i++) {
    final p = lists.first[i];
    if (lists.any((l) => l.length <= i || l[i].label != p.label)) continue;
    final props = [for (final l in lists) l[i]];
    final same = props.every((q) => q.value == p.value && q.text == p.text);
    rows.add(row(
        p.label,
        props.every((q) => q.set != null)
            ? _NumberField(
                key: ValueKey('geom_${sel.first.handle.hex}_${p.label}_${same ? p.value : 'var'}'),
                value: same ? p.value : null,
                hint: same ? null : '*VARIES*',
                suffix: p.suffix,
                onSubmit: (v) {
                  final next = [for (final q in props) q.set!(v)];
                  if (next.any((n) => n == null)) {
                    doc.session.message('Invalid value for ${p.label}.');
                    return;
                  }
                  doc.drawing.transaction((tx) {
                    for (final n in next) {
                      tx.replace(n!);
                    }
                  }, name: 'PROPERTIES');
                })
            : SelectableText(
                same ? (p.text ?? p.value?.toStringAsFixed(4) ?? '') : '*VARIES*',
                style: const TextStyle(fontSize: 12))));
  }
  return rows;
}

class _ViewportScale extends StatelessWidget {
  final DocumentState doc;
  final ViewportEntity vp;
  const _ViewportScale({required this.doc, required this.vp});

  static const _scales = [1.0, 0.5, 0.2, 0.1, 0.05, 0.02, 0.01, 0.005, 0.002];

  @override
  Widget build(BuildContext context) {
    final cur = vp.scale;
    final match = _scales.where((s) => (s - cur).abs() < s * 1e-6).firstOrNull;
    return DropdownButton<double>(
      isDense: true,
      isExpanded: true,
      value: match,
      hint: Text('1:${(1 / cur).toStringAsFixed(2)}'),
      items: [for (final s in _scales) DropdownMenuItem(value: s, child: Text('1:${(1 / s).round()}'))],
      onChanged: (s) {
        if (s != null) doc.drawing.transaction((tx) => tx.replace(vp.withScale(s)), name: 'VPSCALE');
      },
    );
  }
}

class _DynamicParams {
  static List<Widget> rows(DocumentState doc, InsertEntity ins, Widget Function(String, Widget) row) {
    final d = doc.drawing;
    final def = d.dynamicDef(d.dynamicBase(ins)!)!;
    final values = d.dynamicValues(ins);
    void set(String name, Object v) {
      try {
        setDynamicValue(d, d[ins.handle]! as InsertEntity, name, v);
      } on Object catch (e) {
        doc.session.message('$e');
      }
    }

    return [
      for (final p in def.params)
        row(
          p.name,
          switch (p) {
            LinearParam() => _NumberField(
                key: ValueKey('dyn_${ins.handle.hex}_${p.name}_${values[p.name]}'),
                value: values[p.name]! as double,
                onSubmit: (v) => set(p.name, v)),
            RotationParam() => _NumberField(
                key: ValueKey('dyn_${ins.handle.hex}_${p.name}_${values[p.name]}'),
                value: (values[p.name]! as double) * 180 / 3.141592653589793,
                suffix: '°',
                onSubmit: (v) => set(p.name, v * 3.141592653589793 / 180)),
            FlipParam() => Align(
                alignment: Alignment.centerLeft,
                child: Switch(value: values[p.name] == true, onChanged: (v) => set(p.name, v))),
            VisibilityParam(:final states) => DropdownButton<String>(
                isDense: true,
                isExpanded: true,
                value: values[p.name] as String?,
                items: [for (final st in states) DropdownMenuItem(value: st, child: Text(st))],
                onChanged: (v) => v == null ? null : set(p.name, v)),
            LookupParam(:final rows) => DropdownButton<String>(
                isDense: true,
                isExpanded: true,
                value: (values[p.name] as String?)?.isEmpty ?? true ? null : values[p.name] as String,
                hint: const Text('Custom'),
                items: [for (final r in rows) DropdownMenuItem(value: r.label, child: Text(r.label))],
                onChanged: (v) => v == null ? null : set(p.name, v)),
          },
        ),
    ];
  }
}

class _NumberField extends StatefulWidget {
  final double? value;
  final String suffix;
  final String? hint;
  final ValueChanged<double> onSubmit;
  const _NumberField({super.key, required this.value, required this.onSubmit, this.suffix = '', this.hint});

  @override
  State<_NumberField> createState() => _NumberFieldState();
}

class _NumberFieldState extends State<_NumberField> {
  late final _c = TextEditingController(text: widget.value == null ? '' : _fmt(widget.value!));

  static String _fmt(double v) => v.toStringAsFixed(4).replaceFirst(RegExp(r'\.?0+$'), '');

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: _c,
        style: const TextStyle(fontSize: 12),
        decoration: InputDecoration(
            isDense: true, suffixText: widget.suffix, hintText: widget.hint,
            hintStyle: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic)),
        onSubmitted: (t) {
          final v = double.tryParse(t.trim());
          if (v != null) widget.onSubmit(v);
        },
      );
}
