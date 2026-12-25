import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:rover_document/rover_document.dart';
import 'package:rover_dxf/rover_dxf.dart';

/// Reads and writes DWG by converting through an installed ODA File
/// Converter (a free tool from the Open Design Alliance).
class DwgProvider implements ImportExportProvider {
  /// Path of the `ODAFileConverter` executable.
  final String converter;

  /// DWG version written (e.g. `ACAD2018`).
  final String outputVersion;

  const DwgProvider(this.converter, {this.outputVersion = 'ACAD2018'});

  /// Finds the converter from `ODA_FILE_CONVERTER` or standard install paths.
  static String? findConverter({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    final explicit = env['ODA_FILE_CONVERTER'];
    if (explicit != null && File(explicit).existsSync()) return explicit;
    final candidates = <String>[
      if (Platform.isMacOS) '/Applications/ODAFileConverter.app/Contents/MacOS/ODAFileConverter',
      if (Platform.isLinux) ...['/usr/bin/ODAFileConverter', '/usr/local/bin/ODAFileConverter', '/opt/ODAFileConverter/ODAFileConverter'],
    ];
    if (Platform.isWindows) {
      for (final root in [env['ProgramFiles'], env['ProgramFiles(x86)']]) {
        final oda = root == null ? null : Directory(p.join(root, 'ODA'));
        if (oda == null || !oda.existsSync()) continue;
        for (final d in oda.listSync().whereType<Directory>()) {
          if (p.basename(d.path).toLowerCase().startsWith('odafileconverter')) candidates.add(p.join(d.path, 'ODAFileConverter.exe'));
        }
      }
    }
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  @override
  String get name => 'DWG (via ODA File Converter)';
  @override
  List<String> get extensions => const ['dwg'];
  @override
  bool get canRead => true;
  @override
  bool get canWrite => true;

  Future<Uint8List> _convert(Uint8List input, String inExt, String outType) async {
    final tmp = await Directory.systemTemp.createTemp('opendraft_oda');
    try {
      final inDir = await Directory(p.join(tmp.path, 'in')).create();
      final outDir = await Directory(p.join(tmp.path, 'out')).create();
      await File(p.join(inDir.path, 'drawing.$inExt')).writeAsBytes(input, flush: true);
      // ODAFileConverter <in> <out> <version> <DWG|DXF> <recurse> <audit> [filter]
      final r = await Process.run(converter, [inDir.path, outDir.path, outputVersion, outType, '0', '1', '*.${inExt.toUpperCase()}']);
      final out = File(p.join(outDir.path, 'drawing.${outType.toLowerCase()}'));
      if (!await out.exists()) {
        throw FormatException('ODA File Converter failed (exit ${r.exitCode}): ${'${r.stderr}'.trim()}');
      }
      return await out.readAsBytes();
    } finally {
      await tmp.delete(recursive: true);
    }
  }

  @override
  Future<Drawing> read(Uint8List bytes) async => readDxf(await _convert(bytes, 'dwg', 'DXF'));

  @override
  Future<Uint8List> write(Drawing drawing) => _convert(writeDxf(drawing), 'dxf', 'DWG');
}
