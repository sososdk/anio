import 'dart:typed_data';

import 'segment_pool.dart';

/// A fixed-size block of bytes used by segmented byte queues.
///
/// This type is internal to the package and is not exported from
/// `package:anio/anio.dart`.
final class Segment {
  /// Creates an empty, owned segment backed by a fresh 8 KiB buffer.
  Segment()
      : data = Uint8List(size),
        owner = true;

  Segment._(this.data, this.pos, this.limit, this.shared, this.owner);

  /// The number of bytes in each segment.
  static const int size = 8192;

  /// Minimum number of bytes to share instead of copying when splitting.
  static const int shareMinimum = 1024;

  /// The underlying byte storage.
  final Uint8List data;

  /// Index of the next byte to read.
  int pos = 0;

  /// Index after the last valid byte.
  int limit = 0;

  /// Whether [data] is shared with other segments or byte strings.
  bool shared = false;

  /// Whether this segment owns [data] and may append to it.
  bool owner = false;

  /// Next segment in a circular list, or the next pooled segment.
  Segment? next;

  /// Previous segment in a circular list.
  Segment? prev;

  /// Number of readable bytes in this segment.
  int get available => limit - pos;

  /// Returns a new segment that shares [data] with this one.
  ///
  /// Marks this segment as shared so its buffer is not recycled or mutated.
  Segment sharedCopy() {
    shared = true;
    return Segment._(data, pos, limit, true, false);
  }

  /// Returns a new segment with a private copy of [data].
  Segment unsharedCopy() =>
      Segment._(Uint8List.fromList(data), pos, limit, false, true);

  /// Removes this segment from its circular list and returns its successor,
  /// or `null` if this was the only segment.
  Segment? pop() {
    final result = next == this ? null : next;
    prev!.next = next;
    next!.prev = prev;
    next = null;
    prev = null;
    return result;
  }

  /// Inserts [segment] after this segment and returns it.
  Segment push(Segment segment) {
    segment.prev = this;
    segment.next = next;
    next!.prev = segment;
    next = segment;
    return segment;
  }

  /// Splits the first [byteCount] bytes of this segment into a new segment
  /// inserted before this one, and returns that new head segment.
  ///
  /// Large prefixes are shared to avoid copying; small prefixes are copied
  /// into a pooled segment.
  Segment split(int byteCount) {
    RangeError.checkValueInInterval(byteCount, 1, limit - pos, 'byteCount');
    final Segment prefix;
    if (byteCount >= shareMinimum) {
      prefix = sharedCopy();
    } else {
      prefix = SegmentPool.take();
      prefix.data.setRange(0, byteCount, data, pos);
    }
    prefix.limit = prefix.pos + byteCount;
    pos += byteCount;
    prev!.push(prefix);
    return prefix;
  }

  /// Merges this tail segment into its predecessor when there is room.
  void compact() {
    final previous = prev;
    if (previous == null || identical(previous, this)) {
      throw StateError('cannot compact a single segment');
    }
    if (!previous.owner || previous.shared) return;
    final byteCount = limit - pos;
    final available = size - previous.limit + previous.pos;
    if (byteCount > available) return;
    writeTo(previous, byteCount);
    pop();
    SegmentPool.recycle(this);
  }

  /// Moves [byteCount] bytes from this segment into [sink].
  void writeTo(Segment sink, int byteCount) {
    if (!sink.owner) {
      throw StateError('only owner can write');
    }
    if (sink.limit + byteCount > size) {
      if (sink.shared) {
        throw ArgumentError('cannot compact a shared segment');
      }
      if (sink.limit + byteCount - sink.pos > size) {
        throw ArgumentError('sink segment has insufficient capacity');
      }
      final length = sink.limit - sink.pos;
      for (var i = 0; i < length; i++) {
        sink.data[i] = sink.data[sink.pos + i];
      }
      sink.limit -= sink.pos;
      sink.pos = 0;
    }
    sink.data.setRange(sink.limit, sink.limit + byteCount, data, pos);
    sink.limit += byteCount;
    pos += byteCount;
  }
}
