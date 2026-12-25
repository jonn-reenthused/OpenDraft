import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

const occtVersion = '8.0.2';

/// Locates a static OCCT build: `OCCT_DIR`, else the cache written by
/// `tools/build_occt.sh`.
Directory? findOcct(CodeConfig code) {
  final env = Platform.environment['OCCT_DIR'];
  if (env != null && env.isNotEmpty) return Directory(env);
  final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
  if (home == null) return null;
  final os = switch (code.targetOS) { OS.macOS => 'darwin', OS.linux => 'linux', OS.windows => 'windows', _ => code.targetOS.name };
  final arch = switch (code.targetArchitecture) { Architecture.arm64 => 'arm64', Architecture.x64 => 'x86_64', _ => code.targetArchitecture.name };
  final dir = Directory('$home/.cache/opendraft/occt-$occtVersion-$os-$arch');
  return File('${dir.path}/.complete').existsSync() ? dir : null;
}

/// Builds `rover_occt`, the C shim with OpenCascade linked statically. When
/// no OCCT build is found the asset is skipped and `OcctKernel.available`
/// reports false at runtime.
void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final code = input.config.code;
    final occt = findOcct(code);
    if (occt == null) {
      stderr.writeln('rover_occt: OpenCascade not found (run tools/build_occt.sh or set OCCT_DIR); 3D kernel disabled.');
      return;
    }
    final libDir = Directory('${occt.path}/lib');
    final ext = code.targetOS == OS.windows ? '.lib' : '.a';
    final libs = [
      for (final f in libDir.listSync().whereType<File>())
        if (f.path.endsWith(ext)) f.uri.pathSegments.last.replaceFirst(RegExp(r'^lib'), '').replaceFirst(ext, '')
    ]..sort();
    final linux = code.targetOS == OS.linux;
    await CBuilder.library(
      name: 'rover_occt',
      assetName: 'src/bindings.dart',
      sources: ['src/rover_occt.cpp'],
      includes: ['src', '${occt.path}/include/opencascade'],
      language: Language.cpp,
      std: 'c++17',
      libraryDirectories: [libDir.path],
      // GNU ld needs a group for the circular dependencies between toolkits.
      libraries: linux ? const [] : libs,
      flags: [
        if (linux) ...['-Wl,--start-group', for (final l in libs) '-l$l', '-Wl,--end-group', '-lpthread', '-ldl'],
        if (code.targetOS == OS.macOS) ...['-Wl,-dead_strip', '-Wl,-x'],
        if (linux) '-Wl,--gc-sections',
      ],
      defines: const {'OCCT_NO_DEPRECATED': null},
    ).run(input: input, output: output);
    output.dependencies.add(File('${occt.path}/.complete').uri);
  });
}
