import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'media_info.dart';

enum RefKind { xref, image, pdf }

enum RefStatus {
  loaded('Loaded'),
  notFound('Not found'),
  unloaded('Unloaded'),
  needsAccess('Needs access'),
  error('Error');

  final String label;
  const RefStatus(this.label);
}

/// A referenced file as shown in the External References panel.
class ReferenceInfo {
  final String name;
  final RefKind kind;
  final String savedPath;
  final String? resolvedPath;
  final RefStatus status;
  final String? error;

  /// Block name (xrefs) or definition handle (images, PDFs).
  final String? blockName;
  final Handle? definition;
  final bool overlay;
  const ReferenceInfo(this.name, this.kind, this.savedPath, this.status,
      {this.resolvedPath, this.error, this.blockName, this.definition, this.overlay = false});
}

/// File access used by [ReferenceManager] (overridable in tests).
class ReferenceFiles {
  const ReferenceFiles();
  Future<bool> exists(String path) => File(path).exists();
  Future<Uint8List> read(String path) => File(path).readAsBytes();
  Stream<FileSystemEvent> watch(String directory) => Directory(directory).watch();
}

class _State {
  RefStatus status;
  String? path;
  String? error;
  XrefContent? content;
  Uint8List? bytes;
  _State(this.status);
}

/// Resolves, loads, watches, and reloads a drawing's external references:
/// DXF/DWG xrefs (nested attachments too), raster images, and PDF
/// underlays.
class ReferenceManager implements ReferenceService {
  final Drawing drawing;
  final FormatRegistry formats;
  final ReferenceFiles files;

  /// Path of the host drawing (for relative references).
  String? hostPath;

  /// Folders the user granted access to (sandboxed macOS).
  final Set<String> grantedFolders = {};

  final Map<String, _State> _xrefs = {};
  final Map<Handle, _State> _defs = {};
  final Set<String> _unloaded = {};
  final _changes = StreamController<void>.broadcast();
  final _fileChanges = StreamController<ReferenceInfo>.broadcast();
  final Map<String, StreamSubscription<FileSystemEvent>> _watches = {};
  final Map<String, Timer> _debounce = {};

  ReferenceManager(this.drawing, {required this.formats, this.files = const ReferenceFiles(), this.hostPath}) {
    drawing.xrefResolver = (b) => _xrefs[b.key]?.content;
    drawing.underlaySize = underlaySize;
  }

  /// PDF page sizes (points) by definition, from a PDF engine when the app
  /// provides one, else from the fallback parser.
  final Map<Handle, Vec2> pdfPageSizesPt = {};

  /// Optional PDF engine hook: page size in points.
  Future<Vec2?> Function(Uint8List bytes, int page)? pdfPageSize;

  /// Size of a PDF underlay page in drawing units at scale 1.
  Vec2? underlaySize(Handle definition) {
    final pt = pdfPageSizesPt[definition];
    if (pt == null) return null;
    final k = unitsPerInch(drawing.header.units) / 72;
    return Vec2(pt.x * k, pt.y * k);
  }

  /// Emits when reference status or content changes.
  Stream<void> get changes => _changes.stream;

  /// Emits when a referenced file changes on disk.
  Stream<ReferenceInfo> get fileChanges => _fileChanges.stream;

  /// Bytes of a loaded image or PDF definition.
  Uint8List? bytesFor(Handle definition) => _defs[definition]?.bytes;

  /// Candidate locations for a saved path, in search order.
  List<String> candidates(String saved) {
    final norm = saved.replaceAll('\\', '/');
    final host = hostPath == null ? null : p.dirname(hostPath!);
    return {
      if (p.isAbsolute(norm) || RegExp(r'^[A-Za-z]:/').hasMatch(norm)) norm,
      if (host != null && !p.isAbsolute(norm)) p.normalize(p.join(host, norm)),
      if (host != null) p.join(host, p.basename(norm)),
      for (final g in grantedFolders) p.join(g, p.basename(norm)),
    }.toList();
  }

  Future<(String?, RefStatus, String?)> _resolve(String saved) async {
    var denied = false;
    for (final c in candidates(saved)) {
      try {
        if (await files.exists(c)) {
          await files.read(c).then((_) {});
          return (c, RefStatus.loaded, null);
        }
      } on FileSystemException catch (e) {
        if (_isPermission(e)) {
          denied = true;
        } else {
          return (c, RefStatus.error, e.message);
        }
      }
    }
    return (null, denied ? RefStatus.needsAccess : RefStatus.notFound, null);
  }

  static bool _isPermission(FileSystemException e) {
    final code = e.osError?.errorCode;
    return code == 1 || code == 13 || code == 5 || e.message.toLowerCase().contains('permission');
  }

  /// Loads every reference; returns the resulting status list.
  Future<List<ReferenceInfo>> loadAll() async {
    for (final b in drawing.xrefs) {
      await _loadXref(b);
    }
    for (final def in drawing.referenceDefs) {
      await _loadDef(def);
    }
    _afterChange();
    return references;
  }

  Future<void> _loadXref(BlockDef b) async {
    if (_unloaded.contains(b.key)) {
      _xrefs[b.key] = _State(RefStatus.unloaded);
      return;
    }
    final st = _xrefs[b.key] = _State(RefStatus.notFound);
    final (path, status, err) = await _resolve(b.xrefPath);
    st
      ..status = status
      ..path = path
      ..error = err;
    if (path == null || status != RefStatus.loaded) return;
    try {
      final child = await _readDrawing(path);
      final nested = await _nestedResolver(child, path, {p.canonicalize(hostPath ?? ''), p.canonicalize(path)});
      st.content = flattenXref(child, b.name, nested: nested);
      drawing.transaction((tx) {
        for (final r in dependentRecords(child, b.name)) {
          final existing = drawing.table(r.type)[r.name];
          // Keep the host's visibility overrides (VISRETAIN).
          if (existing == null) tx.putRecord(r);
        }
      }, name: 'XREF LOAD');
      _watch(path, ReferenceInfo(b.name, RefKind.xref, b.xrefPath, RefStatus.loaded, resolvedPath: path, blockName: b.name));
    } on Object catch (e) {
      st
        ..status = RefStatus.error
        ..error = '$e';
    }
  }

  Future<Drawing> _readDrawing(String path) async {
    final prov = formats.forExtension(p.extension(path));
    if (prov == null || !prov.canRead) throw UnsupportedError('No reader for ${p.extension(path)} files');
    return prov.read(await files.read(path));
  }

  /// Resolver for xrefs nested in [child] (attachments only; cycles skipped).
  Future<XrefResolver> _nestedResolver(Drawing child, String childPath, Set<String> visiting) async {
    final loaded = <String, XrefContent>{};
    for (final nb in child.xrefs) {
      if (nb.flags & 8 != 0) continue;
      final saved = (nb.xrefPath).replaceAll('\\', '/');
      final dir = p.dirname(childPath);
      final paths = [
        if (p.isAbsolute(saved)) saved else p.normalize(p.join(dir, saved)),
        p.join(dir, p.basename(saved)),
      ];
      for (final np in paths) {
        if (!await files.exists(np)) continue;
        final canon = p.canonicalize(np);
        if (visiting.contains(canon)) break;
        try {
          final grand = await _readDrawing(np);
          final inner = await _nestedResolver(grand, np, {...visiting, canon});
          loaded[nb.key] = flattenXref(grand, nb.name, nested: inner);
        } on Object {
          // Unreadable nested references are skipped.
        }
        break;
      }
    }
    return (BlockDef b) => loaded[b.key];
  }

  Future<void> _loadDef(ReferenceDef def) async {
    final st = _defs[def.handle] = _State(RefStatus.notFound);
    final (path, status, err) = await _resolve(def.path);
    st
      ..status = status
      ..path = path
      ..error = err;
    if (path == null || status != RefStatus.loaded) return;
    try {
      st.bytes = await files.read(path);
      if (def.isPdf) {
        final page = int.tryParse(def.page) ?? 1;
        final size = await pdfPageSize?.call(st.bytes!, page) ?? pdfPageSizes(st.bytes!).elementAtOrNull(page - 1);
        if (size != null) pdfPageSizesPt[def.handle] = size;
      }
      _watch(path, ReferenceInfo(p.basename(def.path), def.isPdf ? RefKind.pdf : RefKind.image, def.path, RefStatus.loaded,
          resolvedPath: path, definition: def.handle));
    } on Object catch (e) {
      st
        ..status = RefStatus.error
        ..error = '$e';
    }
  }

  void _afterChange() {
    drawing.notifyExternalChange();
    if (!_changes.isClosed) _changes.add(null);
  }

  /// Current status of every reference.
  List<ReferenceInfo> get references => [
        for (final b in drawing.xrefs)
          ReferenceInfo(b.name, RefKind.xref, b.xrefPath, _xrefs[b.key]?.status ?? RefStatus.notFound,
              resolvedPath: _xrefs[b.key]?.path, error: _xrefs[b.key]?.error, blockName: b.name, overlay: b.flags & 8 != 0),
        for (final def in drawing.referenceDefs)
          ReferenceInfo(p.basename(def.path), def.isPdf ? RefKind.pdf : RefKind.image, def.path,
              _defs[def.handle]?.status ?? RefStatus.notFound,
              resolvedPath: _defs[def.handle]?.path, error: _defs[def.handle]?.error, definition: def.handle),
      ];

  /// Reloads one reference (or all when [info] is `null`).
  Future<void> reload([ReferenceInfo? info]) async {
    if (info == null) {
      await loadAll();
      return;
    }
    if (info.kind == RefKind.xref) {
      _unloaded.remove(info.blockName!.toUpperCase());
      final b = drawing.block(info.blockName!);
      if (b != null) await _loadXref(b);
    } else {
      final def = drawing.referenceDef(info.definition!);
      if (def != null) await _loadDef(def);
    }
    _afterChange();
  }

  @override
  void unload(String blockName) {
    _unloaded.add(blockName.toUpperCase());
    _xrefs[blockName.toUpperCase()] = _State(RefStatus.unloaded);
    _afterChange();
  }

  /// Records a folder the user granted access to and retries references
  /// that need access or were not found.
  Future<void> grantFolder(String folder) async {
    grantedFolders.add(folder);
    await loadAll();
  }

  @override
  Future<(int, int)?> imageSize(String path) async {
    try {
      return imageDimensions(await files.read(path));
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<Vec2?> pdfPageSizePt(String path, int page) async {
    try {
      final bytes = await files.read(path);
      return await pdfPageSize?.call(bytes, page) ?? pdfPageSizes(bytes).elementAtOrNull(page - 1);
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<void> reloadAll() => loadAll();

  ReferenceInfo? _named(String name) =>
      references.where((r) => r.name.toUpperCase() == name.toUpperCase() || r.blockName?.toUpperCase() == name.toUpperCase()).firstOrNull;

  @override
  Future<void> reloadNamed(String name) async {
    final r = _named(name);
    if (r == null) throw StateError('Reference "$name" not found');
    await reload(r);
  }

  @override
  Future<void> setPathNamed(String name, String path) async {
    final r = _named(name);
    if (r == null) throw StateError('Reference "$name" not found');
    await setPath(r, path);
  }

  @override
  List<String> describe() => [
        for (final r in references)
          '${r.name.padRight(20)} ${r.kind.name.padRight(6)} ${r.status.label.padRight(13)} ${r.savedPath}${r.overlay ? ' (overlay)' : ''}'
      ];

  /// Path to store for [file]: relative to the host drawing when it sits in
  /// the same folder tree, absolute otherwise.
  @override
  String storedPath(String file) {
    if (hostPath == null) return file;
    final host = p.dirname(hostPath!);
    return p.isWithin(host, file) || p.equals(p.dirname(file), host) ? p.relative(file, from: host) : file;
  }

  /// Attaches the drawing at [path] as an xref block and returns its name.
  @override
  Future<String> attachXref(String path, {bool overlay = false, String? name}) async {
    final child = await _readDrawing(path);
    final base = name ?? p.basenameWithoutExtension(path);
    var n = 1;
    var blockName = base;
    while (drawing.block(blockName) != null) {
      blockName = '$base${n++}';
    }
    drawing.transaction((tx) {
      final rec = tx.putRecord(BlockRecord(name: blockName));
      tx.putBlock(BlockDef(
        name: blockName,
        recordHandle: rec.handle,
        beginHandle: drawing.handles.next(),
        endHandle: drawing.handles.next(),
        flags: 4 | (overlay ? 8 : 0),
        xrefPath: storedPath(path),
        basePoint: child.header.getPoint(r'$INSBASE') ?? Vec3.zero,
      ));
    }, name: 'XATTACH');
    final b = drawing.block(blockName)!;
    if (p.isAbsolute(path)) grantedFolders.add(p.dirname(path));
    await _loadXref(b);
    _afterChange();
    return blockName;
  }

  /// Removes an xref: its references, block, and dependent layers.
  @override
  void detach(String blockName) {
    final b = drawing.block(blockName);
    if (b == null) return;
    drawing.transaction((tx) {
      for (final e in drawing.allEntities.toList()) {
        if (e is InsertEntity && e.blockName.toUpperCase() == b.key) tx.erase(e.handle);
      }
      tx.removeBlock(b.name);
      tx.removeRecord(TableType.blockRecord, b.name);
      final prefix = '${b.key}|';
      for (final t in [TableType.layer, TableType.ltype]) {
        for (final r in drawing.table(t).records.toList()) {
          if (r.key.startsWith(prefix)) tx.removeRecord(t, r.name);
        }
      }
    }, name: 'XREF DETACH');
    _xrefs.remove(b.key);
    _afterChange();
  }

  /// Converts a loaded xref into an ordinary block (AutoCAD "Insert" bind):
  /// dependent layers become `NAME$0$Layer`.
  @override
  void bind(String blockName) {
    final b = drawing.block(blockName);
    final content = _xrefs[b?.key]?.content;
    if (b == null || content == null) throw StateError('Xref "$blockName" is not loaded');
    String bound(String n) => n.contains('|') ? n.replaceFirst('|', r'$0$') : n;
    drawing.transaction((tx) {
      final prefix = '${b.key}|';
      for (final t in [TableType.ltype, TableType.layer]) {
        for (final r in drawing.table(t).records.toList()) {
          if (!r.key.startsWith(prefix)) continue;
          tx.removeRecord(t, r.name);
          tx.putRecord(switch (r) {
            LayerRecord() => LayerRecord(
                name: bound(r.name), flags: r.flags & ~48, color: r.color, on: r.on, linetype: bound(r.linetype),
                lineweight: r.lineweight, plot: r.plot),
            LinetypeRecord() => LinetypeRecord(name: bound(r.name), description: r.description, pattern: r.pattern),
            _ => r,
          });
        }
      }
      tx.putBlock(BlockDef(
          name: b.name, recordHandle: b.recordHandle, beginHandle: b.beginHandle, endHandle: b.endHandle, basePoint: content.basePoint));
      for (final e in content.entities) {
        final c = e.common;
        tx.add(e.withCommon(c.copyWith(handle: Handle.none, owner: Handle.none, layer: bound(c.layer), linetype: bound(c.linetype))),
            owner: b.recordHandle);
      }
    }, name: 'XREF BIND');
    _xrefs.remove(b.key);
    _afterChange();
  }

  /// Changes the saved path of an xref or image/PDF definition and reloads.
  Future<void> setPath(ReferenceInfo info, String path) async {
    final stored = storedPath(path);
    if (p.isAbsolute(path)) grantedFolders.add(p.dirname(path));
    drawing.transaction((tx) {
      if (info.kind == RefKind.xref) {
        final b = drawing.block(info.blockName!)!;
        tx.putBlock(BlockDef(
            name: b.name, recordHandle: b.recordHandle, beginHandle: b.beginHandle, endHandle: b.endHandle,
            basePoint: b.basePoint, flags: b.flags, xrefPath: stored));
      } else {
        tx.setReferencePath(info.definition!, stored);
      }
    }, name: 'XREF PATH');
    await reload(references.firstWhere((r) => r.name == info.name || r.definition == info.definition));
  }

  void _watch(String path, ReferenceInfo info) {
    if (_watches.containsKey(path)) return;
    try {
      _watches[path] = files.watch(p.dirname(path)).listen((e) {
        if (!p.equals(e.path, path)) return;
        _debounce[path]?.cancel();
        _debounce[path] = Timer(const Duration(milliseconds: 300), () {
          if (!_fileChanges.isClosed) _fileChanges.add(info);
        });
      }, onError: (Object _) {});
    } on Object {
      // Watching is best-effort (e.g. unsupported file systems).
    }
  }

  void dispose() {
    for (final s in _watches.values) {
      s.cancel();
    }
    for (final t in _debounce.values) {
      t.cancel();
    }
    _changes.close();
    _fileChanges.close();
    if (drawing.xrefResolver != null) drawing.xrefResolver = null;
  }
}
