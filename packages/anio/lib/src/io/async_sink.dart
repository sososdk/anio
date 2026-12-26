part of '../../anio.dart';

/// A destination for bytes that accepts data asynchronously.
abstract interface class AsyncSink extends AsyncCloseable {
  /// Writes [byteCount] bytes from [source] to this sink and consumes them.
  ///
  /// Implementations consume bytes from [source] only as they accept them. If
  /// the write fails, the returned future completes with an error and every
  /// byte that was not accepted is left in [source], so buffered sinks can
  /// retry the write.
  Future<void> write(Buffer source, int byteCount);

  /// Flushes any buffered data to the underlying destination.
  Future<void> flush();

  /// Closes this sink and releases any associated resources.
  @override
  Future<void> close();
}

/// Convenience operations for [AsyncSink].
extension AsyncSinkExtensions on AsyncSink {
  /// Wraps this sink in an [AsyncBufferedSink].
  ///
  /// If this sink is already buffered asynchronously, it is returned as-is.
  AsyncBufferedSink buffer() => this is AsyncBufferedSink
      ? this as AsyncBufferedSink
      : RealAsyncBufferedSink(this);
}
