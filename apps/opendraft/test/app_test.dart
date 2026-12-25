import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rover_document/rover_document.dart';
import 'package:opendraft/main.dart';
import 'package:opendraft/src/app_state.dart';

void main() {
  testWidgets('app shell: command line drives drawing, layers panel updates', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const OpenDraftApp()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final doc = container.read(activeDocumentProvider)!;
    final input = find.byKey(const Key('commandInput'));
    expect(input, findsOneWidget);

    Future<void> type(String text) async {
      await tester.enterText(input, text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
    }

    for (final t in ['LAYER', 'M', 'Walls', '']) {
      await type(t);
    }
    for (final t in ['REC', '0,0', '400,250']) {
      await type(t);
    }
    for (final t in ['CIRCLE', '200,125', '80']) {
      await type(t);
    }
    for (final t in ['LINE', '0,125', '400,125', '']) {
      await type(t);
    }
    expect(doc.drawing.modelSpaceEntities.length, 3);
    expect(doc.drawing.modelSpaceEntities.every((e) => e.layer == 'Walls'), isTrue);
    expect(find.text('Walls'), findsWidgets);
    expect(doc.dirty, isTrue);

    // Toolbar button starts a command.
    await tester.tap(find.byKey(const Key('tool_CIRCLE')));
    await tester.pump();
    expect(doc.session.activeCommand?.name, 'CIRCLE');
    await doc.session.escape();
    doc.view.zoomExtents();
    await tester.pump();

    // Select everything to show grips and properties.
    doc.session.select(doc.drawing.modelSpaceEntities.map((e) => e.handle));
    await tester.pump();
    expect(find.textContaining('3 selected'), findsOneWidget);
    await expectLater(find.byType(OpenDraftApp), matchesGoldenFile('goldens/app_shell.png'));

    // Switch to the layout tab and back.
    await tester.tap(find.byKey(const Key('layout_Layout1')));
    await tester.pump();
    expect(doc.view.isPaper, isTrue);
    expect(find.textContaining('PAPER'), findsOneWidget);
    await tester.tap(find.byKey(const Key('layout_Model')));
    await tester.pump();
    expect(doc.view.isPaper, isFalse);
    doc.session.select(doc.drawing.modelSpaceEntities.map((e) => e.handle));
    await tester.pump();

    // The plot dialog offers the model and paper options.
    await tester.tap(find.byKey(const Key('tool_CIRCLE')));
    await tester.pump();
    await doc.session.escape();
    expect(container.read(registryProvider).lookup('PLOT'), isNotNull);

    // Undo through the command line.
    await type('U');
    expect(doc.drawing.modelSpaceEntities.length, 2);
    expect(doc.drawing.layer('Walls'), isNotNull);
  });

  testWidgets('properties panel edits entity dimensions', (tester) async {
    // Tall window: the properties ListView lazily builds only visible rows.
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const OpenDraftApp()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final doc = container.read(activeDocumentProvider)!;

    final input = find.byKey(const Key('commandInput'));
    Future<void> type(String text) async {
      await tester.enterText(input, text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
    }

    // Draw with typed dimensions, then edit them in the properties panel.
    await type('REC');
    await type('0,0');
    await type('D');
    await type('20');
    await type('10');
    await type('50,50');
    await type('CIRCLE');
    await type('30,30');
    await type('7');
    expect(doc.drawing.modelSpaceEntities, hasLength(2));

    final circle = doc.drawing.modelSpaceEntities.whereType<CircleEntity>().single;
    doc.session.select([circle.handle]);
    await tester.pump();

    Finder fieldInRow(String label) {
      final rows = find.widgetWithText(Row, label).evaluate();
      final row = rows.firstWhere((e) =>
          find.descendant(of: find.byWidget(e.widget), matching: find.byType(TextField)).evaluate().length == 1);
      return find.descendant(of: find.byWidget(row.widget), matching: find.byType(TextField));
    }

    // The panel lists editable geometry rows.
    expect(find.text('Radius'), findsOneWidget);
    expect(find.text('Diameter'), findsOneWidget);
    final radiusField = fieldInRow('Radius');
    await tester.enterText(radiusField, '12');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect((doc.drawing[circle.handle] as CircleEntity).radius, 12);

    // Diameter edits map back to the radius.
    final diameterField = fieldInRow('Diameter');
    await tester.enterText(diameterField, '6');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect((doc.drawing[circle.handle] as CircleEntity).radius, 3);

    // The rect was drawn with typed Dimensions (D → 20 × 10).
    final rect = doc.drawing.modelSpaceEntities.whereType<LwPolylineEntity>().single;
    expect(rect.bbox.width, closeTo(20, 1e-9));
    doc.session.clearSelection();
    doc.session.select([rect.handle]);
    await tester.pump();
    final elevField = fieldInRow('Elevation');
    expect(elevField, findsOneWidget);
    await tester.enterText(elevField, '4');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect((doc.drawing[rect.handle] as LwPolylineEntity).elevation, 4);

    // Multi-select same type: a differing value shows *VARIES* and edits all.
    await type('CIRCLE');
    await type('60,30');
    await type('9');
    final circles = doc.drawing.modelSpaceEntities.whereType<CircleEntity>().toList();
    expect(circles.length, 2);
    doc.session.clearSelection();
    doc.session.select(circles.map((c) => c.handle));
    await tester.pump();
    final varies = find.byWidgetPredicate(
        (w) => w is TextField && w.controller?.text == '' && w.decoration?.hintText == '*VARIES*');
    expect(varies, findsWidgets);
    await tester.enterText(fieldInRow('Radius'), '5');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(doc.drawing.modelSpaceEntities.whereType<CircleEntity>().map((c) => c.radius), everyElement(5));
  });

  testWidgets('arrow keys nudge the selection by the snap step', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const OpenDraftApp()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final doc = container.read(activeDocumentProvider)!;

    final input = find.byKey(const Key('commandInput'));
    Future<void> type(String text) async {
      await tester.enterText(input, text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
    }

    await type('LINE');
    await type('0,0');
    await type('10,0');
    await type('');
    final line = doc.drawing.modelSpaceEntities.whereType<LineEntity>().single;
    doc.session.settings.snapSpacing = 5;

    // The command field keeps focus; with nothing typed, arrows nudge.
    doc.session.clearSelection();
    doc.session.select([line.handle]);
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect((doc.drawing[line.handle] as LineEntity).start.x, 5);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect((doc.drawing[line.handle] as LineEntity).start.y, -5);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await tester.pump();
    expect((doc.drawing[line.handle] as LineEntity).start.z, 5);

    // With text typed, arrows keep their caret meaning.
    await tester.enterText(input, 'x');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect((doc.drawing[line.handle] as LineEntity).start.x, 5);
  });

  test('documents notifier: new, close keeps one document', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(documentsProvider.notifier);
    n.newDrawing();
    expect(c.read(documentsProvider).documents.length, 2);
    n.close(c.read(documentsProvider).current!);
    n.close(c.read(documentsProvider).current!);
    expect(c.read(documentsProvider).documents.length, 1);
    expect(c.read(activeDocumentProvider)!.drawing, isA<Drawing>());
  });
}
