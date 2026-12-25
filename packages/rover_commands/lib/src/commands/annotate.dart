import 'dart:math' as math;

import 'package:rover_document/rover_document.dart';
import 'package:rover_geometry/rover_geometry.dart';

import '../registry.dart';
import '../session.dart';

void registerAnnotateCommands(CommandRegistry r) {
  for (final (name, body, desc) in [
    ('TEXT', text, 'Creates single-line text'),
    ('MTEXT', mtext, 'Creates paragraph text'),
    ('TEXTEDIT', textEdit, 'Edits text content'),
    ('STYLE', style, 'Creates or sets a text style'),
  ]) {
    r.register(CommandDef(name, body, description: desc, group: 'Annotate'));
  }
}

/// Text height default (`$TEXTSIZE`).
double currentTextSize(Drawing d) => d.header.getDouble(r'$TEXTSIZE') ?? 2.5;

void setTextSize(Transaction tx, double h) => tx.setHeader(r'$TEXTSIZE', [RawTag(40, '$h')]);

const _justify = {
  'Left': (HAlign.left, VAlign.baseline),
  'Center': (HAlign.center, VAlign.baseline),
  'Right': (HAlign.right, VAlign.baseline),
  'Align': (HAlign.aligned, VAlign.baseline),
  'Middle': (HAlign.middle, VAlign.baseline),
  'Fit': (HAlign.fit, VAlign.baseline),
  'TL': (HAlign.left, VAlign.top),
  'TC': (HAlign.center, VAlign.top),
  'TR': (HAlign.right, VAlign.top),
  'ML': (HAlign.left, VAlign.middle),
  'MC': (HAlign.center, VAlign.middle),
  'MR': (HAlign.right, VAlign.middle),
  'BL': (HAlign.left, VAlign.bottom),
  'BC': (HAlign.center, VAlign.bottom),
  'BR': (HAlign.right, VAlign.bottom),
};

Future<void> text(CommandContext ctx) async {
  final d = ctx.drawing;
  var styleName = d.currentTextStyle;
  var (h, v) = (HAlign.left, VAlign.baseline);
  Vec2? start, second;
  while (start == null) {
    ctx.message('Current text style: "$styleName"  Text height: ${currentTextSize(d)}');
    final r = await ctx.getPoint('Specify start point of text', keywords: ['Justify', 'Style']);
    switch (r) {
      case PointResult(:final point):
        start = ctx.uv(point);
      case KeywordResult(keyword: 'Justify'):
        final k = await ctx.getKeyword('Enter an option', _justify.keys.toList());
        if (k == null) continue;
        (h, v) = _justify[k]!;
        final p = await ctx.point(switch (k) {
          'Align' || 'Fit' => 'Specify first endpoint of text baseline',
          'Left' => 'Specify start point of text',
          _ => 'Specify ${k.toLowerCase()} point of text',
        });
        if (p == null) return;
        start = ctx.uv(p);
        if (h == HAlign.aligned || h == HAlign.fit) {
          final s2 = await ctx.point('Specify second endpoint of text baseline',
              base: p, preview: (c) => ctx.previewFromUcs([Line2(ctx.uv(p), ctx.uv(c))]));
          if (s2 == null) return;
          second = ctx.uv(s2);
        }
      case KeywordResult(keyword: 'Style'):
        final name = await ctx.getString('Enter style name', defaultValue: styleName);
        if (name != null && d.table(TableType.style).contains(name)) {
          styleName = d.table(TableType.style)[name]!.name;
        } else if (name != null) {
          ctx.message('Cannot find text style "$name".');
        }
      default:
        return;
    }
  }
  final origin = start;
  final st = d.textStyle(styleName);
  var height = st.fixedHeight;
  if (height <= 0 && h != HAlign.aligned) {
    final hh = await ctx.getDistance('Specify height', base: ctx.fromUcs(origin), defaultValue: '${currentTextSize(d)}');
    if (hh == null || hh <= 0) return;
    height = hh;
  }
  if (height <= 0) height = currentTextSize(d);
  var rotation = 0.0;
  if (second == null) {
    final a = await ctx.getAngle('Specify rotation angle of text', base: ctx.fromUcs(origin), defaultValue: '0');
    if (a == null) return;
    rotation = a;
  } else {
    rotation = (second - origin).angle;
  }
  ctx.transaction((tx) => setTextSize(tx, height));
  var at = origin;
  final step = Vec2.polar(height * 5 / 3, rotation - math.pi / 2);
  while (true) {
    final value = await ctx.getString('Enter text');
    if (value == null || value.isEmpty) return;
    final def = h == HAlign.left && v == VAlign.baseline;
    final delta = at - origin;
    ctx.add(TextEntity(
      TextProps(
        insertion: ctx.fromUcs(at),
        alignPoint: def ? null : ctx.fromUcs(second != null ? second + delta : at),
        height: height,
        value: value,
        rotation: rotation,
        widthFactor: st.widthFactor,
        oblique: degToRad(st.obliqueDegrees),
        style: styleName,
        halign: h,
        valign: v,
      ),
      ctx.newCommon(),
    ));
    at = at + step;
  }
}

const _attachments = ['TL', 'TC', 'TR', 'ML', 'MC', 'MR', 'BL', 'BC', 'BR'];

Future<void> mtext(CommandContext ctx) async {
  final d = ctx.drawing;
  final a = await ctx.point('Specify first corner');
  if (a == null) return;
  var height = currentTextSize(d);
  var attachment = 1;
  var rotation = 0.0;
  final ua = ctx.uv(a);
  Vec2? b;
  while (b == null) {
    final r = await ctx.getPoint('Specify opposite corner',
        base: a,
        keywords: ['Height', 'Justify', 'Rotation'],
        preview: (c) => ctx.previewFromUcs([
              Polyline2.fromPoints([ua, Vec2(ctx.uv(c).x, ua.y), ctx.uv(c), Vec2(ua.x, ctx.uv(c).y)], closed: true),
            ]));
    switch (r) {
      case PointResult(:final point):
        b = ctx.uv(point);
      case KeywordResult(keyword: 'Height'):
        height = await ctx.getDistance('Specify height', base: a, defaultValue: '$height') ?? height;
      case KeywordResult(keyword: 'Justify'):
        final k = await ctx.getKeyword('Enter justification', _attachments, defaultKeyword: _attachments[attachment - 1]);
        if (k != null) attachment = _attachments.indexOf(k) + 1;
      case KeywordResult(keyword: 'Rotation'):
        rotation = await ctx.getAngle('Specify rotation angle', base: a, defaultValue: '0') ?? rotation;
      default:
        return;
    }
  }
  // Box in the text's rotated frame.
  final local = (b - ua).rotate(-rotation);
  final width = local.x.abs();
  final left = math.min(0.0, local.x), right = math.max(0.0, local.x);
  final top = math.max(0.0, local.y), bottom = math.min(0.0, local.y);
  final col = (attachment - 1) % 3, row = (attachment - 1) ~/ 3;
  final ax = switch (col) { 0 => left, 1 => (left + right) / 2, _ => right };
  final ay = switch (row) { 0 => top, 1 => (top + bottom) / 2, _ => bottom };
  final insertion = ua + Vec2(ax, ay).rotate(rotation);
  final content = await ctx.getString(r'Enter text (\P starts a new paragraph)');
  if (content == null || content.isEmpty) return;
  ctx.transaction((tx) => setTextSize(tx, height));
  ctx.add(MTextEntity(
    insertion: ctx.fromUcs(insertion),
    text: content,
    height: height,
    width: width,
    attachment: attachment,
    rotation: rotation,
    style: d.currentTextStyle,
    common: ctx.newCommon(),
  ));
}

Future<void> textEdit(CommandContext ctx) async {
  while (true) {
    final picked = await ctx.getEntity('Select an annotation object');
    if (picked == null) return;
    final e = picked.$1;
    switch (e) {
      case TextEntity():
        final v = await ctx.getString('Enter new text', defaultValue: e.props.value);
        if (v != null && v != e.props.value) ctx.transaction((tx) => tx.replace(e.withProps(e.props.copyWith(value: v))));
      case MTextEntity():
        final v = await ctx.getString('Enter new text', defaultValue: e.text);
        if (v != null && v != e.text) ctx.transaction((tx) => tx.replace(e.copyWith(text: v)));
      case AttDefEntity():
        final v = await ctx.getString('Enter new tag', defaultValue: e.tag);
        if (v != null && v.isNotEmpty) {
          ctx.transaction((tx) => tx.replace(AttDefEntity(e.props, tag: v.toUpperCase(), prompt: e.prompt, flags: e.flags, common: e.common)));
        }
      case InsertEntity() when e.attributes.isNotEmpty:
        await editAttributes(ctx, e);
      default:
        ctx.message('Object is not text.');
    }
  }
}

/// Prompts for new values of each attribute of [ins].
Future<void> editAttributes(CommandContext ctx, InsertEntity ins) async {
  final attrs = <AttribEntity>[];
  for (final a in ins.attributes) {
    final v = await ctx.getString('Enter value for ${a.tag}', defaultValue: a.props.value);
    attrs.add(v == null ? a : a.withValue(v));
  }
  ctx.transaction((tx) => tx.replace(ins.copyWith(attributes: attrs)));
}

Future<void> style(CommandContext ctx) async {
  final d = ctx.drawing;
  final name = await ctx.getString('Enter name of text style', defaultValue: d.currentTextStyle);
  if (name == null || name.isEmpty) return;
  final existing = d.table(TableType.style)[name];
  final info = existing == null ? TextStyleInfo(name: name) : TextStyleInfo.fromRecord(existing);
  final font = await ctx.getString('Specify font file name (txt, romans, arial.ttf ...)', defaultValue: info.fontFile);
  if (font == null) return;
  final height = await ctx.getDistance('Specify height of text (0 for variable)', defaultValue: '${info.fixedHeight}');
  final wf = await ctx.getNumber('Specify width factor', defaultValue: '${info.widthFactor}');
  ctx.transaction((tx) {
    tx.putRecord(textStyleRecord(existing?.name ?? name, font: font, height: height ?? 0, widthFactor: wf ?? 1));
    tx.setHeader(r'$TEXTSTYLE', [RawTag(7, existing?.name ?? name)]);
  });
  ctx.message('"${existing?.name ?? name}" is now the current text style.');
}
