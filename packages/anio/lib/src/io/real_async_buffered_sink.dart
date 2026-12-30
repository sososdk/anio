part of '../../anio.dart';

/// An asynchronous [AsyncBufferedSink] that buffers writes in memory before
/// forwarding complete segments to a delegate [AsyncSink].
///
/// Writes are serialized: overlapping calls run one at a time in the order they
/// were made. If the delegate fails without consuming all bytes of a write, the
/// remaining bytes are restored to the buffer so the write can be retried.
final class RealAsyncBufferedSink with CloseGuard implements AsyncBufferedSink {
  /// Creates a buffered sink that forwards writes to the given [AsyncSink].
  RealAsyncBufferedSink(this._sink);

  final AsyncSink _sink;
  final Buffer _buffer = Buffer();
  final OperationQueue _queue = OperationQueue();

  @override
  Buffer get buffer => _buffer;

  /// The underlying sink this buffer writes to.
  ///
  /// This exposes the delegate for adapters such as `anfs` file-handle
  /// streams. Do not write to or close the returned sink directly while this
  /// buffered sink is in use; doing so bypasses buffering, error recovery, and
  /// close bookkeeping.
  AsyncSink get sink => _sink;

  void _restore(Buffer out) {
    if (out.isEmpty) return;
    if (_buffer.isNotEmpty) out.write(_buffer, _buffer.length);
    _buffer.write(out, out.length);
  }

  Future<void> _emitNow() async {
    final count = _buffer.length;
    if (count == 0) return;
    final out = Buffer();
    out.write(_buffer, count);
    try {
      await _sink.write(out, count);
    } catch (_) {
      _restore(out);
      rethrow;
    }
  }

  Future<void> _emitCompleteSegmentsNow() async {
    final count = _buffer.completeSegmentByteCount();
    if (count == 0) return;
    final out = Buffer();
    out.write(_buffer, count);
    try {
      await _sink.write(out, count);
    } catch (_) {
      _restore(out);
      rethrow;
    }
  }

  Future<void> _scheduleWrite(void Function() write) async {
    checkOpen();
    await _queue.schedule(() async {
      write();
      await _emitCompleteSegmentsNow();
    });
  }

  @override
  Future<void> emit() async {
    checkOpen();
    await _queue.schedule(_emitNow);
  }

  @override
  Future<void> emitCompleteSegments() async {
    checkOpen();
    await _queue.schedule(_emitCompleteSegmentsNow);
  }

  @override
  Future<void> writeByte(int value) =>
      _scheduleWrite(() => _buffer.writeByte(value));

  @override
  Future<void> writeShort(int value, {Endian endian = Endian.big}) =>
      _scheduleWrite(() => _buffer.writeShort(value, endian: endian));

  @override
  Future<void> writeInt(int value, {Endian endian = Endian.big}) =>
      _scheduleWrite(() => _buffer.writeInt(value, endian: endian));

  @override
  Future<void> writeLong(int value, {Endian endian = Endian.big}) =>
      _scheduleWrite(() => _buffer.writeLong(value, endian: endian));

  @override
  Future<void> writeUtf8CodePoint(int codePoint) =>
      _scheduleWrite(() => _buffer.writeUtf8CodePoint(codePoint));

  @override
  Future<void> writeString(
    String value, {
    convert.Encoding encoding = _anioUtf8Encoding,
    int start = 0,
    int? end,
  }) =>
      _scheduleWrite(
        () => _buffer.writeString(
          value,
          encoding: encoding,
          start: start,
          end: end,
        ),
      );

  @override
  Future<void> writeBytes(
    Uint8List source, {
    int offset = 0,
    int? byteCount,
  }) =>
      _scheduleWrite(
        () => _buffer.writeBytes(
          source,
          offset: offset,
          byteCount: byteCount,
        ),
      );

  @override
  Future<void> writeByteString(
    ByteString source, {
    int offset = 0,
    int? byteCount,
  }) =>
      _scheduleWrite(
        () => _buffer.writeByteString(
          source,
          offset: offset,
          byteCount: byteCount,
        ),
      );

  @override
  Future<void> writeDecimalLong(int value) =>
      _scheduleWrite(() => _buffer.writeDecimalLong(value));

  @override
  Future<void> writeHexadecimalUnsignedLong(int value) =>
      _scheduleWrite(() => _buffer.writeHexadecimalUnsignedLong(value));

  @override
  Future<void> write(Buffer source, int byteCount) =>
      _scheduleWrite(() => _buffer.write(source, byteCount));

  @override
  Future<void> writeFrom(AsyncSource source, int byteCount) async {
    checkOpen();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    await _queue.schedule(() => _writeFromNow(source, byteCount));
  }

  Future<void> _writeFromNow(AsyncSource source, int byteCount) async {
    var remaining = byteCount;
    while (remaining > 0) {
      final request = _min(remaining, Segment.size);
      final readCount = await source.read(_buffer, request);
      if (readCount == -1) throw const EOFException();
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      remaining -= readCount;
      await _emitCompleteSegmentsNow();
    }
  }

  @override
  Future<int> writeAll(AsyncSource source) async {
    checkOpen();
    return _queue.schedule(() => _writeAllNow(source));
  }

  Future<int> _writeAllNow(AsyncSource source) async {
    var total = 0;
    while (true) {
      final readCount = await source.read(_buffer, Segment.size);
      if (readCount == -1) return total;
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      total += readCount;
      await _emitCompleteSegmentsNow();
    }
  }

  @override
  Future<void> flush() async {
    checkOpen();
    await _queue.schedule(() async {
      await _emitNow();
      await _sink.flush();
    });
  }

  @override
  Future<void> close() => closeOnce(() => _queue.schedule(_closeAction));

  Future<void> _closeAction() async {
    Object? firstError;
    StackTrace? firstStack;
    try {
      await _emitNow();
    } catch (error, stackTrace) {
      firstError = error;
      firstStack = stackTrace;
    }
    try {
      await _sink.close();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStack ??= stackTrace;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }

  Future<void> _closeWithoutEmitting() => closeOnce(
        () => _queue.schedule(() async {
          _buffer.clear();
          await _sink.close();
        }),
      );

  @override
  String toString() => 'buffered($_sink)';
}
