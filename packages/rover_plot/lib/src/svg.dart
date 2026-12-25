import 'dart:convert';

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'plot.dart';
import 'png.dart';

String _n(double v) {
  final s = v.toStringAsFixed(4);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

String _color(int rgb) => '#${rgb.toRadixString(16).padLeft(6, '0')}';

String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

String _d(List<List<Vec2>> subpaths, bool closed) {
  final b = StringBuffer();
  for (final sp in subpaths) {
    if (sp.isEmpty) continue;
    b.write('M${_n(sp.first.x)} ${_n(sp.first.y)}');
    for (final p in sp.skip(1)) {
      b.write('L${_n(p.x)} ${_n(p.y)}');
    }
    if (closed) b.write('Z');
  }
  return b.toString();
}

/// Renders a plot page as SVG (sized in millimetres).
String pageToSvg(PlotPage page) {
  final b = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<svg xmlns="http://www.w3.org/2000/svg" width="${_n(page.widthMm)}mm" height="${_n(page.heightMm)}mm" '
        'viewBox="0 0 ${_n(page.widthMm)} ${_n(page.heightMm)}">')
    ..writeln('<rect width="100%" height="100%" fill="#ffffff"/>')
    ..writeln('<g transform="translate(0 ${_n(page.heightMm)}) scale(1 -1)" stroke-linecap="round" stroke-linejoin="round">');
  var clip = 0;
  for (final item in page.items) {
    switch (item) {
      case PlotPath():
        if (item.fill) {
          b.writeln('<path d="${_d(item.subpaths, true)}" fill="${_color(item.rgb)}" fill-rule="evenodd" stroke="none"/>');
        } else {
          b.writeln('<path d="${_d(item.subpaths, item.closed)}" fill="none" stroke="${_color(item.rgb)}" '
              'stroke-width="${_n(item.widthMm)}"/>');
        }
      case PlotText():
        final fs = TextMetrics.fontSize(item.heightMm);
        b.writeln('<text transform="translate(${_n(item.origin.x)} ${_n(item.origin.y)}) rotate(${_n(radToDeg(item.rotation))}) '
            'scale(1 -1)" font-family="Helvetica, Arial, sans-serif" font-size="${_n(fs)}" fill="${_color(item.rgb)}" '
            'textLength="${_n(item.widthMm)}" lengthAdjust="spacingAndGlyphs">${_esc(item.text)}</text>');
      case PlotImage(:final image, :final origin, :final right, :final up, :final fade):
        final w = image.width, h = image.height;
        final uri = 'data:image/png;base64,${base64Encode(encodePng(image, alpha: 1 - fade))}';
        b.writeln('<image width="$w" height="$h" preserveAspectRatio="none" '
            'transform="matrix(${_n(right.x / w)} ${_n(right.y / w)} ${_n(-up.x / h)} ${_n(-up.y / h)} ${_n(origin.x + up.x)} ${_n(origin.y + up.y)})" '
            'href="$uri"/>');
      case PlotClipBegin():
        clip++;
        b
          ..writeln('<clipPath id="c$clip"><path d="${_d(item.loops, true)}" clip-rule="evenodd"/></clipPath>')
          ..writeln('<g clip-path="url(#c$clip)">');
      case PlotClipEnd():
        b.writeln('</g>');
    }
  }
  b
    ..writeln('</g>')
    ..writeln('</svg>');
  return b.toString();
}
