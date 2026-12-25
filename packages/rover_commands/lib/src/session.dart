import 'dart:async';

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'commands/dynblock.dart';
import 'input_parser.dart';
import 'observable.dart';
import 'osnap.dart';
import 'registry.dart';
import 'tooling.dart';
import 'selection.dart';
import 'settings.dart';

/// Thrown into a running command when the user presses Escape.
class CommandCancelled implements Exception {
  const CommandCancelled();
  @override
  String toString() => '*Cancel*';
}

/// Thrown by commands for user-facing errors that end the command.
class CommandError implements Exception {
  final String message;
  const CommandError(this.message);
  @override
  String toString() => message;
}

sealed class PromptResult {
  const PromptResult();
}

final class PointResult extends PromptResult {
  final Vec3 point;
  const PointResult(this.point);
}

final class KeywordResult extends PromptResult {
  final String keyword;
  const KeywordResult(this.keyword);
}

final class ValueResult extends PromptResult {
  final double value;
  const ValueResult(this.value);
}

final class StringResult extends PromptResult {
  final String value;
  const StringResult(this.value);
}

/// The user pressed Enter on an empty input.
final class NoneResult extends PromptResult {
  const NoneResult();
}

enum PromptKind { point, distance, angle, number, keyword, string, selection, entity }

/// The pointer transform mode shown as a gadget on the current selection.
enum GizmoMode { none, move, rotate }

typedef PreviewBuilder = List<Curve2> Function(Vec3 cursor);

/// Builds world-space preview polylines for a cursor position (3D views).
typedef PreviewBuilder3 = List<List<Vec3>> Function(Vec3 cursor);

/// An outstanding request for user input.
class Prompt {
  final PromptKind kind;
  final String message;
  final List<String> keywords;
  final Vec3? base;
  final PreviewBuilder? preview;
  final PreviewBuilder3? preview3;
  final String? defaultValue;

  /// For "opposite corner" prompts: the first window corner.
  final Vec2? windowFrom;

  /// Whether a bare number is direct-distance entry along the cursor. When
  /// false it yields a [ValueResult] instead (e.g. a radius at a pick prompt).
  final bool directDistance;
  final Completer<PromptResult> _completer = Completer();

  Prompt(this.kind, this.message,
      {this.keywords = const [],
      this.base,
      this.preview,
      this.preview3,
      this.defaultValue,
      this.windowFrom,
      this.directDistance = true});

  String get displayText {
    final b = StringBuffer(message);
    if (keywords.isNotEmpty) b.write(' [${keywords.join('/')}]');
    if (defaultValue != null) b.write(' <$defaultValue>');
    b.write(':');
    return b.toString();
  }

  /// Shortcut letters: the leading capitals (or digits) of a keyword.
  static String shortcut(String k) {
    final m = RegExp(r'^[A-Z0-9]+').firstMatch(k);
    return (m?.group(0) ?? k).toUpperCase();
  }

  String? matchKeyword(String input) {
    final u = input.trim().toUpperCase();
    if (u.isEmpty) return null;
    for (final k in keywords) {
      if (k.toUpperCase() == u) return k;
    }
    for (final k in keywords) {
      if (u.startsWith(shortcut(k)) && k.toUpperCase().startsWith(u)) return k;
    }
    return null;
  }
}

/// Hooks the UI provides for view commands.
abstract interface class ViewHost {
  void zoomExtents();
  void zoomWindow(BBox2 box);
  void zoomScale(double factor);
}

/// Visual styles for 3D views (AutoCAD VSCURRENT).
enum VisualStyle {
  wireframe2d('2D Wireframe'),
  wireframe('Wireframe'),
  hidden('Hidden'),
  shaded('Shaded'),
  shadedEdges('Shaded with Edges'),
  conceptual('Conceptual');

  final String label;
  const VisualStyle(this.label);
}

/// 3D view operations (implemented by the viewport controller).
abstract interface class View3DHost {
  /// Switches to a named 3D view, or back to the plan view when `null`.
  void setNamedView(NamedView? view);

  /// Shows the plan view of [frame]: looking down its Z axis with Y up.
  void setPlanView(Frame3 frame);

  /// The current 3D camera, or `null` in the plan view. Setting it enters
  /// a 3D view (or returns to plan for `null`).
  Camera3? get camera;
  set camera(Camera3? c);

  /// The frame parallel to the screen (X right, Y up, Z toward the eye),
  /// for `UCS View`. `null` in the flat plan view.
  Frame3? get viewFrame;
  VisualStyle get visualStyle;
  set visualStyle(VisualStyle s);
  bool get perspective;
  set perspective(bool v);
  bool get is3D;
}

/// One interactive command session per open drawing.
class CommandSession with Observable {
  final Drawing drawing;
  final DraftingSettings settings;
  final CommandRegistry registry;
  final OsnapEngine osnap;
  ViewHost? viewHost;

  /// Replaces 2D picking (e.g. ray picking in 3D views). Receives the
  /// world point of the click and the pick tolerance; returns hit
  /// candidates nearest first, or `null` to defer to 2D picking.
  List<Entity>? Function(Vec2 world, double tolerance)? picker;

  /// Pick candidates at [world], nearest first.
  List<Entity> pickAt(Vec2 world, double tolerance) =>
      picker?.call(world, tolerance) ?? pickCandidates(drawing, world, tolerance, space: space);

  Entity? pick(Vec2 world, double tolerance) => pickAt(world, tolerance).firstOrNull;

  /// Replaces 2D feature picking (e.g. ray picking in 3D views), like
  /// [picker] but returning the entity and geometric feature.
  (Entity, AlignFeature)? Function(Vec2 world, double tolerance)? featurePicker;

  /// The feature under [world] for ALIGN, or `null`.
  (Entity, AlignFeature)? featureAt(Vec2 world, double tolerance) =>
      featurePicker?.call(world, tolerance) ?? alignFeatureAt(drawing, world, tolerance, space: space);

  /// Replaces 2D solid-edge picking (ray picking in 3D views); returns the
  /// solid and its 1-based B-rep edge index, or `null` to fall back.
  (Solid3dEntity, int)? Function(Vec2 world, double tolerance)? edgePicker;

  /// Replaces 2D solid-face picking (ray picking in 3D views); returns the
  /// solid, its 1-based B-rep face index, the hit point and the face
  /// normal, or `null` to fall back.
  (Solid3dEntity, int, Vec3, Vec3)? Function(Vec2 world, double tolerance)? facePicker;

  /// Optional 3D object snap (installed by the 3D viewport): the nearest
  /// entity grip within pick tolerance of the pointer, keeping its real Z.
  /// Receives the enabled osnap modes for filtering (corner=END, edge
  /// centre=MID, face centre=CEN, generic point=NODE). Called before the
  /// 2D osnap pass; `null` when not in a 3D view or no grip qualifies.
  (Vec3 point, OsnapMode mode, Handle entity)? Function(Set<OsnapMode> modes)? snap3d;

  /// Entity excluded from [snap3d] — the solid whose grip is being dragged.
  Handle? snap3dExclude;

  /// Host services available to commands (e.g. plot output), keyed by name.
  final Map<String, Object> services = {};

  final List<String> history = [];
  final _messages = StreamController<String>.broadcast(sync: true);

  Set<Handle> _selection = {};
  List<Handle> _previous = [];
  Handle? lastCreated;
  Vec3? lastPoint;
  String? lastCommand;

  CommandDef? _active;
  Prompt? _prompt;
  Vec3? _cursor;
  SnapResult? _snap;
  List<Curve2> _preview = const [];
  List<List<Vec3>> _preview3 = const [];
  double pixelSize = 1;
  Vec2? _idleWindowFrom;
  Set<OsnapMode>? _oneShot;
  Handle? _space;

  /// Active pointer transform mode (gizmo): set by the host UI, not commands.
  GizmoMode _gizmoMode = GizmoMode.none;

  /// Entities highlighted while a selection prompt is collecting objects.
  Set<Handle> _collecting = {};

  CommandSession(this.drawing, {DraftingSettings? settings, CommandRegistry? registry})
      : settings = settings ?? DraftingSettings(),
        registry = registry ?? CommandRegistry(),
        osnap = OsnapEngine(drawing) {
    drawing.changes.listen((c) {
      if (c.erased.isNotEmpty) _selection.removeAll(c.erased);
    });
  }

  // --------------------------------------------------------------- state

  Stream<String> get messages => _messages.stream;
  CommandDef? get activeCommand => _active;
  Prompt? get prompt => _prompt;
  String get promptText => _prompt?.displayText ?? 'Command:';
  Vec3? get cursor => _cursor;
  SnapResult? get snap => _snap;
  List<Curve2> get preview => _preview;

  /// The pending prompt's 3D preview polylines (world space).
  List<List<Vec3>> get preview3 => _preview3;
  Set<Handle> get selection => Set.unmodifiable(_selection);
  Set<Handle> get highlighted => {..._selection, ..._collecting};
  bool get isIdle => _active == null;

  /// Pointer transform mode shown on the current selection: axis arrows for
  /// [GizmoMode.move], rotation rings for [GizmoMode.rotate].
  GizmoMode get gizmoMode => _gizmoMode;
  set gizmoMode(GizmoMode m) {
    if (m != _gizmoMode) {
      _gizmoMode = m;
      notifyListeners();
    }
  }

  /// A virtual-tool model (drill press, saw, ...) a running command has
  /// installed so the viewport can show its gadget and ghost preview.
  /// Cleared when the command finishes or is cancelled.
  VirtualTool? get tool => _tool;
  set tool(VirtualTool? v) {
    if (!identical(v, _tool)) {
      _tool = v;
      notifyListeners();
    }
  }

  VirtualTool? _tool;

  /// The block definition being edited in the block editor, or `null`.
  BlockDef? get editingBlock {
    final s = space;
    if (drawing.layoutSpaces.contains(s)) return null;
    for (final b in drawing.blocks) {
      if (b.recordHandle == s) return b;
    }
    return null;
  }

  /// Space to return to when the block editor closes.
  Handle? blockEditorReturn;

  /// The space new objects go into and selection works in: model space or a
  /// layout's paper space block record.
  Handle get space => _space ?? drawing.modelSpace;

  /// The active user coordinate system: typed coordinates, pointer
  /// projection, and ortho/polar tracking work in this frame.
  Frame3 get ucs {
    loadSavedUcs();
    return _ucs;
  }

  Frame3 _ucs = Frame3.world;
  final List<Frame3> _ucsStack = [];
  bool _ucsLoaded = false;
  set ucs(Frame3 f) => setUcs(f);

  /// Switches the UCS, pushing the old frame for `UCS Previous` and
  /// recording it in the drawing header so it survives save/reload.
  void setUcs(Frame3 f, {bool push = true, String? name}) {
    if (push && !_ucs.equals(f)) _ucsStack.add(_ucs);
    if (_ucsStack.length > 10) _ucsStack.removeAt(0);
    _ucs = f;
    drawing.header
      ..setPoint(r'$UCSORG', f.origin)
      ..setPoint(r'$UCSXDIR', f.xAxis)
      ..setPoint(r'$UCSYDIR', f.yAxis);
    message(name ?? (f.isWorld ? 'Current UCS: World' : 'Current UCS changed.'));
    notifyListeners();
  }

  /// Restores the previous UCS, or `null` when the stack is empty.
  Frame3? popUcs() {
    final f = _ucsStack.isEmpty ? null : _ucsStack.removeLast();
    if (f != null) setUcs(f, push: false);
    return f;
  }

  /// Loads the UCS saved in the drawing header (once per session).
  void loadSavedUcs() {
    if (_ucsLoaded) return;
    _ucsLoaded = true;
    final h = drawing.header;
    final o = h.getPoint(r'$UCSORG'), x = h.getPoint(r'$UCSXDIR'), y = h.getPoint(r'$UCSYDIR');
    if (o != null && x != null && y != null && x.lengthSquared > 1e-24 && y.lengthSquared > 1e-24) {
      _ucs = Frame3(o, x, y);
    }
  }

  /// The [world] point in UCS coordinates.
  Vec3 toUcs(Vec3 world) => ucs.toLocal(world);

  /// The UCS point (u, v, w) in world coordinates.
  Vec3 fromUcs(Vec3 local) => ucs.toWorld(local);

  /// Switches the current space, cancelling selection.
  void setSpace(Handle space) {
    if (space == this.space) return;
    _space = space;
    _selection = {};
    _idleWindowFrom = null;
    notifyListeners();
  }

  /// Active selection window: (first corner, crossing?).
  (Vec2, bool)? get pendingWindow {
    final from = _prompt?.windowFrom ?? (_active == null ? _idleWindowFrom : null);
    if (from == null || _cursor == null) return null;
    return (from, _cursor!.x < from.x);
  }

  void message(String text) {
    history.add(text);
    if (history.length > 2000) history.removeRange(0, history.length - 2000);
    _messages.add(text);
    notifyListeners();
  }

  void select(Iterable<Handle> handles, {bool add = true}) {
    if (add) {
      _selection.addAll(handles);
    } else {
      _selection.removeAll(handles);
    }
    notifyListeners();
  }

  void clearSelection() {
    if (_selection.isEmpty) return;
    _previous = _selection.toList();
    _selection = {};
    notifyListeners();
  }

  /// Moves every selected entity by [delta] in one undoable transaction.
  /// Returns the number of entities moved.
  int nudgeSelection(Vec3 delta) {
    if (!isIdle) return 0;
    final sel = [for (final h in _selection) if (drawing[h] != null) drawing[h]!];
    if (sel.isEmpty) return 0;
    final m = Matrix4.translation(delta);
    var moved = 0, skipped = 0;
    drawing.transaction((tx) {
      for (final e in sel) {
        final t = e.transform3(m) ?? e.transform(planarMatrix3(m));
        if (t != null) {
          tx.replace(t);
          moved++;
        } else {
          skipped++;
        }
      }
    }, name: 'NUDGE');
    final axis = delta.x != 0 ? 'X' : delta.y != 0 ? 'Y' : 'Z';
    final d = delta.x != 0 ? delta.x : delta.y != 0 ? delta.y : delta.z;
    message('$moved object(s) moved ${d > 0 ? '+' : ''}$d in $axis.');
    if (skipped > 0) message('$skipped object(s) could not be moved.');
    return moved;
  }

  // ------------------------------------------------------------- input

  Completer<void>? _quiet;
  Future<void> _waitQuiet() => (_quiet ??= Completer<void>()).future;
  void _signalQuiet() {
    final q = _quiet;
    _quiet = null;
    q?.complete();
  }

  /// Resolves the effective point for a raw cursor position (world).
  SnapResult resolvePoint(Vec3 raw) {
    final p = _prompt;
    final aperture = settings.aperturePixels * pixelSize;
    if (p == null || p.kind == PromptKind.selection || p.kind == PromptKind.entity || p.windowFrom != null) {
      return SnapResult(raw);
    }
    final modes = _oneShot ?? (settings.osnap ? settings.modes : const <OsnapMode>{});
    if (modes.isNotEmpty) {
      // 3D grip snap first: keeps the real Z so solids can be aligned
      // vertically, not just in plan.
      if (snap3d?.call(modes) case final s3?) {
        return SnapResult(s3.$1, mode: s3.$2, entity: s3.$3);
      }
    }
    final s = osnap.snap(raw.xy, aperture, modes, base: p.base?.xy, space: space);
    if (s != null) {
      // Snap points drop onto the UCS drawing plane, like AutoCAD.
      final local = ucs.toLocal(s.point);
      return SnapResult(ucs.toWorld(Vec3(local.x, local.y, 0)), mode: s.mode, entity: s.entity);
    }
    // Ortho, polar and grid tracking work in the UCS plane.
    final u = ucs.toLocal(raw).xy;
    final b = p.base == null ? null : ucs.toLocal(p.base!).xy;
    final (pt, aid, polar) = applyDraftingAids(u, settings, base: b, tolerance: aperture);
    return SnapResult(ucs.toWorld(pt.toVec3()), aid: aid, polarAngle: polar);
  }

  /// Cursor moved to the world point [world].
  void hover3(Vec3 world, double pixelSize) {
    this.pixelSize = pixelSize;
    _cursor = world;
    _snap = resolvePoint(world);
    _preview = _prompt?.preview?.call(_snap!.point) ?? const [];
    _preview3 = _prompt?.preview3?.call(_snap!.point) ?? const [];
    notifyListeners();
  }

  /// Cursor moved to [world] on the Z = 0 plane.
  void hover(Vec2 world, double pixelSize) => hover3(world.toVec3(), pixelSize);

  /// A click at the world point [world].
  Future<void> click3(Vec3 world, {double? pixelSize, bool shift = false}) {
    if (pixelSize != null) this.pixelSize = pixelSize;
    final p = _prompt;
    if (_active == null || p == null) {
      _idleClick(world, shift);
      return Future.value();
    }
    final snapped = resolvePoint(world).point;
    _oneShot = null;
    return _resolve(PointResult(snapped));
  }

  /// A click at [world] on the Z = 0 plane.
  Future<void> click(Vec2 world, {double? pixelSize, bool shift = false}) => click3(world.toVec3(), pixelSize: pixelSize, shift: shift);

  void _idleClick(Vec3 world3, bool shift) {
    final world = world3.xy;
    final tol = settings.pickboxPixels * pixelSize;
    if (_idleWindowFrom != null) {
      final from = _idleWindowFrom!;
      _idleWindowFrom = null;
      final box = BBox2.fromCorners(from, world);
      final hits = world.x < from.x ? selectCrossing(drawing, box, space: space) : selectWindow(drawing, box, space: space);
      select(hits.map((e) => e.handle), add: !shift);
      return;
    }
    // Clicking a grip of a selected entity starts grip editing.
    final gripTol = settings.aperturePixels * pixelSize;
    for (final h in _selection) {
      final e = drawing[h];
      if (e is InsertEntity) {
        for (final g in dynamicGrips(drawing, e)) {
          if (g.world.distanceTo(world) <= gripTol) {
            unawaited(_run(CommandDef('DYNGRIP', (ctx) => editDynamicGrip(ctx, e, g)), remember: false));
            return;
          }
        }
      }
      if (e == null) continue;
      final grips = e.gripPoints;
      for (var i = 0; i < grips.length; i++) {
        if (grips[i].distanceTo(world) <= gripTol) {
          startGripEdit(e, i);
          return;
        }
      }
    }
    final e = pick(world, tol);
    if (e != null) {
      select([e.handle], add: !shift);
    } else {
      _idleWindowFrom = world;
      notifyListeners();
    }
  }

  /// Starts a grip edit on [e]: the entity is dragged by that grip and
  /// dropped on the picked point. In 3D views, drops snap to other
  /// entities' 3D grips (corners, edge centres, face centres) with their
  /// real Z — which is how solids get aligned.
  void startGripEdit(Entity e, int index) {
    final grips3 = e.gripPoints3;
    final base3 = index < grips3.length ? grips3[index] : e.gripPoints[index].toVec3();
    final def = CommandDef('GRIPEDIT', (ctx) async {
      snap3dExclude = e.handle;
      try {
        final r = await ctx.getPoint('Specify stretch point', base: base3, preview3: (p) {
          // World-space outline of the moved entity — in a 3D view this is
          // the real solid ghost, not the plan-projected wireframe.
          return e.moveGrip3(index, p)?.previewCurves3 ?? const [];
        });
        if (r is PointResult) {
          final moved = e.moveGrip3(index, r.point);
          if (moved != null) ctx.transaction((tx) => tx.replace(moved));
        }
      } finally {
        snap3dExclude = null;
      }
    });
    unawaited(_run(def, remember: false));
  }

  /// Text typed on the command line (submitted with Enter or Space).
  Future<void> submitText(String text) {
    final p = _prompt;
    if (_active == null) {
      final t = text.trim();
      if (t.isEmpty) {
        if (lastCommand != null) return runCommand(lastCommand!);
        return Future.value();
      }
      return runCommand(t);
    }
    if (p == null) return Future.value();
    history.add('${p.displayText} $text');
    final r = _parseText(p, text);
    if (r == null) {
      final mode = OsnapMode.fromAbbreviation(text.trim());
      if (mode != null && (p.kind == PromptKind.point || p.kind == PromptKind.distance)) {
        _oneShot = {mode};
        message('${mode.label} snap for next point');
        return Future.value();
      }
      message(_invalidMessage(p));
      return Future.value();
    }
    return _resolve(r);
  }

  Future<void> enter() => submitText('');

  /// Escape cancels the active command, or clears selection when idle.
  Future<void> escape() {
    if (_active == null) {
      _idleWindowFrom = null;
      _gizmoMode = GizmoMode.none;
      clearSelection();
      notifyListeners();
      return Future.value();
    }
    final p = _prompt;
    _prompt = null;
    _preview = const [];
    _preview3 = const [];
    p?._completer.completeError(const CommandCancelled());
    return _waitQuiet();
  }

  Future<void> _resolve(PromptResult r) {
    final p = _prompt;
    if (p == null) return Future.value();
    _prompt = null;
    _preview = const [];
    _preview3 = const [];
    if (r is PointResult && p.kind == PromptKind.point) lastPoint = r.point;
    p._completer.complete(r);
    return _waitQuiet();
  }

  String _invalidMessage(Prompt p) => switch (p.kind) {
        PromptKind.point => 'Point or option keyword required.',
        PromptKind.distance => 'Requires numeric distance or two points.',
        PromptKind.angle => 'Requires valid numeric angle or second point.',
        PromptKind.number => 'Requires a number.',
        PromptKind.keyword => 'Invalid option keyword.',
        PromptKind.selection => 'Invalid selection option.',
        _ => 'Invalid input.',
      };

  /// Parses typed coordinates as a world point: UCS input unless `#`.
  PointResult? _parsePoint(String t) {
    final c = parseCoordinate(t, last: lastPoint == null ? null : ucs.toLocal(lastPoint!));
    if (c == null) return null;
    return PointResult(c.$2 ? c.$1 : ucs.toWorld(c.$1));
  }

  PromptResult? _parseText(Prompt p, String text) {
    final t = text.trim();
    if (t.isEmpty && p.kind != PromptKind.string) {
      return p.defaultValue != null ? _parseText(_withoutDefault(p), p.defaultValue!) : const NoneResult();
    }
    final kw = p.matchKeyword(t);
    if (kw != null) return KeywordResult(kw);
    switch (p.kind) {
      case PromptKind.point:
        final c = _parsePoint(t);
        if (c != null) return c;
        final n = parseNumber(t);
        if (n != null && !p.directDistance) return ValueResult(n);
        final base = p.base ?? lastPoint;
        if (n != null && base != null && _cursor != null) {
          // Direct distance entry along the (ortho/polar-constrained) cursor
          // direction, computed in the UCS plane.
          final b = ucs.toLocal(base).xy;
          final aim = applyDraftingAids(ucs.toLocal(_cursor!).xy, settings, base: b,
                  tolerance: settings.aperturePixels * pixelSize)
              .$1;
          final dir = (aim - b).normalized;
          if (dir != Vec2.zero) return PointResult(ucs.toWorld((b + dir * n).toVec3()));
        }
        return null;
      case PromptKind.distance || PromptKind.number:
        final n = parseNumber(t);
        if (n != null) return ValueResult(n);
        return _parsePoint(t);
      case PromptKind.angle:
        final a = parseAngle(t);
        if (a != null) return ValueResult(a);
        return _parsePoint(t);
      case PromptKind.string:
        return StringResult(text);
      case PromptKind.selection || PromptKind.entity:
        return _parsePoint(t);
      case PromptKind.keyword:
        return null;
    }
  }

  Prompt _withoutDefault(Prompt p) =>
      Prompt(p.kind, p.message, keywords: p.keywords, base: p.base, windowFrom: p.windowFrom,
          directDistance: p.directDistance);

  // ----------------------------------------------------------- commands

  /// Starts a command by name or alias.
  Future<void> runCommand(String name) {
    final def = registry.lookup(name);
    if (def == null) {
      message('Unknown command "${name.toUpperCase()}". Press F1 for help.');
      return Future.value();
    }
    if (_active != null) {
      message('A command is already active.');
      return Future.value();
    }
    history.add('Command: ${def.name}');
    return _run(def);
  }

  Future<void> _run(CommandDef def, {bool remember = true}) {
    final wait = _waitQuiet();
    _active = def;
    _idleWindowFrom = null;
    if (remember) lastCommand = def.name;
    notifyListeners();
    drawing.beginUndoGroup(def.name);
    () async {
      try {
        await def.run(CommandContext._(this, def));
      } on CommandCancelled {
        message('*Cancel*');
      } on CommandError catch (e) {
        message(e.message);
      } catch (e) {
        message('Error in ${def.name}: $e');
      } finally {
        drawing.endUndoGroup();
        _active = null;
        _prompt = null;
        _preview = const [];
        _preview3 = const [];
        _collecting = {};
        _oneShot = null;
        notifyListeners();
        _signalQuiet();
      }
    }();
    return wait;
  }

  Future<PromptResult> _request(Prompt p) {
    _prompt = p;
    if (_cursor != null) {
      _snap = resolvePoint(_cursor!);
      _preview = p.preview?.call(_snap!.point) ?? const [];
      _preview3 = p.preview3?.call(_snap!.point) ?? const [];
    }
    notifyListeners();
    _signalQuiet();
    return p._completer.future;
  }

  /// Runs a sequence of inputs (for scripts and tests). Each item is typed
  /// text; a [Vec2] is a click.
  Future<void> script(Iterable<Object> inputs) async {
    for (final i in inputs) {
      if (i is Vec2) {
        await click3(i.toVec3());
      } else if (i is Vec3) {
        await click3(i);
      } else {
        await submitText('$i');
      }
    }
  }

  void dispose() => _messages.close();
}

/// The API available to a running command.
class CommandContext {
  final CommandSession session;
  final CommandDef command;
  CommandContext._(this.session, this.command);

  Drawing get drawing => session.drawing;
  DraftingSettings get settings => session.settings;

  /// The active user coordinate system.
  Frame3 get ucs => session.ucs;

  /// [world] expressed in UCS coordinates.
  Vec3 toUcs(Vec3 world) => session.ucs.toLocal(world);

  /// The UCS-plane coordinate (u, v) in world coordinates.
  Vec3 fromUcs(Vec2 p) => session.ucs.toWorld(p.toVec3());

  /// [world] as UCS-plane 2D coordinates.
  Vec2 uv(Vec3 world) => toUcs(world).xy;

  /// The 2D affine mapping UCS-plane coordinates onto world XY, for entity
  /// geometry stored as world 2D curves plus an elevation.
  Matrix3 get ucsToWorldXY => Matrix3(
      ucs.xAxis.x, ucs.xAxis.y, ucs.yAxis.x, ucs.yAxis.y, ucs.origin.x, ucs.origin.y);

  /// Transforms UCS-space preview curves to world XY for display.
  List<Curve2> previewFromUcs(Iterable<Curve2> curves) =>
      [for (final c in curves) c.transform(ucsToWorldXY)];

  void message(String text) => session.message(text);

  /// Properties for newly created entities (current layer etc.).
  EntityCommon newCommon() {
    final h = drawing.header;
    return EntityCommon(
      layer: h.currentLayer,
      color: AcColor(h.getInt(r'$CECOLOR') ?? 256),
      linetype: h.getString(r'$CELTYPE') ?? 'ByLayer',
      lineweight: h.getInt(r'$CELWEIGHT') ?? Lineweight.byLayer,
    );
  }

  T transaction<T>(T Function(Transaction tx) body) {
    final r = drawing.transaction(body, name: command.name);
    return r;
  }

  /// Adds entities and records the last created one.
  List<Entity> addAll(Iterable<Entity> entities) => transaction((tx) {
        final out = [for (final e in entities) tx.add(e, owner: session.space)];
        if (out.isNotEmpty) session.lastCreated = out.last.handle;
        return out;
      });

  Entity add(Entity e) => addAll([e]).first;

  Future<PromptResult> getPoint(String message,
          {Vec3? base,
          List<String> keywords = const [],
          PreviewBuilder? preview,
          PreviewBuilder3? preview3,
          String? defaultValue,
          bool directDistance = true}) =>
      session._request(Prompt(PromptKind.point, message,
          base: base,
          keywords: keywords,
          preview: preview,
          preview3: preview3,
          defaultValue: defaultValue,
          directDistance: directDistance));

  /// A world point, or `null` when the user presses Enter.
  Future<Vec3?> point(String message, {Vec3? base, PreviewBuilder? preview}) async {
    final r = await getPoint(message, base: base, preview: preview);
    return r is PointResult ? r.point : null;
  }

  /// A distance typed or measured from [base] (or from two picked points).
  /// Returns [ValueResult], [KeywordResult], or [NoneResult].
  Future<PromptResult> getDistanceOrKeyword(String message,
      {Vec3? base, List<String> keywords = const [], String? defaultValue, PreviewBuilder? preview}) async {
    final r = await session._request(Prompt(PromptKind.distance, message,
        base: base, keywords: keywords, defaultValue: defaultValue, preview: preview));
    if (r is PointResult) {
      if (base != null) return ValueResult(r.point.distanceTo(base));
      final second = await point('Specify second point', base: r.point,
          preview: (c) => [Line2(r.point.xy, c.xy)]);
      return second == null ? const NoneResult() : ValueResult(second.distanceTo(r.point));
    }
    return r;
  }

  Future<double?> getDistance(String message, {Vec3? base, String? defaultValue, PreviewBuilder? preview}) async {
    final r = await getDistanceOrKeyword(message, base: base, defaultValue: defaultValue, preview: preview);
    return r is ValueResult ? r.value : null;
  }

  /// An angle in radians, typed in degrees or measured from [base].
  /// Picked-point angles are measured in the UCS XY plane.
  Future<double?> getAngle(String message, {Vec3? base, String? defaultValue, PreviewBuilder? preview}) async {
    Vec2 uv(Vec3 p) => session.ucs.toLocal(p).xy;
    final r = await session._request(Prompt(PromptKind.angle, message,
        base: base, defaultValue: defaultValue, preview: preview));
    switch (r) {
      case ValueResult(:final value):
        return value;
      case PointResult(:final point):
        if (base != null) return (uv(point) - uv(base)).angle;
        final second = await this.point('Specify second point', base: point, preview: (c) => [Line2(point.xy, c.xy)]);
        return second == null ? null : (uv(second) - uv(point)).angle;
      default:
        return null;
    }
  }

  Future<double?> getNumber(String message, {String? defaultValue}) async {
    final r = await session._request(Prompt(PromptKind.number, message, defaultValue: defaultValue));
    return r is ValueResult ? r.value : null;
  }

  /// One of [keywords], or `null` (or [defaultKeyword]) on Enter.
  Future<String?> getKeyword(String message, List<String> keywords, {String? defaultKeyword}) async {
    final r = await session._request(Prompt(PromptKind.keyword, message, keywords: keywords, defaultValue: defaultKeyword));
    return r is KeywordResult ? r.keyword : null;
  }

  Future<String?> getString(String message, {String? defaultValue}) async {
    final r = await session._request(Prompt(PromptKind.string, message, defaultValue: defaultValue));
    if (r is StringResult) return r.value.isEmpty ? defaultValue : r.value;
    return defaultValue;
  }

  /// Picks a single entity; returns the entity and pick point, or `null` on
  /// Enter. When an option keyword is entered, [onKeyword] is called and
  /// `null` is returned.
  Future<(Entity, Vec2)?> getEntity(String message, {List<String> keywords = const [], void Function(String)? onKeyword}) async {
    while (true) {
      final r = await session._request(Prompt(PromptKind.entity, message, keywords: keywords));
      switch (r) {
        case PointResult(:final point):
          final e = session.pick(point.xy, settings.pickboxPixels * session.pixelSize);
          if (e != null) return (e, point.xy);
          this.message('No object found.');
        case KeywordResult(:final keyword):
          onKeyword?.call(keyword);
          return null;
        default:
          return null;
      }
    }
  }

  /// Collects a selection set. Uses the pickfirst selection if there is one.
  /// Entities in [exclude] are avoided by point picks (e.g. the set already
  /// collected by an earlier prompt of the same command).
  Future<List<Entity>> getSelection({String message = 'Select objects', bool usePickfirst = true, Set<Handle> exclude = const {}}) async {
    if (usePickfirst && session._selection.isNotEmpty) {
      final sel = [for (final h in session._selection) if (drawing[h] != null) drawing[h]!];
      session.clearSelection();
      return sel;
    }
    final picked = <Handle>{};
    session._collecting = picked;
    var removing = false;
    void apply(Iterable<Entity> es) {
      final hs = es.map((e) => e.handle);
      removing ? picked.removeAll(hs) : picked.addAll(hs);
      this.message('${es.length} found, ${picked.length} total');
    }

    const kws = ['ALL', 'Last', 'Previous', 'Window', 'Crossing', 'Fence', 'Remove', 'Add'];
    while (true) {
      final r = await session._request(Prompt(PromptKind.selection, removing ? 'Remove objects' : message, keywords: kws));
      switch (r) {
        case NoneResult():
          session._collecting = {};
          session._previous = picked.toList();
          return [for (final h in picked) if (drawing[h] != null) drawing[h]!];
        case PointResult(:final point):
          final cands = session.pickAt(point.xy, settings.pickboxPixels * session.pixelSize);
          // When several entities are stacked under the cursor, add the
          // first one not already picked (or remove the first that is).
          final e = cands
                  .where((c) => picked.contains(c.handle) == removing && !exclude.contains(c.handle))
                  .firstOrNull ??
              cands.firstOrNull;
          if (e != null) {
            apply([e]);
          } else {
            final corner = await session._request(Prompt(PromptKind.point, 'Specify opposite corner', windowFrom: point.xy));
            if (corner is PointResult) {
              final box = BBox2.fromCorners(point.xy, corner.point.xy);
              apply(corner.point.x < point.x
                  ? selectCrossing(drawing, box, space: session.space)
                  : selectWindow(drawing, box, space: session.space));
            }
          }
        case KeywordResult(:final keyword):
          switch (keyword) {
            case 'ALL':
              apply(drawing.entitiesOf(session.space).where((e) => isSelectable(drawing, e) && !(e is ViewportEntity && e.isSheet)));
            case 'Last':
              final l = session.lastCreated;
              if (l != null && drawing[l] != null) apply([drawing[l]!]);
            case 'Previous':
              apply([for (final h in session._previous) if (drawing[h] != null) drawing[h]!]);
            case 'Window' || 'Crossing':
              final a = await point('Specify first corner');
              if (a == null) break;
              final b = await session._request(Prompt(PromptKind.point, 'Specify opposite corner', windowFrom: a.xy));
              if (b is PointResult) {
                final box = BBox2.fromCorners(a.xy, b.point.xy);
                apply(keyword == 'Window'
                    ? selectWindow(drawing, box, space: session.space)
                    : selectCrossing(drawing, box, space: session.space));
              }
            case 'Fence':
              final pts = <Vec3>[];
              while (true) {
                final p = await point(pts.isEmpty ? 'Specify first fence point' : 'Specify next fence point',
                    base: pts.lastOrNull, preview: (c) => pts.isEmpty ? [] : [Polyline2.fromPoints([...pts.map((q) => q.xy), c.xy])]);
                if (p == null) break;
                pts.add(p);
              }
              apply(selectFence(drawing, [for (final p in pts) p.xy], space: session.space));
            case 'Remove':
              removing = true;
            case 'Add':
              removing = false;
          }
        default:
          break;
      }
    }
  }

  /// Preview curves for [entities] transformed by [m].
  List<Curve2> previewTransformed(List<Entity> entities, Matrix3 m) => [
        for (final e in entities)
          if (e.transform(m) case final t?) ...drawing.curvesOf(t)
      ];

  /// Preview curves for a 3D transform (moves solids, carries Z).
  List<Curve2> previewTransformed3(List<Entity> entities, Matrix4 m) => [
        for (final e in entities)
          if (e.transform3(m) case final t?) ...drawing.curvesOf(t)
      ];
}
