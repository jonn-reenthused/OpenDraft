import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

void main() {
  late Drawing d;
  late CommandSession s;
  setUp(() {
    d = Drawing.create();
    s = CommandSession(d, registry: createDefaultRegistry())..settings.osnap = false;
  });

  test('TEXT creates successive lines and remembers height', () async {
    await s.script(['TEXT', '0,0', '5', '0', 'First line', 'Second line', '']);
    final t = d.modelSpaceEntities.whereType<TextEntity>().toList();
    expect(t.map((e) => e.props.value), ['First line', 'Second line']);
    expect(t[1].props.insertion.y, closeTo(-5 * 5 / 3, 1e-9));
    expect(d.header.getDouble(r'$TEXTSIZE'), 5);
  });

  test('TEXT justify MC uses the alignment point', () async {
    await s.script(['DT', 'J', 'MC', '10,10', '2', '45', 'Hello', '']);
    final t = d.modelSpaceEntities.whereType<TextEntity>().single;
    expect(t.props.halign, HAlign.center);
    expect(t.props.valign, VAlign.middle);
    expect(t.layout.anchor, const Vec2(10, 10));
  });

  test('MTEXT box width and attachment', () async {
    await s.script(['MTEXT', '0,10', 'J', 'TL', '50,0', r'One\PTwo']);
    final m = d.modelSpaceEntities.whereType<MTextEntity>().single;
    expect(m.width, 50);
    expect(m.insertion.xy, const Vec2(0, 10));
    expect(m.plainText, 'One\nTwo');
  });

  test('text is selectable inside its box and editable', () async {
    await s.script(['TEXT', '0,0', '10', '0', 'Wide', '']);
    s.pixelSize = 0.01;
    await s.script(['TEXTEDIT', '5,5', 'Changed', '']);
    expect(d.modelSpaceEntities.whereType<TextEntity>().single.props.value, 'Changed');
  });

  test('STYLE creates and sets a text style', () async {
    await s.script(['STYLE', 'Notes', 'arial.ttf', '0', '0.8']);
    expect(d.currentTextStyle, 'Notes');
    expect(d.textStyle('Notes').fontFamily, 'Arial');
    expect(d.textStyle('Notes').widthFactor, 0.8);
    await s.script(['TEXT', '0,0', '3', '0', 'x', '']);
    final t = d.modelSpaceEntities.whereType<TextEntity>().single;
    expect(t.props.style, 'Notes');
    expect(t.props.widthFactor, 0.8);
  });
}
