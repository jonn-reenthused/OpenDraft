import 'package:flutter/material.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_plot/rover_plot.dart';

import '../app_state.dart';

/// Plot settings dialog: area, paper, scale, color, and format.
class PlotDialog extends StatefulWidget {
  final DocumentState doc;
  const PlotDialog({super.key, required this.doc});

  static Future<void> show(BuildContext context, DocumentState doc) =>
      showDialog<void>(context: context, builder: (_) => PlotDialog(doc: doc));

  @override
  State<PlotDialog> createState() => _PlotDialogState();
}

class _PlotDialogState extends State<PlotDialog> {
  late final Layout? _layout = widget.doc.drawing.layoutForSpace(widget.doc.session.space);
  late PlotArea _area = (_layout != null && !_layout.isModel) ? PlotArea.layout : PlotArea.extents;
  String _paper = 'A3';
  bool _landscape = true;
  final _scale = TextEditingController(text: 'Fit');
  bool _mono = false;
  String _format = 'PDF';
  String? _error;

  PlotSettings? _settings() {
    final d = widget.doc.drawing;
    if (_area == PlotArea.layout) {
      return PlotSettings(area: PlotArea.layout, layoutSpace: _layout!.blockRecord, monochrome: _mono);
    }
    var (w, h) = paperSizes[_paper]!;
    if (_landscape) (w, h) = (h, w);
    double? scale;
    if (_scale.text.trim().toUpperCase() != 'FIT') {
      final k = parseScale(_scale.text);
      if (k == null) {
        setState(() => _error = 'Enter Fit or a scale like 1:50');
        return null;
      }
      scale = k * switch (d.header.units) { Units.inches => 25.4, Units.feet => 304.8, Units.meters => 1000.0, Units.centimeters => 10.0, _ => 1.0 };
    }
    return PlotSettings(
      area: _area == PlotArea.window ? PlotArea.window : PlotArea.extents,
      window: _area == PlotArea.window ? widget.doc.view.view.visibleWorld : null,
      paperWidthMm: w,
      paperHeightMm: h,
      scale: scale,
      monochrome: _mono,
    );
  }

  Future<void> _plot() async {
    final settings = _settings();
    if (settings == null) return;
    final rasters = await preparePlotRasters(widget.doc);
    final page = plotDrawing(widget.doc.drawing, settings.withRasters(rasters));
    final name = _area == PlotArea.layout ? _layout!.name : widget.doc.name.replaceAll(RegExp(r'\.dxf$', caseSensitive: false), '');
    final bytes = encodePlot(page, _format, title: name);
    final ok = await DialogPlotHost(widget.doc).savePlot(bytes, '$name.${_format.toLowerCase()}');
    if (ok) widget.doc.session.message('Plotted $name to $_format.');
    if (mounted && ok) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final isLayout = _layout != null && !_layout.isModel;
    Widget row(String label, Widget child) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [SizedBox(width: 110, child: Text(label)), Expanded(child: child)]),
        );
    return AlertDialog(
      title: const Text('Plot'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          row('What to plot', DropdownButton<PlotArea>(
            isExpanded: true,
            value: _area,
            items: [
              const DropdownMenuItem(value: PlotArea.extents, child: Text('Model extents')),
              const DropdownMenuItem(value: PlotArea.window, child: Text('Model: current view')),
              if (isLayout) DropdownMenuItem(value: PlotArea.layout, child: Text('Layout "${_layout.name}"')),
            ],
            onChanged: (v) => setState(() => _area = v!),
          )),
          if (_area != PlotArea.layout) ...[
            row('Paper size', DropdownButton<String>(
              isExpanded: true,
              value: _paper,
              items: [for (final p in paperSizes.keys) DropdownMenuItem(value: p, child: Text(p))],
              onChanged: (v) => setState(() => _paper = v!),
            )),
            row('Orientation', SegmentedButton<bool>(
              segments: const [ButtonSegment(value: true, label: Text('Landscape')), ButtonSegment(value: false, label: Text('Portrait'))],
              selected: {_landscape},
              onSelectionChanged: (s) => setState(() => _landscape = s.first),
            )),
            row('Scale', TextField(controller: _scale, decoration: const InputDecoration(isDense: true, hintText: 'Fit or 1:50'))),
          ],
          row('Monochrome', Align(alignment: Alignment.centerLeft, child: Switch(value: _mono, onChanged: (v) => setState(() => _mono = v)))),
          row('Format', SegmentedButton<String>(
            segments: const [ButtonSegment(value: 'PDF', label: Text('PDF')), ButtonSegment(value: 'SVG', label: Text('SVG'))],
            selected: {_format},
            onSelectionChanged: (s) => setState(() => _format = s.first),
          )),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _plot, child: const Text('Plot…')),
      ],
    );
  }
}
