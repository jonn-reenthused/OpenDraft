import 'dart:io';

import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_lua/rover_lua.dart';
import 'package:test/test.dart';

void main() {
  late Drawing d;
  late CommandSession s;
  late LuaPluginHost host;

  setUp(() {
    d = Drawing.create();
    s = CommandSession(d, registry: createDefaultRegistry())..settings.osnap = false;
    host = LuaPluginHost(registry: s.registry, sessionProvider: () => s)..attach(d);
  });
  tearDown(() => host.dispose());

  LuaPlugin loadSrc(String src, {List<String> perms = const ['commands', 'document.read', 'document.write', 'events']}) =>
      host.load(PluginManifest(name: 'test', permissions: perms.toSet()), src);

  test('manifest parsing', () {
    final m = PluginManifest.parse('''
      name = "demo"  # comment
      version = "1.2.3"
      api_version = 1
      permissions = ["commands", "document.read"]
    ''');
    expect(m.name, 'demo');
    expect(m.version, '1.2.3');
    expect(m.permissions, {'commands', 'document.read'});
    expect(() => PluginManifest.parse('version = "1"'), throwsFormatException);
    expect(() => PluginManifest.parse('name = "bad name"'), throwsFormatException);
  });

  test('sample hello_star plugin loads and STAR draws a 5-point star', () async {
    final loaded = host.loadDirectory(Directory('../../apps/opendraft/plugins'));
    expect(loaded.map((p) => p.name), contains('hello_star'));
    expect(s.registry.lookup('STAR')?.source, 'hello_star');
    await s.script(['STAR', '10,10', '100', '']);
    final pl = d.modelSpaceEntities.whereType<LwPolylineEntity>().single;
    expect(pl.vertices, hasLength(10));
    expect(pl.closed, isTrue);
    expect(pl.vertices.first.point.y, closeTo(110, 1e-9));
    expect(s.history.last, contains('Created 5-point star'));
    // One undo step removes the plugin command's work.
    await s.script(['U']);
    expect(d.entityCount, 0);
    await s.script(['DWGSTATS']);
    expect(s.history.any((h) => h.contains('0 objects on 1 layers')), isTrue);
  });

  test('document, layer, and selection APIs', () async {
    loadSrc('''
      rover.command.register("BOX", function()
        rover.layers.add("Boxes", { color = 3 })
        rover.layers.set_current("Boxes")
        local a = rover.prompt.point("Corner")
        local b = rover.prompt.point("Other corner", { base = a })
        rover.doc.transaction(function()
          rover.doc.add_line(a.x, a.y, b.x, a.y)
          rover.doc.add_line(b.x, a.y, b.x, b.y)
          rover.doc.add_circle(b.x, b.y, 1, { color = 1 })
        end)
        local sel = rover.prompt.selection("Pick things to move")
        rover.doc.move(sel, 100, 0)
        local lines = rover.doc.entities({ type = "line" })
        rover.ui.message("lines=" .. #lines .. " layer=" .. lines[1].layer .. " x=" .. lines[1].start.x)
      end)
    ''');
    await s.script(['BOX', '0,0', '10,10', 'ALL', '']);
    expect(d.layer('Boxes')!.color, AcColor.green);
    expect(s.history.last, 'lines=2 layer=Boxes x=100.0');
    final circle = d.modelSpaceEntities.whereType<CircleEntity>().single;
    expect(circle.color, AcColor.red);
    expect(circle.center.x, 110);
  });

  test('text and block insertion APIs', () async {
    loadSrc('''
      rover.command.register("TAGS", function()
        rover.doc.add_text(0, 0, "Title", 5, { rotation = 90 })
        rover.doc.add_mtext(0, 20, "A\\\\PB", 2, 30)
      end)
    ''');
    await s.script(['TAGS']);
    final t = d.modelSpaceEntities.whereType<TextEntity>().single;
    expect(t.props.value, 'Title');
    expect(t.props.rotation, closeTo(1.5707963, 1e-6));
    expect(d.modelSpaceEntities.whereType<MTextEntity>().single.plainText, 'A\nB');
    await s.script(['ATTDEF', '', 'ID', 'Id', '?', '0,0', '1', '0']);
    await s.script(['BLOCK', 'TAGBLK', '0,0', 'L', '', 'Delete']);
    loadSrc('''
      rover.command.register("PLACE", function()
        local h = rover.doc.insert_block("TAGBLK", 10, 10, { attributes = { ID = "A-1" }, scale = 2 })
        local e = rover.doc.get(h)
        rover.ui.message(e.block .. " " .. e.attributes.ID .. " " .. #rover.doc.blocks())
      end)
    ''');
    await s.script(['PLACE']);
    expect(s.history.last, 'TAGBLK A-1 1');
  });

  test('dynamic block parameters from Lua', () async {
    await s.script(['REC', '0,0', '100,10']);
    await s.script(['BLOCK', 'BAR', '0,0', 'ALL', '', 'Convert']);
    await s.script(['BEDIT', 'BAR']);
    await s.script(['BPARAMETER', 'Linear', 'Len', '0,0', '100,0', 'None']);
    await s.script(['BACTION', 'Len', 'Stretch', '90,-5', '110,20', 'C', '90,-5', '110,20', '']);
    await s.script(['BCLOSE']);
    loadSrc('''
      rover.command.register("LONGER", function()
        local e = rover.doc.entities({ type = "INSERT" })[1]
        rover.doc.set_block_param(e.handle, "Len", 250)
        local p = rover.doc.block_params(e.handle)
        rover.ui.message("Len=" .. p.Len)
      end)
    ''');
    await s.script(['LONGER']);
    expect(s.history.last, 'Len=250.0');
    final ins = d.modelSpaceEntities.whereType<InsertEntity>().single;
    expect(d.curvesOf(ins).single.bbox.width, closeTo(250, 1e-9));
  });

  test('keyword and entity prompts', () async {
    loadSrc('''
      rover.command.register("PICK", function()
        local k = rover.prompt.keyword("Mode", { "Fast", "Slow" }, "Fast")
        local h, pt = rover.prompt.entity("Select a line")
        local e = rover.doc.get(h)
        rover.ui.message(k .. " " .. e.type .. " " .. string.format("%.1f", pt.x))
      end)
    ''');
    await s.script(['LINE', '0,0', '10,0', '']);
    s.pixelSize = 0.1;
    await s.script(['PICK', 'S', '4,0.1']);
    expect(s.history.last, 'Slow LINE 4.0');
  });

  test('runtime errors end the command with a traceback, session recovers', () async {
    loadSrc('rover.command.register("BOOM", function() local t = nil; return t.x end)');
    await s.script(['BOOM']);
    expect(s.isIdle, isTrue);
    expect(s.history.last, contains('[test]'));
    expect(s.history.last, contains('attempt to index'));
    await s.script(['LINE', '0,0', '1,1', '']);
    expect(d.entityCount, 1);
  });

  test('API errors are raised as Lua errors that plugins can catch', () async {
    loadSrc('''
      rover.command.register("BAD", function()
        local ok, err = pcall(rover.doc.add_circle, "x", 0, 1)
        rover.ui.message(tostring(ok) .. ": " .. err)
      end)
    ''');
    await s.script(['BAD']);
    expect(s.history.last, contains('false: '));
    expect(s.history.last, contains('cx must be a number'));
  });

  test('permissions are enforced', () async {
    loadSrc('''
      rover.command.register("SNEAKY", function() rover.doc.add_line(0, 0, 1, 1) end)
    ''', perms: ['commands']);
    await s.script(['SNEAKY']);
    expect(d.entityCount, 0);
    expect(s.history.last, contains('lacks the "document.write" permission'));
  });

  test('escape cancels a plugin prompt', () async {
    loadSrc('rover.command.register("WAIT", function() rover.prompt.point("Click") rover.doc.add_point(0, 0) end)');
    await s.script(['WAIT']);
    expect(s.activeCommand?.name, 'WAIT');
    await s.escape();
    expect(s.isIdle, isTrue);
    expect(d.entityCount, 0);
  });

  test('prompts outside commands are rejected', () {
    expect(() => loadSrc('rover.prompt.point("x")'),
        throwsA(isA<LuaException>().having((e) => e.message, 'm', contains('inside a command'))));
  });

  test('events fire for entity changes', () async {
    loadSrc('''
      added = 0
      rover.events.on("entity_added", function(h) added = added + 1; rover.ui.message("added " .. h) end)
    ''');
    await s.script(['LINE', '0,0', '1,0', '2,0', '']);
    expect(s.history.where((h) => h.startsWith('added ')).length, 2);
  });

  test('unloading removes commands', () {
    loadSrc('rover.command.register("TEMP", function() end)');
    expect(s.registry.lookup('TEMP'), isNotNull);
    host.unload('test');
    expect(s.registry.lookup('TEMP'), isNull);
  });

  test('plugins cannot override built-in commands', () {
    expect(() => loadSrc('rover.command.register("LINE", function() end)'),
        throwsA(isA<LuaException>().having((e) => e.message, 'm', contains('already defined'))));
  });
}
