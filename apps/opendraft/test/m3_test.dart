import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_constraints/rover_constraints.dart';
import 'package:rover_document/rover_document.dart';
import 'package:opendraft/main.dart';
import 'package:opendraft/src/app_state.dart';
import 'package:rover_render/rover_render.dart';

void main() {
  testWidgets('constraints and dynamic block grips render in the app', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const OpenDraftApp()));
    await tester.pump();
    final doc = container.read(activeDocumentProvider)!;
    final s = doc.session..pixelSize = 0.5;
    await s.script(['REC', '0,0', '400,200', 'AUTOCONSTRAIN', 'ALL', '', 'DCHORIZONTAL', '0,0', '400,0', '200,-40', '400']);
    expect(doc.drawing.constraintSet.constraints, hasLength(5));
    // A dynamic block next to it.
    await s.script(['LINE', '600,0', '900,0', '', 'BLOCK', 'BAR', '600,0', 'L', '', 'Convert']);
    await s.script(['BEDIT', 'BAR', 'BPARAMETER', 'Linear', 'Len', '600,0', '900,0', 'None',
      'BACTION', 'Len', 'Stretch', '850,-20', '950,20', 'C', '850,-20', '950,20', '', 'BCLOSE']);
    final ins = doc.drawing.modelSpaceEntities.whereType<InsertEntity>().single;
    expect(doc.drawing.isDynamic(ins), isTrue);
    s.select([ins.handle]);
    doc.view.zoomExtents();
    await tester.pump();
    expect(dynamicGrips(doc.drawing, ins), hasLength(1));
    await expectLater(find.byType(CadViewport), matchesGoldenFile('goldens/m3_viewport.png'));
  });
}
