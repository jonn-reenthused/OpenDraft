import 'package:flutter_gpu_shaders/build.dart';
import 'package:hooks/hooks.dart';

/// Compiles the Flutter GPU shaders for the 3D viewport.
void main(List<String> args) async {
  await build(args, (input, output) async {
    await buildShaderBundleJson(buildInput: input, buildOutput: output, manifestFileName: 'rover3d.shaderbundle.json');
  });
}
