part of '../../anio.dart';

/// A source of bytes that supplies data synchronously.
abstract interface class Source extends Closeable {
  /// Reads up to [byteCount] bytes from this source into [sink].
  ///
  /// Returns the number of bytes read, or `-1` if this source is exhausted.
  int read(Buffer sink, int byteCount);

  /// Closes this source and releases any associated resources.
  @override
  void close();
}

/// Convenience operations for [Source].
extension SourceExtensions on Source {
  /// Wraps this source in a [BufferedSource].
  ///
  /// If this source is already buffered, it is returned as-is.
  BufferedSource buffer() => this is BufferedSource
      ? this as BufferedSource
      : RealBufferedSource(this);

  /// Reads this source until it is exhausted, writing every byte to [sink].
  ///
  /// Returns the total number of bytes written.
  int readAll(Sink sink) => buffer().readAll(sink);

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
      final readCount = read(buffer, chunkSize);
      if (readCount == -1) break;
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      if (buffer.isNotEmpty) yield buffer.readByteArray();
    }
  }
}
