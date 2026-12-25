import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

/// Compiles the vendored Lua 5.4 sources into a shared library that is
/// bundled as a native asset for `package:rover_lua/src/ffi/lua_bindings.dart`.
void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    const srcDir = 'third_party/lua-5.4.7/src';
    final sources = Directory.fromUri(input.packageRoot.resolve('$srcDir/'))
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .where((n) => n.endsWith('.c'))
        .map((n) => '$srcDir/$n')
        .toList()
      ..sort();
    final os = input.config.code.targetOS;
    await CBuilder.library(
      name: 'lua54',
      assetName: 'src/ffi/lua_bindings.dart',
      sources: sources,
      includes: [srcDir],
      defines: {
        if (os == OS.macOS || os == OS.linux || os == OS.iOS || os == OS.android) 'LUA_USE_POSIX': null,
        if (os == OS.windows) 'LUA_BUILD_AS_DLL': null,
        'LUA_COMPAT_5_3': null,
      },
      libraries: [if (os == OS.linux || os == OS.android) 'm'],
    ).run(input: input, output: output);
  });
}
