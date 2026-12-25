// Minimal ACIS SAT reader for the analytic subset (planes, circular
// cones/cylinders, spheres, tori; straight and ellipse edges). Parses SAT text
// into records and lowers the topology to a small IR consumed by the C++ shim
// (rv_sat). Anything outside the subset throws [SatException] so callers can
// fall back to keeping the entity verbatim.
import 'dart:math' as math;

final class SatException implements Exception {
  final String message;
  const SatException(this.message);
  @override
  String toString() => 'SAT: $message';
}

final class SatToken {
  final int? ref; // $N reference, or -1 for $-1
  final double? num;
  final String? word; // enum word or @len string
  const SatToken.ref(this.ref) : num = null, word = null;
  const SatToken.num(this.num) : ref = null, word = null;
  const SatToken.word(this.word) : ref = null, num = null;
}

final class SatRecord {
  final int index;
  final String type; // lowercase full subtype name, e.g. cone-surface
  final List<SatToken> payload; // tokens after the ENTITY attrib header
  SatRecord(this.index, this.type, this.payload);

  List<int> get refs => [for (final t in payload) if (t.ref != null) t.ref!];
  List<double> get nums => [for (final t in payload) if (t.num != null) t.num!];

  /// `forward`/`reversed` sense word; [fallback] when absent or unknown.
  bool senseForward([bool fallback = true]) {
    for (final t in payload) {
      final w = t.word;
      if (w == null) continue;
      final l = w.toLowerCase();
      if (l == 'forward') return true;
      if (l == 'reversed') return false;
    }
    return fallback;
  }
}

final class SatFile {
  final int version;
  final Map<int, SatRecord> records;
  SatFile(this.version, this.records);

  /// One [SatFile] per `body` record — its stream index plus the records
  /// reachable from it, so [toShapeIr] sees exactly one body.
  List<(int, SatFile)> bodies() {
    final ids = [for (final r in records.values) if (r.type == 'body') r.index];
    return [
      for (final b in ids) (b, SatFile(version, {for (final i in _reachable(b)) i: records[i]!}))
    ];
  }

  Set<int> _reachable(int root) {
    final seen = <int>{root};
    final work = [root];
    while (work.isNotEmpty) {
      for (final ref in records[work.removeLast()]?.refs ?? const <int>[]) {
        if (ref >= 0 && records.containsKey(ref) && seen.add(ref)) work.add(ref);
      }
    }
    return seen;
  }

  static final _numRe = RegExp(r'^[+-]?(?:\d+\.\d*|\.\d+|\d+)(?:[eE][+-]?\d+)?$');

  static List<SatToken> _tokenize(String rec) {
    final out = <SatToken>[];
    var i = 0;
    while (i < rec.length) {
      final ch = rec[i];
      if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
        i++;
        continue;
      }
      if (ch == '{') {
        // Skip nested subtype groups entirely (we only read base layouts).
        var depth = 1;
        i++;
        while (i < rec.length && depth > 0) {
          if (rec[i] == '{') depth++;
          if (rec[i] == '}') depth--;
          i++;
        }
        continue;
      }
      if (ch == '@') {
        var j = i + 1;
        while (j < rec.length && rec.codeUnitAt(j) >= 0x30 && rec.codeUnitAt(j) <= 0x39) {
          j++;
        }
        // '@len' followed by a space and that many characters.
        if (j > i + 1 && j < rec.length && rec[j] == ' ') {
          final len = int.parse(rec.substring(i + 1, j));
          final start = j + 1;
          final end = start + len <= rec.length ? start + len : rec.length;
          out.add(SatToken.word(rec.substring(start, end)));
          i = end;
          continue;
        }
      }
      var j = i;
      while (j < rec.length && rec[j] != ' ' && rec[j] != '\t' && rec[j] != '\n' && rec[j] != '\r' && rec[j] != '{') {
        j++;
      }
      final w = rec.substring(i, j);
      i = j;
      if (w.startsWith(r'$')) {
        out.add(SatToken.ref(int.tryParse(w.substring(1)) ?? -1));
      } else if (_numRe.hasMatch(w)) {
        out.add(SatToken.num(double.parse(w)));
      } else {
        out.add(SatToken.word(w));
      }
    }
    return out;
  }

  /// Records are separated by '#'; each starts with an optional '-N' id
  /// (v2800 omits ids, so they are assigned in order).
  static SatFile parse(String text) {
    final lines = text.split(RegExp(r'\r?\n')).where((l) => l.trim().isNotEmpty).toList();
    if (lines.length < 3 || !_numRe.hasMatch(lines[0].split(RegExp(r'\s+')).first)) {
      throw const SatException('bad header');
    }
    final version = int.tryParse(lines[0].split(RegExp(r'\s+')).first) ?? 700;
    var first = 3;
    // v2800 checksum/file-id line: 'T @52 ...' (or a lone 'T'/'F'), with no '#'.
    final head = lines.length > 3 ? lines[3].trim() : '';
    if (head.startsWith('T ') || head.startsWith('F ') || head == 'T' || head == 'F') {
      first = 4;
    }
    var body = lines.sublist(first).join('\n');
    for (final marker in const ['End-of-ACIS-data', 'End-of-ASM-data']) {
      final i = body.indexOf(marker);
      if (i >= 0) body = body.substring(0, i);
    }

    final records = <int, SatRecord>{};
    var implicit = 0;
    for (final chunk in body.split('#')) {
      final toks = _tokenize(chunk);
      if (toks.isEmpty) continue;
      var idx = implicit;
      var start = 0;
      final first = toks.first;
      final isInt = first.num != null && first.num == first.num!.roundToDouble();
      if (isInt && first.num! <= 0 && toks.length > 1 && toks[1].word != null) {
        idx = -first.num!.toInt();
        start = 1;
      }
      if (toks.length <= start || toks[start].word == null) continue;
      records[idx] = SatRecord(idx, toks[start].word!.toLowerCase(), _stripHeader(toks.sublist(start + 1)));
      implicit = implicit + 1 > idx + 1 ? implicit + 1 : idx + 1;
    }
    return SatFile(version, records);
  }

  /// Removes the leading `$attrib` and the v700+/v2800 `id ... $unk` header.
  static List<SatToken> _stripHeader(List<SatToken> toks) {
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

  bool _isType(int r, String base) =>
      records[r] != null && (records[r]!.type == base || records[r]!.type.endsWith('-$base'));

  int? _refTo(SatRecord rec, String base) {
    for (final r in rec.refs) {
      if (r >= 0 && _isType(r, base)) return r;
    }
    return null;
  }

  /// Follows a linked list: from [start], keep taking the first payload ref of
  /// the matching type.
  List<int> _walk(int? start, String base) {
    final out = <int>[];
    var cur = start;
    final seen = <int>{};
    while (cur != null && cur >= 0 && records.containsKey(cur) && !seen.contains(cur)) {
      seen.add(cur);
      if (!_isType(cur, base)) break;
      out.add(cur);
      int? next;
      for (final r in records[cur]!.refs) {
        if (r >= 0 && _isType(r, base)) {
          next = r;
          break;
        }
      }
      cur = next;
    }
    return out;
  }

  List<double> _pointOf(int vertexId) {
    for (final r in records[vertexId]!.refs) {
      if (r >= 0 && _isType(r, 'point')) {
        final n = records[r]!.nums;
        return [n[0], n[1], n[2]];
      }
    }
    throw SatException('vertex \$$vertexId has no point');
  }

  /// Emits the text IR consumed by rv_sat: `face <surf> <reversed>`,
  /// `loop <hole>`, `edge <curve>`, `end` — one item per line.
  String toShapeIr() {
    int? body;
    for (final r in records.values) {
      if (r.type == 'body') body = r.index;
    }
    if (body == null) throw const SatException('no body record');
    final lump = _refTo(records[body]!, 'lump');
    if (lump == null) throw const SatException('body has no lump');
    final shell = _refTo(records[lump]!, 'shell');
    if (shell == null) throw const SatException('lump has no shell');
    final faces = _walk(_refTo(records[shell]!, 'face'), 'face');
    if (faces.isEmpty) throw const SatException('shell has no faces');

    final out = StringBuffer();
    for (final fid in faces) {
      final f = records[fid]!;
      final sid = _refTo(f, 'surface');
      if (sid == null) throw SatException('face \$$fid has no surface');
      out.writeln('face ${_surface(sid)} ${f.senseForward() ? 0 : 1}');
      var first = true;
      for (final lid in _walk(_refTo(f, 'loop'), 'loop')) {
        out.writeln('loop ${first ? 0 : 1}');
        first = false;
        for (final cid in _walk(_refTo(records[lid]!, 'coedge'), 'coedge')) {
          final c = records[cid]!;
          final eid = _refTo(c, 'edge');
          if (eid == null) continue;
          final line = _edge(records[eid]!, reverse: !c.senseForward());
          if (line != null) out.writeln(line);
        }
      }
    }
    out.writeln('end');
    return out.toString();
  }

  /// Edge payload: vertex refs, each optionally followed by its curve
  /// parameter. [reverse] is the coedge sense flip.
  String? _edge(SatRecord e, {required bool reverse}) {
    int? v0, v1;
    double? t0, t1;
    for (var i = 0; i < e.payload.length; i++) {
      final r = e.payload[i].ref;
      if (r != null && r >= 0 && _isType(r, 'vertex')) {
        if (v0 == null) {
          v0 = r;
          if (i + 1 < e.payload.length) t0 = e.payload[i + 1].num;
        } else {
          v1 = r;
          if (i + 1 < e.payload.length) t1 = e.payload[i + 1].num;
          break;
        }
      }
    }
    v1 ??= v0;
    if (v0 == null || v1 == null) throw const SatException('edge without two vertices');
    final p0 = _pointOf(v0), p1 = _pointOf(v1);
    int? curve;
    for (final r in e.refs) {
      if (r >= 0 && _isType(r, 'curve')) {
        curve = r;
        break;
      }
    }
    // A null curve ref marks a degenerate edge (e.g. the apex of a cone);
    // it carries no geometry — drop it and let the wire close on the vertex.
    if (curve == null) return null;
    final c = records[curve]!;
    final fwd = e.senseForward() != reverse;

    if (c.type == 'straight-curve') {
      if (_dist(p0, p1) < 1e-9) return null;
      return fwd ? 'edge line ${p0.join(' ')} ${p1.join(' ')}' : 'edge line ${p1.join(' ')} ${p0.join(' ')}';
    }
    if (c.type == 'ellipse-curve') {
      final n = c.nums;
      if (n.length < 10) throw const SatException('ellipse-curve too short');
      final center = n.sublist(0, 3);
      final normal = n.sublist(3, 6);
      final major = n.sublist(6, 9);
      final ratio = n[9].abs();
      final rMaj = _len(major), rMin = rMaj * ratio;
      if (rMaj < 1e-12 || rMin < 1e-12) throw const SatException('degenerate ellipse');
      if (v0 == v1 || (t0 != null && t1 != null && (t1 - t0).abs() >= 6.283)) {
        return 'edge ellipse ${center.join(' ')} ${normal.join(' ')} ${major.join(' ')} $rMin';
      }
      final minor = _scaled(_cross(normal, major), ratio);
      double eval(int k, double t) => center[k] + major[k] * math.cos(t) + minor[k] * math.sin(t);
      double u0, u1;
      if (t0 != null && t1 != null && (t1 - t0).abs() > 1e-9) {
        final a0 = [eval(0, t0), eval(1, t0), eval(2, t0)];
        final a1 = [eval(0, t1), eval(1, t1), eval(2, t1)];
        final dFwd = _dist(a0, p0) + _dist(a1, p1);
        final dRev = _dist(a1, p0) + _dist(a0, p1);
        u0 = dFwd <= dRev ? t0 : t1;
        u1 = dFwd <= dRev ? t1 : t0;
      } else {
        final u = _scaled(major, 1 / rMaj), v = _scaled(minor, 1 / rMin);
        u0 = math.atan2(_dot(_sub(p0, center), v), _dot(_sub(p0, center), u));
        u1 = math.atan2(_dot(_sub(p1, center), v), _dot(_sub(p1, center), u));
        if (fwd && u1 <= u0) {
          u1 += 6.283185307179586;
        } else if (!fwd && u1 >= u0) {
          u1 -= 6.283185307179586;
        }
      }
      return 'edge ellarc ${center.join(' ')} ${normal.join(' ')} ${major.join(' ')} $rMin $u0 $u1 ${fwd ? 0 : 1}';
    }
    throw SatException('unsupported curve "${c.type}"');
  }

  String _surface(int sid) {
    final s = records[sid]!;
    final n = s.nums;
    switch (s.type) {
      case 'plane-surface':
        if (n.length < 6) throw SatException('plane-surface \$$sid too short');
        final u = n.length >= 9 ? n.sublist(6, 9) : _perp(n.sublist(3, 6));
        return 'plane ${n.sublist(0, 6).join(' ')} ${u.join(' ')}';
      case 'cone-surface':
        if (n.length < 12) throw SatException('cone-surface \$$sid too short');
        final ratio = n[9].abs() > 1e-9 ? n[9].abs() : 1.0;
        if ((ratio - 1).abs() > 1e-6) throw const SatException('elliptical cones not supported');
        final rMaj = _len(n.sublist(6, 9));
        final sinA = n[10], cosA = n[11];
        var axis = n.sublist(3, 6);
        if (sinA.abs() < 1e-9) {
          return 'cyl ${n.sublist(0, 3).join(' ')} ${axis.join(' ')} ${n.sublist(6, 9).join(' ')} $rMaj';
        }
        final semi = math.atan2(sinA, cosA.abs());
        if (sinA < 0) axis = _scaled(axis, -1);
        return 'cone ${n.sublist(0, 3).join(' ')} ${axis.join(' ')} ${n.sublist(6, 9).join(' ')} $rMaj $semi';
      case 'sphere-surface':
        if (n.length < 4) throw SatException('sphere-surface \$$sid too short');
        return 'sphere ${n[0]} ${n[1]} ${n[2]} ${n[3].abs()}';
      case 'torus-surface':
        if (n.length < 8) throw SatException('torus-surface \$$sid too short');
        return 'torus ${n.sublist(0, 6).join(' ')} ${n[6].abs()} ${n[7].abs()}';
      default:
        throw SatException('unsupported surface "${s.type}"');
    }
  }

  static double _len(List<double> v) => math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
  static List<double> _sub(List<double> a, List<double> b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
  static List<double> _scaled(List<double> a, double s) => [a[0] * s, a[1] * s, a[2] * s];
  static double _dot(List<double> a, List<double> b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
  static List<double> _cross(List<double> a, List<double> b) =>
      [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
  static double _dist(List<double> a, List<double> b) => _len(_sub(a, b));
  static List<double> _perp(List<double> n) {
    final c = _cross(n, n[0].abs() < n[1].abs() ? const [1, 0, 0] : const [0, 1, 0]);
    final l = _len(c);
    return l < 1e-12 ? const [1, 0, 0] : [c[0] / l, c[1] / l, c[2] / l];
  }
}
