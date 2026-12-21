part of '../../anio.dart';

final class _StreamSource with CloseGuard implements AsyncSource {
  _StreamSource(Stream<List<int>> stream)
      : _iterator = StreamIterator<List<int>>(stream) {
    _closeSignal.future.then((_) => _wakePendingRead());
  }

  final StreamIterator<List<int>> _iterator;
  final Completer<void> _closeSignal = Completer<void>();
  Completer<bool>? _pendingRead;
  List<int>? _current;
  int _offset = 0;
  bool _done = false;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    checkOpen();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;
    while (true) {
      final chunk = _current;
      if (chunk != null && _offset < chunk.length) {
        final available = chunk.length - _offset;
        final toCopy = _min(byteCount, available);
        sink.writeBytes(
          Uint8List.fromList(chunk.sublist(_offset, _offset + toCopy)),
        );
        _offset += toCopy;
        if (_offset >= chunk.length) {
          _current = null;
          _offset = 0;
        }
        return toCopy;
      }
      _current = null;
      _offset = 0;
      if (_done) return -1;
      final hasNext = await _next();
      if (isClosed) return -1;
      if (!hasNext) {
        _done = true;
        return -1;
      }
      final next = _iterator.current;
      if (next.isEmpty) continue;
      _current = next;
      _offset = 0;
    }
  }

  /// Waits for the next chunk, or for [close] when it is called first.
  Future<bool> _next() {
    final completer = Completer<bool>();
    _pendingRead = completer;
    _iterator.moveNext().then(
          (hasNext) => _settleRead(completer, hasNext),
          onError: (Object error, StackTrace stackTrace) =>
              _settleRead(completer, false, error, stackTrace),
        );
    return completer.future;
  }

  void _settleRead(
    Completer<bool> completer,
    bool hasNext, [
    Object? error,
    StackTrace? stackTrace,
  ]) {
    if (identical(_pendingRead, completer)) _pendingRead = null;
    if (completer.isCompleted) return;
    if (error != null) {
      completer.completeError(error, stackTrace ?? StackTrace.current);
    } else {
      completer.complete(hasNext);
    }
  }

  /// Completes a pending read with `false` so that it stops waiting for data.
  void _wakePendingRead() {
    final pending = _pendingRead;
    if (pending != null && !pending.isCompleted) pending.complete(false);
  }

  @override
  Future<void> close() => closeOnce(_closeStream);

  Future<void> _closeStream() async {
    if (!_closeSignal.isCompleted) _closeSignal.complete();
    _current = null;
    _offset = 0;
    await _iterator.cancel();
  }
}

final class _StreamSinkAdapter with CloseGuard implements AsyncSink {
  _StreamSinkAdapter(this._sink);

  final StreamSink<List<int>> _sink;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    checkOpen();
    if (byteCount < 0 || byteCount > source.size) {
      throw RangeError.range(byteCount, 0, source.size, 'byteCount');
    }
    if (byteCount == 0) return;
    // Copy the bytes first so that a rejected write leaves [source] intact.
    final bytes = Uint8List(byteCount);
    var out = 0;
    source._forEachRange(0, byteCount, (data, start, end) {
      final length = end - start;
      bytes.setRange(out, out + length, data, start);
      out += length;
    });
    _sink.add(bytes);
    source.skip(byteCount);
  }

  @override
  Future<void> flush() async {
    checkOpen();
  }

  @override
  Future<void> close() => closeOnce(_sink.close);
}

/// Adapts a byte stream to an asynchronous [AsyncSource].
extension StreamSourceExtensions on Stream<List<int>> {
  /// Returns a pull-based [AsyncSource] that reads chunks from this stream.
  ///
  /// The subscription is paused while the current chunk is being consumed,
  /// providing backpressure. Callers can use `Future.timeout` or
  /// `Stream.timeout` when time limits are required.
  AsyncSource asSource() => _StreamSource(this);
}

/// Adapts a [StreamSink] to an asynchronous [AsyncSink].
extension StreamSinkExtensions on StreamSink<List<int>> {
  /// Returns an [AsyncSink] that forwards writes to this stream sink.
  ///
  /// Callers can use `Future.timeout` when time limits are required.
  AsyncSink asSink() => _StreamSinkAdapter(this);
}
