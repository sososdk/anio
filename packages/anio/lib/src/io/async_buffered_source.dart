part of '../../anio.dart';

/// An asynchronous source with buffered convenience reads.
abstract interface class AsyncBufferedSource implements AsyncSource {
  /// The buffer used by this source.
  Buffer get buffer;

  /// Whether this source is exhausted.
  Future<bool> exhausted();

  /// Returns whether at least [byteCount] bytes can be read.
  Future<bool> request(int byteCount);

  /// Ensures that at least [byteCount] bytes can be read, or throws an
  /// [EOFException].
  Future<void> require(int byteCount);

  /// Reads one signed byte.
  Future<int> readByte();

  /// Reads [byteCount] bytes, or all remaining bytes when omitted.
  Future<Uint8List> readByteArray({int? byteCount});

  /// Reads up to `byteCount` bytes into [sink] starting at [offset].
  Future<int> readInto(Uint8List sink, {int offset = 0, int? byteCount});

  /// Reads [byteCount] bytes as a [ByteString], or all remaining bytes when
  /// omitted.
  Future<ByteString> readByteString({int? byteCount});

  /// Reads this source until it is exhausted, writing every byte to [sink].
  ///
  /// Returns the total number of bytes written.
  Future<int> readAll(AsyncSink sink);

  /// Reads exactly [byteCount] bytes into [sink].
  ///
  /// When fewer bytes are available, the remaining bytes are still moved to
  /// [sink] and an [EOFException] is thrown.
  Future<void> readFully(Buffer sink, int byteCount);

  /// Reads exactly `sink.length` bytes into [sink].
  ///
  /// When fewer bytes are available, the remaining bytes are still copied to
  /// [sink] and an [EOFException] is thrown.
  Future<void> readFullyInto(Uint8List sink);

  /// Reads a signed 16-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  Future<int> readShort({Endian endian = Endian.big});

  /// Reads a signed 32-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  Future<int> readInt({Endian endian = Endian.big});

  /// Reads a signed 64-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  Future<int> readLong({Endian endian = Endian.big});

  /// Reads a signed decimal integer.
  Future<int> readDecimalLong();

  /// Reads an unsigned hexadecimal integer.
  Future<int> readHexadecimalUnsignedLong();

  /// Reads [byteCount] bytes, or all remaining bytes when omitted, and decodes
  /// them with [encoding].
  Future<String> readString({
    convert.Encoding encoding = convert.utf8,
    int? byteCount,
  });

  /// Reads one line, or returns `null` at end of input.
  ///
  /// A line ends with `\n`, `\r\n`, or the end of input. [encoding] must be
  /// ASCII-compatible: `\n` must encode to the single byte `0x0A` and `\r\n`
  /// to `0x0D 0x0A`. UTF-8, ASCII, and Latin-1 qualify; other encodings throw
  /// an [ArgumentError].
  Future<String?> readLine({convert.Encoding encoding = convert.utf8});

  /// Reads one line terminated by `\n`, throwing an [EOFException] when no
  /// terminator is found.
  ///
  /// When [limit] is provided, the line content may contain at most [limit]
  /// bytes before the terminator. [encoding] must be ASCII-compatible, as
  /// described in [readLine].
  Future<String> readLineStrict({
    convert.Encoding encoding = convert.utf8,
    int? limit,
  });

  /// Reads one UTF-8 code point.
  Future<int> readUtf8CodePoint();

  /// Skips exactly [byteCount] bytes, throwing an [EOFException] when fewer
  /// bytes are available.
  Future<void> skip(int byteCount);

  /// Returns the index of the first [byte] in `[fromIndex, toIndex)`, or `-1`.
  Future<int> indexOf(int byte, {int fromIndex = 0, int? toIndex});

  /// Returns the index of the first occurrence of [bytes] in
  /// `[fromIndex, toIndex)`, or `-1`.
  Future<int> indexOfBytes(ByteString bytes, {int fromIndex = 0, int? toIndex});

  /// Returns the index of the first byte present in [targetBytes] at or after
  /// [fromIndex], or `-1`.
  Future<int> indexOfElement(ByteString targetBytes, {int fromIndex = 0});

  /// Whether [byteCount] bytes at [offset] equal [bytes] starting at
  /// [bytesOffset].
  ///
  /// Returns `false` when either range is out of bounds, including an empty
  /// range that starts past the end.
  Future<bool> rangeEquals(
    int offset,
    ByteString bytes, {
    int bytesOffset = 0,
    int? byteCount,
  });

  /// Returns a buffered source that peeks into this source without consuming
  /// it.
  AsyncBufferedSource peek();
}
