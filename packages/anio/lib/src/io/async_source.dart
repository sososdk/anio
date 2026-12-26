part of '../../anio.dart';

/// A source of bytes that supplies data asynchronously.
abstract interface class AsyncSource extends AsyncCloseable {
  /// Reads up to [byteCount] bytes from this source into [sink].
  ///
  /// Returns the number of bytes read, or `-1` if this source is exhausted.
  Future<int> read(Buffer sink, int byteCount);

  /// Closes this source and releases any associated resources.
  @override
  Future<void> close();
}

/// Convenience operations for [AsyncSource].
extension AsyncSourceExtensions on AsyncSource {
  /// Wraps this source in an [AsyncBufferedSource].
  ///
  /// If this source is already buffered asynchronously, it is returned as-is.
  AsyncBufferedSource buffer() => this is AsyncBufferedSource
      ? this as AsyncBufferedSource
      : RealAsyncBufferedSource(this);

  /// Reads this source until it is exhausted, writing every byte to [sink].
  ///
  /// Returns the total number of bytes written.
  Future<int> readAll(AsyncSink sink) => buffer().readAll(sink);

  /// Reads this source into a byte stream.
  ///
  /// Each emitted chunk contains at most [chunkSize] bytes. [chunkSize] must
  /// be positive.
  Stream<List<int>> asStream({int chunkSize = Segment.size}) async* {
    if (chunkSize < 1) {
      throw ArgumentError.value(chunkSize, 'chunkSize', 'must be positive');
    }
    final buffer = Buffer();
    while (true) {
      final readCount = await read(buffer, chunkSize);
      if (readCount == -1) break;
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      if (buffer.isNotEmpty) yield buffer.readByteArray();
    }
  }
}
