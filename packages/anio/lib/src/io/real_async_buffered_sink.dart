part of '../../anio.dart';

/// An asynchronous [AsyncBufferedSink] that buffers writes in memory before
/// forwarding complete segments to a delegate [AsyncSink].
final class RealAsyncBufferedSink implements AsyncBufferedSink {
  /// Creates a buffered sink that forwards writes to [sink].
  RealAsyncBufferedSink(this._sink);

  final AsyncSink _sink;
  final Buffer _buffer = Buffer();
  Future<void>? _pending;
  Future<void>? _closeFuture;
  bool _closed = false;
  bool _canceled = false;

  @override
  Buffer get buffer => _buffer;

  void _checkOpen() {
    if (_closed) throw StateError('closed');
  }

  void _cancel() {
    _canceled = true;
    _closed = true;
    _buffer.clear();
  }

  void _restore(Buffer out) {
    if (_canceled || out.isEmpty) return;
    if (_buffer.isNotEmpty) out.write(_buffer, _buffer.size);
    _buffer.write(out, out.size);
  }

  Future<void> _schedule(Future<void> Function() action) {
    final pending = _pending;
    if (pending == null) {
      final Future<void> result;
      try {
        result = action();
      } catch (error, stackTrace) {
        return Future<void>.error(error, stackTrace);
      }
      final completer = Completer<void>();
      late final Future<void> tail;
      tail = result.then(
        (_) {
          if (identical(_pending, tail)) _pending = null;
          completer.complete();
        },
        onError: (Object error, StackTrace stackTrace) {
          if (identical(_pending, tail)) _pending = null;
          completer.completeError(error, stackTrace);
        },
      );
      _pending = tail;
      return completer.future;
    }
    final completer = Completer<void>();
    late final Future<void> tail;
    tail = pending.then((_) async {
      try {
        await action();
        completer.complete();
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        if (identical(_pending, tail)) _pending = null;
      }
    });
    _pending = tail;
    return completer.future;
  }

  Future<void> _emitNow() async {
    if (_canceled) throw StateError('canceled');
    final count = _buffer.size;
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
    if (_canceled) throw StateError('canceled');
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
    _checkOpen();
    await _schedule(() async {
      if (_canceled) throw StateError('canceled');
      write();
      await _emitCompleteSegmentsNow();
    });
  }

  @override
  Future<void> emit() async {
    _checkOpen();
    await _schedule(_emitNow);
  }

  @override
  Future<void> emitCompleteSegments() async {
    _checkOpen();
    await _schedule(_emitCompleteSegmentsNow);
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
    convert.Encoding encoding = convert.utf8,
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
    _checkOpen();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    await _schedule(() => _writeFromNow(source, byteCount));
  }

  Future<void> _writeFromNow(AsyncSource source, int byteCount) async {
    var remaining = byteCount;
    while (remaining > 0) {
      if (_canceled) throw StateError('canceled');
      final request = _min(remaining, Segment.size);
      final readCount = await source.read(_buffer, request);
      if (_canceled) {
        _buffer.clear();
        throw StateError('canceled');
      }
      if (readCount == -1) throw const EOFException();
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      remaining -= readCount;
      await _emitCompleteSegmentsNow();
    }
  }

  @override
  Future<int> writeAll(AsyncSource source) async {
    _checkOpen();
    return _scheduleResult(() => _writeAllNow(source));
  }

  Future<T> _scheduleResult<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _schedule(() async {
      final result = await action();
      completer.complete(result);
    }).catchError((Object error, StackTrace stackTrace) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<int> _writeAllNow(AsyncSource source) async {
    var total = 0;
    while (true) {
      if (_canceled) throw StateError('canceled');
      final readCount = await source.read(_buffer, Segment.size);
      if (_canceled) {
        _buffer.clear();
        throw StateError('canceled');
      }
      if (readCount == -1) return total;
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      total += readCount;
      await _emitCompleteSegmentsNow();
    }
  }

  @override
  Future<void> flush() async {
    _checkOpen();
    await _schedule(() async {
      await _emitNow();
      await _sink.flush();
    });
  }

  @override
  Future<void> close() {
    if (_closed) {
      final existing = _closeFuture;
      if (existing != null) return existing;
      return Future<void>.value();
    }
    _closed = true;
    final future = _schedule(_closeAction);
    _closeFuture = future;
    return future;
  }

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

  @override
  String toString() => 'buffered($_sink)';
}
