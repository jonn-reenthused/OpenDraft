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
  // BOX needs the OpenCascade kernel, which isn't built on Windows CI.
  final noKernel = !OcctKernel.available;

  testWidgets('draw on a UCS plane in a 3D view with mouse clicks', (tester) async {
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

    // UCS on the plane Z = 10, axes parallel to the world.
    await type('UCS');
    await type('0,0,10');
    await type('1,0,10');
    await type('0,1,10');
    expect(doc.session.ucs.origin.z, closeTo(10, 1e-9));

    doc.view.zoomExtents();
    doc.view.setNamedView(NamedView.swIso);
    await tester.pump();
    final vp = tester.getTopLeft(find.byType(CadViewport));
    Offset onScreen(Vec3 w) => vp + (doc.view.view as ProjectedViewTransform).project(w);
    Future<void> clickAt(Offset at) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
      await g.addPointer(location: at);
      await g.moveTo(at);
      await tester.pump();
      await g.down(at);
      await tester.pump();
      await g.up();
      await tester.pump();
      await g.removePointer();
    }

    await type('RECTANG');
    await clickAt(onScreen(const Vec3(0, 0, 10)));
    await clickAt(onScreen(const Vec3(30, 20, 10)));
    final rect = doc.drawing.modelSpaceEntities.whereType<LwPolylineEntity>().single;
    expect(rect.elevation, closeTo(10, 1e-6), reason: 'clicks land on the UCS plane');
    expect(rect.polyline.bbox.minX, closeTo(0, 1e-6));
    expect(rect.polyline.bbox.maxY, closeTo(20, 1e-6));
  });

  testWidgets('UCS Face on a solid, then PLAN follows the UCS', (tester) async {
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
    Future<void> clickAt(Offset at) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
      await g.addPointer(location: at);
      await g.moveTo(at);
      await tester.pump();
      await g.down(at);
      await tester.pump();
      await g.up();
      await tester.pump();
      await g.removePointer();
    }

    await type('UCS');
    await type('F');
    // The front (-Y) face of the box: normal points along -Y.
    await clickAt(onScreen(const Vec3(20, 0, 10)));
    await tester.pump();
    expect(doc.session.ucs.zAxis.y, closeTo(-1, 1e-6), reason: 'UCS Z is the face normal');
    expect(doc.session.ucs.origin.y, closeTo(0, 1e-6));

    // Typing coordinates in the new UCS: the point lands on the front face.
    await type('LINE');
    await type('5,5');
    await type('15,5');
    await type('');
    final line = doc.drawing.modelSpaceEntities.whereType<LineEntity>().single;
    expect(line.start.y, closeTo(0, 1e-6));
    expect(line.start.x, closeTo(25, 1e-6));
    expect(line.start.z, closeTo(15, 1e-6));
    expect(line.end.x, closeTo(35, 1e-6), reason: 'UCS X runs along the face');
    expect(line.end.z, closeTo(15, 1e-6));

    await type('PLAN');
    await tester.pump();
    // Plan view looks straight down the UCS Z axis.
    final cam = doc.view.camera;
    expect(cam, isNotNull, reason: 'PLAN of a tilted UCS shows a camera view');
    expect(cam!.direction.y, closeTo(-1, 1e-6));
  }, skip: noKernel);
}
