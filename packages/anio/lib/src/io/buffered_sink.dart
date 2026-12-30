part of '../../anio.dart';

/// A synchronous sink with buffered convenience writes.
///
/// Buffered write methods append to memory and automatically write complete
/// 8 KiB segments to the underlying sink. Use [emit], [flush], or [close] to
/// write any remaining partial segment.
abstract interface class BufferedSink implements Sink {
  /// The buffer used by this sink.
  Buffer get buffer;

  /// Writes all buffered bytes to the underlying sink without flushing it.
  void emit();

  /// Writes complete buffered segments to the underlying sink.
  void emitCompleteSegments();

  /// Buffers a single byte, truncating [value] to 8 bits.
  void writeByte(int value);

  /// Buffers a 16-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  void writeShort(int value, {Endian endian = Endian.big});

  /// Buffers a 32-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  void writeInt(int value, {Endian endian = Endian.big});

  /// Buffers a 64-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  void writeLong(int value, {Endian endian = Endian.big});

  /// Buffers a Unicode code point encoded as UTF-8.
  void writeUtf8CodePoint(int codePoint);

  /// Buffers [value] encoded with [encoding]. When omitted, anio's UTF-8
  /// encoding is used; an explicit codec is used directly.
  void writeString(
    String value, {
    convert.Encoding encoding = _anioUtf8Encoding,
    int start = 0,
    int? end,
  });

  /// Buffers bytes from [source].
  void writeBytes(
    Uint8List source, {
    int offset = 0,
    int? byteCount,
  });

  /// Buffers bytes from [source].
  void writeByteString(
    ByteString source, {
    int offset = 0,
    int? byteCount,
  });

  /// Buffers the decimal representation of [value].
  void writeDecimalLong(int value);

  /// Buffers [value] as unsigned lowercase hexadecimal.
  void writeHexadecimalUnsignedLong(int value);

  /// Reads exactly [byteCount] bytes from [source] into this sink's buffer.
  ///
  /// Complete 8 KiB segments are automatically written to the underlying
  /// sink. Throws an [EOFException] if [source] is exhausted early.
  void writeFrom(Source source, int byteCount);

  /// Reads all bytes from [source] into this sink and returns the count.
  ///
  /// Complete 8 KiB segments are automatically written to the underlying
  /// sink.
  int writeAll(Source source);
}
