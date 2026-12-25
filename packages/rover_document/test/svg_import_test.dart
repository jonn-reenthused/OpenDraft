import 'dart:convert';

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

SvgImport parse(String body) => parseSvg(utf8.encode(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">$body</svg>'));

void main() {
  test('basic shapes become entities; y is flipped', () {
    final imp = parse('<line x1="1" y1="2" x2="3" y2="4"/>'
        '<rect x="10" y="10" width="40" height="20"/>'
        '<circle cx="70" cy="50" r="10"/>'
        '<ellipse cx="50" cy="80" rx="20" ry="5"/>'
        '<polygon points="0,0 5,0 5,5"/>');
    expect(imp.size, const Vec2(100, 100));
    expect(imp.entities, hasLength(5));

    final line = imp.entities[0] as LineEntity;
    expect(line.start, const Vec3(1, -2, 0));
    expect(line.end, const Vec3(3, -4, 0));

    final rect = imp.entities[1] as LwPolylineEntity;
    expect(rect.closed, isTrue);
    expect(rect.vertices, hasLength(4));
    expect(rect.vertices[1].point, const Vec2(50, -10));

    final circle = imp.entities[2] as CircleEntity;
    expect(circle.center, const Vec3(70, -50, 0));
    expect(circle.radius, 10);

    final ellipse = imp.entities[3] as LwPolylineEntity;
    expect(ellipse.closed, isTrue);
    expect(ellipse.vertices.length, greaterThan(60));
  });

  test('group transforms and stroke colors apply', () {
    final imp = parse('<g transform="translate(10,5) scale(2)" stroke="#00ff00">'
        '<line x1="0" y1="0" x2="10" y2="0"/>'
        '</g>');
    final line = imp.entities.single as LineEntity;
    expect(line.start, const Vec3(10, -5, 0));
    expect(line.end, const Vec3(30, -5, 0));
    expect(line.common.color.rgb, 0x00FF00);
  });

  test('paths: subpaths, close, cubic/quad/arc flattening', () {
    final imp = parse(
        '<path d="M0 0 L10 0 L10 10 Z M20 20 l5 0"/>' // two subpaths, one closed
        '<path d="M0 0 C10 0 10 10 20 10"/>' // cubic
        '<path d="M0 0 Q10 10 20 0"/>' // quad
        '<path d="M0 0 A5 5 0 0 1 10 0"/>' // arc (half circle-ish)
        );
    final pls = imp.entities.whereType<LwPolylineEntity>().toList();
    expect(pls, hasLength(5));
    expect(pls[0].closed, isTrue);
    expect(pls[0].vertices, hasLength(3));
    expect(pls[1].vertices.map((v) => v.point), [const Vec2(20, -20), const Vec2(25, -20)]);
    // Cubic: starts at 0,0 ends at 20,-10 after flattening.
    expect(pls[2].vertices.first.point, const Vec2(0, 0));
    expect(pls[2].vertices.last.point, closeTo2(const Vec2(20, -10)));
    // Arc M0 0 A5 5 0 0 1 10 0 -> lower half circle (sweep=1, y-down coords),
    // which after the y-flip is the *upper* half in CAD space.
    final arcPts = pls[4].vertices.map((v) => v.point).toList();
    expect(arcPts.first, const Vec2(0, 0));
    expect(arcPts.last, closeTo2(const Vec2(10, 0)));
    final mid = arcPts[arcPts.length ~/ 2];
    expect(mid.y, closeTo(5, 0.4)); // arc bulge ~ +5 in CAD space
  });

  test('style attribute, fill fallback, skipped elements counted', () {
    final imp = parse('<rect x="0" y="0" width="10" height="10" style="fill:#0000ff"/>'
        '<text x="0" y="0">hi</text>'
        '<image href="x.png" x="0" y="0" width="5" height="5"/>');
    final rect = imp.entities.single as LwPolylineEntity;
    expect(rect.common.color.rgb, 0x0000FF);
    expect(imp.skipped, 2);
  });

  test('bad input throws FormatException', () {
    expect(() => parseSvg(utf8.encode('<html/>')), throwsFormatException);
  });
}

Matcher closeTo2(Vec2 v, [double tol = 1e-9]) =>
    predicate<Vec2>((p) => (p.x - v.x).abs() <= tol && (p.y - v.y).abs() <= tol, 'close to $v');
