import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_state.dart';

const luaTypes = XTypeGroup(label: 'Lua scripts', extensions: ['lua']);

/// Editor draft, shared across documents and kept while switching tabs.
String _scriptDraft = '''-- OpenDraft Lua script. Press Run (or F5) to execute.
-- rover.cad adds solids and returns their handles; boolean ops consume the
-- operands into parametric features (see the Features panel).

local cad = rover.cad

local plate = cad.box{ size = {60, 40, 6} }
for _, x in ipairs({10, 50}) do
  for _, y in ipairs({10, 30}) do
    local hole = cad.cylinder{ r = 3, h = 10 }
    cad.move(hole, {x, y, -2})
    plate = cad.difference{ plate, hole }
  end
end

local rib = cad.wedge{ size = {8, 40, 14} }
cad.union{ plate, rib }
''';

/// Lua script editor: write code, Run it against the current drawing.
class ScriptPanel extends ConsumerStatefulWidget {
  final DocumentState doc;
  const ScriptPanel({super.key, required this.doc});

  @override
  ConsumerState<ScriptPanel> createState() => _ScriptPanelState();
}

class _ScriptPanelState extends ConsumerState<ScriptPanel> {
  late final TextEditingController _ctrl;
  String? _filePath;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: _scriptDraft);
  }

  @override
  void dispose() {
    _scriptDraft = _ctrl.text;
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    _scriptDraft = _ctrl.text;
    final s = widget.doc.session;
    if (!s.isIdle) await s.escape();
    if (!s.isIdle) return;
    unawaited(ref.read(pluginHostProvider).runInSession(s, _ctrl.text, name: _filePath ?? 'script'));
  }

  Future<void> _open() async {
    final file = await openFile(acceptedTypeGroups: [luaTypes]);
    if (file == null) return;
    _ctrl.text = await file.readAsString();
    _filePath = file.path;
    _scriptDraft = _ctrl.text;
  }

  Future<void> _save() async {
    final loc = await getSaveLocation(
      suggestedName: _filePath?.split(Platform.pathSeparator).last ?? 'script.lua',
      acceptedTypeGroups: [luaTypes],
    );
    if (loc == null) return;
    await File(loc.path).writeAsString(_ctrl.text);
    _filePath = loc.path;
    widget.doc.session.message('Saved $_filePath');
  }

  @override
  Widget build(BuildContext context) {
    const mono = TextStyle(
        fontFamily: 'Menlo', fontFamilyFallback: ['Consolas', 'DejaVu Sans Mono', 'monospace'], fontSize: 12);
    return Column(children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(children: [
          IconButton(
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              tooltip: 'Run script (F5)',
              icon: const Icon(Icons.play_arrow),
              onPressed: _run),
          IconButton(
              iconSize: 16,
              visualDensity: VisualDensity.compact,
              tooltip: 'Open .lua file',
              icon: const Icon(Icons.folder_open),
              onPressed: _open),
          IconButton(
              iconSize: 16,
              visualDensity: VisualDensity.compact,
              tooltip: 'Save script',
              icon: const Icon(Icons.save),
              onPressed: _save),
          const Spacer(),
          if (_filePath != null)
            Expanded(
                child: Text(_filePath!.split(Platform.pathSeparator).last,
                    overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: Colors.grey))),
        ]),
      ),
      const Divider(height: 1),
      Expanded(
        child: Shortcuts(
          shortcuts: const {SingleActivator(LogicalKeyboardKey.f5): _RunIntent()},
          child: Actions(
            actions: {_RunIntent: CallbackAction<_RunIntent>(onInvoke: (_) => _run())},
            child: TextField(
              controller: _ctrl,
              style: mono,
              maxLines: null,
              expands: true,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(
                  contentPadding: EdgeInsets.all(8),
                  border: InputBorder.none,
                  hintText: '-- Lua script (rover.cad, rover.doc, rover.prompt …)'),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// F5 = run script.
class _RunIntent extends Intent {
  const _RunIntent();
}
