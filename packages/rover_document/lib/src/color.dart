/// AutoCAD color: an ACI index with an optional 24-bit true color.
class AcColor {
  /// ACI index: 0 = ByBlock, 256 = ByLayer, 1..255 palette.
  final int aci;

  /// 0xRRGGBB true color (DXF group 420) or `null`.
  final int? rgb;

  const AcColor(this.aci, [this.rgb]);
  const AcColor.rgb(int rgb) : this(7, rgb);

  static const byLayer = AcColor(256);
  static const byBlock = AcColor(0);
  static const red = AcColor(1);
  static const yellow = AcColor(2);
  static const green = AcColor(3);
  static const cyan = AcColor(4);
  static const blue = AcColor(5);
  static const magenta = AcColor(6);
  static const white = AcColor(7);

  bool get isByLayer => aci == 256 && rgb == null;
  bool get isByBlock => aci == 0 && rgb == null;

  /// Resolved 0xRRGGBB value (ByLayer/ByBlock resolve to white).
  int get resolvedRgb => rgb ?? aciToRgb(aci);

  @override
  bool operator ==(Object other) => other is AcColor && other.aci == aci && other.rgb == rgb;
  @override
  int get hashCode => Object.hash(aci, rgb);
  @override
  String toString() => rgb != null
      ? 'RGB:${rgb!.toRadixString(16).padLeft(6, '0')}'
      : isByLayer
          ? 'ByLayer'
          : isByBlock
              ? 'ByBlock'
              : 'ACI $aci';
}

/// Converts an AutoCAD Color Index to 0xRRGGBB.
int aciToRgb(int aci) {
  const base = [
    0xFFFFFF, 0xFF0000, 0xFFFF00, 0x00FF00, 0x00FFFF, 0x0000FF, 0xFF00FF, 0xFFFFFF,
    0x808080, 0xC0C0C0,
  ];
  if (aci <= 0 || aci >= 256) return 0xFFFFFF;
  if (aci < 10) return base[aci];
  if (aci >= 250) {
    const greys = [0x333333, 0x505050, 0x696969, 0x828282, 0xBEBEBE, 0xFFFFFF];
    return greys[aci - 250];
  }
  // 10..249: 24 hues x 10 shades.
  final hue = ((aci - 10) ~/ 10) * 15.0;
  final shade = (aci - 10) % 10;
  const values = [1.0, 1.0, 0.8, 0.8, 0.6, 0.6, 0.5, 0.5, 0.3, 0.3];
  final v = values[shade];
  final s = shade.isOdd ? 0.5 : 1.0;
  final c = v * s;
  final x = c * (1 - ((hue / 60) % 2 - 1).abs());
  final m = v - c;
  final (r, g, b) = switch (hue ~/ 60) {
    0 => (c, x, 0.0),
    1 => (x, c, 0.0),
    2 => (0.0, c, x),
    3 => (0.0, x, c),
    4 => (x, 0.0, c),
    _ => (c, 0.0, x),
  };
  int ch(double f) => ((f + m) * 255).round().clamp(0, 255);
  return (ch(r) << 16) | (ch(g) << 8) | ch(b);
}
