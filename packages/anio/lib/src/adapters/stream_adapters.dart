part of '../../anio.dart';

final class _StreamSource implements AsyncSource {
  _StreamSource(Stream<List<int>> stream)
      : _iterator = StreamIterator<List<int>>(stream);

  final StreamIterator<List<int>> _iterator;
  final Completer<bool> _closeSignal = Completer<bool>();
  List<int>? _current;
  int _offset = 0;
  Future<void>? _closeFuture;
  bool _closed = false;
  bool _done = false;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_closed) throw StateError('closed');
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
      if (_closed) return -1;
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

  Future<bool> _next() {
    final move = _iterator.moveNext();
    move.ignore();
    return Future.any<bool>([move, _closeSignal.future]);
  }

  @override
  Future<void> close() {
    final existing = _closeFuture;
    if (existing != null) return existing;
    _closed = true;
    final future = _closeStream();
    _closeFuture = future;
    return future;
  }

  Future<void> _closeStream() async {
    if (!_closeSignal.isCompleted) _closeSignal.complete(false);
    _current = null;
    _offset = 0;
    await _iterator.cancel();
  }
}

final class _StreamSinkAdapter implements AsyncSink {
  _StreamSinkAdapter(this._sink);

  final StreamSink<List<int>> _sink;
  bool _closed = false;
  Future<void>? _closeFuture;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (_closed) throw StateError('closed');
    if (byteCount < 0 || byteCount > source.size) {
      throw RangeError.range(byteCount, 0, source.size, 'byteCount');
    }
    if (byteCount == 0) return;
    final bytes = source.readByteArray(byteCount: byteCount);
    _sink.add(bytes);
  }

  @override
  Future<void> flush() async {
    if (_closed) throw StateError('closed');
  }

  @override
  Future<void> close() {
    final existing = _closeFuture;
    if (existing != null) return existing;
    _closed = true;
    final future = Future<void>.sync(_sink.close);
    _closeFuture = future;
    return future;
  }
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
