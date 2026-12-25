import 'dart:io';
import 'dart:typed_data';

import 'plot.dart';

final List<int> _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc32(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

/// Encodes [img] as an RGBA PNG.
Uint8List encodePng(RgbaImage img, {double alpha = 1}) {
  final raw = BytesBuilder(copy: false);
  final row = img.width * 4;
  for (var y = 0; y < img.height; y++) {
    raw.addByte(0);
    if (alpha >= 1) {
      raw.add(Uint8List.sublistView(img.rgba, y * row, (y + 1) * row));
    } else {
      final r = Uint8List.fromList(img.rgba.sublist(y * row, (y + 1) * row));
      for (var i = 3; i < r.length; i += 4) {
        r[i] = (r[i] * alpha).round();
      }
      raw.add(r);
    }
  }
  final out = BytesBuilder();
  void chunk(String type, List<int> data) {
    final t = type.codeUnits;
    out
      ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
      ..add(t)
      ..add(data)
      ..add((ByteData(4)..setUint32(0, _crc32([...t, ...data]))).buffer.asUint8List());
  }

  out.add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdr = ByteData(13)
    ..setUint32(0, img.width)
    ..setUint32(4, img.height)
    ..setUint8(8, 8)
    ..setUint8(9, 6);
  chunk('IHDR', ihdr.buffer.asUint8List());
  chunk('IDAT', ZLibEncoder(level: 6).convert(raw.takeBytes()));
  chunk('IEND', const []);
  return out.toBytes();
}
