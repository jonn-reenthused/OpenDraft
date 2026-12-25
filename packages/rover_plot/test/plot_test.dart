import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_plot/rover_plot.dart';
import 'package:test/test.dart';

class _Host extends PlotHost {
  Uint8List? bytes;
  String? name;
  @override
  Future<bool> savePlot(Uint8List bytes, String suggestedName) async {
    this.bytes = bytes;
    name = suggestedName;
    return true;
  }
}

class _Rasters implements PlotRasters {
  final Handle img, pdf;
  final RgbaImage px;
  _Rasters(this.img, this.pdf, this.px);
  @override
  RgbaImage? image(Handle h) => h == img ? px : null;
  @override
  RgbaImage? pdfPage(Handle h) => h == pdf ? px : null;
}

Drawing sample() {
  final d = Drawing.create();
  d.transaction((tx) {
    tx.putRecord(const LayerRecord(name: 'NoPlot', plot: false));
    tx.add(LwPolylineEntity.fromPolyline(
        Polyline2.fromPoints(const [Vec2(0, 0), Vec2(200, 0), Vec2(200, 100), Vec2(0, 100)], closed: true),
        common: const EntityCommon(color: AcColor.red)));
    tx.add(const CircleEntity(Vec3(100, 50, 0), 30));
    tx.add(const LineEntity(Vec3(0, 50, 0), Vec3(200, 50, 0), EntityCommon(linetype: 'DASHED')));
    tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(200, 100, 0), EntityCommon(layer: 'NoPlot')));
    tx.add(const TextEntity(TextProps(insertion: Vec3(10, 80, 0), height: 5, value: 'Plan (1) 45%%d ⌀20')));
    tx.add(HatchEntity.withPattern([
      Polyline2.fromPoints(const [Vec2(150, 10), Vec2(190, 10), Vec2(190, 40), Vec2(150, 40)], closed: true),
    ], 'ANSI31'));
    tx.add(const DimensionEntity(dimType: DimType.linear, defPoint: Vec3(100, -10, 0), textMid: Vec3(100, -10, 0),
        p13: Vec3(0, 0, 0), p14: Vec3(200, 0, 0)));
  });
  return d;
}

final outDir = Directory('${Directory.systemTemp.path}/opendraft_plot_out')..createSync(recursive: true);

void main() {
  test('model extents fit on A3 landscape; no-plot layers skipped; white becomes black', () {
    final d = sample();
    final page = plotDrawing(d, const PlotSettings());
    expect(page.widthMm, 420);
    final paths = page.items.whereType<PlotPath>().toList();
    // Everything outside nested clips (hatch patterns) lies within the margins.
    var depth = 0;
    final unclipped = <PlotPath>[];
    for (final i in page.items) {
      if (i is PlotClipBegin) depth++;
      if (i is PlotClipEnd) depth--;
      if (i is PlotPath && depth <= 1) unclipped.add(i);
    }
    for (final p in unclipped) {
      for (final sp in p.subpaths) {
        for (final v in sp) {
          expect(v.x, inInclusiveRange(9.99, 410.01));
          expect(v.y, inInclusiveRange(9.99, 287.01));
        }
      }
    }
    expect(paths.any((p) => p.rgb == 0xFF0000), isTrue);
    expect(paths.where((p) => p.rgb == 0xFFFFFF), isEmpty);
    // The no-plot diagonal is absent: no path goes from one corner to the other.
    bool isDiagonal(List<Vec2> sp) {
      if (sp.length != 2) return false;
      final v = sp.last - sp.first;
      return v.x.abs() > 100 && (v.y / v.x - 0.5).abs() < 1e-6;
    }
    expect(paths.any((p) => p.subpaths.any(isDiagonal)), isFalse);
    // Dashed line becomes many subpaths; hatch is clipped.
    expect(paths.any((p) => p.subpaths.length > 10), isTrue);
    expect(page.items.whereType<PlotClipBegin>().length, greaterThanOrEqualTo(2));
    final texts = page.items.whereType<PlotText>().map((t) => t.text).toList();
    expect(texts, contains('Plan (1) 45° ⌀20'));
    expect(texts, contains('200'));
  });

  test('fixed scale and monochrome', () {
    final page = plotDrawing(sample(), const PlotSettings(scale: 1, monochrome: true));
    final rect = page.items.whereType<PlotPath>().firstWhere((p) => p.closed && p.subpaths.single.length == 4);
    final b = BBox2.fromPoints(rect.subpaths.single);
    expect(b.width, closeTo(200, 1e-9));
    expect(page.items.whereType<PlotPath>().every((p) => p.rgb == 0), isTrue);
  });

  test('layout plot includes viewport content clipped and scaled', () {
    final d = sample();
    final ps = d.layoutNamed('Layout1')!.blockRecord;
    d.transaction((tx) => tx.add(const ViewportEntity(center: Vec3(210, 150, 0), width: 300, height: 200, id: 2,
        viewCenter: Vec2(100, 50), viewHeight: 200), owner: ps));
    final page = plotDrawing(d, PlotSettings(area: PlotArea.layout, layoutSpace: ps));
    expect(page.widthMm, 420);
    expect(page.heightMm, 297);
    final circle = page.items.whereType<PlotPath>().where((p) => p.subpaths.single.length > 30).first;
    final b = BBox2.fromPoints(circle.subpaths.single);
    expect(b.center.x, closeTo(210, 0.1));
    expect(b.width, closeTo(60, 0.1)); // radius 30 at 1:1
  });

  test('SVG and PDF output are well formed', () {
    final page = plotDrawing(sample(), const PlotSettings());
    final svg = pageToSvg(page);
    expect(svg, startsWith('<?xml'));
    expect(svg, contains('clipPath'));
    expect(svg, contains('Plan (1) 45° ⌀20'));
    File('${outDir.path}/sample.svg').writeAsStringSync(svg);
    final pdf = pageToPdf(page, title: 'Sample');
    final text = latin1.decode(pdf);
    expect(text, startsWith('%PDF-1.4'));
    expect(text, contains('/BaseFont /Helvetica'));
    // xref offsets point at "n 0 obj".
    final xrefAt = int.parse(RegExp(r'startxref\n(\d+)').firstMatch(text)![1]!);
    expect(text.substring(xrefAt, xrefAt + 4), 'xref');
    final offsets = RegExp(r'(\d{10}) 00000 n').allMatches(text).map((m) => int.parse(m[1]!)).toList();
    for (var i = 0; i < offsets.length; i++) {
      expect(text.substring(offsets[i]).startsWith('${i + 1} 0 obj'), isTrue);
    }
    File('${outDir.path}/sample.pdf').writeAsBytesSync(pdf);
  });

  test('PLOT command writes through the host', () async {
    final d = sample();
    final host = _Host();
    final reg = createDefaultRegistry();
    registerPlotCommands(reg);
    final s = CommandSession(d, registry: reg)..services[plotHostService] = host;
    await s.script(['PLOT', '', 'A4', 'P', '1:2', 'Y', 'SVG']);
    expect(host.name, 'Model.svg');
    expect(utf8.decode(host.bytes!), contains('width="210mm"'));
    await s.script(['LAYOUT', 'S', 'Layout1']);
    await s.script(['PRINT', '', '']);
    expect(host.name, 'Layout1.pdf');
    expect(latin1.decode(host.bytes!), startsWith('%PDF'));
    File('${outDir.path}/layout1.pdf').writeAsBytesSync(host.bytes!);
  });

  test('images, PDF underlays, and clipped references plot as rasters', () {
    final d = Drawing.create();
    late Handle img, pdf;
    d.transaction((tx) {
      img = tx.addImageDef('a.png', 2, 2);
      tx.add(ImageEntity(insertion: Vec3.zero, u: const Vec3(10, 0, 0), v: const Vec3(0, 10, 0), widthPx: 2, heightPx: 2, definition: img, fade: 25));
      pdf = tx.addPdfDef('b.pdf', 1);
      tx.add(PdfUnderlayEntity(insertion: const Vec3(30, 0, 0), definition: pdf, flags: 3, clipBoundary: const [Vec2(0, 0), Vec2(5, 5)]));
      final rec = tx.putRecord(const BlockRecord(name: 'B'));
      tx.putBlock(BlockDef(name: 'B', recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next()));
      tx.add(const LineEntity(Vec3(0, 0, 0), Vec3(100, 0, 0)), owner: rec.handle);
      tx.add(withClip(InsertEntity('B', const Vec3(0, -10, 0)), const ClipBoundary([Vec2(0, -1), Vec2(50, 1)])));
    });
    d.underlaySize = (h) => h == pdf ? const Vec2(20, 10) : null;
    final px = RgbaImage(2, 2, Uint8List.fromList([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 128]));
    final page = plotDrawing(d, PlotSettings(scale: 1, rasters: _Rasters(img, pdf, px)));
    final images = page.items.whereType<PlotImage>().toList();
    expect(images, hasLength(2));
    expect(images.first.right.length, closeTo(20, 1e-9));
    expect(images.first.fade, 0.25);
    expect(page.items.whereType<PlotClipBegin>().length, 3, reason: 'margin, pdf clip, insert clip');
    final svg = pageToSvg(page);
    expect(svg, contains('data:image/png;base64,'));
    File('${outDir.path}/rasters.svg').writeAsStringSync(svg);
    File('${outDir.path}/rasters.pdf').writeAsBytesSync(pageToPdf(page));
  });

  test('dash splitting', () {
    final dashes = dashPolyline(const [Vec2(0, 0), Vec2(10, 0)], const [2, -1]);
    expect(dashes.length, 4);
    expect(dashes.first.last.x, closeTo(2, 1e-9));
    expect(dashes[1].first.x, closeTo(3, 1e-9));
  });
}
