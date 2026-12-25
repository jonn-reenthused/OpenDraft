// ACIS text ("SAT") de/obfuscation used by DXF 3DSOLID/BODY/REGION/SURFACE
// entities in files before R2013 (later versions store binary SAB in
// AcDsData instead). The cipher maps each byte through a small table, with
// all other bytes XOR 0x5F; a decoded 'A' is written as '^' + a padding space.

import 'package:rover_document/rover_document.dart' show RawTag;

/// Decodes one obfuscated SAT text line.
String acisDecodeLine(String text) {
  final b = StringBuffer();
  var skip = false;
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (skip) {
      skip = false;
      if (c == 0x20) continue; // padding after a decoded 'A'
    }
    if (c == 0x20) {
      b.write(' ');
    } else if (c >= 0x41 && c <= 0x5E) {
      // 'A'..'^' decode reversed: '^'->'A', ']'->'B', ..., 'A'->'^'.
      b.writeCharCode(0x41 + (0x5E - c));
      skip = c == 0x5E;
    } else if (c == 0x5F) {
      b.write('@');
    } else if (c == 0x40) {
      b.write('_');
    } else {
      b.writeCharCode(c ^ 0x5F);
    }
  }
  return b.toString();
}

/// Encodes one SAT text line into the obfuscated form.
String acisEncodeLine(String text) {
  final b = StringBuffer();
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c == 0x20) {
      b.write(' ');
    } else if (c == 0x40) {
      b.write('_');
    } else if (c == 0x5F) {
      b.write('@');
    } else if (c >= 0x41 && c <= 0x5E) {
      b.writeCharCode(0x5E - (c - 0x41));
      if (c == 0x41) b.write(' '); // padding after '^'
    } else {
      b.writeCharCode(c ^ 0x5F);
    }
  }
  return b.toString();
}

/// Joins entity tags (code 1 starts a line, code 3 continues it) and decodes
/// them into SAT text lines.
List<String> acisLinesFromTags(Iterable<RawTag> tags) {
  final lines = <String>[];
  for (final t in tags) {
    if (t.code == 1) {
      lines.add(acisDecodeLine(t.value));
    } else if (t.code == 3 && lines.isNotEmpty) {
      lines[lines.length - 1] += acisDecodeLine(t.value);
    }
  }
  return lines;
}

/// Encodes SAT text into entity tags: code 1 per line, code 3 for any
/// continuation past 255 characters.
List<RawTag> acisTagsFromLines(Iterable<String> lines) {
  final tags = <RawTag>[];
  for (final line in lines) {
    var enc = acisEncodeLine(line.trimRight().replaceAll('\n', ''));
    tags.add(RawTag(1, enc.length > 255 ? enc.substring(0, 255) : enc));
    enc = enc.length > 255 ? enc.substring(255) : '';
    while (enc.isNotEmpty) {
      tags.add(RawTag(3, enc.length > 255 ? enc.substring(0, 255) : enc));
      enc = enc.length > 255 ? enc.substring(255) : '';
    }
  }
  return tags;
}
