part of '../../anio.dart';

/// A synchronous [BufferedSink] that buffers writes in memory before
/// forwarding complete segments to a delegate [Sink].
final class RealBufferedSink implements BufferedSink {
  /// Creates a buffered sink that forwards writes to [sink].
  RealBufferedSink(this._sink);

  final Sink _sink;
  final Buffer _buffer = Buffer();
  bool _closed = false;

  @override
  Buffer get buffer => _buffer;

  void _checkOpen() {
    if (_closed) throw StateError('closed');
  }

  void _emitAll() {
    final count = _buffer.size;
    if (count > 0) _sink.write(_buffer, count);
  }

  void _emitCompleteSegmentsIfNeeded() {
    final count = _buffer.completeSegmentByteCount();
    if (count > 0) _sink.write(_buffer, count);
  }

  @override
  void emit() {
    _checkOpen();
    _emitAll();
  }

  @override
  void emitCompleteSegments() {
    _checkOpen();
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeByte(int value) {
    _checkOpen();
    _buffer.writeByte(value);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeShort(int value, {Endian endian = Endian.big}) {
    _checkOpen();
    _buffer.writeShort(value, endian: endian);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeInt(int value, {Endian endian = Endian.big}) {
    _checkOpen();
    _buffer.writeInt(value, endian: endian);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeLong(int value, {Endian endian = Endian.big}) {
    _checkOpen();
    _buffer.writeLong(value, endian: endian);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeUtf8CodePoint(int codePoint) {
    _checkOpen();
    _buffer.writeUtf8CodePoint(codePoint);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeString(
    String value, {
    convert.Encoding encoding = convert.utf8,
    int start = 0,
    int? end,
  }) {
    _checkOpen();
    _buffer.writeString(value, encoding: encoding, start: start, end: end);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeBytes(
    Uint8List source, {
    int offset = 0,
    int? byteCount,
  }) {
    _checkOpen();
    _buffer.writeBytes(source, offset: offset, byteCount: byteCount);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeByteString(
    ByteString source, {
    int offset = 0,
    int? byteCount,
  }) {
    _checkOpen();
    _buffer.writeByteString(source, offset: offset, byteCount: byteCount);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeDecimalLong(int value) {
    _checkOpen();
    _buffer.writeDecimalLong(value);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeHexadecimalUnsignedLong(int value) {
    _checkOpen();
    _buffer.writeHexadecimalUnsignedLong(value);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void write(Buffer source, int byteCount) {
    _checkOpen();
    _buffer.write(source, byteCount);
    _emitCompleteSegmentsIfNeeded();
  }

  @override
  void writeFrom(Source source, int byteCount) {
    _checkOpen();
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
    _checkOpen();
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
    _checkOpen();
    _emitAll();
    _sink.flush();
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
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

  @override
  String toString() => 'buffered($_sink)';
}
