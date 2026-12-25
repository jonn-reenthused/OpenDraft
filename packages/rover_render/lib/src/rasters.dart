import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:rover_document/rover_document.dart';

/// Decoded raster content for images and PDF underlays.
abstract interface class RasterSource implements Listenable {
  /// The decoded image of an IMAGEDEF, or `null` while loading/unavailable.
  ui.Image? image(Handle definition);

  /// A rendering of a PDF definition's page about [widthPx] wide, or the
  /// closest available one while a better one renders.
  ui.Image? pdfPage(Handle definition, int widthPx);
}

/// Rasterizes page [page] (1-based) of a PDF to an image [widthPx] wide.
typedef PdfRasterizer = Future<ui.Image?> Function(Uint8List bytes, int page, int widthPx);

/// Caches decoded images and PDF page renderings for a drawing.
class ReferenceRasterCache extends ChangeNotifier implements RasterSource {
  final Drawing drawing;
  final Uint8List? Function(Handle definition) bytes;
  final PdfRasterizer? pdfRasterizer;

  final Map<Handle, ui.Image?> _images = {};
  final Set<Handle> _decoding = {};
  final Map<Handle, Map<int, ui.Image>> _pages = {};
  final Set<String> _rendering = {};
  bool _disposed = false;

  ReferenceRasterCache(this.drawing, {required this.bytes, this.pdfRasterizer});

  @override
  ui.Image? image(Handle def) {
    if (_images.containsKey(def)) return _images[def];
    if (_decoding.add(def)) unawaited(_decode(def));
    return null;
  }

  Future<void> _decode(Handle def) async {
    final b = bytes(def);
    if (b == null) {
      _decoding.remove(def);
      return;
    }
    ui.Image? img;
    try {
      final codec = await ui.instantiateImageCodec(b);
      img = (await codec.getNextFrame()).image;
    } on Object {
      img = null;
    }
    _decoding.remove(def);
    if (_disposed) return;
    _images[def] = img;
    notifyListeners();
  }

  static int bucket(int w) => math.pow(2, (math.log(w.clamp(256, 4096)) / math.ln2).ceil()).toInt().clamp(256, 4096);

  @override
  ui.Image? pdfPage(Handle def, int widthPx) {
    final want = bucket(widthPx);
    final have = _pages[def];
    final exact = have?[want];
    if (exact != null) return exact;
    final key = '${def.hex}:$want';
    if (pdfRasterizer != null && _rendering.add(key)) unawaited(_render(def, want, key));
    if (have == null || have.isEmpty) return null;
    // Closest available resolution while rendering.
    final best = have.keys.reduce((a, b) => (a - want).abs() <= (b - want).abs() ? a : b);
    return have[best];
  }

  Future<void> _render(Handle def, int width, String key) async {
    final b = bytes(def);
    final page = int.tryParse(drawing.referenceDef(def)?.page ?? '1') ?? 1;
    ui.Image? img;
    if (b != null) {
      try {
        img = await pdfRasterizer!(b, page, width);
      } on Object {
        img = null;
      }
    }
    _rendering.remove(key);
    if (_disposed || img == null) return;
    (_pages[def] ??= {})[width] = img;
    notifyListeners();
  }

  /// Drops cached rasters (after references reload).
  void clear() {
    _images.clear();
    _pages.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
