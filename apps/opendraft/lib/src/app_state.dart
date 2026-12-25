import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_constraints/rover_constraints.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_lua/rover_lua.dart';
import 'package:rover_modeling/rover_modeling.dart';
import 'package:rover_plot/rover_plot.dart';
import 'package:rover_render/rover_render.dart';
import 'package:rover_storage/rover_storage.dart';

import 'pdf_support.dart';

/// Notifies when a drawing changes (for widgets that show tables etc.).
class DrawingListenable extends ChangeNotifier {
  late final StreamSubscription<DrawingChange> _sub;
  DrawingListenable(Drawing d) {
    _sub = d.changes.listen((_) => notifyListeners());
  }
  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}

/// An open drawing with its command session and view.
class DocumentState extends ChangeNotifier {
  static int _untitled = 1;
  final Drawing drawing;
  final CommandSession session;
  final ViewController view;
  final DrawingListenable changes;
  late final ObservableListenable sessionChanges;
  String? _path;
  String name;
  bool _dirty = false;
  late final StreamSubscription<DrawingChange> _sub;

  /// External references (xrefs, images, PDF underlays).
  late final ReferenceManager refs;

  /// Decoded images and PDF pages for the viewport.
  late final ReferenceRasterCache rasters;

  /// Files that changed on disk and may need reloading.
  final ValueNotifier<List<FileNotice>> notices = ValueNotifier(const []);

  final List<StreamSubscription<Object?>> _subs = [];
  StreamSubscription<void>? _selfWatch;
  DateTime _savedAt = DateTime.fromMillisecondsSinceEpoch(0);

  DocumentState(this.drawing,
      {required CommandRegistry registry, required DraftingSettings settings, FormatRegistry? formats, String? path})
      : session = CommandSession(drawing, registry: registry, settings: settings),
        view = ViewController(drawing),
        changes = DrawingListenable(drawing),
        _path = path,
        name = path != null ? p.basename(path) : 'Drawing${_untitled++}.dxf' {
    sessionChanges = ObservableListenable(session);
    session.services[plotHostService] = DialogPlotHost(this);
    ConstraintEnforcer.of(drawing);
    FeatureUpdater.of(drawing);
    refs = ReferenceManager(drawing, formats: formats ?? defaultFormats(), hostPath: path)..pdfPageSize = pdfPageSizePt;
    session.services[referenceServiceKey] = refs;
    rasters = ReferenceRasterCache(drawing, bytes: refs.bytesFor, pdfRasterizer: rasterizePdf);
    _subs
      ..add(refs.changes.listen((_) => rasters.clear()))
      ..add(refs.fileChanges.listen((r) => _notice(FileNotice(r.name, r))));
    _sub = drawing.changes.listen((c) {
      if (c.undoName != 'REFERENCES') dirty = true;
    });
    _watchSelf();
  }

  String? get path => _path;
  set path(String? v) {
    _path = v;
    refs.hostPath = v;
    _watchSelf();
  }

  void _notice(FileNotice n) {
    if (notices.value.any((x) => x.name == n.name)) return;
    notices.value = [...notices.value, n];
  }

  void dismissNotice(FileNotice n) => notices.value = [for (final x in notices.value) if (x != n) x];

  /// Marks a save so our own write is not reported as an outside change.
  void markSaved() => _savedAt = DateTime.now();

  void _watchSelf() {
    _selfWatch?.cancel();
    final path = _path;
    if (path == null) return;
    try {
      _selfWatch = LocalFileStore().watch(path).listen((_) {
        if (DateTime.now().difference(_savedAt) < const Duration(seconds: 3)) return;
        _notice(FileNotice(p.basename(path), null));
      }, onError: (Object _) {});
    } on Object {
      _selfWatch = null;
    }
  }

  /// Resolves and loads references in the background.
  Future<void> loadReferences() async {
    if (drawing.xrefs.isEmpty && drawing.referenceDefs.isEmpty) return;
    await refs.loadAll();
  }

  bool get dirty => _dirty;
  set dirty(bool v) {
    if (v == _dirty) return;
    _dirty = v;
    notifyListeners();
  }

  @override
  void dispose() {
    _sub.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _selfWatch?.cancel();
    refs.dispose();
    rasters.dispose();
    notices.dispose();
    changes.dispose();
    sessionChanges.dispose();
    view.dispose();
    session.dispose();
    drawing.dispose();
    super.dispose();
  }
}

/// A file that changed on disk: a reference ([reference] set) or the
/// drawing itself.
class FileNotice {
  final String name;
  final ReferenceInfo? reference;
  const FileNotice(this.name, this.reference);
}

class DocumentsState {
  final List<DocumentState> documents;
  final int active;
  const DocumentsState(this.documents, this.active);
  DocumentState? get current => documents.isEmpty ? null : documents[active.clamp(0, documents.length - 1)];
}

final registryProvider = Provider<CommandRegistry>((ref) {
  final r = createDefaultRegistry();
  registerPlotCommands(r);
  registerConstraintCommands(r);
  registerModelingCommands(r);
  return r;
});

/// Saves plot output through a save dialog.
class DialogPlotHost extends PlotHost {
  /// The document whose references supply plot rasters.
  final DocumentState? doc;
  DialogPlotHost([this.doc]);

  @override
  Future<PlotRasters?> prepareRasters(Drawing d) async => doc == null ? null : preparePlotRasters(doc!);

  @override
  Future<bool> savePlot(Uint8List bytes, String suggestedName) async {
    final ext = p.extension(suggestedName).replaceFirst('.', '');
    final loc = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: [XTypeGroup(label: ext.toUpperCase(), extensions: [ext], uniformTypeIdentifiers: const ['public.data'])],
    );
    if (loc == null) return false;
    final path = loc.path.toLowerCase().endsWith('.$ext') ? loc.path : '${loc.path}.$ext';
    await File(path).writeAsBytes(bytes, flush: true);
    return true;
  }
}
final settingsProvider = Provider<DraftingSettings>((ref) => DraftingSettings());
final formatsProvider = Provider<FormatRegistry>((ref) => defaultFormats());
final storeProvider = Provider<DrawingStore>((ref) => LocalFileStore(ref.read(formatsProvider)));

class DocumentsNotifier extends Notifier<DocumentsState> {
  @override
  DocumentsState build() => DocumentsState([_create(Drawing.create())], 0);

  DocumentState _create(Drawing d, {String? path}) {
    final doc = DocumentState(d,
        registry: ref.read(registryProvider), settings: ref.read(settingsProvider), formats: ref.read(formatsProvider), path: path);
    // Restore the view saved in the file's *Active VPORT record.
    doc.view.restoreSavedView();
    return doc;
  }

  void newDrawing() {
    final docs = [...state.documents, _create(Drawing.create())];
    state = DocumentsState(docs, docs.length - 1);
  }

  Future<void> open(String path) async {
    final existing = state.documents.indexWhere((d) => d.path == path);
    if (existing >= 0) {
      activate(existing);
      return;
    }
    final drawing = await ref.read(storeProvider).open(path);
    refreshSolids(drawing);
    final doc = _create(drawing, path: path);
    unawaited(doc.loadReferences());
    var docs = [...state.documents];
    // Replace a pristine untitled drawing.
    final cur = state.current;
    if (cur != null && cur.path == null && !cur.dirty && cur.drawing.entityCount == 0 && docs.length == 1) {
      docs = [];
      cur.dispose();
    }
    docs.add(doc);
    state = DocumentsState(docs, docs.length - 1);
    doc.session.message('Opened ${doc.name}: ${drawing.entityCount} objects, ${drawing.layers.length} layers.');
  }

  Future<void> save(DocumentState doc, String path) async {
    doc.markSaved();
    doc.drawing.savedCamera = doc.view.camera ?? doc.view.planCamera;
    await ref.read(storeProvider).save(path, doc.drawing);
    doc.markSaved();
    doc
      ..path = path
      ..name = p.basename(path)
      ..dirty = false;
    doc.session.message('Saved ${doc.name}.');
    state = DocumentsState(state.documents, state.active);
  }

  /// Replaces [doc] with a fresh copy read from its file.
  Future<void> reload(DocumentState doc) async {
    final path = doc.path;
    final i = state.documents.indexOf(doc);
    if (path == null || i < 0) return;
    final fresh = _create(await ref.read(storeProvider).open(path), path: path);
    unawaited(fresh.loadReferences());
    final docs = [...state.documents]..[i] = fresh;
    state = DocumentsState(docs, i);
    doc.dispose();
  }

  void activate(int index) => state = DocumentsState(state.documents, index);

  void close(DocumentState doc) {
    final docs = [...state.documents]..remove(doc);
    doc.dispose();
    if (docs.isEmpty) docs.add(_create(Drawing.create()));
    state = DocumentsState(docs, (state.active).clamp(0, docs.length - 1));
  }
}

final documentsProvider = NotifierProvider<DocumentsNotifier, DocumentsState>(DocumentsNotifier.new);

final activeDocumentProvider = Provider<DocumentState?>((ref) => ref.watch(documentsProvider).current);

/// Lua plugin host bound to the active document.
final pluginHostProvider = Provider<LuaPluginHost>((ref) {
  final host = LuaPluginHost(
    registry: ref.read(registryProvider),
    sessionProvider: () => ref.read(activeDocumentProvider)?.session,
    onLog: debugPrint,
  );
  ref.listen(activeDocumentProvider, (_, doc) => host.attach(doc?.drawing), fireImmediately: true);
  ref.onDispose(host.dispose);
  return host;
});

/// Folder for user-installed plugins.
String userPluginDirectory() {
  final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';
  return p.join(home, '.opendraft', 'plugins');
}

/// Loads plugins bundled as assets and from the user plugin folder.
Future<List<String>> loadPlugins(LuaPluginHost host) async {
  final log = <String>[];
  try {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final tomls = manifest.listAssets().where((a) => a.startsWith('plugins/') && a.endsWith('/plugin.toml'));
    for (final t in tomls) {
      try {
        final m = PluginManifest.parse(await rootBundle.loadString(t));
        final main = await rootBundle.loadString('${p.posix.dirname(t)}/${m.main}');
        host.load(m, main);
        log.add('Loaded plugin ${m.name} ${m.version}');
      } catch (e) {
        log.add('Failed to load bundled plugin $t: $e');
      }
    }
  } catch (e) {
    log.add('Plugin system unavailable: $e');
    return log;
  }
  for (final pl in host.loadDirectory(Directory(userPluginDirectory()))) {
    log.add('Loaded plugin ${pl.name} ${pl.manifest.version} from ${pl.directory}');
  }
  return log;
}

class _PreparedRasters implements PlotRasters {
  final Map<Handle, RgbaImage> images, pages;
  _PreparedRasters(this.images, this.pages);
  @override
  RgbaImage? image(Handle definition) => images[definition];
  @override
  RgbaImage? pdfPage(Handle definition) => pages[definition];
}

Future<RgbaImage?> _rgba(ui.Image? img) async {
  if (img == null) return null;
  final data = await img.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  return data == null ? null : RgbaImage(img.width, img.height, data.buffer.asUint8List());
}

/// Decodes images and rasterizes PDF underlay pages (about 200 dpi) of
/// [doc] for plotting.
Future<PlotRasters> preparePlotRasters(DocumentState doc) async {
  final images = <Handle, RgbaImage>{}, pages = <Handle, RgbaImage>{};
  for (final def in doc.drawing.referenceDefs) {
    final bytes = doc.refs.bytesFor(def.handle);
    if (bytes == null) continue;
    try {
      if (def.isPdf) {
        final page = int.tryParse(def.page) ?? 1;
        final size = await pdfPageSizePt(bytes, page);
        final width = ((size?.x ?? 612) / 72 * 200).round().clamp(256, 6000);
        final img = await _rgba(await rasterizePdf(bytes, page, width));
        if (img != null) pages[def.handle] = img;
      } else {
        final codec = await ui.instantiateImageCodec(bytes);
        final img = await _rgba((await codec.getNextFrame()).image);
        if (img != null) images[def.handle] = img;
      }
    } on Object {
      // Unreadable rasters are left out of the plot.
    }
  }
  return _PreparedRasters(images, pages);
}
