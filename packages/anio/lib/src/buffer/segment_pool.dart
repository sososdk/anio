import 'segment.dart';

/// A bounded pool of reusable [Segment] instances.
///
/// This type is internal to the package and is not exported from
/// `package:anio/anio.dart`.
final class SegmentPool {
  SegmentPool._();

  /// Maximum number of pooled bytes (64 KiB, or eight segments).
  static const int maxSize = 64 * 1024;

  static Segment? _head;
  static int _byteCount = 0;

  /// Number of bytes currently held in the pool.
  static int get byteCount => _byteCount;

  /// Removes and returns a reusable segment, or allocates a new one.
  static Segment take() {
    final head = _head;
    if (head == null) return Segment();
    _head = head.next;
    head.next = null;
    head.prev = null;
    head.pos = 0;
    head.limit = 0;
    _byteCount -= Segment.size;
    return head;
  }

  /// Returns [segment] to the pool when it is unshared and there is room.
  static void recycle(Segment segment) {
    if (segment.next != null || segment.prev != null) {
      throw StateError('Cannot recycle a linked segment');
    }
    if (segment.shared || !segment.owner) return;
    if (_byteCount >= maxSize) return;
    segment.next = _head;
    segment.pos = 0;
    segment.limit = 0;
    _head = segment;
    _byteCount += Segment.size;
  }

  /// Clears all pooled segments. Intended for tests.
  static void resetForTesting() {
    _head = null;
    _byteCount = 0;
  }
}
