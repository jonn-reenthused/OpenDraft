import 'entity.dart';
import 'tags.dart';

/// Registered application name for OpenDraft extended data.
const roverApp = 'OPENDRAFT';

/// Pre-rename application name still read from older files.
const legacyRoverApp = 'ROVERCAD';

/// The tags of [app]'s XDATA group (without the 1001 marker), or `null`.
List<RawTag>? appXdata(List<RawTag> xdata, String app) {
  final i = xdata.indexWhere((t) => t.code == 1001 && t.value == app);
  if (i < 0) return null;
  var j = i + 1;
  while (j < xdata.length && xdata[j].code != 1001) {
    j++;
  }
  return xdata.sublist(i + 1, j);
}

/// [xdata] with [app]'s group replaced by [tags] (removed when `null`).
List<RawTag> withAppXdata(List<RawTag> xdata, String app, List<RawTag>? tags) {
  final out = <RawTag>[];
  var skipping = false;
  for (final t in xdata) {
    if (t.code == 1001) skipping = t.value == app;
    if (!skipping) out.add(t);
  }
  if (tags != null) out.addAll([RawTag(1001, app), ...tags]);
  return out;
}

const _chunk = 250;

/// OpenDraft key/value data stored in an entity's XDATA.
Map<String, String> roverXdata(EntityCommon c) {
  final tags = appXdata(c.xdata, roverApp) ?? appXdata(c.xdata, legacyRoverApp);
  final out = <String, String>{};
  if (tags == null) return out;
  var i = 0;
  while (i + 1 < tags.length) {
    if (tags[i].code != 1000 || tags[i + 1].code != 1071) {
      i++;
      continue;
    }
    final key = tags[i].value;
    final n = int.tryParse(tags[i + 1].value.trim()) ?? 0;
    final b = StringBuffer();
    for (var k = 0; k < n && i + 2 + k < tags.length; k++) {
      b.write(tags[i + 2 + k].value);
    }
    out[key] = b.toString();
    i += 2 + n;
  }
  return out;
}

/// [c] with OpenDraft XDATA set to [data] (removed when empty).
EntityCommon withRoverXdata(EntityCommon c, Map<String, String> data) {
  final stripped = withAppXdata(c.xdata, legacyRoverApp, null);
  if (data.isEmpty) return c.copyWith(xdata: withAppXdata(stripped, roverApp, null));
  final tags = <RawTag>[];
  for (final e in data.entries) {
    final chunks = <String>[for (var i = 0; i < e.value.length; i += _chunk) e.value.substring(i, (i + _chunk).clamp(0, e.value.length))];
    tags
      ..add(RawTag(1000, e.key))
      ..add(RawTag(1071, '${chunks.length}'))
      ..addAll([for (final ch in chunks) RawTag(1000, ch)]);
  }
  return c.copyWith(xdata: withAppXdata(stripped, roverApp, tags));
}
