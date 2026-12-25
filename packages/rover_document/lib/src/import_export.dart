import 'dart:typed_data';

import 'drawing.dart';

/// A file format that can read and/or write drawings.
///
/// DXF ships with OpenDraft. A DWG provider can be added later (for example by
/// driving an external converter process) without linking GPL code.
abstract interface class ImportExportProvider {
  String get name;
  List<String> get extensions;
  bool get canRead;
  bool get canWrite;
  Future<Drawing> read(Uint8List bytes);
  Future<Uint8List> write(Drawing drawing);
}

/// Registry of available providers, keyed by file extension.
class FormatRegistry {
  final List<ImportExportProvider> _providers = [];

  void register(ImportExportProvider p) => _providers.add(p);
  List<ImportExportProvider> get providers => List.unmodifiable(_providers);

  ImportExportProvider? forExtension(String ext) {
    final e = ext.toLowerCase().replaceFirst('.', '');
    for (final p in _providers) {
      if (p.extensions.contains(e)) return p;
    }
    return null;
  }
}
