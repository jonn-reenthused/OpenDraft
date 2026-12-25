import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:rover_render/rover_render.dart';
import 'package:rover_occt/rover_occt.dart';
import 'package:opendraft/main.dart';
import 'package:opendraft/src/app_state.dart';

void main() {
  // BOX, SUBTRACT, ALIGN and FILLETEDGE need the OpenCascade kernel, which
  // isn't built on Windows CI.
  final noKernel = !OcctKernel.available;
  for (final (in3d, asBlock) in [(false, false), (true, false), (false, true), (true, true)]) {
    testWidgets('move a box ${asBlock ? 'block' : 'solid'} with the mouse (${in3d ? '3D' : 'plan'})', (tester) async {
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

      await type('BOX');
      await type('0,0');
      await type('40,30');
      await type('20');
      if (asBlock) {
        for (final t in ['BLOCK', 'CRATE', '0,0', 'L', '', 'Convert']) {
          await type(t);
        }
      }
      doc.view.zoomExtents();
      doc.view.zoomScale(0.4);
      if (in3d) doc.view.setNamedView(NamedView.swIso);
      await tester.pump();
      final vp = tester.getTopLeft(find.byType(CadViewport));
      Offset onScreen(Vec3 w) {
        final v = doc.view.view;
        return vp + (v is ProjectedViewTransform ? v.project(w) : v.worldToScreen(w.xy));
      }

      Future<void> clickAt(Offset at, {int buttons = kPrimaryMouseButton}) async {
        final g = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: buttons);
        await g.addPointer(location: at);
        await g.moveTo(at);
        await tester.pump();
        await g.down(at);
        await tester.pump();
        await g.up();
        await tester.pump();
        await g.removePointer();
      }

      await type('MOVE');
      // Plan: click inside the box's footprint; 3D: click its top face.
      await clickAt(onScreen(in3d ? const Vec3(20, 15, 20) : const Vec3(20, 15, 0)));
      // Right-click on empty canvas acts as Enter.
      await clickAt(vp + const Offset(150, 450), buttons: kSecondaryMouseButton);
      await clickAt(onScreen(const Vec3(0, 0, 0)));
      await clickAt(onScreen(const Vec3(10, 5, 0)));
      final s = doc.drawing.modelSpaceEntities.single;
      final box = s is InsertEntity ? doc.drawing.bboxOf(s) : BBox2(s.bbox3.min.x, s.bbox3.min.y, s.bbox3.max.x, s.bbox3.max.y);
      expect(box.minX, closeTo(10, 1));
    }, skip: noKernel);
  }

  testWidgets('subtract overlapping boxes: each stacked click picks a different solid', (tester) async {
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

    await type('BOX');
    await type('0,0');
    await type('40,30');
    await type('20');
    await type('BOX');
    await type('10,10');
    await type('30,25');
    await type('15');
    doc.view.zoomExtents();
    doc.view.zoomScale(0.5);
    await tester.pump();
    final vp = tester.getTopLeft(find.byType(CadViewport));
    Offset onScreen(Vec2 w) => vp + doc.view.view.worldToScreen(w);
    Future<void> clickAt(Offset at, {int buttons = kPrimaryMouseButton}) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: buttons);
      await g.addPointer(location: at);
      await g.moveTo(at);
      await tester.pump();
      await g.down(at);
      await tester.pump();
      await g.up();
      await tester.pump();
      await g.removePointer();
    }

    await type('SUBTRACT');
    // First set: click inside the big box's footprint only, then Enter.
    await clickAt(onScreen(const Vec2(35, 5)));
    await clickAt(vp + const Offset(150, 450), buttons: kSecondaryMouseButton);
    // Second set: click inside the overlap; it must hit the small box,
    // not re-pick the big one.
    await clickAt(onScreen(const Vec2(20, 20)));
    await clickAt(vp + const Offset(150, 450), buttons: kSecondaryMouseButton);
    final solids =
        doc.drawing.modelSpaceEntities.whereType<Solid3dEntity>().where((e) => !e.common.invisible).toList();
    expect(solids, hasLength(1));
    final b = solids.single.bbox3;
    expect(b.max.x - b.min.x, closeTo(40, 1e-6), reason: 'big box minus small box');
  }, skip: noKernel);

  testWidgets('align a box face to another box face (3D)', (tester) async {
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

    await type('BOX');
    await type('0,0');
    await type('40,30');
    await type('20');
    await type('BOX');
    await type('50,0');
    await type('60,10');
    await type('10');
    doc.view.zoomExtents();
    doc.view.setNamedView(NamedView.swIso);
    await tester.pump();
    final vp = tester.getTopLeft(find.byType(CadViewport));
    Offset onScreen(Vec3 w) => vp + (doc.view.view as ProjectedViewTransform).project(w);
    Future<void> clickAt(Offset at, {int buttons = kPrimaryMouseButton}) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: buttons);
      await g.addPointer(location: at);
      await g.moveTo(at);
      await tester.pump();
      await g.down(at);
      await tester.pump();
      await g.up();
      await tester.pump();
      await g.removePointer();
    }

    await type('ALIGN');
    // Select the small box (click its top face), Enter.
    await clickAt(onScreen(const Vec3(55, 5, 10)));
    await clickAt(vp + const Offset(150, 450), buttons: kSecondaryMouseButton);
    // Source feature: the small box's top face.
    await clickAt(onScreen(const Vec3(55, 5, 10)));
    // Target feature: the big box's top face -> small box flips onto it.
    await clickAt(onScreen(const Vec3(20, 15, 20)));
    await tester.pump();
    final small = doc.drawing.modelSpaceEntities.whereType<Solid3dEntity>().last;
    expect(small.bbox3.min.z, closeTo(20, 1e-6), reason: 'mated face sits on the big box top');
    expect(small.bbox3.min.x, closeTo(15, 1e-6));
    expect(small.bbox3.min.y, closeTo(10, 1e-6));
  }, skip: noKernel);

  testWidgets('fillet a box edge by clicking it in a 3D view', (tester) async {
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

    await type('BOX');
    await type('0,0');
    await type('40,30');
    await type('20');
    doc.view.zoomExtents();
    doc.view.setNamedView(NamedView.swIso);
    await tester.pump();
    final vp = tester.getTopLeft(find.byType(CadViewport));
    Offset onScreen(Vec3 w) => vp + (doc.view.view as ProjectedViewTransform).project(w);
    Future<void> clickAt(Offset at, {int buttons = kPrimaryMouseButton}) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: buttons);
      await g.addPointer(location: at);
      await g.moveTo(at);
      await tester.pump();
      await g.down(at);
      await tester.pump();
      await g.up();
      await tester.pump();
      await g.removePointer();
    }

    await type('FILLETEDGE');
    // Click the midpoint of the box's front-top edge ((0,0,20)-(40,0,20)).
    await clickAt(onScreen(const Vec3(20, 0, 20)));
    // A bare number at the edge prompt sets the radius (no R keyword needed).
    await type('2');
    // Right-click ends edge selection and applies the fillet.
    await clickAt(vp + const Offset(150, 450), buttons: kSecondaryMouseButton);
    await tester.pump();
    expect(doc.session.history.any((l) => l.contains('filleted')), isTrue,
        reason: 'a visible solid edge resolves from the click ray');
    final solid = doc.drawing.modelSpaceEntities
        .whereType<Solid3dEntity>()
        .where((e) => !e.common.invisible)
        .single;
    expect(solid.localMesh.triangleCount, greaterThan(12), reason: 'fillet adds faces');
  }, skip: noKernel);

  testWidgets('features panel lists, selects, deletes features', (tester) async {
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

    await type('BOX');
    await type('0,0');
    await type('10,10');
    await type('10');
    await type('CYLINDER');
    await type('5,5');
    await type('2');
    await type('20');
    await type('SUBTRACT');
    await type('0,0.01');
    await type('');
    await type('7,5');
    await type('');
    await tester.pump(const Duration(milliseconds: 100));
    // Features tab lists box, cylinder (consumed), subtract.
    await tester.tap(find.byKey(const Key('featuresTab')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Subtract'), findsOneWidget);
    expect(find.textContaining('consumed'), findsNWidgets(2));
    // Tap the result tile -> selects the entity.
    await tester.tap(find.byKey(Key('feat_${doc.drawing.modelSpaceEntities
        .whereType<Solid3dEntity>()
        .where((e) => !e.common.invisible)
        .single
        .handle
        .hex}')));
    await tester.pump();
    expect(doc.session.selection, hasLength(1));
    // Delete the feature -> consumed sources reappear.
    await tester.tap(find.byTooltip('Delete feature').last);
    await tester.pump();
    expect(
        doc.drawing.modelSpaceEntities
            .whereType<Solid3dEntity>()
            .where((e) => !e.common.invisible),
        hasLength(2));
  }, skip: noKernel);
}
