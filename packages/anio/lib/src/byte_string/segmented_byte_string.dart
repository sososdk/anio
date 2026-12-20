part of '../../anio.dart';

/// A [ByteString] backed by a list of shared segments.
///
/// The directory stores `2 * n` integers: the first `n` entries are
/// cumulative byte offsets (the end of each segment in the byte string) and
/// the last `n` entries are the starting positions within each segment's
/// buffer.
final class _SegmentedByteString extends ByteString {
  _SegmentedByteString(this._segments, this._directory) : super._(Uint8List(0));

  final List<Uint8List> _segments;
  final List<int> _directory;

  int get _segmentCount => _segments.length;

  @override
  int get length => _directory[_segmentCount - 1];

  int _segmentIndex(int offset) {
    var low = 0;
    var high = _segmentCount - 1;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_directory[mid] > offset) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    return low;
  }

  @override
  int _byteAt(int index) {
    final segmentIndex = _segmentIndex(index);
    final segmentStart = segmentIndex == 0 ? 0 : _directory[segmentIndex - 1];
    final position =
        _directory[_segmentCount + segmentIndex] + (index - segmentStart);
    return _segments[segmentIndex][position];
  }

  @override
  Iterator<int> get iterator => _SegmentedByteStringIterator(this);

  @override
  void _forEachChunk(void Function(Uint8List data, int start, int end) action) {
    final count = _segmentCount;
    var start = 0;
    for (var i = 0; i < count; i++) {
      final end = _directory[i];
      if (end > start) {
        final position = _directory[count + i];
        action(_segments[i], position, position + (end - start));
      }
      start = end;
    }
  }

  @override
  void _copyRange(
    Uint8List destination,
    int destinationOffset,
    int start,
    int end,
  ) {
    final count = _segmentCount;
    var logicalStart = 0;
    var out = destinationOffset;
    for (var i = 0; i < count; i++) {
      final logicalEnd = _directory[i];
      if (logicalEnd > start) {
        final copyStart = _max(start, logicalStart);
        final copyEnd = _min(end, logicalEnd);
        if (copyStart < copyEnd) {
          final sourcePosition =
              _directory[count + i] + (copyStart - logicalStart);
          final length = copyEnd - copyStart;
          destination.setRange(out, out + length, _segments[i], sourcePosition);
          out += length;
        }
      }
      logicalStart = logicalEnd;
      if (logicalStart >= end) break;
    }
  }

  @override
  Uint8List toBytes() {
    if (length == 0) return Uint8List(0);
    final result = Uint8List(length);
    _copyRange(result, 0, 0, length);
    return result;
  }
}

final class _SegmentedByteStringIterator implements Iterator<int> {
  _SegmentedByteStringIterator(this._bytes);

  final _SegmentedByteString _bytes;
  int _segment = 0;
  int _offsetInSegment = 0;
  int _current = 0;
  bool _hasCurrent = false;

  @override
  bool moveNext() {
    while (_segment < _bytes._segmentCount) {
      final segmentEnd = _bytes._directory[_segment];
      final segmentStart = _segment == 0 ? 0 : _bytes._directory[_segment - 1];
      final segmentLength = segmentEnd - segmentStart;
      if (_offsetInSegment < segmentLength) {
        final position = _bytes._directory[_bytes._segmentCount + _segment] +
            _offsetInSegment;
        _current = _bytes._segments[_segment][position];
        _offsetInSegment++;
        _hasCurrent = true;
        return true;
      }
      _segment++;
      _offsetInSegment = 0;
    }
    _hasCurrent = false;
    return false;
  }

  @override
  int get current {
    if (!_hasCurrent) throw StateError('No element');
    return _current;
  }
}
