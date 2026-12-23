import 'dart:typed_data';

/// Pull-based decompressor for a raw DEFLATE stream (RFC 1951).
abstract interface class InflateEngine {
  /// Adds compressed bytes from `[start, end)` of [data].
  void addInput(Uint8List data, int start, int end);

  /// Signals that no more compressed input will be supplied.
  void finishInput();

  /// Returns the next chunk of decompressed bytes, or `null` when no output is
  /// currently available or the stream is finished.
  Uint8List? pump();

  /// Whether the stream reached its final block and all output was returned.
  bool get isFinished;

  /// Releases resources held by the engine.
  void close();
}

/// Pull-based compressor producing a raw DEFLATE stream (RFC 1951).
abstract interface class DeflateEngine {
  /// Adds uncompressed bytes from `[start, end)` of [data].
  void addInput(Uint8List data, int start, int end);

  /// Signals that no more uncompressed input will be supplied.
  void finishInput();

  /// Returns the next chunk of compressed bytes, or `null` when more input is
  /// needed or the stream is finished.
  Uint8List? pump();

  /// Whether the final block was emitted and all output was returned.
  bool get isFinished;

  /// Releases resources held by the engine.
  void close();
}

/// Creates raw DEFLATE engines for the current platform.
abstract interface class CompressionCodec {
  /// Creates a new raw DEFLATE decompressor.
  InflateEngine createInflater();

  /// Creates a new raw DEFLATE compressor using [level] (`0` to `9`).
  DeflateEngine createDeflater(int level);
}
