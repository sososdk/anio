part of '../../anio.dart';

/// A destination for bytes that accepts data synchronously.
abstract interface class Sink extends Closeable {
  /// Writes [byteCount] bytes from [source] to this sink and consumes them.
  ///
  /// Implementations consume bytes from [source] only as they accept them. If
  /// the write fails and throws, every byte that was not accepted is left in
  /// [source], so buffered sinks can retry the write.
  void write(Buffer source, int byteCount);

  /// Flushes any buffered data to the underlying destination.
  void flush();

  /// Closes this sink and releases any associated resources.
  @override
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
