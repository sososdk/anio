part of '../../anio.dart';

/// A bounded in-memory pipe connecting an asynchronous [AsyncSink] to an
/// [AsyncSource].
///
/// Writers wait while the internal buffer is full and readers wait while it is
/// empty, providing backpressure without blocking the event loop. Closing the
/// sink signals end-of-input to the source after buffered bytes are drained.
///
/// Callers may apply `Future.timeout` to pipe operations. When a timeout
/// occurs, call [cancel] to discard buffered bytes and wake pending waiters.
class Pipe {
  /// Creates a pipe that buffers at most [maxBufferSize] bytes.
  ///
  /// [maxBufferSize] must be positive.
  Pipe({this.maxBufferSize = 8192}) {
    if (maxBufferSize < 1) {
      throw ArgumentError.value(
        maxBufferSize,
        'maxBufferSize',
        'must be positive',
      );
    }
  }

  /// Maximum number of bytes held in the pipe's internal buffer.
  final int maxBufferSize;

  final Buffer _buffer = Buffer();
  final List<Completer<void>> _readWaiters = <Completer<void>>[];
  final List<Completer<void>> _writeWaiters = <Completer<void>>[];
  final List<RealAsyncBufferedSource> _sources = <RealAsyncBufferedSource>[];
  final List<RealAsyncBufferedSink> _sinks = <RealAsyncBufferedSink>[];
  bool _sinkClosed = false;
  bool _sourceClosed = false;
  bool _canceled = false;
  bool _folded = false;

  /// Returns the reading end of this pipe as an [AsyncBufferedSource].
  AsyncBufferedSource source() {
    final source = RealAsyncBufferedSource(_PipeSource(this));
    _sources.add(source);
    return source;
  }

  /// Returns the writing end of this pipe as an [AsyncBufferedSink].
  AsyncBufferedSink sink() {
    final sink = RealAsyncBufferedSink(_PipeSink(this));
    _sinks.add(sink);
    return sink;
  }

  /// Reads this pipe until its sink is closed and writes every byte to [sink].
  ///
  /// Returns the total number of bytes written.
  Future<int> fold(AsyncSink sink) async {
    if (_folded) throw StateError('Pipe has already been folded');
    _folded = true;
    final source = _PipeSource(this);
    final buffer = Buffer();
    var total = 0;
    while (true) {
      final readCount = await source.read(buffer, Segment.size);
      if (readCount == -1) break;
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      total += readCount;
      await sink.write(buffer, readCount);
    }
    return total;
  }

  /// Cancels this pipe, discarding buffered bytes and waking all waiters.
  ///
  /// Buffered bytes already prefetched by endpoints created from [source] are
  /// discarded, and buffered sinks created from [sink] reject further writes
  /// with a [StateError]. Pending writes fail with a [StateError]; pending
  /// low-level reads return `-1` and future low-level reads on an open source
  /// return `-1`. Buffered read helpers report end of input according to their
  /// normal EOF behavior.
  void cancel() {
    if (_canceled) return;
    _canceled = true;
    _buffer.clear();
    for (final source in _sources) {
      source.buffer.clear();
    }
    for (final sink in _sinks) {
      sink._cancel();
    }
    _sources.clear();
    _sinks.clear();
    _wakeAll(_readWaiters);
    _wakeAll(_writeWaiters);
  }

  void _wakeAll(List<Completer<void>> waiters) {
    while (waiters.isNotEmpty) {
      final waiter = waiters.removeLast();
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  Future<void> _awaitSignal(List<Completer<void>> waiters) async {
    final waiter = Completer<void>();
    waiters.add(waiter);
    try {
      await waiter.future;
    } catch (_) {
      waiters.remove(waiter);
      rethrow;
    }
  }
}

final class _PipeSource implements AsyncSource {
  _PipeSource(this._pipe);

  final Pipe _pipe;
  bool _closed = false;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_closed) throw StateError('closed');
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;
    while (true) {
      if (_pipe._canceled) return -1;
      if (_pipe._buffer.isNotEmpty) {
        final toRead = _min(byteCount, _pipe._buffer.size);
        final result = _pipe._buffer.read(sink, toRead);
        if (_pipe._buffer.size < _pipe.maxBufferSize) {
          _pipe._wakeAll(_pipe._writeWaiters);
        }
        return result;
      }
      if (_pipe._sinkClosed || _pipe._sourceClosed) return -1;
      await _pipe._awaitSignal(_pipe._readWaiters);
      if (_closed) return -1;
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _pipe._sourceClosed = true;
    _pipe._wakeAll(_pipe._readWaiters);
    _pipe._wakeAll(_pipe._writeWaiters);
  }
}

final class _PipeSink implements AsyncSink {
  _PipeSink(this._pipe);

  final Pipe _pipe;
  bool _closed = false;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (_closed || _pipe._sinkClosed) throw StateError('closed');
    if (byteCount < 0 || byteCount > source.size) {
      throw RangeError.range(byteCount, 0, source.size, 'byteCount');
    }
    if (byteCount == 0) return;
    while (byteCount > 0) {
      if (_pipe._canceled) throw StateError('canceled');
      if (_closed || _pipe._sinkClosed || _pipe._sourceClosed) {
        throw StateError('closed');
      }
      final space = _pipe.maxBufferSize - _pipe._buffer.size;
      if (space > 0) {
        final toWrite = _min(byteCount, space);
        _pipe._buffer.write(source, toWrite);
        byteCount -= toWrite;
        _pipe._wakeAll(_pipe._readWaiters);
      } else {
        await _pipe._awaitSignal(_pipe._writeWaiters);
      }
    }
  }

  @override
  Future<void> flush() async {
    if (_closed || _pipe._sinkClosed) throw StateError('closed');
    if (_pipe._canceled) throw StateError('canceled');
    if (_pipe._sourceClosed && _pipe._buffer.isNotEmpty) {
      throw StateError('closed');
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    if (_pipe._sourceClosed && _pipe._buffer.isNotEmpty) {
      throw StateError('closed');
    }
    _closed = true;
    _pipe._sinkClosed = true;
    _pipe._wakeAll(_pipe._readWaiters);
    _pipe._wakeAll(_pipe._writeWaiters);
  }
}
