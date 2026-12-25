import 'dart:typed_data';

import 'package:rover_document/rover_document.dart';

import 'reader.dart';
import 'writer.dart';

/// DXF import/export provider.
class DxfProvider implements ImportExportProvider {
  final DxfVersion version;
  const DxfProvider({this.version = DxfVersion.r2013});

  @override
  String get name => 'AutoCAD DXF';
  @override
  List<String> get extensions => const ['dxf'];
  @override
  bool get canRead => true;
  @override
  bool get canWrite => true;
  @override
  Future<Drawing> read(Uint8List bytes) async => readDxf(bytes);
  @override
  Future<Uint8List> write(Drawing drawing) async => writeDxf(drawing, version: version);
}
