import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:rover_commands/rover_commands.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../app_state.dart';

/// AutoCAD-style command line: history, prompt, and input.
class CommandLine extends StatefulWidget {
  final DocumentState doc;
  final FocusNode focusNode;
  const CommandLine({super.key, required this.doc, required this.focusNode});

  @override
  State<CommandLine> createState() => CommandLineState();
}

class CommandLineState extends State<CommandLine> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  final List<String> _recall = [];
  int _recallIndex = -1;

  CommandSession get _session => widget.doc.session;

  /// Inserts typed text from elsewhere (e.g. keys pressed in the viewport).
  void insert(String s) {
    _text.text += s;
    _text.selection = TextSelection.collapsed(offset: _text.text.length);
    widget.focusNode.requestFocus();
  }

  Future<void> _submit() async {
    final t = _text.text;
    _text.clear();
    if (t.trim().isNotEmpty) {
      _recall.add(t);
      _recallIndex = -1;
    }
    await _session.submitText(t);
    widget.focusNode.requestFocus();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = e.logicalKey;
    final isStringPrompt = _session.prompt?.kind == PromptKind.string;
    if (key == LogicalKeyboardKey.space && !isStringPrompt) {
      _submit();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      _text.clear();
      _session.escape();
      return KeyEventResult.handled;
    }
    // Arrows and PageUp/PageDown nudge the selection by the snap step when
    // there is nothing typed to edit (X/Y on arrows, Z on PageUp/Down).
    if (_text.text.isEmpty && _session.isIdle && _session.selection.isNotEmpty) {
      final step = _session.settings.snapSpacing;
      final delta = switch (key) {
        LogicalKeyboardKey.arrowLeft => Vec3(-step, 0, 0),
        LogicalKeyboardKey.arrowRight => Vec3(step, 0, 0),
        LogicalKeyboardKey.arrowDown => Vec3(0, -step, 0),
        LogicalKeyboardKey.arrowUp => Vec3(0, step, 0),
        LogicalKeyboardKey.pageDown => Vec3(0, 0, -step),
        LogicalKeyboardKey.pageUp => Vec3(0, 0, step),
        _ => null,
      };
      if (delta != null) {
        _session.nudgeSelection(delta);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.arrowUp && _recall.isNotEmpty) {
      _recallIndex = _recallIndex < 0 ? _recall.length - 1 : (_recallIndex - 1).clamp(0, _recall.length - 1);
      _text.text = _recall[_recallIndex];
      _text.selection = TextSelection.collapsed(offset: _text.text.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab && _session.isIdle) {
      final c = _session.registry.complete(_text.text);
      if (c.isNotEmpty) {
        _text.text = c.first;
        _text.selection = TextSelection.collapsed(offset: _text.text.length);
      }
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) &&
        _text.text.isEmpty &&
        _session.isIdle &&
        _session.selection.isNotEmpty) {
      _session.runCommand('ERASE');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const mono = TextStyle(fontFamily: 'Menlo', fontFamilyFallback: ['Consolas', 'DejaVu Sans Mono', 'monospace'], fontSize: 12.5);
    return ListenableBuilder(
      listenable: widget.doc.sessionChanges,
      builder: (context, _) {
        final history = _session.history;
        final start = history.length > 200 ? history.length - 200 : 0;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
        });
        return Container(
          color: theme.colorScheme.surfaceContainerLow,
          child: Column(children: [
            SizedBox(
              height: 92,
              child: ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                itemCount: history.length - start,
                itemBuilder: (_, i) => Text(history[start + i], style: mono.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(children: [
                Icon(Icons.chevron_right, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 4),
                Text(_session.promptText, style: mono.copyWith(color: theme.colorScheme.primary)),
                const SizedBox(width: 8),
                Expanded(
                  child: Focus(
                    onKeyEvent: _onKey,
                    child: ListenableBuilder(
                      listenable: _text,
                      builder: (context, _) {
                        final suggestions = _session.isIdle ? _session.registry.complete(_text.text).take(8).toList() : const <String>[];
                        return Row(children: [
                          Expanded(
                            child: TextField(
                              key: const Key('commandInput'),
                              controller: _text,
                              focusNode: widget.focusNode,
                              autofocus: true,
                              style: mono,
                              decoration: const InputDecoration(isDense: true, border: InputBorder.none, hintText: 'Type a command'),
                              onSubmitted: (_) => _submit(),
                            ),
                          ),
                          if (suggestions.isNotEmpty)
                            Text(suggestions.join('  '), style: mono.copyWith(color: theme.colorScheme.outline)),
                        ]);
                      },
                    ),
                  ),
                ),
              ]),
            ),
          ]),
        );
      },
    );
  }
}
