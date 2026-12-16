/// A reference to a whole capture or to one of its fragments.
///
/// [segmentIndex] null means the whole capture. The text form is `id` or
/// `id#<index>`, which is what a selection set in the queue can hold.
class SegmentRef {
  const SegmentRef(this.recordingId, [this.segmentIndex]);

  final String recordingId;
  final int? segmentIndex;

  /// Null when [text] is not `id` or `id#<non-negative int>`.
  static SegmentRef? parse(String text) {
    final List<String> parts = text.split('#');
    if (parts.length > 2 || parts.first.isEmpty) return null;
    if (parts.length == 1) return SegmentRef(parts.first);
    if (!RegExp(r'^\d+$').hasMatch(parts[1])) return null;
    return SegmentRef(parts.first, int.parse(parts[1]));
  }

  @override
  bool operator ==(Object other) =>
      other is SegmentRef &&
      other.recordingId == recordingId &&
      other.segmentIndex == segmentIndex;

  @override
  int get hashCode => Object.hash(recordingId, segmentIndex);

  @override
  String toString() =>
      segmentIndex == null ? recordingId : '$recordingId#$segmentIndex';
}
