/// Plugin permissions.
abstract final class PluginPermission {
  static const commands = 'commands';
  static const documentRead = 'document.read';
  static const documentWrite = 'document.write';
  static const events = 'events';
  static const all = {commands, documentRead, documentWrite, events};
}

/// Metadata from a plugin's `plugin.toml`.
class PluginManifest {
  final String name;
  final String version;
  final int apiVersion;
  final String description;
  final String author;
  final Set<String> permissions;
  final String main;

  const PluginManifest({
    required this.name,
    this.version = '0.0.0',
    this.apiVersion = 1,
    this.description = '',
    this.author = '',
    this.permissions = const {PluginPermission.commands},
    this.main = 'main.lua',
  });

  /// Parses the TOML subset used by plugin manifests: `key = value` with
  /// strings, integers, booleans, and string arrays; `#` comments.
  factory PluginManifest.parse(String toml) {
    final values = parseSimpleToml(toml);
    final name = values['name'];
    if (name is! String || name.isEmpty) throw const FormatException('plugin.toml: "name" is required');
    if (!RegExp(r'^[A-Za-z0-9_\-]+$').hasMatch(name)) {
      throw FormatException('plugin.toml: invalid plugin name "$name"');
    }
    final perms = values['permissions'];
    return PluginManifest(
      name: name,
      version: '${values['version'] ?? '0.0.0'}',
      apiVersion: (values['api_version'] as int?) ?? 1,
      description: '${values['description'] ?? ''}',
      author: '${values['author'] ?? ''}',
      permissions: perms is List ? {for (final p in perms) '$p'} : const {PluginPermission.commands},
      main: '${values['main'] ?? 'main.lua'}',
    );
  }
}

Map<String, Object> parseSimpleToml(String toml) {
  final out = <String, Object>{};
  var section = '';
  for (final raw in toml.split('\n')) {
    final line = _stripComment(raw).trim();
    if (line.isEmpty) continue;
    if (line.startsWith('[') && line.endsWith(']')) {
      section = '${line.substring(1, line.length - 1).trim()}.';
      continue;
    }
    final eq = line.indexOf('=');
    if (eq <= 0) throw FormatException('Invalid TOML line: $raw');
    final key = section + line.substring(0, eq).trim();
    out[key] = _value(line.substring(eq + 1).trim());
  }
  return out;
}

String _stripComment(String s) {
  var inStr = false;
  for (var i = 0; i < s.length; i++) {
    if (s[i] == '"' && (i == 0 || s[i - 1] != '\\')) inStr = !inStr;
    if (s[i] == '#' && !inStr) return s.substring(0, i);
  }
  return s;
}

Object _value(String v) {
  if (v.startsWith('"') && v.endsWith('"') && v.length >= 2) {
    return v.substring(1, v.length - 1).replaceAll(r'\"', '"').replaceAll(r'\\', '\\');
  }
  if (v.startsWith('[') && v.endsWith(']')) {
    final inner = v.substring(1, v.length - 1).trim();
    if (inner.isEmpty) return <Object>[];
    return [for (final part in inner.split(',')) if (part.trim().isNotEmpty) _value(part.trim())];
  }
  if (v == 'true') return true;
  if (v == 'false') return false;
  return int.tryParse(v) ?? double.tryParse(v) ?? v;
}
