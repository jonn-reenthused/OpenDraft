import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';
import 'package:test/test.dart';

void main() {
  late Drawing d;
  setUp(() => d = Drawing.create());

  test('savedCamera of a fresh drawing is the plan view over the limits', () {
    final c = d.savedCamera!;
    expect(c.isPlan, isTrue);
    // The standard *Active VPORT centers on the A3 limits (210 x 148.5).
    expect(c.target.xy, const Vec2(210, 148.5));
    expect(c.height, 297);
  });

  test('savedCamera round-trips a 3D camera through the VPORT record', () {
    final cam = Camera3(
        target: const Vec3(10, 20, 30),
        direction: const Vec3(1, 1, 1).normalized,
        height: 250,
        perspective: true,
        lens: 35);
    d.savedCamera = cam;
    final got = d.savedCamera!;
    expect(got.direction.dot(cam.direction), closeTo(1, 1e-9));
    expect(got.target, cam.target);
    expect(got.height, 250);
    expect(got.perspective, isTrue);
    expect(got.lens, 35);
  });

  test('savedCamera preserves a twisted up vector', () {
    // SW-iso-ish direction with a rolled camera.
    final dir = const Vec3(1, 1, 0.7).normalized;
    final up = Matrix4.rotation(dir, math.pi / 3).transformVector(SavedView.naturalUp(dir));
    d.savedCamera = Camera3(direction: dir, up: up, height: 50);
    final got = d.savedCamera!;
    expect(got.up.normalized.dot(up.normalized), closeTo(1, 1e-6), reason: 'twist reproduces the up vector');
  });

  test('savedCamera null writes a plan view', () {
    d.savedCamera = Camera3(direction: const Vec3(1, 1, 1).normalized);
    d.savedCamera = null;
    expect(d.savedCamera!.isPlan, isTrue);
  });

  test('putSavedView stores and restores a named view', () {
    final cam = Camera3(
        target: const Vec3(5, 5, 5), direction: -Vec3.unitY, height: 80, lens: 60);
    d.transaction((tx) => d.putSavedView(tx, 'FRONT', cam));
    final got = d.savedView('front')!;
    expect(got.direction.dot(cam.direction), closeTo(1, 1e-9));
    expect(got.target, cam.target);
    expect(d.savedViews.map((v) => v.$1), ['FRONT']);
    // Replacing the name updates the same record.
    d.transaction((tx) => d.putSavedView(tx, 'Front', cam.copyWith(height: 99)));
    expect(d.savedView('FRONT')!.height, 99);
    expect(d.savedViews.length, 1);
    // Undo removes it again.
    d.undo();
    d.undo();
    expect(d.savedView('FRONT'), isNull);
  });
}
