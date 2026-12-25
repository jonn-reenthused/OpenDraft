import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// Golden comparisons tolerate this fraction of differing pixels.
///
/// Skia's raster pipeline produces small pixel differences between CPU
/// architectures (e.g. macOS NEON vs x86 SSE/AVX2) in shader stages such as
/// color filters, image sampling, and drawVertices, so goldens generated on
/// one platform can differ from CI-rendered output on another by a few
/// tenths of a percent. Anything larger is still a real failure.
const double kGoldenDiffTolerance = 0.005;

/// A [LocalFileComparator] that accepts golden diffs up to [tolerance] of
/// pixels (cross-platform raster noise) and fails beyond it, writing the
/// usual `test/failures/` diff images.
class TolerantGoldenComparator extends LocalFileComparator {
  TolerantGoldenComparator(super.testFile, {this.tolerance = kGoldenDiffTolerance});

  final double tolerance;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final result = await GoldenFileComparator.compareLists(imageBytes, await getGoldenBytes(golden));
    if (result.passed || result.diffPercent <= tolerance) {
      if (!result.passed) {
        debugPrint('Golden "$golden": accepting '
            '${(result.diffPercent * 100).toStringAsFixed(2)}% diff within '
            '${(tolerance * 100).toStringAsFixed(1)}% tolerance.');
      }
      result.dispose();
      return true;
    }
    final error = await generateFailureOutput(result, golden, basedir);
    result.dispose();
    throw FlutterError(error);
  }
}

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final inner = goldenFileComparator;
  if (inner is LocalFileComparator) {
    goldenFileComparator = TolerantGoldenComparator(inner.basedir.resolve('_tolerant_.dart'));
  }
  await testMain();
}
