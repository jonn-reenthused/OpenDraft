import 'dart:math' as math;

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

Matcher closeVec(Vec2 v, [double tol = 1e-9]) => predicate<Vec2>(
    (p) => (p.x - v.x).abs() <= tol && (p.y - v.y).abs() <= tol, 'close to $v');

Matcher closeVec3(Vec3 v, [double tol = 1e-9]) => predicate<Vec3>(
    (p) => (p.x - v.x).abs() <= tol && (p.y - v.y).abs() <= tol && (p.z - v.z).abs() <= tol,
    'close to $v');

void main() {
  late Drawing d;
  late CommandSession s;
  setUp(() {
    d = Drawing.create();
    s = CommandSession(d, registry: createDefaultRegistry())..settings.osnap = false;
  });

  List<T> all<T extends Entity>() => d.modelSpaceEntities.whereType<T>().toList();

  group('input parsing', () {
    test('coordinates', () {
      expect(parseCoordinate('10,20')?.$1, const Vec3(10, 20, 0));
      expect(parseCoordinate('@5,-5', last: const Vec3(1, 1, 0))?.$1, const Vec3(6, -4, 0));
      expect(parseCoordinate('@100<30', last: Vec3.zero)?.$1, closeVec3(Vec3(100 * math.cos(math.pi / 6), 50, 0)));
      expect(parseCoordinate('10<90')?.$1, closeVec3(const Vec3(0, 10, 0)));
      expect(parseCoordinate('#3, 4')?.$1, const Vec3(3, 4, 0));
      expect(parseCoordinate('abc'), isNull);
      expect(parseNumber('3 1/4'), 3.25);
      expect(parseAngle('90'), closeTo(math.pi / 2, 1e-15));
    });
    test('keyword matching', () {
      final p = Prompt(PromptKind.point, 'x', keywords: ['3P', '2P', 'Ttr', 'Close']);
      expect(p.matchKeyword('3p'), '3P');
      expect(p.matchKeyword('t'), 'Ttr');
      expect(p.matchKeyword('CL'), 'Close');
      expect(p.matchKeyword('x'), isNull);
    });
  });

  group('ucs', () {
    test('3-point UCS moves typed coordinates and clicks onto the new plane', () async {
      await s.script(['UCS', '10,10,0', '11,10,0', '10,11,0']);
      expect(s.ucs.origin, const Vec3(10, 10, 0));
      await s.script(['LINE', '0,0', '5,0', '']);
      final l = all<LineEntity>().single;
      expect(l.start, const Vec3(10, 10, 0));
      expect(l.end, const Vec3(15, 10, 0));
      // Clicks resolve through the UCS plane too.
      await s.script(['LINE']);
      await s.click(const Vec2(30, 15), pixelSize: 0.1);
      await s.click(const Vec2(35, 15), pixelSize: 0.1);
      await s.escape();
      final l2 = all<LineEntity>().last;
      expect(l2.start, const Vec3(30, 15, 0));
      expect(l2.end, const Vec3(35, 15, 0));
    });

    test('UCS rotated about Z draws rotated entities and restores with Previous/World', () async {
      // 45-degree UCS at the origin: +X along (1,1)/sqrt2.
      await s.script(['UCS', '0,0', '1,1', '-1,1']);
      final f = s.ucs;
      expect(f.xAxis.x, closeTo(math.sqrt1_2, 1e-9));
      expect(f.xAxis.y, closeTo(math.sqrt1_2, 1e-9));
      await s.script(['LINE', '0,0', '10,0', '']);
      final l = all<LineEntity>().single;
      expect(l.end.x, closeTo(10 * math.sqrt1_2, 1e-9));
      expect(l.end.y, closeTo(10 * math.sqrt1_2, 1e-9));
      // Elevation: the UCS plane stays at Z=0; a ZAxis UCS lifts it.
      await s.script(['UCS', 'P']);
      expect(s.ucs.isWorld, isTrue);
      await s.script(['UCS', 'ZA', '0,0,5', '0,0,9']);
      expect(s.ucs.origin.z, closeTo(5, 1e-9));
      await s.script(['LINE', '0,0', '10,0', '']);
      expect(all<LineEntity>().last.start.z, closeTo(5, 1e-9));
      await s.script(['UCS', 'W']);
      expect(s.ucs.isWorld, isTrue);
    });

    test('ortho and polar tracking run in UCS space', () async {
      // UCS rotated 90 degrees: +X along world +Y.
      await s.script(['UCS', '0,0', '0,1', '-1,0']);
      s.settings
        ..ortho = true
        ..polar = false
        ..gridSnap = false;
      await s.script(['LINE', '0,0']);
      // Moving right on screen (+u) goes along world +Y under ortho.
      final r = s.resolvePoint(const Vec3(0.2, 8.0, 0));
      expect(r.aid, 'ORTHO');
      expect(r.point, closeVec3(const Vec3(0, 8, 0)));
      await s.escape();
    });

    test('UCS persists through the drawing header', () async {
      await s.script(['UCS', '3,4,0', '4,4,0', '3,5,0']);
      final s2 = CommandSession(d, registry: createDefaultRegistry());
      expect(s2.ucs.origin, const Vec3(3, 4, 0));
    });
  });

  group('draw', () {
    test('LINE with relative polar input and close, undone as one step', () async {
      await s.script(['LINE', '0,0', '@100<0', '@100<90', 'C']);
      final lines = all<LineEntity>();
      expect(lines, hasLength(3));
      expect(lines[1].end.xy, closeVec(const Vec2(100, 100)));
      expect(lines[2].end.xy, closeVec(Vec2.zero));
      expect(s.isIdle, isTrue);
      await s.script(['U']);
      expect(d.entityCount, 0);
    });

    test('LINE undo option and repeat last command with Enter', () async {
      await s.script(['L', '0,0', '10,0', '20,0', 'U', '']);
      expect(all<LineEntity>(), hasLength(1));
      await s.script(['', '5,5', '6,6', '']);
      expect(all<LineEntity>(), hasLength(2));
    });

    test('direct distance entry follows cursor direction (ortho)', () async {
      s.settings.ortho = true;
      await s.script(['LINE', '0,0']);
      s.hover(const Vec2(30, 3), 0.1);
      await s.script(['50', '']);
      expect(all<LineEntity>().single.end.xy, closeVec(const Vec2(50, 0)));
    });

    test('CIRCLE variants', () async {
      await s.script(['CIRCLE', '0,0', '5']);
      await s.script(['C', '0,0', 'D', '20']);
      await s.script(['C', '3P', '1,0', '0,1', '-1,0']);
      await s.script(['C', '2P', '0,0', '4,0']);
      final cs = all<CircleEntity>();
      expect(cs.map((c) => c.radius).toList(), [5, 10, closeTo(1, 1e-12), 2]);
      expect(cs[3].center.xy, closeVec(const Vec2(2, 0)));
    });

    test('CIRCLE TTR between two lines', () async {
      await s.script(['LINE', '0,0', '100,0', '']);
      await s.script(['LINE', '0,0', '0,100', '']);
      await s.script(['CIRCLE', 'T', const Vec2(30, 0), const Vec2(0, 30), '10']);
      expect(all<CircleEntity>().single.center.xy, closeVec(const Vec2(10, 10)));
    });

    test('ARC three points and start-center-end', () async {
      await s.script(['ARC', '1,0', '0,1', '-1,0']);
      await s.script(['ARC', '5,0', 'C', '0,0', '0,5']);
      final arcs = all<ArcEntity>();
      expect(arcs[0].arc.midpoint, closeVec(const Vec2(0, 1)));
      expect(arcs[1].radius, 5);
      expect(arcs[1].arc.sweep, closeTo(math.pi / 2, 1e-12));
    });

    test('PLINE with arc segment and close', () async {
      await s.script(['PLINE', '0,0', '10,0', 'A', '10,10', 'L', '0,10', 'C']);
      final pl = all<LwPolylineEntity>().single;
      expect(pl.closed, isTrue);
      expect(pl.vertices, hasLength(4));
      expect(pl.vertices[1].bulge, closeTo(1, 1e-12)); // tangent semicircle
    });

    test('RECTANG, ELLIPSE, POINT', () async {
      await s.script(['REC', '0,0', '@20,10']);
      await s.script(['ELLIPSE', '0,0', '10,0', '2']);
      await s.script(['POINT', '3,3', '']);
      expect(all<LwPolylineEntity>().single.polyline.signedArea.abs(), closeTo(200, 1e-9));
      final e = all<EllipseEntity>().single;
      expect(e.center.xy, closeVec(const Vec2(5, 0)));
      expect(e.ratio, closeTo(0.4, 1e-12));
      expect(all<PointEntity>(), hasLength(1));
    });

    test('RECTANG Dimensions sets length and width, quadrant by pick', () async {
      await s.script(['REC', '0,0', 'D', '20', '10', '50,50']);
      await s.script(['REC', '0,0', 'D', '4', '6', '-9,-9']);
      final pls = all<LwPolylineEntity>();
      expect(pls.length, 2);
      expect(pls[0].bbox.width, closeTo(20, 1e-9));
      expect(pls[0].bbox.height, closeTo(10, 1e-9));
      expect(pls[0].bbox.min, closeVec(Vec2.zero));
      expect(pls[1].bbox.min, closeVec(const Vec2(-4, -6)));
      expect(pls[1].bbox.max, closeVec(Vec2.zero));
    });

    test('PLINE Length adds a segment of a given length along the tangent', () async {
      await s.script(['PLINE', '0,0', '5,0', 'L', '3', '']);
      final pl = all<LwPolylineEntity>().single;
      expect(pl.vertices.map((v) => v.point).toList(),
          [closeVec(Vec2.zero), closeVec(const Vec2(5, 0)), closeVec(const Vec2(8, 0))]);
      // After an arc the length segment follows the arc tangent.
      await s.script(['PLINE', '0,0', '10,0', 'A', '10,10', 'L', 'L', '4', '']);
      final pl2 = all<LwPolylineEntity>().last;
      expect(pl2.vertices.last.point, closeVec(const Vec2(6, 10)));
    });

    test('new entities use the current layer', () async {
      await s.script(['LAYER', 'M', 'Walls', '']);
      await s.script(['LINE', '0,0', '1,1', '']);
      expect(all<LineEntity>().single.layer, 'Walls');
    });
  });

  group('modify', () {
    setUp(() async {
      await s.script(['LINE', '0,0', '10,0', '']);
    });

    test('MOVE with window selection', () async {
      await s.script(['MOVE', const Vec2(-1, -1), const Vec2(11, 1), '', '0,0', '5,5']);
      expect(all<LineEntity>().single.start.xy, closeVec(const Vec2(5, 5)));
    });

    test('MOVE Displacement: typed dx,dy,dz vector', () async {
      await s.script(['MOVE', 'ALL', '', 'D', '5,-3,2']);
      final l = all<LineEntity>().single;
      expect(l.start, closeVec3(const Vec3(5, -3, 2)));
      expect(l.end, closeVec3(const Vec3(15, -3, 2)));
    });

    test('nudgeSelection moves selection by a fixed step in X/Y/Z', () async {
      // The group's setUp drew LINE 0,0 -> 10,0.
      s.select([all<LineEntity>().single.handle]);
      expect(s.nudgeSelection(const Vec3(10, 0, 0)), 1);
      expect(all<LineEntity>().single.start, closeVec3(const Vec3(10, 0, 0)));
      s.nudgeSelection(const Vec3(0, 0, -2));
      expect(all<LineEntity>().single.start, closeVec3(const Vec3(10, 0, -2)));
      // Undoable as one step.
      await s.script(['U']);
      expect(all<LineEntity>().single.start, closeVec3(const Vec3(10, 0, 0)));
      // No selection / active command → no-op.
      s.clearSelection();
      expect(s.nudgeSelection(const Vec3(1, 0, 0)), 0);
    });

    test('COPY multiple with pickfirst selection', () async {
      s.select([all<LineEntity>().single.handle]);
      await s.script(['COPY', '0,0', '0,10', '0,20', '']);
      expect(all<LineEntity>(), hasLength(3));
    });

    test('ROTATE and SCALE', () async {
      await s.script(['ROTATE', 'ALL', '', '0,0', '90']);
      expect(all<LineEntity>().single.end.xy, closeVec(const Vec2(0, 10)));
      await s.script(['SCALE', 'L', '', '0,0', '2']);
      expect(all<LineEntity>().single.end.xy, closeVec(const Vec2(0, 20)));
    });

    test('MIRROR keeps source by default', () async {
      await s.script(['MIRROR', 'ALL', '', '0,1', '1,1', '']);
      final ls = all<LineEntity>();
      expect(ls, hasLength(2));
      expect(ls[1].start.xy, closeVec(const Vec2(0, 2)));
    });

    test('ERASE by crossing', () async {
      await s.script(['ERASE', 'C', '4,-1', '5,1', '']);
      expect(d.entityCount, 0);
    });

    test('OFFSET line by distance', () async {
      await s.script(['OFFSET', '2', const Vec2(5, 0), '5,5', '']);
      final ls = all<LineEntity>();
      expect(ls, hasLength(2));
      expect(ls[1].start.xy, closeVec(const Vec2(0, 2)));
    });

    test('TRIM middle segment between two cutters', () async {
      await s.script(['LINE', '3,-5', '3,5', '']);
      await s.script(['LINE', '7,-5', '7,5', '']);
      await s.script(['TRIM', const Vec2(5, 0), '']);
      final horizontals = all<LineEntity>().where((l) => l.start.y == 0 && l.end.y == 0).toList();
      expect(horizontals, hasLength(2));
      expect(horizontals.map((l) => l.line.length).toList(), [closeTo(3, 1e-9), closeTo(3, 1e-9)]);
    });

    test('TRIM circle to arc', () async {
      await s.script(['CIRCLE', '5,0', '3']);
      await s.script(['TRIM', const Vec2(5, 3), '']);
      final arc = all<ArcEntity>().single;
      expect(arc.arc.midpoint, closeVec(const Vec2(5, -3)));
    });

    test('EXTEND line to boundary', () async {
      await s.script(['LINE', '20,-5', '20,5', '']);
      await s.script(['EXTEND', const Vec2(9, 0), '']);
      expect(all<LineEntity>().first.end.xy, closeVec(const Vec2(20, 0)));
    });

    test('FILLET two lines with radius', () async {
      await s.script(['LINE', '10,0', '10,10', '']);
      await s.script(['FILLET', 'R', '2', const Vec2(5, 0), const Vec2(10, 5)]);
      final arc = all<ArcEntity>().single;
      expect(arc.center.xy, closeVec(const Vec2(8, 2)));
      expect(all<LineEntity>()[0].end.xy, closeVec(const Vec2(8, 0)));
    });

    test('STRETCH moves crossed endpoints and whole contained objects', () async {
      await s.script(['REC', '20,20', '40,30']);
      await s.script(['CIRCLE', '38,25', '1']);
      await s.script(['STRETCH', '35,15', '45,35', '0,0', '10,0']);
      final pl = all<LwPolylineEntity>().single;
      expect(pl.polyline.bbox.maxX, closeTo(50, 1e-9));
      expect(pl.polyline.bbox.minX, closeTo(20, 1e-9));
      expect(all<CircleEntity>().single.center.x, closeTo(48, 1e-9));
      expect(all<LineEntity>().single.end.x, closeTo(10, 1e-9), reason: 'line outside window untouched');
    });

    test('EXPLODE polyline', () async {
      await s.script(['REC', '20,20', '30,30']);
      await s.script(['EXPLODE', 'L', '']);
      expect(all<LwPolylineEntity>(), isEmpty);
      expect(all<LineEntity>(), hasLength(5));
    });

    test('Escape cancels and keeps prior work', () async {
      await s.script(['MOVE', 'ALL', '', '0,0']);
      await s.escape();
      expect(s.isIdle, isTrue);
      expect(all<LineEntity>().single.start.xy, closeVec(Vec2.zero));
      expect(s.history.last, '*Cancel*');
    });
  });

  group('osnap and aids', () {
    test('endpoint / midpoint / intersection / center snaps', () async {
      await s.script(['LINE', '0,0', '10,0', '']);
      await s.script(['LINE', '5,-5', '5,5', '']);
      await s.script(['CIRCLE', '20,0', '3']);
      s.settings.osnap = true;
      await s.script(['LINE']);
      SnapResult snapAt(Vec2 p) {
        s.hover(p, 0.1);
        return s.snap!;
      }

      expect(snapAt(const Vec2(0.3, 0.2)).mode, OsnapMode.endpoint);
      expect(snapAt(const Vec2(5.4, 0.3)).point, closeVec3(const Vec3(5, 0, 0)));
      expect(snapAt(const Vec2(5.4, 0.3)).mode, OsnapMode.intersection);
      expect(snapAt(const Vec2(20.2, 0.1)).mode, OsnapMode.center);
      expect(snapAt(const Vec2(5.2, 4.9)).mode, OsnapMode.endpoint);
      await s.escape();
    });

    test('perpendicular snap from base point', () async {
      await s.script(['LINE', '0,0', '10,0', '']);
      s.settings
        ..osnap = true
        ..modes = {OsnapMode.perpendicular};
      await s.script(['LINE', '3,5']);
      s.hover(const Vec2(3.4, 0.3), 0.1);
      expect(s.snap!.point, closeVec3(const Vec3(3, 0, 0)));
      expect(s.snap!.mode, OsnapMode.perpendicular);
      await s.escape();
    });

    test('one-shot snap override typed at prompt', () async {
      await s.script(['LINE', '0,0', '10,0', '']);
      s.settings.osnap = false;
      await s.script(['LINE', 'MID']);
      await s.click(const Vec2(5.5, 0.2), pixelSize: 0.1);
      expect(s.lastPoint, closeVec3(const Vec3(5, 0, 0)));
      await s.escape();
    });

    test('polar tracking snaps to increment', () {
      final settings = DraftingSettings()
        ..polar = true
        ..polarIncrement = degToRad(45);
      final r = applyDraftingAids(const Vec2(10, 10.2), settings, base: Vec2.zero, tolerance: 0.5);
      expect(r.$2, 'POLAR');
      expect(r.$1.x, closeTo(r.$1.y, 1e-12));
    });

    test('grid snap', () {
      final settings = DraftingSettings()
        ..gridSnap = true
        ..snapSpacing = 5;
      expect(applyDraftingAids(const Vec2(7.4, 12.6), settings).$1, const Vec2(5, 15));
    });
  });

  group('selection and layers', () {
    test('locked layer entities are not selectable', () async {
      await s.script(['LAYER', 'M', 'L1', '']);
      await s.script(['LINE', '0,0', '1,0', '']);
      await s.script(['LAYER', 'LO', 'L1', '']);
      await s.script(['ERASE', 'ALL', '']);
      expect(d.entityCount, 1);
    });

    test('idle click selects, window selects, escape clears', () async {
      await s.script(['LINE', '0,0', '10,0', '']);
      await s.script(['LINE', '0,5', '10,5', '']);
      s.pixelSize = 0.1;
      await s.click(const Vec2(5, 0.2));
      expect(s.selection, hasLength(1));
      await s.escape();
      await s.click(const Vec2(-1, -1));
      await s.click(const Vec2(11, 6));
      expect(s.selection, hasLength(2));
    });

    test('LAYER options are undoable', () async {
      await s.script(['LAYER', 'N', 'A,B', 'C', '1', 'A', 'OFF', 'B', '']);
      expect(d.layer('A')!.color, AcColor.red);
      expect(d.layer('B')!.on, isFalse);
      await s.script(['U']);
      expect(d.layer('A'), isNull);
    });

    test('grip edit moves line endpoint', () async {
      await s.script(['LINE', '0,0', '10,0', '']);
      final l = all<LineEntity>().single;
      s.pixelSize = 0.1;
      s.select([l.handle]);
      await s.click(const Vec2(10.1, 0));
      expect(s.activeCommand?.name, 'GRIPEDIT');
      await s.script(['20,5']);
      expect(all<LineEntity>().single.end.xy, closeVec(const Vec2(20, 5)));
    });

    test('3D grip edit translates a solid by its corner, keeping Z', () async {
      const v0 = Vec3.zero, v1 = Vec3(10, 0, 0), v2 = Vec3(0, 10, 0), v3 = Vec3(0, 0, 10);
      final box = Mesh3.fromTriangles(
          [v0, v1, v2, v3],
          const [0, 1, 2, 0, 1, 3, 1, 2, 3, 2, 0, 3],
          edges: const [
            [v0, v1, v2, v0], [v0, v1, v3, v0], [v1, v2, v3, v1], [v0, v2, v3, v0],
          ]);
      final e = d.transaction(
          (tx) => tx.add(Solid3dEntity(brep: 'b', localMesh: box)));
      s.select([e.handle]);
      expect(e.gripPoints3, isNotEmpty);
      s.startGripEdit(e, 0);
      expect(s.activeCommand?.name, 'GRIPEDIT');
      // While the drag point is pending the ghost is the 3D outline, not
      // the plan-projected wireframe.
      while (s.prompt == null) {
        await Future<void>.delayed(Duration.zero);
      }
      s.hover3(const Vec3(30, 40, 20), 0.1);
      expect(s.preview3, hasLength(4));
      expect(s.preview, isEmpty);
      await s.script(['30,40,20']);
      final moved = d[e.handle]! as Solid3dEntity;
      // Grip 0 is corner (0,0,0): it lands on the drop point, so the
      // tetra's min corner is the drop and the centre keeps Z.
      expect(moved.bbox3.min, closeVec3(const Vec3(30, 40, 20)));
      expect(moved.bbox3.center, closeVec3(const Vec3(35, 45, 25)));
    });

    test('LIST and DIST report values', () async {
      await s.script(['LINE', '0,0', '3,4', '']);
      await s.script(['DIST', '0,0', '3,4']);
      expect(s.history.any((h) => h.startsWith('Distance = 5.0000')), isTrue);
      await s.script(['LIST', 'ALL', '']);
      expect(s.history.any((h) => h.contains('length: 5.0000')), isTrue);
    });
  });

  test('MATERIAL: new, assign, list, remove', () async {
    await s.script(['LINE', '0,0', '10,0', '']);
    await s.script(['MATERIAL', 'N', 'Copper', '184,115,51', '0.6', '0.8', '']);
    final m = d.materialByName('Copper')!;
    expect(m.diffuseRgb, 0xB87333);
    expect(m.opacity, 0.6);
    expect(m.specularGlossFactor, 0.8);

    // Assign to the picked line.
    await s.script(['MATERIAL', 'A', const Vec3(5, 0, 0), '', 'Copper', '']);
    expect(all<LineEntity>().single.common.material, m.handle);

    // ? lists it.
    await s.script(['MATERIAL', '?', '']);
    expect(s.history.any((h) => h.contains('Copper')), isTrue);

    // Remove clears the object.
    await s.script(['MATERIAL', 'R', 'Copper', '']);
    expect(d.materialByName('Copper'), isNull);

    // Undo restores it.
    await s.script(['U']);
    expect(d.materialByName('Copper'), isNotNull);
  });

  test('VIEW: save, list, restore, delete', () async {
    final host = _Fake3dHost();
    s.services['view3d'] = host;
    host.camera_ = Camera3(target: const Vec3(10, 20, 5), direction: const Vec3(1, 1, 1).normalized, height: 300);
    await s.script(['VIEW', 'S', 'Iso1']);
    expect(d.savedView('ISO1')!.target, const Vec3(10, 20, 5));

    await s.script(['VIEW', '?']);
    expect(s.history.any((h) => h.contains('Iso1')), isTrue);

    // Restore applies the saved camera to the viewport.
    host.camera_ = null;
    await s.script(['VIEW', 'R', 'iso1']);
    expect(host.camera_!.target, const Vec3(10, 20, 5));
    expect(host.camera_!.height, 300);

    // Delete drops the record; undo restores it.
    await s.script(['VIEW', 'D', 'Iso1']);
    expect(d.savedView('ISO1'), isNull);
    await s.script(['U']);
    expect(d.savedView('ISO1'), isNotNull);
  });

  test('unknown command message', () async {
    await s.script(['FOO']);
    expect(s.history.last, contains('Unknown command'));
  });
}

class _Fake3dHost implements View3DHost {
  Camera3? camera_;
  @override
  Camera3? get camera => camera_;
  @override
  set camera(Camera3? c) => camera_ = c;
  @override
  void setNamedView(NamedView? v) {}
  @override
  void setPlanView(Frame3 f) {}
  @override
  Frame3? get viewFrame => null;
  @override
  VisualStyle get visualStyle => VisualStyle.conceptual;
  @override
  set visualStyle(VisualStyle s) {}
  @override
  bool get perspective => false;
  @override
  set perspective(bool v) {}
  @override
  bool get is3D => camera_ != null;
}
