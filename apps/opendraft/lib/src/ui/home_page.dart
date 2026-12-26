import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rover_commands/rover_commands.dart' show VisualStyle;
import 'package:rover_geometry/rover_geometry.dart' show NamedView, Vec3;
import 'package:rover_render/rover_render.dart';
import 'package:rover_storage/rover_storage.dart' show RefKind;

import '../app_state.dart';
import 'command_line.dart';
import 'layer_panel.dart';
import 'constraint_overlay.dart';
import 'layout_tabs.dart';
import 'features_panel.dart';
import 'references_panel.dart';
import 'menus.dart';
import 'plot_dialog.dart';
import 'properties_panel.dart';
import 'script_panel.dart';
import 'status_bar.dart';
import 'toolbar.dart';
import 'view3d_bar.dart';

const _dxfGroup = XTypeGroup(label: 'AutoCAD DXF', extensions: ['dxf'], uniformTypeIdentifiers: ['public.data']);
const _dwgGroup = XTypeGroup(label: 'AutoCAD DWG', extensions: ['dwg'], uniformTypeIdentifiers: ['public.data']);

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  final _commandFocus = FocusNode(debugLabel: 'command line');
  final _commandLineKey = GlobalKey<CommandLineState>();
  bool _pluginsLoaded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadPlugins());
  }

  Future<void> _loadPlugins() async {
    if (_pluginsLoaded) return;
    _pluginsLoaded = true;
    final log = await loadPlugins(ref.read(pluginHostProvider));
    final doc = ref.read(activeDocumentProvider);
    for (final l in log) {
      doc?.session.message(l);
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _commandFocus.dispose();
    super.dispose();
  }

  DocumentsNotifier get _docs => ref.read(documentsProvider.notifier);

  bool get _dwg => ref.read(formatsProvider).forExtension('dwg') != null;

  Future<void> _open() async {
    final file = await openFile(acceptedTypeGroups: [
      if (_dwg) const XTypeGroup(label: 'Drawings', extensions: ['dxf', 'dwg'], uniformTypeIdentifiers: ['public.data']),
      _dxfGroup,
      if (_dwg) _dwgGroup,
    ]);
    if (file == null) return;
    try {
      await _docs.open(file.path);
    } catch (e) {
      _error('Could not open ${file.name}: $e');
    }
  }

  Future<bool> _save(DocumentState doc, {bool saveAs = false}) async {
    var path = doc.path;
    if (path == null || saveAs) {
      final loc = await getSaveLocation(acceptedTypeGroups: [_dxfGroup, if (_dwg) _dwgGroup], suggestedName: doc.name);
      if (loc == null) return false;
      final lower = loc.path.toLowerCase();
      path = lower.endsWith('.dxf') || (_dwg && lower.endsWith('.dwg')) ? loc.path : '${loc.path}.dxf';
    }
    try {
      await _docs.save(doc, path);
      return true;
    } catch (e) {
      _error('Could not save: $e');
      return false;
    }
  }

  Future<void> _reload(DocumentState doc) async {
    if (doc.dirty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Reload drawing?'),
          content: Text('Discard your unsaved changes to ${doc.name} and reload it from disk?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Reload')),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await _docs.reload(doc);
    } catch (e) {
      _error('Could not reload ${doc.name}: $e');
    }
  }

  Future<void> _close(DocumentState doc) async {
    if (doc.dirty) {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Save changes?'),
          content: Text('Save changes to ${doc.name}?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, 'cancel'), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, 'discard'), child: const Text("Don't save")),
            FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
          ],
        ),
      );
      if (choice == null || choice == 'cancel') return;
      if (choice == 'save' && !await _save(doc)) return;
    }
    _docs.close(doc);
  }

  void _error(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    ref.read(activeDocumentProvider)?.session.message(msg);
  }

  void _cmd(String name) {
    final doc = ref.read(activeDocumentProvider);
    if (doc != null) invokeCommand(doc, name);
    _commandFocus.requestFocus();
  }

  List<MenuEntry> _menus(DocumentState doc) => [
        MenuEntry('File', children: [
          MenuEntry('New', shortcut: primaryShortcut(LogicalKeyboardKey.keyN), onSelected: _docs.newDrawing),
          MenuEntry('Open…', shortcut: primaryShortcut(LogicalKeyboardKey.keyO), onSelected: _open),
          const MenuEntry.divider(),
          MenuEntry('Save', shortcut: primaryShortcut(LogicalKeyboardKey.keyS), onSelected: () => _save(doc)),
          MenuEntry('Save As…',
              shortcut: primaryShortcut(LogicalKeyboardKey.keyS, shift: true), onSelected: () => _save(doc, saveAs: true)),
          const MenuEntry.divider(),
          MenuEntry('Plot…', shortcut: primaryShortcut(LogicalKeyboardKey.keyP), onSelected: () => PlotDialog.show(context, doc)),
          const MenuEntry.divider(),
          MenuEntry('Close', shortcut: primaryShortcut(LogicalKeyboardKey.keyW), onSelected: () => _close(doc)),
        ]),
        MenuEntry('Edit', children: [
          MenuEntry('Undo', shortcut: primaryShortcut(LogicalKeyboardKey.keyZ), onSelected: () => _cmd('U')),
          MenuEntry('Redo', shortcut: primaryShortcut(LogicalKeyboardKey.keyZ, shift: true), onSelected: () => _cmd('REDO')),
          const MenuEntry.divider(),
          MenuEntry('Select All', shortcut: primaryShortcut(LogicalKeyboardKey.keyA), onSelected: () {
            doc.session.select(doc.drawing.modelSpaceEntities
                .where((e) => doc.drawing.isVisible(e) && !doc.drawing.isLayerLocked(e.layer))
                .map((e) => e.handle));
          }),
          MenuEntry('Erase', onSelected: () => _cmd('ERASE')),
        ]),
        MenuEntry('View', children: [
          MenuEntry('Zoom Extents', shortcut: primaryShortcut(LogicalKeyboardKey.digit0), onSelected: doc.view.zoomExtents),
          MenuEntry('Zoom In', shortcut: primaryShortcut(LogicalKeyboardKey.equal), onSelected: () => doc.view.zoomScale(1.5)),
          MenuEntry('Zoom Out', shortcut: primaryShortcut(LogicalKeyboardKey.minus), onSelected: () => doc.view.zoomScale(1 / 1.5)),
          MenuEntry('Zoom Window', onSelected: () => _cmd('ZOOM')),
          const MenuEntry.divider(),
          MenuEntry('Plan View', onSelected: () => doc.view.setNamedView(null)),
          for (final v in NamedView.values) MenuEntry(v.label, onSelected: () => doc.view.setNamedView(v)),
          const MenuEntry.divider(),
          for (final s in VisualStyle.values)
            MenuEntry('Visual Style: ${s.label}', onSelected: () {
              if (s != VisualStyle.wireframe2d && !doc.view.is3D) doc.view.setNamedView(NamedView.swIso);
              doc.view.visualStyle = s;
            }),
          MenuEntry('Toggle Perspective', onSelected: () => doc.view.perspective = !doc.view.perspective),
        ]),
        MenuEntry('Model', children: [
          for (final c in ['BOX', 'CYLINDER', 'CONE', 'SPHERE', 'TORUS', 'WEDGE']) MenuEntry(_title(c), onSelected: () => _cmd(c)),
          const MenuEntry.divider(),
          for (final c in ['EXTRUDE', 'REVOLVE', 'REGION']) MenuEntry(_title(c), onSelected: () => _cmd(c)),
          const MenuEntry.divider(),
          for (final c in ['UNION', 'SUBTRACT', 'INTERSECT', 'FILLETEDGE', 'CHAMFEREDGE']) MenuEntry(_title(c), onSelected: () => _cmd(c)),
          const MenuEntry.divider(),
          for (final c in ['SLICE', 'SPLITBODY', 'SPLITFACE', 'MOVEFACE', 'DRAFTFACE', 'JOINFACES', 'SHELL', 'SECTIONPLANE', 'EDITFEATURE'])
            MenuEntry(_title(c), onSelected: () => _cmd(c)),
          const MenuEntry.divider(),
          for (final c in ['MITRE', 'DRILLPRESS', 'ROUTER']) MenuEntry(_title(c), onSelected: () => _cmd(c)),
          const MenuEntry.divider(),
          MenuEntry('Mass Properties', onSelected: () => _cmd('MASSPROP')),
          MenuEntry('Import STEP/IGES/STL/3MF/F3D/SCAD…', onSelected: () => import3dDialog(doc)),
          MenuEntry('Export STEP…', onSelected: () => export3dDialog(doc)),
          MenuEntry('Export IGES…', onSelected: () => export3dDialog(doc, extension: 'iges')),
          MenuEntry('Export STL…', onSelected: () => export3dDialog(doc, extension: 'stl')),
          MenuEntry('Export 3MF…', onSelected: () => export3dDialog(doc, extension: '3mf')),
          MenuEntry('Export OpenSCAD…', onSelected: () => export3dDialog(doc, extension: 'scad')),
        ]),
        MenuEntry('Draw', children: [
          for (final c in ['LINE', 'PLINE', 'CIRCLE', 'ARC', 'RECTANG', 'ELLIPSE', 'POINT'])
            MenuEntry(_title(c), onSelected: () => _cmd(c)),
          const MenuEntry.divider(),
          for (final c in ['REGION', 'UNION', 'SUBTRACT', 'INTERSECT']) MenuEntry(_title(c), onSelected: () => _cmd(c)),
        ]),
        MenuEntry('Modify', children: [
          for (final c in ['MOVE', 'COPY', 'ROTATE', 'SCALE', 'MIRROR', 'OFFSET', 'TRIM', 'EXTEND', 'FILLET', 'ARRAY', 'EXPLODE', 'ERASE'])
            MenuEntry(_title(c), onSelected: () => _cmd(c)),
        ]),
        MenuEntry('Annotate', children: [
          for (final c in ['TEXT', 'MTEXT', 'DIMLINEAR', 'DIMALIGNED', 'DIMRADIUS', 'DIMDIAMETER', 'DIMANGULAR', 'DIMSTYLE', 'STYLE'])
            MenuEntry(_title(c), onSelected: () => _cmd(c)),
        ]),
        MenuEntry('Insert', children: [
          MenuEntry('Import SVG…', onSelected: () => importSvgDialog(doc)),
          const MenuEntry.divider(),
          MenuEntry('Attach DWG/DXF Reference…', onSelected: () => attachReference(doc, RefKind.xref)),
          MenuEntry('Attach Image…', onSelected: () => attachReference(doc, RefKind.image)),
          MenuEntry('Attach PDF…', onSelected: () => attachReference(doc, RefKind.pdf)),
          for (final c in ['XREF', 'XCLIP', 'IMAGECLIP', 'IMAGEADJUST', 'PDFCLIP']) MenuEntry(_title(c), onSelected: () => _cmd(c)),
          const MenuEntry.divider(),
          for (final c in ['BLOCK', 'INSERT', 'ATTDEF', 'ATTEDIT', 'HATCH'])
            MenuEntry(_title(c), onSelected: () => _cmd(c)),
          const MenuEntry.divider(),
          for (final c in ['LAYOUT', 'MVIEW', 'VPSCALE']) MenuEntry(_title(c), onSelected: () => _cmd(c)),
          const MenuEntry.divider(),
          for (final c in ['BEDIT', 'BPARAMETER', 'BACTION', 'BVSTATE', 'BLOOKUP', 'BCLOSE']) MenuEntry(_title(c), onSelected: () => _cmd(c)),
        ]),
        MenuEntry('Parametric', children: [
          for (final c in ['GCHORIZONTAL', 'GCVERTICAL', 'GCPERPENDICULAR', 'GCPARALLEL', 'GCTANGENT', 'GCCOINCIDENT',
            'GCCONCENTRIC', 'GCCOLLINEAR', 'GCEQUAL', 'GCSYMMETRIC', 'GCFIX'])
            MenuEntry(_title(c), onSelected: () => _cmd(c)),
          const MenuEntry.divider(),
          for (final c in ['DCLINEAR', 'DCALIGNED', 'DCRADIUS', 'DCDIAMETER', 'DCANGULAR']) MenuEntry(_title(c), onSelected: () => _cmd(c)),
          const MenuEntry.divider(),
          for (final c in ['AUTOCONSTRAIN', 'PARAMETERS', 'DELCONSTRAINT', 'CONSTRAINTBAR']) MenuEntry(_title(c), onSelected: () => _cmd(c)),
        ]),
        MenuEntry('Tools', children: [
          MenuEntry('Distance', onSelected: () => _cmd('DIST')),
          MenuEntry('List', onSelected: () => _cmd('LIST')),
          MenuEntry('Layer (command line)', onSelected: () => _cmd('LAYER')),
          const MenuEntry.divider(),
          MenuEntry('Reload Plugins', onSelected: () async {
            final host = ref.read(pluginHostProvider);
            for (final p in host.plugins.toList()) {
              host.unload(p.name);
            }
            _pluginsLoaded = false;
            await _loadPlugins();
          }),
          MenuEntry('Show Plugin Folder', onSelected: () => doc.session.message('User plugins: ${userPluginDirectory()}')),
          const MenuEntry.divider(),
          MenuEntry('Run Lua Script…', onSelected: () async {
            final file = await openFile(acceptedTypeGroups: [luaTypes]);
            if (file == null) return;
            if (!doc.session.isIdle) await doc.session.escape();
            unawaited(doc.session.script(['LUASCRIPT', file.path]));
          }),
        ]),
      ];

  static String _title(String c) => switch (c) {
        _ when c.startsWith('GC') => '${c[2]}${c.substring(3).toLowerCase()} Constraint',
        _ when c.startsWith('DC') => '${c[2]}${c.substring(3).toLowerCase()} Dimensional Constraint',
        'AUTOCONSTRAIN' => 'Auto Constrain',
        'DELCONSTRAINT' => 'Delete Constraints',
        'CONSTRAINTBAR' => 'Show/Hide Constraints',
        'PLINE' => 'Polyline',
        'RECTANG' => 'Rectangle',
        'MTEXT' => 'Multiline Text',
        'DIMLINEAR' => 'Linear Dimension',
        'DIMALIGNED' => 'Aligned Dimension',
        'DIMRADIUS' => 'Radius Dimension',
        'DIMDIAMETER' => 'Diameter Dimension',
        'DIMANGULAR' => 'Angular Dimension',
        'DIMSTYLE' => 'Dimension Style',
        'STYLE' => 'Text Style',
        'ATTDEF' => 'Attribute Definition',
        'ATTEDIT' => 'Edit Attributes',
        'MVIEW' => 'Layout Viewport',
        'VPSCALE' => 'Viewport Scale',
        'BEDIT' => 'Block Editor',
        'BPARAMETER' => 'Add Block Parameter',
        'BACTION' => 'Add Block Action',
        'SPLITBODY' => 'Split Body',
        'SPLITFACE' => 'Split Face',
        'MOVEFACE' => 'Move Face',
        'DRAFTFACE' => 'Draft Face',
        'MITRE' => 'Mitre Saw',
        'DRILLPRESS' => 'Drill Press',
        'ROUTER' => 'Router',
        'JOINFACES' => 'Join Faces',
        'SHELL' => 'Shell',
        'SLICE' => 'Slice',
        'SECTIONPLANE' => 'Section Plane (live)',
        'EDITFEATURE' => 'Edit Feature',
        'BVSTATE' => 'Visibility States',
        'BLOOKUP' => 'Lookup Table',
        'BCLOSE' => 'Close Block Editor',
        'XREF' => 'External References (command)',
        'XCLIP' => 'Clip Reference',
        'IMAGECLIP' => 'Clip Image',
        'IMAGEADJUST' => 'Adjust Image',
        'PDFCLIP' => 'Clip PDF',
        'FILLETEDGE' => 'Fillet Edges',
        'CHAMFEREDGE' => 'Chamfer Edges',
        _ => c[0] + c.substring(1).toLowerCase(),
      };

  /// Whether the keyboard focus is inside a text field (command line,
  /// properties panel inputs, dialogs) — arrows keep their caret meaning.
  bool _typingInField() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx?.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  static final _nudgeKeys = {
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.pageUp,
    LogicalKeyboardKey.pageDown,
  };

  KeyEventResult _globalKey(FocusNode node, KeyEvent e) {
    // Key-repeat (holding a key) is accepted only for the nudge keys.
    if (e is! KeyDownEvent && !(e is KeyRepeatEvent && _nudgeKeys.contains(e.logicalKey))) {
      return KeyEventResult.ignored;
    }
    final doc = ref.read(activeDocumentProvider);
    if (doc == null) return KeyEventResult.ignored;
    final s = doc.session.settings;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.f3:
        s.osnap = !s.osnap;
      case LogicalKeyboardKey.f7:
        s.grid = !s.grid;
      case LogicalKeyboardKey.f8:
        s.ortho = !s.ortho;
      case LogicalKeyboardKey.f9:
        s.gridSnap = !s.gridSnap;
      case LogicalKeyboardKey.f10:
        s.polar = !s.polar;
      case LogicalKeyboardKey.escape:
        doc.session.escape();
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.arrowRight:
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.arrowDown:
      case LogicalKeyboardKey.pageUp:
      case LogicalKeyboardKey.pageDown:
        // Arrow keys nudge the selection by the snap step: ←/→/↑/↓ move in
        // X/Y, PageUp/PageDown move in Z. Ignored while typing or mid-command.
        if (_commandFocus.hasFocus || !doc.session.isIdle || doc.session.selection.isEmpty ||
            HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed ||
            HardwareKeyboard.instance.isAltPressed || _typingInField()) {
          return KeyEventResult.ignored;
        }
        final step = doc.session.settings.snapSpacing;
        final delta = switch (e.logicalKey) {
          LogicalKeyboardKey.arrowLeft => Vec3(-step, 0, 0),
          LogicalKeyboardKey.arrowRight => Vec3(step, 0, 0),
          LogicalKeyboardKey.arrowDown => Vec3(0, -step, 0),
          LogicalKeyboardKey.arrowUp => Vec3(0, step, 0),
          LogicalKeyboardKey.pageDown => Vec3(0, 0, -step),
          _ => Vec3(0, 0, step),
        };
        doc.session.nudgeSelection(delta);
      default:
        // Route printable keys to the command line when it is not focused.
        final ch = e.character;
        if (!_commandFocus.hasFocus && ch != null && ch.trim().isNotEmpty && !HardwareKeyboard.instance.isMetaPressed &&
            !HardwareKeyboard.instance.isControlPressed) {
          _commandLineKey.currentState?.insert(ch);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final docs = ref.watch(documentsProvider);
    final doc = docs.current!;
    final theme = Theme.of(context);
    final menus = _menus(doc);
    return AppMenus(
      menus: menus,
      child: CallbackShortcuts(
        bindings: useNativeMenus ? const {} : _shortcutBindings(menus),
        child: Focus(
          autofocus: true,
          onKeyEvent: _globalKey,
          child: Scaffold(
            body: Column(children: [
              CadToolbar(doc: doc),
              const Divider(height: 1),
              _Tabs(
                docs: docs,
                onSelect: _docs.activate,
                onClose: _close,
                onNew: _docs.newDrawing,
              ),
              Expanded(
                child: Row(children: [
                  Expanded(
                    child: Column(children: [
                      FileNoticeBar(doc: doc, reloadDrawing: () => _reload(doc)),
                      Expanded(
                        child: Stack(children: [
                          Positioned.fill(
                            child: Listener(
                              onPointerDown: (_) => _commandFocus.requestFocus(),
                              child: CadViewport(
                                  key: ObjectKey(doc),
                                  session: doc.session,
                                  controller: doc.view,
                                  overlays: const [paintConstraints],
                                  rasters: doc.rasters),
                            ),
                          ),
                          Positioned(top: 8, right: 8, child: View3DBar(doc: doc)),
                        ]),
                      ),
                      LayoutTabs(doc: doc),
                    ]),
                  ),
                  VerticalDivider(width: 1, color: theme.dividerColor),
                  SizedBox(
                    width: 300,
                    child: Column(children: [
                      Expanded(
                        flex: 3,
                        child: DefaultTabController(
                          length: 4,
                          child: Column(children: [
                            const TabBar(
                              tabs: [
                                Tab(height: 30, text: 'Layers'),
                                Tab(key: Key('referencesTab'), height: 30, text: 'References'),
                                Tab(key: Key('featuresTab'), height: 30, text: 'Features'),
                                Tab(key: Key('scriptTab'), height: 30, text: 'Script'),
                              ],
                              labelStyle: TextStyle(fontSize: 12),
                            ),
                            Expanded(
                              child: TabBarView(children: [
                                LayerPanel(doc: doc),
                                ReferencesPanel(doc: doc),
                                FeaturesPanel(doc: doc),
                                ScriptPanel(doc: doc),
                              ]),
                            ),
                          ]),
                        ),
                      ),
                      const Divider(height: 1),
                      Expanded(flex: 2, child: PropertiesPanel(doc: doc)),
                    ]),
                  ),
                ]),
              ),
              const Divider(height: 1),
              CommandLine(key: _commandLineKey, doc: doc, focusNode: _commandFocus),
              StatusBar(doc: doc),
            ]),
          ),
        ),
      ),
    );
  }

  Map<ShortcutActivator, VoidCallback> _shortcutBindings(List<MenuEntry> menus) {
    final out = <ShortcutActivator, VoidCallback>{};
    void walk(MenuEntry m) {
      if (m.shortcut != null && m.onSelected != null) out[m.shortcut!] = m.onSelected!;
      m.children?.forEach(walk);
    }

    menus.forEach(walk);
    return out;
  }
}

class _Tabs extends StatelessWidget {
  final DocumentsState docs;
  final ValueChanged<int> onSelect;
  final ValueChanged<DocumentState> onClose;
  final VoidCallback onNew;
  const _Tabs({required this.docs, required this.onSelect, required this.onClose, required this.onNew});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: 32,
      color: theme.colorScheme.surfaceContainerLowest,
      child: Row(children: [
        for (var i = 0; i < docs.documents.length; i++)
          ListenableBuilder(
            listenable: docs.documents[i],
            builder: (context, _) {
              final d = docs.documents[i];
              final active = identical(d, docs.current);
              return InkWell(
                onTap: () => onSelect(i),
                child: Container(
                  padding: const EdgeInsets.only(left: 12, right: 4),
                  decoration: BoxDecoration(
                    color: active ? theme.colorScheme.surfaceContainerHigh : null,
                    border: Border(bottom: BorderSide(color: active ? theme.colorScheme.primary : Colors.transparent, width: 2)),
                  ),
                  child: Row(children: [
                    Text('${d.name}${d.dirty ? ' •' : ''}', style: const TextStyle(fontSize: 12)),
                    IconButton(
                      iconSize: 14,
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close),
                      onPressed: () => onClose(d),
                    ),
                  ]),
                ),
              );
            },
          ),
        IconButton(iconSize: 16, tooltip: 'New drawing', icon: const Icon(Icons.add), onPressed: onNew),
      ]),
    );
  }
}
