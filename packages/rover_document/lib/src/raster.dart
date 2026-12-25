import 'dart:math' as math;

import 'package:rover_geometry/rover_geometry.dart';

import 'drawing.dart';
import 'entity.dart';
import 'handle.dart';
import 'header.dart';
import 'tags.dart';

Vec3 _tx(Matrix3 m, Vec3 p) => m.transform(p.xy).toVec3(p.z);
Vec3 _tv(Matrix3 m, Vec3 v) => m.transformVector(v.xy).toVec3(v.z);

/// A raster image reference (IMAGE).
class ImageEntity extends Entity {
  /// Lower-left corner of the image.
  final Vec3 insertion;

  /// World vectors of one pixel along the image's width and height.
  final Vec3 u;
  final Vec3 v;
  final double widthPx;
  final double heightPx;
  final Handle definition;
  final Handle reactor;

  /// Display flags (DXF 70): 1 show, 2 show unaligned, 4 clip, 8 transparency.
  final int displayFlags;
  final bool clipping;
  final int brightness;
  final int contrast;
  final int fade;

  /// Clip boundary in pixel coordinates (two points = rectangle).
  final List<Vec2> clipBoundary;

  ImageEntity({
    required this.insertion,
    required this.u,
    required this.v,
    required this.widthPx,
    required this.heightPx,
    required this.definition,
    this.reactor = Handle.none,
    this.displayFlags = 7,
    this.clipping = false,
    this.brightness = 50,
    this.contrast = 50,
    this.fade = 0,
    List<Vec2> clipBoundary = const [],
    EntityCommon common = const EntityCommon(),
  })  : clipBoundary = List.unmodifiable(clipBoundary),
        super(common);

  ImageEntity copyWith({
    Vec3? insertion,
    Vec3? u,
    Vec3? v,
    Handle? reactor,
    bool? clipping,
    int? brightness,
    int? contrast,
    int? fade,
    List<Vec2>? clipBoundary,
    EntityCommon? common,
  }) =>
      ImageEntity(
        insertion: insertion ?? this.insertion,
        u: u ?? this.u,
        v: v ?? this.v,
        widthPx: widthPx,
        heightPx: heightPx,
        definition: definition,
        reactor: reactor ?? this.reactor,
        displayFlags: displayFlags,
        clipping: clipping ?? this.clipping,
        brightness: brightness ?? this.brightness,
        contrast: contrast ?? this.contrast,
        fade: fade ?? this.fade,
        clipBoundary: clipBoundary ?? this.clipBoundary,
        common: common ?? this.common,
      );

  /// Pixel coordinates (x right, y down from the top-left, as stored) to
  /// world. DXF pixel space has its origin at the top-left pixel center.
  Vec2 pixelToWorld(Vec2 px) => insertion.xy + u.xy * (px.x + 0.5) + v.xy * (heightPx - px.y - 0.5);

  /// Corners in world coordinates (lower-left, lower-right, upper-right, upper-left).
  List<Vec2> get corners {
    final o = insertion.xy, a = u.xy * widthPx, b = v.xy * heightPx;
    return [o, o + a, o + a + b, o + b];
  }

  /// The clip polygon in world coordinates, if clipping is on.
  List<Vec2>? get worldClip {
    if (!clipping || clipBoundary.length < 2) return null;
    var pts = clipBoundary;
    if (pts.length == 2) {
      final b = BBox2.fromCorners(pts[0], pts[1]);
      pts = [b.min, Vec2(b.maxX, b.minY), b.max, Vec2(b.minX, b.maxY)];
    }
    return [for (final p in pts) pixelToWorld(p)];
  }

  @override
  String get dxfType => 'IMAGE';
  @override
  ImageEntity withCommon(EntityCommon common) => copyWith(common: common);
  @override
  List<Curve2> get curves => const [];
  @override
  List<Curve2> get outline => [Polyline2.fromPoints(worldClip ?? corners, closed: true)];
  @override
  BBox2 get bbox => BBox2.fromPoints(corners);
  @override
  ImageEntity transform(Matrix3 m) => copyWith(insertion: _tx(m, insertion), u: _tv(m, u), v: _tv(m, v));

  @override
  ImageEntity translate3(Vec3 delta) => copyWith(insertion: insertion + delta);
  @override
  List<Vec2> get gripPoints => corners;
  @override
  Entity? moveGrip(int index, Vec2 to) => index == 0 ? transform(Matrix3.translation(to - insertion.xy)) : null;
  @override
  Map<String, String> describe() => {
        'size (px)': '${widthPx.round()} x ${heightPx.round()}',
        'width': (u.xy.length * widthPx).toStringAsFixed(4),
        'height': (v.xy.length * heightPx).toStringAsFixed(4),
        'fade': '$fade',
      };
}

/// A PDF page underlay (PDFUNDERLAY).
class PdfUnderlayEntity extends Entity {
  final Vec3 insertion;
  final Vec3 scale;
  final double rotation;
  final Handle definition;

  /// Flags (DXF 280): 1 clip, 2 on, 4 monochrome, 8 adjust for background.
  final int flags;
  final int contrast;
  final int fade;

  /// Clip boundary in underlay coordinates (two points = rectangle).
  final List<Vec2> clipBoundary;

  PdfUnderlayEntity({
    required this.insertion,
    required this.definition,
    this.scale = const Vec3(1, 1, 1),
    this.rotation = 0,
    this.flags = 10,
    this.contrast = 100,
    this.fade = 0,
    List<Vec2> clipBoundary = const [],
    EntityCommon common = const EntityCommon(),
  })  : clipBoundary = List.unmodifiable(clipBoundary),
        super(common);

  bool get clipping => flags & 1 != 0;
  bool get isOn => flags & 2 != 0;
  bool get monochrome => flags & 4 != 0;

  PdfUnderlayEntity copyWith({Vec3? insertion, Vec3? scale, double? rotation, int? flags, int? fade, int? contrast, List<Vec2>? clipBoundary, EntityCommon? common}) =>
      PdfUnderlayEntity(
        insertion: insertion ?? this.insertion,
        definition: definition,
        scale: scale ?? this.scale,
        rotation: rotation ?? this.rotation,
        flags: flags ?? this.flags,
        contrast: contrast ?? this.contrast,
        fade: fade ?? this.fade,
        clipBoundary: clipBoundary ?? this.clipBoundary,
        common: common ?? this.common,
      );

  /// Underlay coordinates (drawing units at scale 1) to world.
  Matrix3 get matrix => Matrix3.translation(insertion.xy) * Matrix3.rotation(rotation) * Matrix3.scaling(scale.x, scale.y);

  /// World corners for a page of [size] (underlay units).
  List<Vec2> cornersFor(Vec2 size) => [
        for (final p in [Vec2.zero, Vec2(size.x, 0), size, Vec2(0, size.y)]) matrix.transform(p)
      ];

  List<Vec2>? worldClip() {
    if (!clipping || clipBoundary.length < 2) return null;
    var pts = clipBoundary;
    if (pts.length == 2) {
      final b = BBox2.fromCorners(pts[0], pts[1]);
      pts = [b.min, Vec2(b.maxX, b.minY), b.max, Vec2(b.minX, b.maxY)];
    }
    return [for (final p in pts) matrix.transform(p)];
  }

  @override
  String get dxfType => 'PDFUNDERLAY';
  @override
  PdfUnderlayEntity withCommon(EntityCommon common) => copyWith(common: common);
  @override
  List<Curve2> get curves => const [];
  @override
  BBox2 get bbox => BBox2.fromPoints([insertion.xy]);
  @override
  PdfUnderlayEntity transform(Matrix3 m) {
    final s = m.uniformScale;
    final dir = m.transformVector(Vec2.polar(1, rotation));
    if (m.isReflection) {
      return copyWith(insertion: _tx(m, insertion), scale: Vec3(-scale.x * s, scale.y * s, scale.z), rotation: normalizeAngle(dir.angle + math.pi));
    }
    return copyWith(insertion: _tx(m, insertion), scale: Vec3(scale.x * s, scale.y * s, scale.z), rotation: normalizeAngle(dir.angle));
  }

  @override
  List<Vec2> get gripPoints => [insertion.xy];
  @override
  Entity? moveGrip(int index, Vec2 to) => transform(Matrix3.translation(to - insertion.xy));

  @override
  PdfUnderlayEntity translate3(Vec3 delta) => copyWith(insertion: insertion + delta);
}

/// A view of an IMAGEDEF or PDFDEFINITION object.
class ReferenceDef {
  final RawObject object;
  const ReferenceDef(this.object);

  String? _s(int code) {
    for (final t in object.tags) {
      if (t.code == code) return t.value;
    }
    return null;
  }

  Handle get handle => object.handle;
  bool get isPdf => object.type == 'PDFDEFINITION';
  String get path => _s(1) ?? '';
  String get page => _s(2) ?? '1';
  Vec2 get pixelSize => Vec2(double.tryParse(_s(10)?.trim() ?? '') ?? 0, double.tryParse(_s(20)?.trim() ?? '') ?? 0);

  RawObject withPath(String path) => RawObject(object.type, [for (final t in object.tags) t.code == 1 ? RawTag(1, path) : t]);
}

/// Drawing units per inch for [units] (unitless drawings use inches).
double unitsPerInch(Units units) => switch (units) {
      Units.millimeters => 25.4,
      Units.centimeters => 2.54,
      Units.meters => 0.0254,
      Units.feet => 1 / 12,
      _ => 1,
    };

extension DrawingRasterDefs on Drawing {
  ReferenceDef? referenceDef(Handle h) {
    for (final o in objects) {
      if (o.handle == h && (o.type == 'IMAGEDEF' || o.type == 'PDFDEFINITION')) return ReferenceDef(o);
    }
    return null;
  }

  Iterable<ReferenceDef> get referenceDefs =>
      objects.where((o) => o.type == 'IMAGEDEF' || o.type == 'PDFDEFINITION').map(ReferenceDef.new);

  Handle? _dictEntry(RawObject dict, String name) {
    for (var i = 0; i + 1 < dict.tags.length; i++) {
      if (dict.tags[i].code == 3 && dict.tags[i].value == name) return Handle.tryParse(dict.tags[i + 1].value);
    }
    return null;
  }

  RawObject? get rootDictionary => objects.where((o) => o.type == 'DICTIONARY').firstOrNull;

  RawObject? objectByHandle(Handle? h) => h == null ? null : objects.where((o) => o.handle == h).firstOrNull;

  /// The root dictionary entry [name] (e.g. ACAD_IMAGE_DICT), or `null`.
  RawObject? namedObject(String name) {
    final root = rootDictionary;
    return root == null ? null : objectByHandle(_dictEntry(root, name));
  }
}

List<RawTag> _reactors(Handle owner) => [
      const RawTag(102, '{ACAD_REACTORS'),
      RawTag(330, owner.hex),
      const RawTag(102, '}'),
      RawTag(330, owner.hex),
    ];

extension RasterDefEditing on Transaction {
  /// Ensures root dictionary entry [name] exists as a dictionary.
  RawObject _ensureDict(String name, {String type = 'DICTIONARY'}) {
    final d = drawing;
    final existing = d.namedObject(name);
    if (existing != null) return existing;
    final root = d.rootDictionary!;
    final h = d.handles.next();
    final dict = RawObject(type, [RawTag(5, h.hex), ..._reactors(root.handle), const RawTag(100, 'AcDbDictionary'), const RawTag(281, '1')]);
    putObject(dict);
    putObject(RawObject(root.type, [...root.tags, RawTag(3, name), RawTag(350, h.hex)]));
    return dict;
  }

  String _uniqueKey(RawObject dict, String base) {
    final used = {for (final t in dict.tags) if (t.code == 3) t.value.toUpperCase()};
    var k = base, n = 1;
    while (used.contains(k.toUpperCase())) {
      k = '$base-${n++}';
    }
    return k;
  }

  /// Adds an IMAGEDEF for [path] and returns its handle.
  Handle addImageDef(String path, int widthPx, int heightPx) {
    final d = drawing;
    final dict = _ensureDict('ACAD_IMAGE_DICT');
    if (d.namedObject('ACAD_IMAGE_VARS') == null) {
      final root = d.rootDictionary!;
      final h = d.handles.next();
      putObject(RawObject('RASTERVARIABLES', [
        RawTag(5, h.hex), ..._reactors(root.handle), const RawTag(100, 'AcDbRasterVariables'),
        const RawTag(90, '0'), const RawTag(70, '1'), const RawTag(71, '1'), const RawTag(72, '3'),
      ]));
      final r = d.rootDictionary!;
      putObject(RawObject(r.type, [...r.tags, const RawTag(3, 'ACAD_IMAGE_VARS'), RawTag(350, h.hex)]));
    }
    final h = d.handles.next();
    final stem = path.split(RegExp(r'[\\/]')).last.replaceFirst(RegExp(r'\.[^.]*$'), '');
    final current = d.objectByHandle(dict.handle)!;
    putObject(RawObject('IMAGEDEF', [
      RawTag(5, h.hex), ..._reactors(dict.handle), const RawTag(100, 'AcDbRasterImageDef'), const RawTag(90, '0'),
      RawTag(1, path), RawTag(10, '$widthPx.0'), RawTag(20, '$heightPx.0'), const RawTag(11, '1.0'), const RawTag(21, '1.0'),
      const RawTag(280, '1'), const RawTag(281, '0'),
    ]));
    putObject(RawObject(current.type, [...current.tags, RawTag(3, _uniqueKey(current, stem)), RawTag(350, h.hex)]));
    return h;
  }

  /// Adds an IMAGEDEF_REACTOR owned by image [image].
  Handle addImageReactor(Handle image) {
    final h = drawing.handles.next();
    putObject(RawObject('IMAGEDEF_REACTOR', [
      RawTag(5, h.hex), RawTag(330, image.hex), const RawTag(100, 'AcDbRasterImageDefReactor'), const RawTag(90, '2'), RawTag(330, image.hex),
    ]));
    return h;
  }

  /// Adds a PDFDEFINITION for [path] page [page] and returns its handle.
  Handle addPdfDef(String path, int page) {
    final d = drawing;
    final dict = _ensureDict('ACAD_PDFDEFINITIONS');
    final h = d.handles.next();
    final stem = path.split(RegExp(r'[\\/]')).last.replaceFirst(RegExp(r'\.[^.]*$'), '');
    final current = d.objectByHandle(dict.handle)!;
    putObject(RawObject('PDFDEFINITION', [
      RawTag(5, h.hex), ..._reactors(dict.handle), const RawTag(100, 'AcDbUnderlayDefinition'), RawTag(1, path), RawTag(2, '$page'),
    ]));
    putObject(RawObject(current.type, [...current.tags, RawTag(3, _uniqueKey(current, '$stem - $page')), RawTag(350, h.hex)]));
    return h;
  }

  /// Changes the file path of a reference definition.
  void setReferencePath(Handle def, String path) {
    final o = drawing.objectByHandle(def);
    if (o != null) putObject(ReferenceDef(o).withPath(path));
  }
}
