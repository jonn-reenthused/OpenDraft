import 'package:rover_geometry/rover_geometry.dart';

import 'color.dart';
import 'handle.dart';
import 'tags.dart';

/// Lineweight special values (DXF group 370).
abstract final class Lineweight {
  static const byLayer = -1;
  static const byBlock = -2;
  static const byDefault = -3;
}

/// Properties shared by every entity.
class EntityCommon {
  final Handle handle;
  final Handle owner;
  final String layer;
  final AcColor color;
  final String linetype;
  final int lineweight;
  final double linetypeScale;

  /// Transparency as stored in DXF group 440, or `null` for ByLayer.
  final int? transparency;

  /// Material object reference (DXF group 347), or none for ByLayer.
  final Handle material;
  final bool invisible;

  /// Paper-space flag (DXF group 67).
  final bool paperSpace;

  /// Application-defined groups (102 `{...}`), e.g. reactors and extension
  /// dictionaries, kept verbatim.
  final List<RawTag> appData;

  /// Extended data (1001+), kept verbatim.
  final List<RawTag> xdata;

  /// Group codes inside a known entity that OpenDraft does not interpret.
  final List<RawTag> extra;

  const EntityCommon({
    this.handle = Handle.none,
    this.owner = Handle.none,
    this.layer = '0',
    this.color = AcColor.byLayer,
    this.linetype = 'ByLayer',
    this.lineweight = Lineweight.byLayer,
    this.linetypeScale = 1.0,
    this.transparency,
    this.material = Handle.none,
    this.invisible = false,
    this.paperSpace = false,
    this.appData = const [],
    this.xdata = const [],
    this.extra = const [],
  });

  EntityCommon copyWith({
    Handle? handle,
    Handle? owner,
    String? layer,
    AcColor? color,
    String? linetype,
    int? lineweight,
    double? linetypeScale,
    int? Function()? transparency,
    Handle? material,
    bool? invisible,
    bool? paperSpace,
    List<RawTag>? appData,
    List<RawTag>? xdata,
    List<RawTag>? extra,
  }) =>
      EntityCommon(
        handle: handle ?? this.handle,
        owner: owner ?? this.owner,
        layer: layer ?? this.layer,
        color: color ?? this.color,
        linetype: linetype ?? this.linetype,
        lineweight: lineweight ?? this.lineweight,
        linetypeScale: linetypeScale ?? this.linetypeScale,
        transparency: transparency != null ? transparency() : this.transparency,
        material: material ?? this.material,
        invisible: invisible ?? this.invisible,
        paperSpace: paperSpace ?? this.paperSpace,
        appData: appData ?? this.appData,
        xdata: xdata ?? this.xdata,
        extra: extra ?? this.extra,
      );
}

/// Base class for all drawing entities. Entities are immutable; edits produce
/// new instances that are committed through a transaction.
abstract class Entity {
  final EntityCommon common;
  const Entity(this.common);

  /// DXF entity type name, e.g. `LINE`.
  String get dxfType;

  Handle get handle => common.handle;
  Handle get owner => common.owner;
  String get layer => common.layer;
  AcColor get color => common.color;

  Entity withCommon(EntityCommon common);

  /// Geometry in WCS (XY plane) used for display, snapping, and editing.
  /// Block references return an empty list; use `Drawing.curvesOf`.
  List<Curve2> get curves;

  /// Shape used for picking and window/crossing selection. Defaults to
  /// [curves]; text returns its bounding outline.
  List<Curve2> get outline => curves;

  /// Bounding box in WCS. Block references resolve through the drawing.
  BBox2 get bbox => curves.fold(BBox2.empty, (b, c) => b.union(c.bbox));

  /// A transformed copy of this entity, or `null` if the entity cannot be
  /// transformed (e.g. unknown entities).
  Entity? transform(Matrix3 m);

  /// Characteristic points for grips and endpoint snaps.
  List<Vec2> get gripPoints;

  /// A copy with one grip moved to [to], or `null` if unsupported.
  Entity? moveGrip(int index, Vec2 to) => null;

  /// Characteristic 3D points (world space) for grips and 3D snaps:
  /// corners, edge centres and face centres. Defaults to the 2D
  /// [gripPoints] at Z = 0 — indexes correspond between the two lists.
  List<Vec3> get gripPoints3 => [for (final g in gripPoints) g.toVec3()];

  /// Optional kind per [gripPoints3] entry, for snap markers.
  List<Grip3Kind>? get gripKinds3 => null;

  /// A copy with one 3D grip moved to [to], or `null` if unsupported.
  /// Defaults to the planar [moveGrip].
  Entity? moveGrip3(int index, Vec3 to) => moveGrip(index, to.xy);

  /// World-space outline polylines for previews (e.g. a grip-edit ghost);
  /// defaults to tessellated [curves] at Z = 0.
  List<List<Vec3>> get previewCurves3 =>
      [for (final c in curves) [for (final p in c.tessellate()) p.toVec3()]];

  /// Short description for LIST.
  Map<String, String> describe() => {};

  /// 3D bounding box (2D entities lie in the XY plane at their elevation).
  BBox3 get bbox3 {
    final b = bbox;
    return b.isEmpty ? BBox3.empty : BBox3(Vec3(b.minX, b.minY, 0), Vec3(b.maxX, b.maxY, 0));
  }

  /// A copy transformed in 3D, or `null` if only planar transforms apply.
  /// The default handles transforms that keep the XY plane, carrying any
  /// Z translation through [translate3].
  Entity? transform3(Matrix4 m) {
    if (!isPlanarMatrix4(m)) return null;
    final t = transform(planarMatrix3(m));
    final dz = m.at(2, 3);
    return (dz == 0 || t == null) ? t : t.translate3(Vec3(0, 0, dz));
  }

  /// A copy moved by [delta] in Z, or `null` if there is no elevation to
  /// adjust. Entities with Vec3 or elevation storage override this.
  Entity? translate3(Vec3 delta) => null;
}

/// Whether [m] maps the XY plane onto itself (no out-of-plane shear or
/// rotation; Z translation is allowed).
bool isPlanarMatrix4(Matrix4 m) =>
    m.at(2, 0).abs() < 1e-12 && m.at(2, 1).abs() < 1e-12 && m.at(0, 2).abs() < 1e-12 && m.at(1, 2).abs() < 1e-12;

/// The XY part of a planar [m] as a [Matrix3].
Matrix3 planarMatrix3(Matrix4 m) =>
    Matrix3(m.at(0, 0), m.at(1, 0), m.at(0, 1), m.at(1, 1), m.at(0, 3), m.at(1, 3));

/// Coarse classification of a 3D grip, used for snap markers.
enum Grip3Kind { corner, edge, face, point }
