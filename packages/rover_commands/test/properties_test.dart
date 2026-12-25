import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:test/test.dart';

void main() {
  late Drawing d;
  late CommandSession s;
  setUp(() {
    d = Drawing.create();
    s = CommandSession(d, registry: createDefaultRegistry())..settings.osnap = false;
  });

  test('current color, linetype, and lineweight apply to new objects', () async {
    await s.script(['COLOR', '1']);
    await s.script(['LINETYPE', 'S', 'hidden', '']);
    await s.script(['LWEIGHT', '0.31']);
    await s.script(['LINE', '0,0', '1,1', '']);
    final l = d.modelSpaceEntities.single;
    expect(l.color, AcColor.red);
    expect(l.common.linetype, 'HIDDEN');
    expect(l.common.lineweight, 30);
    await s.script(['U', 'U', 'U']);
    await s.script(['LINE', '0,0', '1,1', '']);
    expect(d.modelSpaceEntities.last.common.linetype, 'ByLayer');
  });

  test('LTSCALE and LINETYPE load', () async {
    await s.script(['LTSCALE', '2.5']);
    expect(d.header.ltscale, 2.5);
    d.transaction((tx) => tx.removeRecord(TableType.ltype, 'DASHED'));
    await s.script(['LT', 'L', 'dashed,bogus', '']);
    expect(d.linetype('DASHED'), isNotNull);
    expect(s.history, contains('Linetype "BOGUS" not found.'));
  });
}
