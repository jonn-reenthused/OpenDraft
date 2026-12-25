import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart';
import 'package:rover_geometry/rover_geometry.dart';

final Expando<Future<PdfDocument>> _docs = Expando('pdfDocument');
Future<void>? _init;

Future<PdfDocument> _open(Uint8List bytes) {
  _init ??= pdfrxFlutterInitialize();
  return _docs[bytes] ??= _init!.then((_) => PdfDocument.openData(Uint8List.fromList(bytes), sourceName: 'underlay-${identityHashCode(bytes)}'));
}

/// Page size in points (1/72 inch) of page [page] (1-based).
Future<Vec2?> pdfPageSizePt(Uint8List bytes, int page) async {
  final doc = await _open(bytes);
  if (page < 1 || page > doc.pages.length) return null;
  final pg = doc.pages[page - 1];
  return Vec2(pg.width, pg.height);
}

/// Renders page [page] about [width] pixels wide on a white background.
Future<ui.Image?> rasterizePdf(Uint8List bytes, int page, int width) async {
  final doc = await _open(bytes);
  if (page < 1 || page > doc.pages.length) return null;
  final pg = doc.pages[page - 1];
  final height = (width * pg.height / pg.width).round().clamp(1, 8192);
  final img = await pg.render(
      width: width, height: height, fullWidth: width.toDouble(), fullHeight: height.toDouble(), backgroundColor: 0xFFFFFFFF);
  if (img == null) return null;
  try {
    return await img.createImage();
  } finally {
    img.dispose();
  }
}
