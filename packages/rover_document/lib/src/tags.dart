/// A raw DXF group code / value pair, used to preserve data OpenDraft does not
/// interpret so it can be written back unchanged.
class RawTag {
  final int code;
  final String value;
  const RawTag(this.code, this.value);

  double get asDouble => double.parse(value.trim());
  int get asInt => int.parse(value.trim());

  @override
  bool operator ==(Object other) => other is RawTag && other.code == code && other.value == value;
  @override
  int get hashCode => Object.hash(code, value);
  @override
  String toString() => '($code, $value)';
}
