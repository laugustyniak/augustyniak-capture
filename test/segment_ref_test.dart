import 'package:flutter_test/flutter_test.dart';
import 'package:augustyniak_capture/features/recordings/domain/segment_ref.dart';

void main() {
  test('a whole-capture ref prints as the id and parses back', () {
    const SegmentRef ref = SegmentRef('abc');
    expect(ref.toString(), 'abc');
    expect(SegmentRef.parse('abc'), ref);
    expect(SegmentRef.parse('abc')!.segmentIndex, isNull);
  });

  test('a fragment ref prints as id#index and parses back', () {
    const SegmentRef ref = SegmentRef('abc', 2);
    expect(ref.toString(), 'abc#2');
    expect(SegmentRef.parse('abc#2'), ref);
    expect(ref.hashCode, const SegmentRef('abc', 2).hashCode);
    expect(ref, isNot(const SegmentRef('abc')));
    expect(ref, isNot(const SegmentRef('abc', 3)));
  });

  test('malformed input parses to null', () {
    expect(SegmentRef.parse(''), isNull);
    expect(SegmentRef.parse('#1'), isNull);
    expect(SegmentRef.parse('abc#'), isNull);
    expect(SegmentRef.parse('abc#x'), isNull);
    expect(SegmentRef.parse('abc#-1'), isNull);
    expect(SegmentRef.parse('a#1#2'), isNull);
  });
}
