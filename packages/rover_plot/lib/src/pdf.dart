import 'dart:convert';
import 'dart:io' show ZLibEncoder;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'plot.dart';

const _ptPerMm = 72 / 25.4;

String _n(double v) {
  final s = v.toStringAsFixed(4);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

String _rgb(int rgb) => '${_n(((rgb >> 16) & 255) / 255)} ${_n(((rgb >> 8) & 255) / 255)} ${_n((rgb & 255) / 255)}';

/// Encodes [s] as a PDF literal string in WinAnsiEncoding.
String _pdfString(String s) {
  final b = StringBuffer('(');
  for (final r in s.runes) {
    final c = switch (r) {
      0x2300 => 0xD8, // diameter sign -> Ø
      0x2013 => 0x96,
      0x2014 => 0x97,
      0x20AC => 0x80,
      0x2022 => 0x95,
      0x00A0 => 0x20,
      _ => r < 256 ? r : 0x3F,
    };
    if (c == 0x28 || c == 0x29 || c == 0x5C) {
      b.write('\\${String.fromCharCode(c)}');
    } else if (c < 32 || c > 126) {
      b.write('\\${c.toRadixString(8).padLeft(3, '0')}');
    } else {
      b.writeCharCode(c);
    }
  }
  b.write(')');
  return b.toString();
}

void _path(StringBuffer b, List<List<Vec2>> subpaths, bool closed) {
  for (final sp in subpaths) {
    if (sp.isEmpty) continue;
    b.write('${_n(sp.first.x)} ${_n(sp.first.y)} m\n');
    for (final p in sp.skip(1)) {
      b.write('${_n(p.x)} ${_n(p.y)} l\n');
    }
    if (closed) b.write('h\n');
  }
}

/// Renders a plot page as a single-page PDF.
Uint8List pageToPdf(PlotPage page, {String title = 'OpenDraft plot'}) {
  final images = <PlotImage>[];
  final c = StringBuffer()
    ..write('${_n(_ptPerMm)} 0 0 ${_n(_ptPerMm)} 0 0 cm\n1 J 1 j\n');
  for (final item in page.items) {
    switch (item) {
      case PlotPath():
        _path(c, item.subpaths, item.closed || item.fill);
        if (item.fill) {
          c.write('${_rgb(item.rgb)} rg\nf*\n');
        } else {
          c.write('${_rgb(item.rgb)} RG\n${_n(item.widthMm)} w\nS\n');
        }
      case PlotText():
        final fs = TextMetrics.fontSize(item.heightMm);
        final natural = TextMetrics.width(item.text, item.heightMm);
        final hs = natural > 0 ? item.widthMm / natural : item.widthFactor;
        final co = math.cos(item.rotation), si = math.sin(item.rotation);
        c.write('BT\n${_rgb(item.rgb)} rg\n/F1 ${_n(fs)} Tf\n'
            '${_n(hs * co)} ${_n(hs * si)} ${_n(-si)} ${_n(co)} ${_n(item.origin.x)} ${_n(item.origin.y)} Tm\n'
            '${_pdfString(item.text)} Tj\nET\n');
      case PlotImage(:final origin, :final right, :final up):
        c.write('q\n${_n(right.x)} ${_n(right.y)} ${_n(up.x)} ${_n(up.y)} ${_n(origin.x)} ${_n(origin.y)} cm\n/Im${images.length} Do\nQ\n');
        images.add(item);
      case PlotClipBegin():
        c.write('q\n');
        _path(c, item.loops, true);
        c.write('W* n\n');
      case PlotClipEnd():
        c.write('Q\n');
    }
  }
  final content = latin1.encode(c.toString());
  final w = page.widthMm * _ptPerMm, h = page.heightMm * _ptPerMm;
  // Image XObjects (RGB) with alpha soft masks follow the fixed objects.
  final imageObjects = <List<int>>[];
  final xobjects = StringBuffer();
  for (var i = 0; i < images.length; i++) {
    final im = images[i];
    final n = im.image.width * im.image.height;
    final rgb = Uint8List(n * 3), alpha = Uint8List(n);
    final keep = 1 - im.fade;
    for (var k = 0; k < n; k++) {
      rgb[k * 3] = im.image.rgba[k * 4];
      rgb[k * 3 + 1] = im.image.rgba[k * 4 + 1];
      rgb[k * 3 + 2] = im.image.rgba[k * 4 + 2];
      alpha[k] = (im.image.rgba[k * 4 + 3] * keep).round();
    }
    final imgNum = 7 + imageObjects.length, maskNum = imgNum + 1;
    List<int> stream(String dict, List<int> data) {
      final z = ZLibEncoder().convert(data);
      return [...latin1.encode('<< $dict /Filter /FlateDecode /Length ${z.length} >>\nstream\n'), ...z, ...latin1.encode('\nendstream')];
    }

    imageObjects
      ..add(stream('/Type /XObject /Subtype /Image /Width ${im.image.width} /Height ${im.image.height} '
          '/ColorSpace /DeviceRGB /BitsPerComponent 8 /SMask $maskNum 0 R', rgb))
      ..add(stream('/Type /XObject /Subtype /Image /Width ${im.image.width} /Height ${im.image.height} '
          '/ColorSpace /DeviceGray /BitsPerComponent 8', alpha));
    xobjects.write('/Im$i $imgNum 0 R ');
  }
  final objects = <List<int>>[
    latin1.encode('<< /Type /Catalog /Pages 2 0 R >>'),
    latin1.encode('<< /Type /Pages /Kids [3 0 R] /Count 1 >>'),
    latin1.encode('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${_n(w)} ${_n(h)}] '
        '/Resources << /Font << /F1 5 0 R >>${images.isEmpty ? '' : ' /XObject << $xobjects>>'} >> /Contents 4 0 R >>'),
    [...latin1.encode('<< /Length ${content.length} >>\nstream\n'), ...content, ...latin1.encode('\nendstream')],
    latin1.encode('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>'),
    latin1.encode('<< /Title ${_pdfString(title)} /Producer (OpenDraft) >>'),
    ...imageObjects,
  ];
  final out = BytesBuilder()..add(latin1.encode('%PDF-1.4\n%\xE2\xE3\xCF\xD3\n'));
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(out.length);
    out
      ..add(latin1.encode('${i + 1} 0 obj\n'))
      ..add(objects[i])
      ..add(latin1.encode('\nendobj\n'));
  }
  final xref = out.length;
  final x = StringBuffer('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final o in offsets) {
    x.write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  x.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R /Info 6 0 R >>\nstartxref\n$xref\n%%EOF\n');
  out.add(latin1.encode(x.toString()));
  return out.toBytes();
}
