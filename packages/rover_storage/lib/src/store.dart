import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rover_document/rover_document.dart';
import 'package:rover_dxf/rover_dxf.dart';

import 'dwg.dart';

/// Metadata about a stored drawing.
class DrawingInfo {
  final String id;
  final String name;
  final DateTime modified;
  final int size;
  const DrawingInfo(this.id, this.name, this.modified, this.size);
}

/// A place drawings are stored: the local file system now, cloud later.
abstract interface class DrawingStore {
  String get name;
  Future<Drawing> open(String id);
  Future<void> save(String id, Drawing drawing);
  Future<List<DrawingInfo>> list(String folder);

  /// Emits when the drawing at [id] changes outside this app (e.g. an xref
  /// edited by a teammate).
  Stream<void> watch(String id);
}

/// The default format registry: DXF, plus DWG when an ODA File Converter
/// is installed.
FormatRegistry defaultFormats({String? odaConverter}) {
  final r = FormatRegistry()..register(const DxfProvider());
  final oda = odaConverter ?? DwgProvider.findConverter();
  if (oda != null && oda.isNotEmpty) r.register(DwgProvider(oda));
  return r;
}

/// Stores drawings as files; ids are absolute paths.
class LocalFileStore implements DrawingStore {
  final FormatRegistry formats;
  LocalFileStore([FormatRegistry? formats]) : formats = formats ?? defaultFormats();

  @override
  String get name => 'Local files';

  ImportExportProvider _provider(String path, {required bool write}) {
    final prov = formats.forExtension(p.extension(path));
    if (prov == null || (write ? !prov.canWrite : !prov.canRead)) {
      throw UnsupportedError('Unsupported file type: ${p.extension(path)}');
    }
    return prov;
  }

  @override
  Future<Drawing> open(String id) async => _provider(id, write: false).read(await File(id).readAsBytes());

  @override
  Future<void> save(String id, Drawing drawing) async {
    final bytes = await _provider(id, write: true).write(drawing);
    // Write atomically so a crash never leaves a truncated drawing. A
    // sandboxed app may have write access to the target file only, not
    // its directory, so the sibling temp file can be denied (EPERM);
    // fall back to a direct write then.
    try {
      final tmp = File('$id.rovertmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(id);
    } on FileSystemException {
      await File(id).writeAsBytes(bytes, flush: true);
    }
  }

  @override
  Future<List<DrawingInfo>> list(String folder) async {
    final dir = Directory(folder);
    if (!await dir.exists()) return const [];
    final out = <DrawingInfo>[];
    await for (final e in dir.list()) {
      if (e is File && formats.forExtension(p.extension(e.path)) != null) {
        final st = await e.stat();
        out.add(DrawingInfo(e.path, p.basename(e.path), st.modified, st.size));
      }
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  @override
  Stream<void> watch(String id) =>
      File(id).parent.watch().where((e) => p.equals(e.path, id)).map((_) {});
}
