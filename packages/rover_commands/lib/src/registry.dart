import 'session.dart';

typedef CommandBody = Future<void> Function(CommandContext ctx);

/// A named command.
class CommandDef {
  final String name;
  final String description;
  final CommandBody run;

  /// Group for menus / ribbon (e.g. Draw, Modify).
  final String group;

  /// Plugin that registered the command, or `null` for built-ins.
  final String? source;

  const CommandDef(this.name, this.run, {this.description = '', this.group = 'General', this.source});
}

/// Command and alias lookup.
class CommandRegistry {
  final Map<String, CommandDef> _commands = {};
  final Map<String, String> _aliases = {};

  void register(CommandDef def) => _commands[def.name.toUpperCase()] = def;
  void unregister(String name) => _commands.remove(name.toUpperCase());
  void alias(String alias, String command) => _aliases[alias.toUpperCase()] = command.toUpperCase();

  Iterable<CommandDef> get commands => _commands.values;
  Map<String, String> get aliases => Map.unmodifiable(_aliases);

  /// Resolves a typed name or alias. A leading `_` (international) or `-`
  /// (command-line variant) is ignored when no exact match exists.
  CommandDef? lookup(String input) {
    var n = input.trim().toUpperCase();
    if (_commands[n] case final d?) return d;
    if (_aliases[n] case final a?) return _commands[a];
    while (n.startsWith('_') || n.startsWith('-') || n.startsWith("'")) {
      n = n.substring(1);
      if (_commands[n] case final d?) return d;
      if (_aliases[n] case final a?) return _commands[a];
    }
    return null;
  }

  /// Loads aliases from AutoCAD PGP syntax (`L, *LINE`).
  void loadPgp(String content) {
    for (final raw in content.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith(';')) continue;
      final m = RegExp(r'^([^,\s]+)\s*,\s*\*(\S+)').firstMatch(line);
      if (m != null) alias(m[1]!, m[2]!);
    }
  }

  /// Command names starting with [prefix] (for autocomplete).
  List<String> complete(String prefix) {
    final p = prefix.trim().toUpperCase();
    if (p.isEmpty) return const [];
    return [
      ..._commands.keys.where((k) => k.startsWith(p)),
      ..._aliases.keys.where((k) => k.startsWith(p) && !_commands.containsKey(k)),
    ]..sort();
  }
}

/// Default aliases, following acad.pgp.
const defaultPgp = '''
L, *LINE
PL, *PLINE
C, *CIRCLE
A, *ARC
REC, *RECTANG
EL, *ELLIPSE
PO, *POINT
E, *ERASE
M, *MOVE
CO, *COPY
CP, *COPY
RO, *ROTATE
SC, *SCALE
MI, *MIRROR
O, *OFFSET
TR, *TRIM
EX, *EXTEND
F, *FILLET
X, *EXPLODE
S, *STRETCH
LA, *LAYER
DI, *DIST
LI, *LIST
U, *UNDO
Z, *ZOOM
OS, *OSNAP
DT, *TEXT
T, *MTEXT
MT, *MTEXT
ED, *TEXTEDIT
DDEDIT, *TEXTEDIT
ST, *STYLE
B, *BLOCK
I, *INSERT
ATT, *ATTDEF
ATE, *ATTEDIT
DLI, *DIMLINEAR
DAL, *DIMALIGNED
DRA, *DIMRADIUS
DDI, *DIMDIAMETER
DAN, *DIMANGULAR
D, *DIMSTYLE
DST, *DIMSTYLE
H, *HATCH
BH, *HATCH
LT, *LINETYPE
LTS, *LTSCALE
COL, *COLOR
LW, *LWEIGHT
MV, *MVIEW
LO, *LAYOUT
BE, *BEDIT
BC, *BCLOSE
BPARAM, *BPARAMETER
AC, *BACTION
''';
