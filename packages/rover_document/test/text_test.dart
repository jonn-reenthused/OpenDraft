import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

void main() {
  test('metrics', () {
    // "Hi" = H(722) + i(222) at em = h / 0.718.
    expect(TextMetrics.width('Hi', 0.718), closeTo(0.944, 1e-12));
    expect(TextMetrics.width('Hi', 0.718, 2), closeTo(1.888, 1e-12));
  });

  test('codes and mtext formatting', () {
    expect(decodeTextCodes('45%%d %%c10 %%p0.1 100%%%'), '45° ⌀10 ±0.1 100%');
    expect(mtextParagraphs(r'{\fArial|b1;Bold} text\Pline\~2 \S1/2;'), ['Bold text', 'line\u00A02 1/2']);
    expect(mtextParagraphs(r'a\\b\{c\}'), [r'a\b{c}']);
  });

  test('TEXT alignment anchors', () {
    const base = TextProps(insertion: Vec3(10, 0, 0), height: 2, value: 'ABC');
    final w = TextMetrics.width('ABC', 2);
    expect(base.layout().localBox.minX, 0);
    final right = base.copyWith(halign: HAlign.right, alignPoint: () => const Vec3(10, 0, 0)).layout();
    expect(right.localBox.maxX, closeTo(0, 1e-12));
    expect(right.lines.single.origin.x, closeTo(-w, 1e-12));
    final mc = base.copyWith(halign: HAlign.center, valign: VAlign.middle, alignPoint: () => const Vec3(0, 0, 0)).layout();
    expect(mc.anchor, Vec2.zero);
    expect(mc.lines.single.origin.y, -1);
    final fit = base.copyWith(halign: HAlign.fit, alignPoint: () => const Vec3(30, 0, 0)).layout();
    expect(fit.lines.single.width, closeTo(20, 1e-9));
  });

  test('text outline rotates with the text', () {
    const t = TextEntity(TextProps(insertion: Vec3(0, 0, 0), height: 1, value: 'W', rotation: math.pi / 2));
    final b = t.bbox;
    expect(b.maxY, closeTo(TextMetrics.width('W', 1), 1e-9));
    expect(b.minX, closeTo(-1, 1e-9));
  });

  test('mirroring keeps text readable', () {
    const t = TextEntity(TextProps(insertion: Vec3(10, 0, 0), height: 1, value: 'AB'));
    final m = t.transform(Matrix3.mirror(Vec2.zero, const Vec2(0, 1))) as TextEntity;
    expect(m.props.rotation, closeTo(0, 1e-12));
    expect(m.props.halign, HAlign.right);
    expect(m.layout.toWorld(m.layout.lines.single.origin).x, closeTo(-10 - TextMetrics.width('AB', 1), 1e-9));
  });

  test('mtext wraps to width and honours attachment', () {
    const m = MTextEntity(insertion: Vec3(0, 0, 0), text: 'aaaa bbbb cccc', height: 1, width: 4, attachment: 5);
    final l = m.layout;
    expect(l.lines.length, 3);
    expect(l.localBox.minX, closeTo(-2, 1e-12));
    final totalH = 1 + 2 * 5 / 3;
    expect(l.localBox.maxY, closeTo(totalH / 2, 1e-12));
  });

  test('insert render parts hide variable attdefs and show attributes', () {
    final d = Drawing.create();
    final rec = d.transaction((tx) => tx.putRecord(const BlockRecord(name: 'B')));
    d.transaction((tx) {
      tx.putBlock(BlockDef(name: 'B', recordHandle: rec.handle, beginHandle: d.handles.next(), endHandle: d.handles.next()));
      tx.add(const AttDefEntity(TextProps(insertion: Vec3.zero, value: 'x'), tag: 'VAR'), owner: rec.handle);
      tx.add(const AttDefEntity(TextProps(insertion: Vec3.zero, value: 'K'), tag: 'CONST', flags: AttFlags.constant), owner: rec.handle);
    });
    final ins = d.transaction((tx) => tx.add(InsertEntity('B', const Vec3(1, 1, 0), attributes: const [
          AttribEntity(TextProps(insertion: Vec3(1, 1, 0), value: 'v'), tag: 'VAR'),
        ])));
    final parts = d.renderParts(ins);
    expect(parts.map((p) => p is TextLikeEntity ? p.displayText : '?'), ['K', 'v']);
    expect(ins.attributes.single.owner, ins.handle);
    final moved = ins.transform(Matrix3.translation(const Vec2(5, 0)));
    expect(moved.attributes.single.props.insertion.x, 6);
  });
}
