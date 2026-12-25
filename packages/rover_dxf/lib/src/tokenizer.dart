import 'dart:convert';
import 'dart:typed_data';

import 'package:rover_document/rover_document.dart';

import 'codes.dart';

class DxfFormatException implements Exception {
  final String message;
  final int? line;
  DxfFormatException(this.message, [this.line]);
  @override
  String toString() => 'DxfFormatException: $message${line != null ? ' (line $line)' : ''}';
}

const _binarySentinel = 'AutoCAD Binary DXF\r\n\x1a\x00';

bool _isBinary(Uint8List b) {
  if (b.length < 22) return false;
  for (var i = 0; i < 22; i++) {
    if (b[i] != _binarySentinel.codeUnitAt(i)) return false;
  }
  return true;
}

/// Decodes DXF text. Files from AutoCAD 2007 (AC1021) onward are UTF-8;
/// older files use the `$DWGCODEPAGE` (decoded here as Windows-1252/Latin-1).
String decodeDxfText(Uint8List bytes) {
  var start = 0;
  if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) start = 3;
  final body = Uint8List.sublistView(bytes, start);
  // Peek at $ACADVER to pick the encoding.
  final head = latin1.decode(Uint8List.sublistView(body, 0, body.length < 4096 ? body.length : 4096));
  final m = RegExp(r'\$ACADVER\s*\r?\n\s*1\s*\r?\n\s*(AC\d{4})').firstMatch(head);
  final ver = m?.group(1);
  if (ver == null || ver.compareTo('AC1021') >= 0) {
    try {
      return utf8.decode(body);
    } on FormatException {
      return latin1.decode(body);
    }
  }
  return latin1.decode(body);
}

/// Tokenizes ASCII or binary DXF content into group code/value pairs.
List<RawTag> tokenizeDxf(Uint8List bytes) {
  if (_isBinary(bytes)) return _tokenizeBinary(bytes);
  return tokenizeDxfString(decodeDxfText(bytes));
}

List<RawTag> tokenizeDxfString(String text) {
  final lines = const LineSplitter().convert(text);
  final out = <RawTag>[];
  var i = 0;
  while (i + 1 < lines.length) {
    final codeStr = lines[i].trim();
    if (codeStr.isEmpty && i == lines.length - 2) break;
    final code = int.tryParse(codeStr);
    if (code == null) throw DxfFormatException('Invalid group code "$codeStr"', i + 1);
    final raw = lines[i + 1];
    final keepRaw = code == 1 || code == 3 || code == 1000 || (code >= 300 && code <= 309);
    final value = keepRaw ? raw : raw.trim();
    out.add(RawTag(code, value));
    i += 2;
    if (code == 0 && value == 'EOF') break;
  }
  return out;
}

List<RawTag> _tokenizeBinary(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  var pos = 22;
  final out = <RawTag>[];
  // R12 binary files use 1-byte codes (255 escapes to 2-byte); R13+ use 2-byte.
  // Detect: the first tag is (0, "SECTION"); with 2-byte codes byte[23] is 0.
  final twoByte = bytes.length > 23 && bytes[23] == 0;
  String readString() {
    final start = pos;
    while (pos < bytes.length && bytes[pos] != 0) {
      pos++;
    }
    final s = utf8.decode(Uint8List.sublistView(bytes, start, pos), allowMalformed: true);
    pos++;
    return s;
  }

  while (pos < bytes.length) {
    int code;
    if (twoByte) {
      code = data.getUint16(pos, Endian.little);
      pos += 2;
    } else {
      code = bytes[pos++];
      if (code == 255) {
        code = data.getUint16(pos, Endian.little);
        pos += 2;
      }
    }
    final String value;
    switch (groupValueType(code)) {
      case GroupValueType.double:
        value = _fmtDouble(data.getFloat64(pos, Endian.little));
        pos += 8;
      case GroupValueType.int16:
        value = '${data.getInt16(pos, Endian.little)}';
        pos += 2;
      case GroupValueType.int32:
        value = '${data.getInt32(pos, Endian.little)}';
        pos += 4;
      case GroupValueType.int64:
        value = '${data.getInt64(pos, Endian.little)}';
        pos += 8;
      case GroupValueType.boolean:
        value = '${bytes[pos]}';
        pos += 1;
      case GroupValueType.binary:
        final n = bytes[pos++];
        value = [
          for (var k = 0; k < n; k++) bytes[pos + k].toRadixString(16).padLeft(2, '0').toUpperCase()
        ].join();
        pos += n;
      case GroupValueType.string || GroupValueType.handle:
        value = readString();
    }
    out.add(RawTag(code, value));
    if (code == 0 && value == 'EOF') break;
  }
  return out;
}

String _fmtDouble(double v) => v.toString();
