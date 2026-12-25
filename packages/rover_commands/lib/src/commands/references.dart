import 'dart:io';
import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../registry.dart';
import '../session.dart';

const referenceServiceKey = 'references';

void registerReferenceCommands(CommandRegistry r) {
  for (final (name, body, desc) in [
    ('XATTACH', xattach, 'Attaches a drawing as an external reference'),
    ('XREF', xref, 'Manages external references'),
    ('XCLIP', xclip, 'Clips a block or xref reference'),
    ('IMAGEATTACH', imageAttach, 'Attaches a raster image'),
    ('IMAGECLIP', imageClip, 'Clips a raster image'),
    ('IMAGEADJUST', imageAdjust, 'Adjusts image brightness, contrast, and fade'),
    ('PDFATTACH', pdfAttach, 'Attaches a PDF page as an underlay'),
    ('PDFCLIP', pdfClip, 'Clips a PDF underlay'),
    ('SVGIMPORT', svgImport, 'Imports an SVG as drawing geometry'),
  ]) {
    r.register(CommandDef(name, body, description: desc, group: 'Insert'));
  }
  r
    ..alias('XA', 'XATTACH')
    ..alias('XR', 'XREF')
    ..alias('-XREF', 'XREF')
    ..alias('XC', 'XCLIP')
    ..alias('IAT', 'IMAGEATTACH')
    ..alias('ICL', 'IMAGECLIP')
    ..alias('SVGIN', 'SVGIMPORT');
}

ReferenceService _refs(CommandContext ctx) =>
    ctx.session.services[referenceServiceKey] as ReferenceService? ?? (throw const CommandError('External references are not available.'));

Future<String> _path(CommandContext ctx, String what) async {
  final s = await ctx.getString('Enter path of $what');
  if (s == null || s.trim().isEmpty) throw const CommandCancelled();
  var t = s.trim();
  if (t.length > 1 && t.startsWith('"') && t.endsWith('"')) t = t.substring(1, t.length - 1);
  return t;
}

/// Prompts for insertion point, scale, and rotation. When [referenceWidth] is
/// given (the content's width in its own units), a `Reference` option lets the
/// user pick or type the world width the content should span.
Future<(Vec3, double, double)?> _placement(CommandContext ctx,
    {required double defaultScale, String scaleLabel = 'scale factor', double? referenceWidth}) async {
  final at = await ctx.point('Specify insertion point');
  if (at == null) return null;
  final r = await ctx.getDistanceOrKeyword(
      'Specify $scaleLabel${referenceWidth != null ? ' or [Reference]' : ''}',
      base: at,
      keywords: [if (referenceWidth != null) 'Reference'],
      defaultValue: _fmt(defaultScale));
  double? scale;
  switch (r) {
    case ValueResult(:final value):
      scale = value;
    case KeywordResult(keyword: 'Reference'):
      final w = await ctx.getDistance('Specify reference length');
      if (w == null) return null;
      scale = w / referenceWidth!;
    case NoneResult():
      scale = defaultScale;
    default:
      return null;
  }
  if (scale <= 0) throw const CommandError('Scale must be positive.');
  final rot = await ctx.getAngle('Specify rotation angle', base: at, defaultValue: '0') ?? 0;
  return (at, scale, rot);
}

String _fmt(double v) => v.toStringAsFixed(6).replaceFirst(RegExp(r'\.?0+$'), '');

Future<void> xattach(CommandContext ctx) async {
  final refs = _refs(ctx);
  final path = await _path(ctx, 'drawing to attach');
  final type = await ctx.getKeyword('Reference type', ['Attach', 'Overlay'], defaultKeyword: 'Attach');
  if (type == null) return;
  String name;
  try {
    name = await refs.attachXref(path, overlay: type == 'Overlay');
  } on Object catch (e) {
    throw CommandError('Cannot attach "$path": $e');
  }
  final place = await _placement(ctx, defaultScale: 1);
  if (place == null) {
    ctx.message('Xref "$name" attached; no reference inserted.');
    return;
  }
  final (at, scale, rot) = place;
  ctx.add(InsertEntity(name, at, scale: Vec3(scale, scale, scale), rotation: rot, common: ctx.newCommon()));
  ctx.message('Attached "$name" (${type.toLowerCase()}).');
}

Future<void> xref(CommandContext ctx) async {
  final refs = _refs(ctx);
  final k = await ctx.getKeyword('Enter an option', ['?', 'Bind', 'Detach', 'Path', 'Unload', 'Reload', 'Attach'], defaultKeyword: '?');
  Future<String> name() async {
    final n = await ctx.getString('Enter xref name');
    if (n == null || n.isEmpty) throw const CommandCancelled();
    return n;
  }

  try {
    switch (k) {
      case '?':
        final lines = refs.describe();
        if (lines.isEmpty) ctx.message('No external references.');
        lines.forEach(ctx.message);
      case 'Bind':
        refs.bind(await name());
      case 'Detach':
        refs.detach(await name());
      case 'Path':
        final n = await name();
        await refs.setPathNamed(n, await _path(ctx, 'new location'));
      case 'Unload':
        refs.unload(await name());
      case 'Reload':
        final n = await ctx.getString('Enter xref name (* for all)', defaultValue: '*');
        if (n == null || n == '*') {
          await refs.reloadAll();
        } else {
          await refs.reloadNamed(n);
        }
      case 'Attach':
        await xattach(ctx);
      default:
        return;
    }
  } on StateError catch (e) {
    throw CommandError(e.message);
  }
}

Future<List<Vec2>?> _boundary(CommandContext ctx) async {
  final k = await ctx.getKeyword('Enter clipping type', ['Rectangular', 'Polygonal'], defaultKeyword: 'Rectangular');
  if (k == 'Rectangular') {
    final a = await ctx.point('Specify first corner');
    if (a == null) return null;
    final b = await ctx.point('Specify opposite corner',
        preview: (c) => [Polyline2.fromPoints([a.xy, Vec2(c.x, a.y), c.xy, Vec2(a.x, c.y)], closed: true)]);
    if (b == null) return null;
    final box = BBox2.fromCorners(a.xy, b.xy);
    return [box.min, Vec2(box.maxX, box.minY), box.max, Vec2(box.minX, box.maxY)];
  }
  if (k != 'Polygonal') return null;
  final pts = <Vec2>[];
  Vec3? last;
  while (true) {
    final p = await ctx.point(pts.isEmpty ? 'Specify first point' : 'Specify next point or <done>',
        base: last, preview: (c) => [if (pts.isNotEmpty) Polyline2.fromPoints([...pts, c.xy], closed: true)]);
    if (p == null) break;
    last = p;
    pts.add(p.xy);
  }
  if (pts.length < 3) throw const CommandError('A polygonal boundary needs at least 3 points.');
  return pts;
}

Future<void> xclip(CommandContext ctx) async {
  final sel = (await ctx.getSelection()).whereType<InsertEntity>().toList();
  if (sel.isEmpty) throw const CommandError('Select block or xref references.');
  final k = await ctx.getKeyword('Enter clipping option', ['ON', 'OFF', 'Delete', 'New'], defaultKeyword: 'New');
  final d = ctx.drawing;
  switch (k) {
    case 'ON' || 'OFF':
      ctx.transaction((tx) {
        for (final ins in sel) {
          final c = d.clipOf(ins);
          if (c != null) tx.replace(withClip(ins, ClipBoundary(c.points, enabled: k == 'ON')));
        }
      });
    case 'Delete':
      ctx.transaction((tx) {
        for (final ins in sel) {
          tx.replace(withClip(ins, null));
        }
      });
    case 'New':
      final world = await _boundary(ctx);
      if (world == null) return;
      ctx.transaction((tx) {
        for (final ins in sel) {
          final inv = d.insertMatrix(ins).inverted();
          tx.replace(withClip(ins, ClipBoundary([for (final p in world) inv.transform(p)])));
        }
      });
    default:
      return;
  }
}

Future<void> imageAttach(CommandContext ctx) async {
  final refs = _refs(ctx);
  final path = await _path(ctx, 'image');
  final size = await refs.imageSize(path);
  if (size == null) throw CommandError('Cannot read image "$path" (PNG, JPEG, GIF, BMP, or WebP).');
  final (w, h) = size;
  final place = await _placement(ctx, defaultScale: w.toDouble(), scaleLabel: 'image width');
  if (place == null) return;
  final (at, width, rot) = place;
  final px = width / w;
  final d = ctx.drawing;
  ctx.transaction((tx) {
    final def = tx.addImageDef(refs.storedPath(path), w, h);
    final img = ctx.add(ImageEntity(
      insertion: at,
      u: Vec2.polar(px, rot).toVec3(),
      v: Vec2.polar(px, rot + math.pi / 2).toVec3(),
      widthPx: w.toDouble(),
      heightPx: h.toDouble(),
      definition: def,
      common: ctx.newCommon(),
    )) as ImageEntity;
    tx.replace(img.copyWith(reactor: tx.addImageReactor(img.handle)));
  });
  await refs.reloadAll();
  ctx.message('Attached image ${w}x$h px (${_fmt(width)} x ${_fmt(px * h)} units).');
  d.notifyExternalChange();
}

/// Inverse of [ImageEntity.pixelToWorld].
Vec2 _worldToPixel(ImageEntity img, Vec2 w) {
  final a = img.u.xy, b = img.v.xy, r = w - img.insertion.xy;
  final det = a.cross(b);
  final s = r.cross(b) / det, t = a.cross(r) / det;
  return Vec2(s - 0.5, img.heightPx - t - 0.5);
}

Future<void> imageClip(CommandContext ctx) async {
  final picked = await ctx.getEntity('Select image to clip');
  final img = picked?.$1;
  if (img is! ImageEntity) throw const CommandError('That is not an image.');
  final k = await ctx.getKeyword('Enter image clipping option', ['ON', 'OFF', 'Delete', 'New'], defaultKeyword: 'New');
  switch (k) {
    case 'ON' || 'OFF':
      ctx.transaction((tx) => tx.replace(img.copyWith(clipping: k == 'ON')));
    case 'Delete':
      ctx.transaction((tx) => tx.replace(img.copyWith(clipping: false, clipBoundary: const [])));
    case 'New':
      final world = await _boundary(ctx);
      if (world == null) return;
      ctx.transaction((tx) => tx.replace(img.copyWith(clipping: true, clipBoundary: [for (final p in world) _worldToPixel(img, p)])));
    default:
      return;
  }
}

Future<void> imageAdjust(CommandContext ctx) async {
  final sel = (await ctx.getSelection()).whereType<ImageEntity>().toList();
  if (sel.isEmpty) throw const CommandError('Select images.');
  final first = sel.first;
  int clamp(double? v, int def) => (v ?? def).round().clamp(0, 100);
  final b = clamp(await ctx.getNumber('Enter brightness (0-100)', defaultValue: '${first.brightness}'), first.brightness);
  final c = clamp(await ctx.getNumber('Enter contrast (0-100)', defaultValue: '${first.contrast}'), first.contrast);
  final f = clamp(await ctx.getNumber('Enter fade (0-100)', defaultValue: '${first.fade}'), first.fade);
  ctx.transaction((tx) {
    for (final img in sel) {
      tx.replace(img.copyWith(brightness: b, contrast: c, fade: f));
    }
  });
}

/// Imports an SVG file as drawing geometry (paths flattened to polylines).
/// Scale defaults to physical size at 96 user units per inch.
Future<void> svgImport(CommandContext ctx) async {
  final path = await _path(ctx, 'SVG file');
  final SvgImport imp;
  try {
    imp = parseSvg(await File(path).readAsBytes());
  } on FormatException catch (e) {
    throw CommandError('Cannot read "$path": ${e.message}');
  }
  if (imp.entities.isEmpty) throw CommandError('No importable geometry in "$path".');
  final place = await _placement(ctx, defaultScale: _pxScale(ctx.drawing.header.units), referenceWidth: imp.size.x);
  if (place == null) return;
  final (at, scale, rot) = place;
  final m = Matrix3.translation(at.xy) * Matrix3.rotation(rot) * Matrix3.scaling(scale);
  ctx.addAll([for (final e in imp.entities) e.transform(m)].nonNulls);
  ctx.message('Imported ${imp.entities.length} object(s)${imp.skipped > 0 ? ' (${imp.skipped} element(s) skipped)' : ''} from $path.');
}

/// Drawing units per SVG user unit (1/96 in) so artwork lands at physical size.
double _pxScale(Units u) => _ptScale(u) * 72 / 96;

/// Drawing units per PDF point (1/72 in) so an underlay lands at physical size.
double _ptScale(Units u) => switch (u) {
      Units.inches => 1 / 72,
      Units.feet => 1 / 864,
      Units.millimeters => 25.4 / 72,
      Units.centimeters => 2.54 / 72,
      Units.meters => 0.0254 / 72,
      Units.unitless => 25.4 / 72, // assume mm
    };

Future<void> pdfAttach(CommandContext ctx) async {
  final refs = _refs(ctx);
  final path = await _path(ctx, 'PDF file');
  final page = (await ctx.getNumber('Enter page number', defaultValue: '1') ?? 1).round();
  final size = await refs.pdfPageSizePt(path, page);
  if (size == null) throw CommandError('Cannot read page $page of "$path".');
  final place = await _placement(ctx, defaultScale: _ptScale(ctx.drawing.header.units), referenceWidth: size.x);
  if (place == null) return;
  final (at, scale, rot) = place;
  ctx.transaction((tx) {
    final def = tx.addPdfDef(refs.storedPath(path), page);
    ctx.add(PdfUnderlayEntity(
        insertion: at, definition: def, scale: Vec3(scale, scale, 1), rotation: rot, common: ctx.newCommon()));
  });
  await refs.reloadAll();
  ctx.message('Attached PDF page $page (${_fmt(size.x / 72)} x ${_fmt(size.y / 72)} in).');
}

Future<void> pdfClip(CommandContext ctx) async {
  final picked = await ctx.getEntity('Select PDF underlay to clip');
  final u = picked?.$1;
  if (u is! PdfUnderlayEntity) throw const CommandError('That is not a PDF underlay.');
  final k = await ctx.getKeyword('Enter clipping option', ['ON', 'OFF', 'Delete', 'New'], defaultKeyword: 'New');
  switch (k) {
    case 'ON' || 'OFF':
      ctx.transaction((tx) => tx.replace(u.copyWith(flags: k == 'ON' ? u.flags | 1 : u.flags & ~1)));
    case 'Delete':
      ctx.transaction((tx) => tx.replace(u.copyWith(flags: u.flags & ~1, clipBoundary: const [])));
    case 'New':
      final world = await _boundary(ctx);
      if (world == null) return;
      final inv = u.matrix.inverted();
      ctx.transaction((tx) => tx.replace(u.copyWith(flags: u.flags | 1, clipBoundary: [for (final p in world) inv.transform(p)])));
    default:
      return;
  }
}
