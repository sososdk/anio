part of '../../anio.dart';

/// Adapts a [Buffer] to an [AsyncSource] that reads from its head.
///
/// Reading consumes bytes from the underlying shared buffer. When the shared
/// buffer is empty, `read` completes with `-1`. Closing this adapter marks only
/// the adapter as closed and does not clear or modify the shared buffer; other
/// adapters or synchronous users of the same buffer are unaffected.
///
/// The shared buffer is exposed as [sharedBuffer] (not `buffer`) so that the
/// standard `Source.buffer()` extension remains callable on this source.
///
/// Each `read` mutates the shared buffer synchronously without yielding
/// mid-operation, so overlapping calls cannot partially interleave.
final class BufferAsyncSource with CloseGuard implements AsyncSource {
  /// Creates an asynchronous source that reads from [sharedBuffer].
  BufferAsyncSource(Buffer sharedBuffer) : _shared = sharedBuffer;

  final Buffer _shared;

  /// The shared buffer read by this source.
  Buffer get sharedBuffer => _shared;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    checkOpen();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;
    return _shared.read(sink, byteCount);
  }

  @override
  Future<void> close() => closeOnce(() async {});
}

/// Adapts a [Buffer] to an [AsyncSink] that appends to its tail.
///
/// Writing appends to the shared buffer and consumes the written bytes from
/// the source buffer only after all checks pass. Closing this adapter marks
/// only the adapter as closed and does not clear or modify the shared buffer.
///
/// The shared buffer is exposed as [sharedBuffer] (not `buffer`) so that the
/// standard `Sink.buffer()` extension remains callable on this sink.
///
/// Each `write` mutates the shared buffer synchronously without yielding
/// mid-operation, so overlapping calls cannot partially interleave.
final class BufferAsyncSink with CloseGuard implements AsyncSink {
  /// Creates an asynchronous sink that appends to [sharedBuffer].
  BufferAsyncSink(Buffer sharedBuffer) : _shared = sharedBuffer;

  final Buffer _shared;

  /// The shared buffer written by this sink.
  Buffer get sharedBuffer => _shared;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    checkOpen();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return;
    if (byteCount > source.length) {
      throw RangeError.range(byteCount, 0, source.length, 'byteCount');
    }
    _shared.write(source, byteCount);
  }

  @override
  Future<void> flush() async {
    checkOpen();
  }

  @override
  Future<void> close() => closeOnce(() async {});
}

/// Async adapter conversions for [Buffer].
extension BufferAsyncAdapterExtension on Buffer {
  /// Returns an [AsyncSource] that reads from this buffer's head.
  BufferAsyncSource asAsyncSource() => BufferAsyncSource(this);

  /// Returns an [AsyncSink] that appends to this buffer's tail.
  BufferAsyncSink asAsyncSink() => BufferAsyncSink(this);
}
