part of '../../anio.dart';

/// An asynchronous sink with buffered convenience writes.
///
/// Buffered write methods append to memory and return a [Future] that completes
/// after any complete 8 KiB segments have been written to the underlying sink.
/// Use [emit], [flush], or [close] to write any remaining partial segment.
abstract interface class AsyncBufferedSink implements AsyncSink {
  /// The buffer used by this sink.
  Buffer get buffer;

  /// Writes all buffered bytes to the underlying sink without flushing it.
  Future<void> emit();

  /// Writes complete buffered segments to the underlying sink.
  Future<void> emitCompleteSegments();

  /// Buffers a single byte, truncating [value] to 8 bits.
  Future<void> writeByte(int value);

  /// Buffers a 16-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  Future<void> writeShort(int value, {Endian endian = Endian.big});

  /// Buffers a 32-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  Future<void> writeInt(int value, {Endian endian = Endian.big});

  /// Buffers a 64-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  Future<void> writeLong(int value, {Endian endian = Endian.big});

  /// Buffers a Unicode code point encoded as UTF-8.
  Future<void> writeUtf8CodePoint(int codePoint);

  /// Buffers [value] encoded with [encoding]. When omitted, anio's UTF-8
  /// encoding is used; an explicit codec is used directly.
  Future<void> writeString(
    String value, {
    convert.Encoding encoding = _anioUtf8Encoding,
    int start = 0,
    int? end,
  });

  /// Buffers bytes from [source].
  Future<void> writeBytes(
    Uint8List source, {
    int offset = 0,
    int? byteCount,
  });

  /// Buffers bytes from [source].
  Future<void> writeByteString(
    ByteString source, {
    int offset = 0,
    int? byteCount,
  });

  /// Buffers the decimal representation of [value].
  Future<void> writeDecimalLong(int value);

  /// Buffers [value] as unsigned lowercase hexadecimal.
  Future<void> writeHexadecimalUnsignedLong(int value);

  /// Reads exactly [byteCount] bytes from [source] into this sink's buffer.
  ///
  /// Complete 8 KiB segments are automatically written to the underlying
  /// sink. Throws an [EOFException] if [source] is exhausted early.
  Future<void> writeFrom(AsyncSource source, int byteCount);

  /// Reads all bytes from [source] into this sink and returns the count.
  ///
  /// Complete 8 KiB segments are automatically written to the underlying
  /// sink.
  Future<int> writeAll(AsyncSource source);
}
