import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_render/rover_render.dart';
import 'package:opendraft/main.dart';
import 'package:opendraft/src/app_state.dart';

void main() {
  testWidgets('MOVE driven by mouse clicks in the viewport', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const OpenDraftApp()));
    await tester.pump(const Duration(milliseconds: 100));
    final doc = container.read(activeDocumentProvider)!;
    final input = find.byKey(const Key('commandInput'));
    Future<void> type(String text) async {
      await tester.enterText(input, text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
    }

    await type('CIRCLE');
    await type('100,100');
    await type('50');
    doc.view.zoomExtents();
    await tester.pump();
    final vp = tester.getTopLeft(find.byType(CadViewport));
    Offset screen(Vec2 w) => vp + doc.view.view.worldToScreen(w);
    Future<void> click(Vec2 w, {int buttons = kPrimaryMouseButton}) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: buttons);
      await g.addPointer(location: screen(w));
      await g.moveTo(screen(w));
      await tester.pump();
      await g.down(screen(w));
      await tester.pump();
      await g.up();
      await tester.pump();
      await g.removePointer();
    }

    // Pick the circle, Enter (right-click), base point, destination.
    await type('MOVE');
    await click(const Vec2(150, 100));
    await click(const Vec2(150, 100), buttons: kSecondaryMouseButton);
    await click(const Vec2(100, 100));
    await click(const Vec2(130, 120));
    final c = doc.drawing.modelSpaceEntities.single as CircleEntity;
    expect(c.center.x, closeTo(130, 1));
  });
}
