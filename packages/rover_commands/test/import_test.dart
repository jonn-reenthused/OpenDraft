import 'dart:io';

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

class FakeReferenceService implements ReferenceService {
  Vec2 pageSize = const Vec2(595, 842); // A4 in points

  @override
  Future<(int, int)?> imageSize(String path) async => (100, 50);
  @override
  Future<Vec2?> pdfPageSizePt(String path, int page) async => pageSize;
  @override
  String storedPath(String path) => path;
  @override
  Future<void> reloadAll() async {}
  @override
  Future<String> attachXref(String path, {bool overlay = false}) async => path;
  @override
  Future<void> reloadNamed(String name) async {}
  @override
  void unload(String blockName) {}
  @override
  void detach(String blockName) {}
  @override
  void bind(String blockName) {}
  @override
  Future<void> setPathNamed(String name, String path) async {}
  @override
  List<String> describe() => const [];
}

void main() {
  late Drawing d;
  late CommandSession s;
  late Directory dir;
  setUp(() {
    d = Drawing.create();
    s = CommandSession(d, registry: createDefaultRegistry())..settings.osnap = false;
    s.services['references'] = FakeReferenceService();
    dir = Directory.systemTemp.createTempSync('rover_import');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('SCALE Reference: rescale by a known length', () async {
    await s.script(['REC', '0,0', '10,10']);
    await s.script(['SCALE', 'ALL', '', '0,0', 'R', '10', '20']);
    final pl = d.modelSpaceEntities.whereType<LwPolylineEntity>().single;
    expect(pl.vertices[2].point, closeTo2(const Vec2(20, 20)));
  });

  test('PDFATTACH defaults to physical page size and supports Reference', () async {
    // Default: 25.4/72 drawing units (mm) per point -> A4 lands at 210x297.
    await s.script(['PDFATTACH', 'x.pdf', '1', '0,0', '', '0']);
    var u = d.modelSpaceEntities.whereType<PdfUnderlayEntity>().single;
    expect(u.scale.x, closeTo(25.4 / 72, 1e-5));

    // Reference: pick/type the width the page should span.
    await s.script(['PDFATTACH', 'x.pdf', '1', '0,0', 'R', '210', '0']);
    u = d.modelSpaceEntities.whereType<PdfUnderlayEntity>().last;
    expect(u.scale.x, closeTo(210 / 595, 1e-5));
  });

  test('SVGIMPORT places parsed geometry at scale', () async {
    final svg = '${dir.path}/t.svg';
    File(svg).writeAsStringSync(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
        '<rect x="10" y="10" width="40" height="20" stroke="#ff0000"/>'
        '<circle cx="70" cy="50" r="10"/>'
        '<path d="M 0 0 L 10 0 L 10 10 Z"/>'
        '</svg>');
    await s.script(['SVGIMPORT', svg, '0,0', '2', '0']);
    final ents = d.modelSpaceEntities.toList();
    expect(ents, hasLength(3));
    final circle = ents.whereType<CircleEntity>().single;
    expect(circle.radius, closeTo(20, 1e-9)); // r=10, scale 2
    expect(circle.center.xy, closeTo2(const Vec2(140, -100))); // y flipped
    expect(s.history.last, contains('3 object'));
  });
}

Matcher closeTo2(Vec2 v, [double tol = 1e-9]) =>
    predicate<Vec2>((p) => (p.x - v.x).abs() <= tol && (p.y - v.y).abs() <= tol, 'close to $v');
