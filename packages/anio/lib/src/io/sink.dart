part of '../../anio.dart';

/// A destination for bytes that accepts data synchronously.
abstract interface class Sink {
  /// Writes [byteCount] bytes from [source] to this sink and consumes them.
  void write(Buffer source, int byteCount);

  /// Flushes any buffered data to the underlying destination.
  void flush();

  /// Closes this sink and releases any associated resources.
  void close();
}

/// Convenience operations for [Sink].
extension SinkExtensions on Sink {
  /// Wraps this sink in a [BufferedSink].
  ///
  /// If this sink is already buffered, it is returned as-is.
  BufferedSink buffer() =>
      this is BufferedSink ? this as BufferedSink : RealBufferedSink(this);
}
