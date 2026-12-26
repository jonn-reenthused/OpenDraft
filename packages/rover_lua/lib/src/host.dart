import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import 'cad.dart';
import 'lua_state.dart';
import 'manifest.dart';
import 'runtime.dart';

/// The Lua `rover` API, built from the wrapped natives table.
const _apiLua = r'''
local W = ...
local yield, pack, unpack = coroutine.yield, table.pack, table.unpack

local function request(op, ...)
  if not coroutine.isyieldable() then
    error("rover.prompt." .. op .. " can only be used inside a command", 3)
  end
  return yield(op, ...)
end

rover = {
  api_version = 1,
  command = { register = W.register_command },
  prompt = {
    point = function(msg, opts) return request("point", msg, opts) end,
    distance = function(msg, opts) return request("distance", msg, opts) end,
    angle = function(msg, opts) return request("angle", msg, opts) end,
    number = function(msg, opts) return request("number", msg, opts) end,
    keyword = function(msg, keywords, default) return request("keyword", msg, keywords, default) end,
    string = function(msg, default) return request("string", msg, default) end,
    selection = function(msg) return request("selection", msg) end,
    entity = function(msg) return request("entity", msg) end,
  },
  doc = {
    add_line = W.add_line,
    add_circle = W.add_circle,
    add_arc = W.add_arc,
    add_polyline = W.add_polyline,
    add_point = W.add_point,
    add_text = W.add_text,
    add_mtext = W.add_mtext,
    insert_block = W.insert_block,
    blocks = W.blocks_list,
    block_params = W.block_params,
    set_block_param = W.set_block_param,
    entities = W.entities,
    get = W.get,
    erase = W.erase,
    move = W.move,
    rotate = W.rotate,
    scale = W.scale,
    set_props = W.set_props,
    undo = W.undo,
    transaction = function(fn, name)
      W.begin_group(name or "LUA")
      local ok, err = pcall(fn)
      W.end_group()
      if not ok then error(err, 0) end
    end,
  },
  layers = {
    list = W.layers_list,
    add = W.layer_add,
    set = W.layer_set,
    current = W.layer_current,
    set_current = W.layer_set_current,
  },
  -- Solid modeling (needs the OCCT kernel). Constructors add an entity and
  -- return its handle; booleans consume their operands into a parametric
  -- feature and return the result's handle.
  cad = {
    box = W.cad_box,
    cube = W.cad_box,
    cylinder = W.cad_cylinder,
    sphere = W.cad_sphere,
    torus = W.cad_torus,
    wedge = W.cad_wedge,
    polyhedron = W.cad_polyhedron,
    extrude = W.cad_extrude,
    linear_extrude = W.cad_extrude,
    revolve = W.cad_revolve,
    rotate_extrude = W.cad_revolve,
    union = W.cad_union,
    difference = W.cad_subtract,
    subtract = W.cad_subtract,
    intersection = W.cad_intersect,
    intersect = W.cad_intersect,
    move = W.cad_move,
    translate = W.cad_move,
    rotate = W.cad_rotate,
    scale = W.cad_scale,
    copy = W.cad_copy,
    mass = W.cad_mass,
  },
  events = { on = W.on_event },
  ui = { message = W.message },
  geom = {
    distance = function(a, b) return math.sqrt((b.x - a.x)^2 + (b.y - a.y)^2) end,
    polar = function(pt, angle, dist) return { x = pt.x + dist * math.cos(angle), y = pt.y + dist * math.sin(angle) } end,
    rad = math.rad,
    deg = math.deg,
  },
}
''';

/// A loaded plugin.
class LuaPlugin {
  final PluginManifest manifest;
  final LuaRuntime runtime;
  final String? directory;
  final List<String> commands = [];
  final Map<String, List<int>> handlers = {};
  LuaPlugin._(this.manifest, this.runtime, this.directory);

  String get name => manifest.name;
}

/// Loads Lua plugins and connects them to the command registry and the
/// active drawing.
class LuaPluginHost {
  final CommandRegistry registry;

  /// Returns the session commands and document calls operate on.
  final CommandSession? Function() sessionProvider;

  final Map<String, LuaPlugin> _plugins = {};
  final Map<LuaPlugin, CommandContext> _activeCtx = {};
  StreamSubscription<DrawingChange>? _changes;
  Drawing? _attached;
  bool _dispatching = false;

  /// Receives plugin load errors and messages when no session is active.
  void Function(String message)? onLog;

  int _scriptSeq = 0;

  LuaPluginHost({required this.registry, required this.sessionProvider, this.onLog}) {
    registry.register(CommandDef('LUASCRIPT', runFile,
        description: 'Runs a .lua script in this drawing', group: 'Scripting', source: 'lua'));
  }

  Iterable<LuaPlugin> get plugins => _plugins.values;

  /// Loads every plugin folder (containing `plugin.toml`) under [root].
  List<LuaPlugin> loadDirectory(Directory root) {
    if (!root.existsSync()) return const [];
    final out = <LuaPlugin>[];
    for (final dir in root.listSync().whereType<Directory>()) {
      final manifest = File(p.join(dir.path, 'plugin.toml'));
      if (!manifest.existsSync()) continue;
      try {
        final m = PluginManifest.parse(manifest.readAsStringSync());
        final main = File(p.join(dir.path, m.main));
        out.add(load(m, main.readAsStringSync(), directory: dir.path));
      } catch (e) {
        _log('Failed to load plugin in ${dir.path}: $e');
      }
    }
    return out;
  }

  /// Loads a plugin from a manifest and its main script.
  LuaPlugin load(PluginManifest manifest, String mainSource, {String? directory}) {
    if (manifest.apiVersion > 1) {
      throw LuaException('Plugin ${manifest.name} requires API version ${manifest.apiVersion}');
    }
    unload(manifest.name);
    late final LuaPlugin plugin;
    final rt = LuaRuntime(natives: _natives(() => plugin));
    plugin = LuaPlugin._(manifest, rt, directory);
    _plugins[manifest.name] = plugin;
    try {
      rt.run(_apiLua, name: 'rover_api', args: [rt.wrappedNatives]);
      rt.run(mainSource, name: '${manifest.name}/${manifest.main}');
    } catch (e) {
      unload(manifest.name);
      rethrow;
    }
    return plugin;
  }

  void unload(String name) {
    final plugin = _plugins.remove(name);
    if (plugin == null) return;
    for (final c in plugin.commands) {
      registry.unregister(c);
    }
    plugin.runtime.close();
  }

  void dispose() {
    for (final n in _plugins.keys.toList()) {
      unload(n);
    }
    registry.unregister('LUASCRIPT');
    _changes?.cancel();
  }

  // ------------------------------------------------------------ scripts

  /// Runs [source] as an ad-hoc script inside command [ctx] with full
  /// permissions (the user invoked it explicitly). The script body is a
  /// command coroutine, so `rover.prompt.*` works in it.
  Future<void> runSource(CommandContext ctx, String source, {String name = 'script'}) async {
    late final LuaPlugin plugin;
    plugin = LuaPlugin._(
        const PluginManifest(name: 'script', permissions: PluginPermission.all),
        LuaRuntime(natives: _natives(() => plugin)),
        null);
    try {
      plugin.runtime.run(_apiLua, name: 'rover_api', args: [plugin.runtime.wrappedNatives]);
      final ref = plugin.runtime.loadForRef(source, name: name);
      await _runCommand(plugin, ref, ctx);
    } finally {
      // Script-registered commands can't outlive the runtime: unload them
      // before closing or the registry would keep refs into a dead state.
      for (final c in plugin.commands) {
        registry.unregister(c);
      }
      plugin.runtime.close();
    }
  }

  /// The `LUASCRIPT` command: prompts for a `.lua` path (or takes [path])
  /// and runs the file as a script.
  Future<void> runFile(CommandContext ctx) async {
    final path = (await ctx.getString('Enter Lua file path (.lua)'))?.trim() ?? '';
    if (path.isEmpty) return;
    final String source;
    try {
      source = await File(path).readAsString();
    } on FileSystemException catch (e) {
      throw CommandError('Cannot read "$path": ${e.message}');
    }
    await runSource(ctx, source, name: p.basename(path));
  }

  /// Runs [source] as a one-shot command on [session] (which must be idle).
  /// For UI entry points that have no [CommandContext].
  Future<void> runInSession(CommandSession session, String source, {String name = 'script'}) {
    final cmd = 'LUASRC${++_scriptSeq}';
    registry.register(CommandDef(cmd, (ctx) => runSource(ctx, source, name: name),
        group: 'Scripting', source: 'lua'));
    return session.runCommand(cmd).whenComplete(() => registry.unregister(cmd));
  }

  /// Subscribes plugin event handlers to [drawing] changes.
  void attach(Drawing? drawing) {
    if (identical(drawing, _attached)) return;
    _changes?.cancel();
    _attached = drawing;
    _changes = drawing?.changes.listen(_dispatchChange);
  }

  void _dispatchChange(DrawingChange c) {
    if (_dispatching) return;
    _dispatching = true;
    try {
      for (final plugin in _plugins.values) {
        void fire(String event, Iterable<Handle> hs) {
          for (final ref in plugin.handlers[event] ?? const <int>[]) {
            for (final h in hs) {
              try {
                plugin.runtime.callRef(ref, [h.hex]);
              } on LuaException catch (e) {
                _log('[${plugin.name}] $event handler error: $e');
              }
            }
          }
        }

        fire('entity_added', c.added);
        fire('entity_modified', c.modified);
        fire('entity_erased', c.erased);
      }
    } finally {
      _dispatching = false;
    }
  }

  void _log(String message) {
    final s = sessionProvider();
    if (s != null) {
      s.message(message);
    } else {
      onLog?.call(message);
    }
  }

  // ------------------------------------------------------------- natives

  Map<String, LuaNative> _natives(LuaPlugin Function() pluginOf) {
    CommandSession session() {
      final ctx = _activeCtx[pluginOf()];
      final s = ctx?.session ?? sessionProvider();
      if (s == null) throw const LuaApiError('no active drawing');
      return s;
    }

    Drawing drawing() => session().drawing;

    void require(String perm) {
      if (!pluginOf().manifest.permissions.contains(perm)) {
        throw LuaApiError('plugin "${pluginOf().name}" lacks the "$perm" permission');
      }
    }

    String txName() => 'LUA:${pluginOf().name}';

    Handle addEntity(Entity e, Object? props) {
      require(PluginPermission.documentWrite);
      final s = session();
      final common = _applyProps(EntityCommon(layer: s.drawing.header.currentLayer), props);
      final stored = s.drawing.transaction((tx) => tx.add(e.withCommon(common)), name: txName());
      s.lastCreated = stored.handle;
      return stored.handle;
    }

    List<Entity> handles(Object? arg) {
      final list = arg is List ? arg : [arg];
      return [
        for (final h in list)
          if (Handle.tryParse('$h') case final hh? when drawing()[hh] != null) drawing()[hh]!
      ];
    }

    void transformAll(Object? arg, Matrix3 m) {
      require(PluginPermission.documentWrite);
      drawing().transaction((tx) {
        for (final e in handles(arg)) {
          if (e.transform(m) case final t?) tx.replace(t);
        }
      }, name: txName());
    }

    double n(Object? v, String what) =>
        v is num ? v.toDouble() : throw LuaApiError('$what must be a number');

    return {
      'message': (l, a) {
        session().message(a.map((x) => '$x').join(' '));
        return const [];
      },
      'register_command': (l, a) {
        require(PluginPermission.commands);
        final name = a.isNotEmpty ? a[0] : null;
        final fn = a.length > 1 ? a[1] : null;
        if (name is! String || !RegExp(r'^[A-Za-z][A-Za-z0-9_\-]*$').hasMatch(name)) {
          throw const LuaApiError('command name must be a word');
        }
        if (fn is! LuaFunctionArg) throw const LuaApiError('command function required');
        final opts = a.length > 2 && a[2] is Map ? a[2]! as Map : const <Object?, Object?>{};
        final plugin = pluginOf();
        final ref = fn.ref();
        final upper = name.toUpperCase();
        final existing = registry.lookup(upper);
        if (existing != null && existing.source != plugin.name) {
          throw LuaApiError('command $upper is already defined');
        }
        registry.register(CommandDef(upper, (ctx) => _runCommand(plugin, ref, ctx),
            description: '${opts['description'] ?? ''}',
            group: '${opts['group'] ?? 'Plugins'}',
            source: plugin.name));
        if (!plugin.commands.contains(upper)) plugin.commands.add(upper);
        return const [];
      },
      'add_line': (l, a) => [
            addEntity(LineEntity(Vec3(n(a[0], 'x1'), n(a[1], 'y1'), 0), Vec3(n(a[2], 'x2'), n(a[3], 'y2'), 0)),
                    a.elementAtOrNull(4))
                .hex
          ],
      'add_circle': (l, a) => [
            addEntity(CircleEntity(Vec3(n(a[0], 'cx'), n(a[1], 'cy'), 0), n(a[2], 'radius')), a.elementAtOrNull(3)).hex
          ],
      'add_arc': (l, a) => [
            addEntity(
                    ArcEntity(Vec3(n(a[0], 'cx'), n(a[1], 'cy'), 0), n(a[2], 'radius'),
                        degToRad(n(a[3], 'start angle')), degToRad(n(a[4], 'end angle'))),
                    a.elementAtOrNull(5))
                .hex
          ],
      'add_point': (l, a) => [addEntity(PointEntity(Vec3(n(a[0], 'x'), n(a[1], 'y'), 0)), a.elementAtOrNull(2)).hex],
      'add_polyline': (l, a) {
        final pts = a.isNotEmpty ? a[0] : null;
        if (pts is! List || pts.length < 2) throw const LuaApiError('polyline needs at least two points');
        final verts = [
          for (final pt in pts)
            LwVertex(_point(pt), bulge: pt is List && pt.length > 2 ? (pt[2] as num).toDouble() : (pt is Map ? (pt['bulge'] as num?)?.toDouble() ?? 0 : 0))
        ];
        return [addEntity(LwPolylineEntity(verts, closed: a.elementAtOrNull(1) == true), a.elementAtOrNull(2)).hex];
      },
      'add_text': (l, a) {
        final opts = a.elementAtOrNull(4) is Map ? a[4]! as Map : const <Object?, Object?>{};
        final p = TextProps(
          insertion: Vec3(n(a[0], 'x'), n(a[1], 'y'), 0),
          value: '${a.elementAtOrNull(2) ?? ''}',
          height: a.elementAtOrNull(3) == null ? 2.5 : n(a[3], 'height'),
          rotation: degToRad((opts['rotation'] as num?)?.toDouble() ?? 0),
          style: (opts['style'] as String?) ?? drawing().currentTextStyle,
        );
        return [addEntity(TextEntity(p), opts).hex];
      },
      'add_mtext': (l, a) {
        final opts = a.elementAtOrNull(5) is Map ? a[5]! as Map : const <Object?, Object?>{};
        return [
          addEntity(
                  MTextEntity(
                    insertion: Vec3(n(a[0], 'x'), n(a[1], 'y'), 0),
                    text: '${a.elementAtOrNull(2) ?? ''}',
                    height: a.elementAtOrNull(3) == null ? 2.5 : n(a[3], 'height'),
                    width: a.elementAtOrNull(4) == null ? 0 : n(a[4], 'width'),
                    attachment: ((opts['attachment'] as num?) ?? 1).toInt().clamp(1, 9),
                  ),
                  opts)
              .hex
        ];
      },
      'insert_block': (l, a) {
        final d = drawing();
        final name = '${a.elementAtOrNull(0)}';
        final b = d.block(name);
        if (b == null || b.isLayout) throw LuaApiError('no block named "$name"');
        final opts = a.elementAtOrNull(3) is Map ? a[3]! as Map : const <Object?, Object?>{};
        final sc = (opts['scale'] as num?)?.toDouble() ?? 1;
        final ins = InsertEntity(b.name, Vec3(n(a[1], 'x'), n(a[2], 'y'), 0),
            scale: Vec3(sc, sc, 1), rotation: degToRad((opts['rotation'] as num?)?.toDouble() ?? 0));
        final values = opts['attributes'] is Map
            ? {for (final e in (opts['attributes']! as Map).entries) '${e.key}'.toUpperCase(): '${e.value}'}
            : const <String, String>{};
        return [addEntity(ins.copyWith(attributes: d.buildAttributes(ins, values)), opts).hex];
      },
      'block_params': (l, a) {
        require(PluginPermission.documentRead);
        final e = handles(a.elementAtOrNull(0)).firstOrNull;
        if (e is! InsertEntity) throw const LuaApiError('expected a block reference handle');
        final v = drawing().dynamicValues(e);
        return [v.isEmpty ? null : {for (final x in v.entries) x.key: x.value}];
      },
      'set_block_param': (l, a) {
        require(PluginPermission.documentWrite);
        final e = handles(a.elementAtOrNull(0)).firstOrNull;
        if (e is! InsertEntity || !drawing().isDynamic(e)) throw const LuaApiError('expected a dynamic block reference');
        final name = '${a.elementAtOrNull(1)}';
        var v = a.elementAtOrNull(2);
        if (v is int) v = v.toDouble();
        if (v == null) throw const LuaApiError('value required');
        try {
          setDynamicValue(drawing(), e, name, v);
        } on StateError catch (err) {
          throw LuaApiError(err.message);
        }
        return const [];
      },
      'blocks_list': (l, a) {
        require(PluginPermission.documentRead);
        return [
          [for (final b in drawing().blocks) if (!b.isLayout && !b.name.startsWith('*')) b.name]
        ];
      },
      'entities': (l, a) {
        require(PluginPermission.documentRead);
        final f = a.isNotEmpty && a[0] is Map ? a[0]! as Map : const <Object?, Object?>{};
        final type = (f['type'] as String?)?.toUpperCase();
        final layer = (f['layer'] as String?)?.toUpperCase();
        return [
          [
            for (final e in drawing().modelSpaceEntities)
              if ((type == null || e.dxfType == type) && (layer == null || e.layer.toUpperCase() == layer)) entityToLua(e)
          ]
        ];
      },
      'get': (l, a) {
        require(PluginPermission.documentRead);
        final e = handles(a.elementAtOrNull(0)).firstOrNull;
        return [e == null ? null : entityToLua(e)];
      },
      'erase': (l, a) {
        require(PluginPermission.documentWrite);
        drawing().transaction((tx) {
          for (final e in handles(a.elementAtOrNull(0))) {
            tx.erase(e.handle);
          }
        }, name: txName());
        return const [];
      },
      'move': (l, a) {
        transformAll(a[0], Matrix3.translation(Vec2(n(a[1], 'dx'), n(a[2], 'dy'))));
        return const [];
      },
      'rotate': (l, a) {
        transformAll(a[0], Matrix3.rotationAbout(Vec2(n(a[1], 'cx'), n(a[2], 'cy')), degToRad(n(a[3], 'angle'))));
        return const [];
      },
      'scale': (l, a) {
        final f = n(a[3], 'factor');
        if (f <= 0) throw const LuaApiError('scale factor must be positive');
        transformAll(a[0], Matrix3.scalingAbout(Vec2(n(a[1], 'cx'), n(a[2], 'cy')), f));
        return const [];
      },
      'set_props': (l, a) {
        require(PluginPermission.documentWrite);
        drawing().transaction((tx) {
          for (final e in handles(a.elementAtOrNull(0))) {
            tx.replace(e.withCommon(_applyProps(e.common, a.elementAtOrNull(1))));
          }
        }, name: txName());
        return const [];
      },
      'undo': (l, a) {
        require(PluginPermission.documentWrite);
        return [drawing().undo()];
      },
      'begin_group': (l, a) {
        drawing().beginUndoGroup('${a.elementAtOrNull(0) ?? txName()}');
        return const [];
      },
      'end_group': (l, a) {
        drawing().endUndoGroup();
        return const [];
      },
      'layers_list': (l, a) {
        require(PluginPermission.documentRead);
        return [
          [
            for (final layer in drawing().layers)
              {
                'name': layer.name,
                'color': layer.color.aci,
                'on': layer.on,
                'frozen': layer.frozen,
                'locked': layer.locked,
                'linetype': layer.linetype,
              }
          ]
        ];
      },
      'layer_add': (l, a) {
        require(PluginPermission.documentWrite);
        final name = a.elementAtOrNull(0);
        if (name is! String || name.isEmpty) throw const LuaApiError('layer name required');
        final d = drawing();
        d.transaction((tx) {
          final base = d.layer(name) ?? LayerRecord(name: name);
          tx.putRecord(_applyLayerProps(base, a.elementAtOrNull(1)));
        }, name: txName());
        return const [];
      },
      'layer_set': (l, a) {
        require(PluginPermission.documentWrite);
        final d = drawing();
        final layer = d.layer('${a.elementAtOrNull(0)}');
        if (layer == null) throw LuaApiError('no layer named "${a.elementAtOrNull(0)}"');
        d.transaction((tx) => tx.putRecord(_applyLayerProps(layer, a.elementAtOrNull(1))), name: txName());
        return const [];
      },
      'layer_current': (l, a) => [drawing().header.currentLayer],
      'layer_set_current': (l, a) {
        require(PluginPermission.documentWrite);
        final d = drawing();
        final layer = d.layer('${a.elementAtOrNull(0)}');
        if (layer == null) throw LuaApiError('no layer named "${a.elementAtOrNull(0)}"');
        d.transaction((tx) => setCurrentLayer(tx, layer.name), name: txName());
        return const [];
      },
      'on_event': (l, a) {
        require(PluginPermission.events);
        final event = a.elementAtOrNull(0);
        final fn = a.elementAtOrNull(1);
        const known = {'entity_added', 'entity_modified', 'entity_erased'};
        if (event is! String || !known.contains(event)) {
          throw LuaApiError('unknown event "$event" (expected one of ${known.join(', ')})');
        }
        if (fn is! LuaFunctionArg) throw const LuaApiError('handler function required');
        pluginOf().handlers.putIfAbsent(event, () => []).add(fn.ref());
        return const [];
      },
      ...cadNatives(session: session, requirePerm: require),
    };
  }

  Future<void> _runCommand(LuaPlugin plugin, int fnRef, CommandContext ctx) async {
    final thread = plugin.runtime.newThread(fnRef);
    _activeCtx[plugin] = ctx;
    var args = <Object?>[];
    try {
      while (true) {
        final ResumeResult r;
        try {
          r = thread.resume(args);
        } on LuaException catch (e) {
          throw CommandError('[${plugin.name}] $e');
        }
        if (r is ResumeDone) return;
        args = await _perform(ctx, (r as ResumeYield).values);
      }
    } finally {
      _activeCtx.remove(plugin);
      thread.close();
    }
  }

  Future<List<Object?>> _perform(CommandContext ctx, List<Object?> req) async {
    final op = req.elementAtOrNull(0);
    final msg = '${req.elementAtOrNull(1) ?? ''}';
    final opts = req.elementAtOrNull(2) is Map ? req[2]! as Map : const <Object?, Object?>{};
    final base = opts['base'] == null ? null : _point(opts['base']).toVec3();
    final def = opts['default']?.toString();
    switch (op) {
      case 'point':
        final kws = [for (final k in (opts['keywords'] as List?) ?? const []) '$k'];
        final r = await ctx.getPoint(msg, base: base, keywords: kws, defaultValue: def,
            preview: base == null ? null : (c) => [Line2(base.xy, c.xy)]);
        return [
          switch (r) {
            PointResult(:final point) => _pointToLua(point),
            KeywordResult(:final keyword) => keyword,
            _ => null,
          }
        ];
      case 'distance':
        return [await ctx.getDistance(msg, base: base, defaultValue: def)];
      case 'angle':
        return [await ctx.getAngle(msg, base: base, defaultValue: def)];
      case 'number':
        return [await ctx.getNumber(msg, defaultValue: def)];
      case 'keyword':
        final kws = [for (final k in (req.elementAtOrNull(2) as List?) ?? const []) '$k'];
        return [await ctx.getKeyword(msg, kws, defaultKeyword: req.elementAtOrNull(3) as String?)];
      case 'string':
        return [await ctx.getString(msg, defaultValue: req.elementAtOrNull(2) as String?)];
      case 'selection':
        final sel = await ctx.getSelection(message: msg.isEmpty ? 'Select objects' : msg);
        return [
          [for (final e in sel) e.handle.hex]
        ];
      case 'entity':
        final r = await ctx.getEntity(msg.isEmpty ? 'Select object' : msg);
        return r == null ? [null] : [r.$1.handle.hex, _pointToLua(r.$2.toVec3())];
      default:
        throw CommandError('Unknown prompt "$op"');
    }
  }
}

Vec2 _point(Object? v) => switch (v) {
      {'x': final num x, 'y': final num y} => Vec2(x.toDouble(), y.toDouble()),
      [final num x, final num y, ...] => Vec2(x.toDouble(), y.toDouble()),
      _ => throw LuaApiError('expected a point {x=, y=} or {x, y}, got $v'),
    };

Map<String, double> _pointToLua(Vec3 p) => {'x': p.x, 'y': p.y, 'z': p.z};

EntityCommon _applyProps(EntityCommon c, Object? props) {
  if (props is! Map) return c;
  final color = props['color'];
  return c.copyWith(
    layer: props['layer'] as String?,
    color: color is int ? AcColor(color) : (color == 'bylayer' ? AcColor.byLayer : null),
    linetype: props['linetype'] as String?,
  );
}

LayerRecord _applyLayerProps(LayerRecord l, Object? props) {
  if (props is! Map) return l;
  final color = props['color'];
  return l.copyWith(
    color: color is int ? AcColor(color) : null,
    on: props['on'] as bool?,
    frozen: props['frozen'] as bool?,
    locked: props['locked'] as bool?,
    linetype: props['linetype'] as String?,
  );
}

/// Lua table representation of an entity.
Map<String, Object?> entityToLua(Entity e) {
  Map<String, double> pt(Vec3 p) => {'x': p.x, 'y': p.y};
  return {
    'handle': e.handle.hex,
    'type': e.dxfType,
    'layer': e.layer,
    'color': e.color.aci,
    ...switch (e) {
      LineEntity() => {'start': pt(e.start), 'end': pt(e.end), 'length': e.line.length},
      CircleEntity() => {'center': pt(e.center), 'radius': e.radius},
      ArcEntity() => {
          'center': pt(e.center),
          'radius': e.radius,
          'start_angle': radToDeg(e.startAngle),
          'end_angle': radToDeg(e.endAngle),
        },
      LwPolylineEntity() => {
          'closed': e.closed,
          'points': [
            for (final v in e.vertices) {'x': v.point.x, 'y': v.point.y, 'bulge': v.bulge}
          ],
        },
      PointEntity() => {'position': pt(e.location)},
      TextLikeEntity() => {'text': e.props.value, 'position': pt(e.props.insertion), 'height': e.props.height},
      MTextEntity() => {'text': e.plainText, 'position': pt(e.insertion), 'height': e.height},
      EllipseEntity() => {'center': pt(e.center), 'major_axis': pt(e.majorAxis), 'ratio': e.ratio},
      InsertEntity() => {
          'block': e.blockName,
          'position': pt(e.insertion),
          'rotation': radToDeg(e.rotation),
          'scale': {'x': e.scale.x, 'y': e.scale.y},
          'attributes': {for (final at in e.attributes) at.tag: at.props.value},
        },
      Solid3dEntity() => {
          'recipe': featureRecipe(e)?.op,
          'consumed': isFeatureConsumed(e),
        },
      _ => const <String, Object?>{},
    },
  };
}
