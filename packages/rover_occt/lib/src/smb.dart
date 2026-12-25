// ASM binary stream reader ('ASM BinaryFile8' / 'ASM BinaryFile4') — the
// format Fusion stores B-reps as inside `.f3d` archives
// (`Breps.BlobParts/*.smb`; `.smbh` additionally carries rollback history).
// Decodes the tagged token stream into [SatRecord]s so the ACIS subset path
// ([SatFile.toShapeIr]) can build shapes from Fusion's own kernel data.
// Layout per the ASM/ACIS stream specification (cadmpeg docs): one-byte
// tags frame typed fields; records end at the 0x11 terminator.
import 'dart:convert';
import 'dart:typed_data';

import 'sat.dart';

sealed class _Tok {}

final class _Num extends _Tok {
  final double v;
  _Num(this.v);
}

final class _Ref extends _Tok {
  final int v;
  _Ref(this.v);
}

final class _Bool extends _Tok {
  final bool v;
  _Bool(this.v);
}

final class _Vec extends _Tok {
  final List<double> v;
  _Vec(this.v);
}

final class _Str extends _Tok {
  final String s;
  _Str(this.s);
}

final class _Ident extends _Tok {
  final bool leaf; // 0x0D leaf vs 0x0E base-class token
  final String s;
  _Ident(this.leaf, this.s);
}

final class _Open extends _Tok {}

final class _Close extends _Tok {}

final class _Term extends _Tok {}

final class _Cursor {
  final Uint8List d;
  final ByteData r;
  final int refSize;
  int pos;
  _Cursor(this.d, this.pos)
      : r = ByteData.sublistView(d),
        refSize = d[14] == 0x38 ? 8 : 4; // magic[14]: '8' or '4'

  _Tok? read() {
    if (pos >= d.length) return null;
    final t = d[pos++];
    int intRef() {
      final v = refSize == 8 ? r.getInt64(pos, Endian.little) : r.getInt32(pos, Endian.little);
      pos += refSize;
      return v;
    }

    switch (t) {
      case 0x02:
        return _Num(d[pos++].toDouble());
      case 0x03:
        pos += 2;
        return _Num(r.getInt16(pos - 2, Endian.little).toDouble());
      case 0x04:
        return _Num(intRef().toDouble());
      case 0x05:
        pos += 4;
        return _Num(r.getFloat32(pos - 4, Endian.little).toDouble());
      case 0x06:
        pos += 8;
        return _Num(r.getFloat64(pos - 8, Endian.little));
      case 0x07:
      case 0x08:
      case 0x09:
      case 0x12:
        final w = switch (t) {
          0x07 => () {
              final v = d[pos];
              pos += 1;
              return v;
            }(),
          0x08 => () {
              final v = r.getUint16(pos, Endian.little);
              pos += 2;
              return v;
            }(),
          _ => () {
              final v = refSize == 8 ? r.getUint64(pos, Endian.little) : r.getUint32(pos, Endian.little);
              pos += refSize;
              return v;
            }(),
        };
        final s = utf8.decode(d.sublist(pos, pos + w), allowMalformed: true);
        pos += w;
        return _Str(s);
      case 0x0A:
        return _Bool(true);
      case 0x0B:
        return _Bool(false);
      case 0x0C:
        return _Ref(intRef());
      case 0x0D:
      case 0x0E:
        final n = d[pos];
        final s = utf8.decode(d.sublist(pos + 1, pos + 1 + n), allowMalformed: true);
        pos += 1 + n;
        return _Ident(t == 0x0D, s);
      case 0x0F:
        return _Open();
      case 0x10:
        return _Close();
      case 0x11:
        return _Term();
      case 0x13:
      case 0x14:
        final v = [r.getFloat64(pos, Endian.little), r.getFloat64(pos + 8, Endian.little), r.getFloat64(pos + 16, Endian.little)];
        pos += 24;
        return _Vec(v);
      case 0x15:
        return _Num(intRef().toDouble());
      case 0x16:
        final v = [r.getFloat64(pos, Endian.little), r.getFloat64(pos + 8, Endian.little)];
        pos += 16;
        return _Vec(v);
      case 0x17:
        pos += 8;
        return _Num(r.getInt64(pos - 8, Endian.little).toDouble());
    }
    throw SatException('bad tag ${t.toRadixString(16)} at ${pos - 1}');
  }
}

/// One decoded ASM binary stream: the shared record table, indexed as in
/// the stream (`records[0]` is `asmheader`).
final class SmbFile {
  /// Save-format version (`major * 100 + minor`).
  final int version;

  /// Model-space length → mm (the first header double; usually 10 for cm).
  final double scale;
  final Map<int, SatRecord> records;
  SmbFile(this.version, this.scale, this.records);

  /// One [SatFile] per `body` record — its stream index plus the records
  /// reachable from it, so [SatFile.toShapeIr] sees exactly one body.
  List<(int, SatFile)> bodies() => SatFile(version, records).bodies();

  /// The 13-doubles transform record referenced by the body at index
  /// [bodyIndex] (local → world in stream units), or null. The numeric
  /// payload can carry a leading integer field before the matrix, so the
  /// matrix is read from the tail: 13 f64s followed by the 3 classification
  /// booleans end the record.
  List<double>? bodyTransform(int bodyIndex) {
    for (final ref in records[bodyIndex]!.refs) {
      final t = records[ref];
      if (t != null && t.type == 'transform') {
        final n = t.nums;
        if (n.length >= 13) return n.sublist(n.length - 13);
      }
    }
    return null;
  }
}

/// Parses an `ASM BinaryFile{4,8}` stream. Throws [SatException] when the
/// stream is malformed.
SmbFile decodeSmb(Uint8List bytes) {
  const magic = 'ASM BinaryFile';
  if (bytes.length < 47 ||
      !(bytes[14] == 0x38 || bytes[14] == 0x34) ||
      ascii.decode(bytes.sublist(0, 14)) != magic) {
    throw const SatException('not an ASM binary stream');
  }
  final c = _Cursor(bytes, bytes[14] == 0x38 ? 47 : 31);
  final records = <int, SatRecord>{};
  var scale = 1.0;
  var headerDoubles = 0;
  while (true) {
    // A record starts with its name chain (0x0E* then 0x0D); other leading
    // items are header data (product/version/date strings, header doubles).
    final item = c.read();
    if (item == null) break;
    if (item is! _Ident) {
      if (item is _Num) {
        if (headerDoubles == 0) scale = item.v;
        headerDoubles++;
      }
      continue;
    }
    var ident = item;
    final parts = [ident.s];
    while (!ident.leaf) {
      final n = c.read();
      if (n is! _Ident) throw const SatException('broken name chain');
      ident = n;
      parts.add(n.s);
    }
    var name = parts.join('-');
    if (name == 'subshell') name = 'subshell-shell'; // reach faces under -shell
    final payload = <SatToken>[];
    while (true) {
      final f = c.read();
      if (f == null || f is _Term) break;
      switch (f) {
        case _Bool(v: final b):
          payload.add(SatToken.word(b ? 'reversed' : 'forward'));
        case _Num(v: final v):
          payload.add(SatToken.num(v));
        case _Vec(v: final v):
          payload.addAll([for (final x in v) SatToken.num(x)]);
        case _Ref(v: final v):
          payload.add(SatToken.ref(v));
        case _Str(s: final s):
        case _Ident(s: final s):
          payload.add(SatToken.word(s));
        case _Open() || _Close() || _Term():
          break;
      }
    }
    records[records.length] = SatRecord(records.length, name.toLowerCase(), _stripHeader(payload));
    if (name.endsWith('end-of-asm-data') || name.endsWith('end-of-acis-data')) break;
  }
  if (records.isEmpty) throw const SatException('no records');
  _fixCarrierSenses(records);
  return SmbFile(_version(bytes), scale, records);
}

/// Face senses are stored relative to the *native* surface normal, which
/// points inward for some carriers (cone with cos(half-angle) < 0, sphere
/// with negative radius, torus with negative minor radius, plane with
/// `reverse_v`). The IR builds the outward carrier, so those faces flip.
void _fixCarrierSenses(Map<int, SatRecord> records) {
  bool flips(SatRecord s) {
    final n = s.nums;
    final firstSense = s.payload
        .where((t) => t.word == 'forward' || t.word == 'reversed')
        .firstOrNull;
    return switch (s.type) {
      // First bool is v-sense: TRUE ('reversed') = reverse_v carrier.
      'plane-surface' => firstSense?.word == 'reversed',
      'cone-surface' => n.length > 11 && n[11] < 0,
      'sphere-surface' => n.length > 3 && n[3] < 0,
      'torus-surface' => n.length > 7 && n[7] < 0,
      _ => false,
    };
  }

  for (final f in records.values) {
    if (f.type != 'face') continue;
    final sid = f.refs
        .where((r) => r >= 0 && records[r] != null && records[r]!.type.endsWith('-surface'))
        .firstOrNull;
    if (sid == null || !flips(records[sid]!)) continue;
    for (var i = 0; i < f.payload.length; i++) {
      final w = f.payload[i].word;
      if (w == 'forward' || w == 'reversed') {
        f.payload[i] = SatToken.word(w == 'forward' ? 'reversed' : 'forward');
        break;
      }
    }
  }
}

int _version(Uint8List d) => ByteData.sublistView(d).getUint32(15, Endian.little);

/// Removes the leading `attrib`, entity-id int(s) and `pattern` ref — the
/// binary equivalent of the SAT reader's entity-header strip.
List<SatToken> _stripHeader(List<SatToken> toks) {
  var i = 0;
  if (i < toks.length && toks[i].ref != null) i++;
  var j = i, ints = 0;
  while (j < toks.length && toks[j].num != null && toks[j].num == toks[j].num!.roundToDouble() && ints < 2) {
    j++;
    ints++;
  }
  if (ints > 0 && j < toks.length && toks[j].ref != null) return toks.sublist(j + 1);
  return toks.sublist(i);
}
