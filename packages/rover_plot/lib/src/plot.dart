import 'dart:typed_data';
import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

/// A drawing primitive on the page, in millimetres with the origin at the
/// lower-left corner and Y up.
sealed class PlotItem {
  const PlotItem();
}

/// Polylines, stroked or filled.
final class PlotPath extends PlotItem {
  /// Each subpath is a list of points; [closed] applies to all subpaths.
  final List<List<Vec2>> subpaths;
  final bool closed;
  final int rgb;
  final double widthMm;
  final bool fill;
  const PlotPath(this.subpaths, {required this.rgb, this.widthMm = 0.25, this.closed = false, this.fill = false});
}

final class PlotText extends PlotItem {
  final String text;

  /// Baseline-left of the text.
  final Vec2 origin;
  final double heightMm;
  final double rotation;
  final double widthFactor;

  /// Advance width of the text in millimetres (Helvetica metrics).
  final double widthMm;
  final int rgb;
  const PlotText(this.text, this.origin, this.heightMm, this.rotation, this.widthFactor, this.widthMm, this.rgb);
}

/// Decoded raster pixels (RGBA, 8 bits per channel, rows top to bottom).
class RgbaImage {
  final int width;
  final int height;
  final Uint8List rgba;
  const RgbaImage(this.width, this.height, this.rgba);
}

/// Rasters for IMAGE and PDFUNDERLAY entities, prepared by the host.
abstract interface class PlotRasters {
  RgbaImage? image(Handle definition);
  RgbaImage? pdfPage(Handle definition);
}

/// A raster placed on the page: the image's bottom-left corner at [origin],
/// its bottom edge along [right] and left edge along [up] (millimetres).
final class PlotImage extends PlotItem {
  final RgbaImage image;
  final Vec2 origin;
  final Vec2 right;
  final Vec2 up;

  /// 0 (opaque) to 1 (invisible).
  final double fade;
  const PlotImage(this.image, this.origin, this.right, this.up, {this.fade = 0});
}

/// Starts clipping to [loops] (even-odd) until the matching [PlotClipEnd].
final class PlotClipBegin extends PlotItem {
  final List<List<Vec2>> loops;
  const PlotClipBegin(this.loops);
}

final class PlotClipEnd extends PlotItem {
  const PlotClipEnd();
}

class PlotPage {
  final double widthMm;
  final double heightMm;
  final List<PlotItem> items;
  const PlotPage(this.widthMm, this.heightMm, this.items);
}

enum PlotArea { extents, window, layout }

/// Standard paper sizes in millimetres (portrait).
const paperSizes = <String, (double, double)>{
  'A4': (210, 297),
  'A3': (297, 420),
  'A2': (420, 594),
  'A1': (594, 841),
  'A0': (841, 1189),
  'Letter': (215.9, 279.4),
  'Tabloid': (279.4, 431.8),
};

class PlotSettings {
  final PlotArea area;

  /// Model window for [PlotArea.window].
  final BBox2? window;

  /// Layout space for [PlotArea.layout].
  final Handle? layoutSpace;

  /// Paper size in millimetres (model plots).
  final double paperWidthMm;
  final double paperHeightMm;
  final double marginMm;

  /// Millimetres on paper per drawing unit, or `null` to fit.
  final double? scale;
  final bool monochrome;
  final double defaultLineweightMm;

  /// Rasters for images and PDF underlays (omitted when `null`).
  final PlotRasters? rasters;

  const PlotSettings({
    this.area = PlotArea.extents,
    this.window,
    this.layoutSpace,
    this.paperWidthMm = 420,
    this.paperHeightMm = 297,
    this.marginMm = 10,
    this.scale,
    this.monochrome = false,
    this.defaultLineweightMm = 0.25,
    this.rasters,
  });

  PlotSettings withRasters(PlotRasters r) => PlotSettings(
        area: area, window: window, layoutSpace: layoutSpace, paperWidthMm: paperWidthMm, paperHeightMm: paperHeightMm,
        marginMm: marginMm, scale: scale, monochrome: monochrome, defaultLineweightMm: defaultLineweightMm, rasters: r);
}

/// Converts a drawing to a page of plot primitives.
class Plotter {
  final Drawing d;
  final PlotSettings s;
  final List<PlotItem> _out = [];
  Plotter(this.d, this.s);

  PlotPage plot() {
    if (s.area == PlotArea.layout) {
      final layout = d.layoutForSpace(s.layoutSpace ?? Handle.none);
      if (layout == null || layout.isModel) throw ArgumentError('Not a paper space layout');
      final f = layout.paperUnitsMm ? 1.0 : 25.4;
      final paper = layout.paperSize;
      final toMm = Matrix3.scaling(f);
      for (final vp in d.entitiesOf(layout.blockRecord).whereType<ViewportEntity>()) {
        if (vp.isSheet || !vp.isOn || !d.isVisible(vp) || vp.viewHeight <= 0) continue;
        final r = vp.rect;
        _out.add(PlotClipBegin([
          [for (final p in [r.min, Vec2(r.maxX, r.minY), r.max, Vec2(r.minX, r.maxY)]) toMm.transform(p)]
        ]));
        final m = toMm * Matrix3.translation(vp.center.xy) * Matrix3.scaling(vp.scale) * Matrix3.translation(-vp.viewCenter);
        final view = BBox2.fromCorners(vp.paperToModel(r.min), vp.paperToModel(r.max));
        _space(d.modelSpace, m, view);
        _out.add(const PlotClipEnd());
      }
      _space(layout.blockRecord, toMm, null);
      return PlotPage(paper.x * f, paper.y * f, _out);
    }
    final box = s.area == PlotArea.window && s.window != null ? s.window! : d.extents;
    final w = s.paperWidthMm, h = s.paperHeightMm;
    if (box.isEmpty) return PlotPage(w, h, const []);
    final availW = w - 2 * s.marginMm, availH = h - 2 * s.marginMm;
    final k = s.scale ?? math.min(availW / math.max(box.width, 1e-12), availH / math.max(box.height, 1e-12));
    final offset = Vec2((w - box.width * k) / 2, (h - box.height * k) / 2);
    final m = Matrix3.translation(offset) * Matrix3.scaling(k) * Matrix3.translation(-box.min);
    // Clip outside the margin so strokes on the fitted extents stay whole.
    final c = s.marginMm / 2;
    _out.add(PlotClipBegin([
      [Vec2(c, c), Vec2(w - c, c), Vec2(w - c, h - c), Vec2(c, h - c)]
    ]));
    _space(d.modelSpace, m, box);
    _out.add(const PlotClipEnd());
    return PlotPage(w, h, _out);
  }

  bool _plottable(Entity e) {
    if (!d.isVisible(e)) return false;
    final l = d.layer(e.layer);
    return l == null || (l.plot && l.key != 'DEFPOINTS');
  }

  void _space(Handle space, Matrix3 m, BBox2? view) {
    final entities = view == null ? d.entitiesOf(space) : d.query(view, space: space);
    for (final e in entities) {
      if (!_plottable(e) || (e is ViewportEntity && e.isSheet)) continue;
      _entity(e, m);
    }
  }

  int _rgb(Entity e, Entity? parent, String? parentLayer) {
    if (s.monochrome) return 0;
    final rgb = d.effectiveColor(e, parent: parent, parentLayer: parentLayer).resolvedRgb;
    return rgb == 0xFFFFFF ? 0 : rgb;
  }

  double _width(Entity e, Entity? parent) {
    var lw = d.effectiveLineweight(e);
    if (lw == Lineweight.byBlock && parent != null) lw = d.effectiveLineweight(parent);
    return lw <= 0 ? s.defaultLineweightMm : lw / 100;
  }

  void _entity(Entity e, Matrix3 m, {Entity? parent, String? parentLayer, int depth = 0}) {
    if (depth > 8) return;
    final layer = e.layer == '0' && parentLayer != null ? parentLayer : e.layer;
    if (e is InsertEntity) {
      final clip = d.worldClip(e);
      if (clip != null) {
        _out.add(PlotClipBegin([[for (final p in clip) m.transform(p)]]));
        _entityParts(e, m, layer, depth);
        _out.add(const PlotClipEnd());
        return;
      }
    }
    if (e is InsertEntity || e is DimensionEntity) {
      _entityParts(e, m, layer, depth);
      return;
    }
    _leaf(e, m, parent: parent, parentLayer: parentLayer);
  }

  void _entityParts(Entity e, Matrix3 m, String layer, int depth) {
    {
      final parts = e is InsertEntity ? d.renderParts(e) : d.dimensionParts(e as DimensionEntity);
      for (final p in parts) {
        if (p is PointEntity) continue;
        if (!p.common.invisible && (p.layer == '0' || _plottable(p))) {
          _entity(p, m, parent: e, parentLayer: layer, depth: depth + 1);
        }
      }
    }
  }

  void _leaf(Entity e, Matrix3 m, {Entity? parent, String? parentLayer}) {
    final rgb = _rgb(e, parent, parentLayer);
    final width = _width(e, parent);
    final k = m.uniformScale;
    final tol = 0.02 / math.max(k, 1e-12);
    List<Vec2> tx(List<Vec2> pts) => [for (final p in pts) m.transform(p)];
    switch (e) {
      case ImageEntity():
        final img = s.rasters?.image(e.definition);
        if (img == null) return;
        final clip = e.worldClip;
        if (clip != null) _out.add(PlotClipBegin([tx(clip)]));
        final c = tx(e.corners);
        _out.add(PlotImage(img, c[0], c[1] - c[0], c[3] - c[0], fade: e.fade / 100));
        if (clip != null) _out.add(const PlotClipEnd());
      case PdfUnderlayEntity():
        final img = s.rasters?.pdfPage(e.definition);
        final size = d.underlaySize?.call(e.definition);
        if (img == null || size == null || !e.isOn) return;
        final clip = e.worldClip();
        if (clip != null) _out.add(PlotClipBegin([tx(clip)]));
        final c = tx(e.cornersFor(size));
        _out.add(PlotImage(img, c[0], c[1] - c[0], c[3] - c[0], fade: e.fade / 100));
        if (clip != null) _out.add(const PlotClipEnd());
      case TextLikeEntity() || MTextEntity():
        final layout = e is MTextEntity ? e.layout : (e as TextLikeEntity).layout;
        for (final line in layout.lines) {
          if (line.text.trim().isEmpty) continue;
          final dir = m.transformVector(Vec2.polar(1, layout.rotation));
          _out.add(PlotText(line.text, m.transform(layout.toWorld(line.origin)), layout.height * k, dir.angle,
              layout.widthFactor, line.width * k, rgb));
        }
      case HatchEntity():
        final loops = [for (final l in e.loops) tx(l.tessellate(tol))];
        if (e.solid) {
          _out.add(PlotPath(loops, rgb: rgb, closed: true, fill: true));
        } else {
          final segs = e.patternSegments();
          if (segs == null) {
            _out.add(PlotPath(loops, rgb: rgb, closed: true, widthMm: width));
          } else {
            _out
              ..add(PlotClipBegin(loops))
              ..add(PlotPath([for (final sgm in segs) tx([sgm.a, sgm.b])], rgb: rgb, widthMm: width))
              ..add(const PlotClipEnd());
          }
        }
      case SolidEntity():
        _out.add(PlotPath([tx(e.polygon)], rgb: rgb, closed: true, fill: true));
      case PointEntity():
        final p = m.transform(e.location.xy);
        _out.add(PlotPath([[p, p + const Vec2(0.01, 0)]], rgb: rgb, widthMm: math.max(width, 0.3)));
      default:
        final lt = d.linetype(e.common.linetype.toUpperCase() == 'BYBLOCK' && parent != null
            ? d.effectiveLinetype(parent)
            : d.effectiveLinetype(e));
        final scale = d.header.ltscale * e.common.linetypeScale;
        for (final c in e.curves) {
          var pts = c.tessellate(tol);
          final closed = c.isClosed && pts.length > 2 && pts.first.equals(pts.last);
          if (lt != null && lt.pattern.length >= 2 && lt.patternLength > 0) {
            final dashes = dashPolyline(pts, [for (final p in lt.pattern) p * scale]);
            _out.add(PlotPath([for (final dsh in dashes) tx(dsh)], rgb: rgb, widthMm: width));
          } else {
            if (closed) pts = pts.sublist(0, pts.length - 1);
            _out.add(PlotPath([tx(pts)], rgb: rgb, widthMm: width, closed: closed));
          }
        }
    }
  }
}

/// Splits a polyline into dashes following [pattern] (positive dash,
/// negative gap, zero dot).
List<List<Vec2>> dashPolyline(List<Vec2> pts, List<double> pattern) {
  final total = pattern.fold(0.0, (a, b) => a + b.abs());
  if (total <= 0 || pts.length < 2) return [pts];
  var length = 0.0;
  for (var i = 1; i < pts.length; i++) {
    length += pts[i].distanceTo(pts[i - 1]);
  }
  if (length / total > 20000) return [pts];
  final out = <List<Vec2>>[];
  var idx = 0;
  var remaining = pattern[0].abs();
  var on = pattern[0] >= 0;
  var cur = <Vec2>[if (on) pts.first];
  for (var i = 1; i < pts.length; i++) {
    var a = pts[i - 1];
    final b = pts[i];
    var seg = a.distanceTo(b);
    while (seg > 1e-12) {
      if (remaining <= 1e-12) {
        if (on && cur.isNotEmpty) {
          if (cur.length == 1) cur.add(cur.first + const Vec2(1e-6, 0));
          out.add(cur);
        }
        idx = (idx + 1) % pattern.length;
        remaining = pattern[idx].abs();
        on = pattern[idx] >= 0;
        cur = on ? [a] : [];
        if (remaining <= 1e-12 && on) {
          out.add([a, a + (b - a).normalized * 1e-6]);
          cur = [];
          continue;
        }
      }
      final step = math.min(seg, remaining);
      final p = a + (b - a).normalized * step;
      if (on) cur.add(p);
      a = p;
      seg -= step;
      remaining -= step;
    }
  }
  if (on && cur.length >= 2) out.add(cur);
  return out;
}

/// Plots [d] with [settings].
PlotPage plotDrawing(Drawing d, PlotSettings settings) => Plotter(d, settings).plot();
