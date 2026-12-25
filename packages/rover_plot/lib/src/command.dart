import 'dart:convert';
import 'dart:typed_data';

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'pdf.dart';
import 'plot.dart';
import 'svg.dart';

/// Saves plot output; implemented by the app (file dialog) or tests.
abstract class PlotHost {
  /// Returns false if the user cancelled.
  Future<bool> savePlot(Uint8List bytes, String suggestedName);

  /// Decodes images and rasterizes PDF underlays used by [d] for plotting.
  Future<PlotRasters?> prepareRasters(Drawing d) async => null;
}

const plotHostService = 'plotHost';

void registerPlotCommands(CommandRegistry r) {
  r.register(const CommandDef('PLOT', plot, description: 'Plots the drawing or a layout to PDF or SVG', group: 'Output'));
  r.alias('PRINT', 'PLOT');
}

/// Encodes [page] in [format] (`PDF` or `SVG`).
Uint8List encodePlot(PlotPage page, String format, {String title = 'OpenDraft plot'}) =>
    format.toUpperCase() == 'SVG' ? Uint8List.fromList(utf8.encode(pageToSvg(page))) : pageToPdf(page, title: title);

Future<void> plot(CommandContext ctx) async {
  final d = ctx.drawing;
  final host = ctx.session.services[plotHostService] as PlotHost?;
  if (host == null) throw const CommandError('Plotting is not available.');
  final layout = d.layoutForSpace(ctx.session.space);
  PlotSettings settings;
  String name;
  if (layout != null && !layout.isModel) {
    name = layout.name;
    final mono = await ctx.getKeyword('Plot layout "${layout.name}" in monochrome?', ['Yes', 'No'], defaultKeyword: 'No');
    if (mono == null) return;
    settings = PlotSettings(area: PlotArea.layout, layoutSpace: layout.blockRecord, monochrome: mono == 'Yes');
  } else {
    name = 'Model';
    final area = await ctx.getKeyword('What to plot', ['Extents', 'Window'], defaultKeyword: 'Extents');
    if (area == null) return;
    BBox2? window;
    if (area == 'Window') {
      final a = await ctx.point('Specify first corner');
      if (a == null) return;
      final b = await ctx.point('Specify opposite corner', base: a,
          preview: (c) => [Polyline2.fromPoints([a.xy, Vec2(c.x, a.y), c.xy, Vec2(a.x, c.y)], closed: true)]);
      if (b == null) return;
      window = BBox2.fromCorners(a.xy, b.xy);
    }
    final paper = await ctx.getKeyword('Paper size', paperSizes.keys.toList(), defaultKeyword: 'A3');
    if (paper == null) return;
    final orient = await ctx.getKeyword('Orientation', ['Landscape', 'Portrait'], defaultKeyword: 'Landscape');
    if (orient == null) return;
    final scaleText = await ctx.getString('Plot scale (Fit or 1:n in drawing units)', defaultValue: 'Fit');
    double? scale;
    if (scaleText != null && scaleText.trim().toUpperCase() != 'FIT') {
      final k = parseScale(scaleText);
      if (k == null) throw CommandError('Invalid scale "$scaleText".');
      scale = k * (d.header.units == Units.inches ? 25.4 : d.header.units == Units.feet ? 304.8 : d.header.units == Units.meters ? 1000 : 1);
    }
    final mono = await ctx.getKeyword('Monochrome?', ['Yes', 'No'], defaultKeyword: 'No');
    if (mono == null) return;
    var (pw, ph) = paperSizes[paper]!;
    if (orient == 'Landscape') (pw, ph) = (ph, pw);
    settings = PlotSettings(
      area: window == null ? PlotArea.extents : PlotArea.window,
      window: window,
      paperWidthMm: pw,
      paperHeightMm: ph,
      scale: scale,
      monochrome: mono == 'Yes',
    );
  }
  final format = await ctx.getKeyword('Output format', ['PDF', 'SVG'], defaultKeyword: 'PDF');
  if (format == null) return;
  final rasters = await host.prepareRasters(d);
  final page = plotDrawing(d, rasters == null ? settings : settings.withRasters(rasters));
  final bytes = encodePlot(page, format, title: name);
  final ok = await host.savePlot(bytes, '$name.${format.toLowerCase()}');
  ctx.message(ok ? 'Plotted $name (${page.widthMm.round()} x ${page.heightMm.round()} mm, ${page.items.length} items).' : 'Plot cancelled.');
}
