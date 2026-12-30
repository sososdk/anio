part of '../../anio.dart';

/// A synchronous [BufferedSink] that buffers writes in memory before
/// forwarding complete segments to a delegate [Sink].
final class RealBufferedSink with CloseGuard implements BufferedSink {
  /// Creates a buffered sink that forwards writes to the given [Sink].
  RealBufferedSink(this._sink);

  final Sink _sink;
  final Buffer _buffer = Buffer();

  @override
  Buffer get buffer => _buffer;

  void _emitAll() {
    final count = _buffer.length;
    if (count > 0) _sink.write(_buffer, count);
  }

  void _emitCompleteSegmentsIfNeeded() {
    final count = _buffer.completeSegmentByteCount();
    if (count > 0) _sink.write(_buffer, count);
  }

  @override
  void emit() {
    checkOpen();
    _emitAll();
  }

  @override
  void emitCompleteSegments() {
    checkOpen();
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeByte(int value) {
    checkOpen();
    _buffer.writeByte(value);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeShort(int value, {Endian endian = Endian.big}) {
    checkOpen();
    _buffer.writeShort(value, endian: endian);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeInt(int value, {Endian endian = Endian.big}) {
    checkOpen();
    _buffer.writeInt(value, endian: endian);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeLong(int value, {Endian endian = Endian.big}) {
    checkOpen();
    _buffer.writeLong(value, endian: endian);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeUtf8CodePoint(int codePoint) {
    checkOpen();
    _buffer.writeUtf8CodePoint(codePoint);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeString(
    String value, {
    convert.Encoding encoding = _anioUtf8Encoding,
    int start = 0,
    int? end,
  }) {
    checkOpen();
    _buffer.writeString(value, encoding: encoding, start: start, end: end);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeBytes(
    Uint8List source, {
    int offset = 0,
    int? byteCount,
  }) {
    checkOpen();
    _buffer.writeBytes(source, offset: offset, byteCount: byteCount);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeByteString(
    ByteString source, {
    int offset = 0,
    int? byteCount,
  }) {
    checkOpen();
    _buffer.writeByteString(source, offset: offset, byteCount: byteCount);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeDecimalLong(int value) {
    checkOpen();
    _buffer.writeDecimalLong(value);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeHexadecimalUnsignedLong(int value) {
    checkOpen();
    _buffer.writeHexadecimalUnsignedLong(value);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void write(Buffer source, int byteCount) {
    checkOpen();
    _buffer.write(source, byteCount);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeFrom(Source source, int byteCount) {
    checkOpen();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    var remaining = byteCount;
    while (remaining > 0) {
      final request = _min(remaining, Segment.size);
      final readCount = source.read(_buffer, request);
      if (readCount == -1) throw const EOFException();
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      remaining -= readCount;
      _emitCompleteSegmentsIfNeeded();
    }
  }

  @override
  int writeAll(Source source) {
    checkOpen();
    var total = 0;
    while (true) {
      final readCount = source.read(_buffer, Segment.size);
      if (readCount == -1) return total;
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      total += readCount;
      _emitCompleteSegmentsIfNeeded();
    }
  }

  @override
  void flush() {
    checkOpen();
    _emitAll();
    _sink.flush();
  }

  @override
  void close() {
    if (!beginClose()) return;
    Object? firstError;
    StackTrace? firstStack;
    try {
      _emitAll();
    } catch (error, stackTrace) {
      firstError = error;
      firstStack = stackTrace;
    }
    try {
      _sink.close();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStack ??= stackTrace;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }

  void _closeWithoutEmitting() {
    if (!beginClose()) return;
    _buffer.clear();
    _sink.close();
  }

  @override
  String toString() => 'buffered($_sink)';
}
