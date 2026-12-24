part of '../../anfs.dart';

abstract class _FileHandleStream with CloseGuard {
  _FileHandleStream(this._handle, this._position);

  final FileHandle _handle;
  int _position;
  int _pendingOperations = 0;
  Completer<void>? _drainCompleter;

  Future<T> _track<T>(Future<T> future) {
    _pendingOperations++;
    future
        .then<void>(
          (_) => _operationDone(),
          onError: (Object _, StackTrace _) {
            _operationDone();
          },
        )
        .ignore();
    return future;
  }

  void _operationDone() {
    _pendingOperations--;
    if (_pendingOperations == 0) {
      final completer = _drainCompleter;
      _drainCompleter = null;
      completer?.complete();
    }
  }

  Future<void> _waitForPendingOperations() {
    if (_pendingOperations == 0) return Future<void>.value();
    final existing = _drainCompleter;
    if (existing != null) return existing.future;
    final completer = Completer<void>();
    _drainCompleter = completer;
    return completer.future;
  }

  Future<void> _reposition(int position) {
    try {
      checkOpen();
      RangeError.checkNotNegative(position, 'position');
    } catch (error, stackTrace) {
      return Future<void>.error(error, stackTrace);
    }
    return _track(
      _handle._queue.schedule(() async {
        _position = position;
      }),
    );
  }

  Future<void> _closeStream() => closeOnce(() {
    final last = _handle._releaseStream();
    if (last) return _handle._closeFileIfReady();
    return _waitForPendingOperations();
  });
}

final class _FileHandleSource extends _FileHandleStream implements AsyncSource {
  _FileHandleSource(super._handle, super._position);

  @override
  Future<int> read(Buffer sink, int byteCount) {
    try {
      checkOpen();
      RangeError.checkNotNegative(byteCount, 'byteCount');
      if (byteCount == 0) return Future<int>.value(0);
    } catch (error, stackTrace) {
      return Future<int>.error(error, stackTrace);
    }
    return _track(
      _handle._queue.schedule(() async {
        final start = _position;
        return _handle._readFromFile(
          start,
          sink,
          byteCount,
          onProgress: (delivered) {
            _position = start + delivered;
          },
        );
      }),
    );
  }

  @override
  Future<void> close() => _closeStream();
}

final class _FileHandleSink extends _FileHandleStream implements AsyncSink {
  _FileHandleSink(super._handle, super._position);

  @override
  Future<void> write(Buffer source, int byteCount) {
    try {
      checkOpen();
      RangeError.checkNotNegative(byteCount, 'byteCount');
      if (byteCount == 0) return Future<void>.value();
    } catch (error, stackTrace) {
      return Future<void>.error(error, stackTrace);
    }
    return _track(
      _handle._queue.schedule(() async {
        if (byteCount > source.length) {
          throw RangeError.range(byteCount, 0, source.length, 'byteCount');
        }
        final bytes = source.snapshot(byteCount: byteCount).toByteArray();
        final start = _position;
        await _handle._writeBytesToFile(start, bytes);
        _position = start + byteCount;
        source.skip(byteCount);
      }),
    );
  }

  @override
  Future<void> flush() {
    try {
      checkOpen();
    } catch (error, stackTrace) {
      return Future<void>.error(error, stackTrace);
    }
    return _track(_handle._queue.schedule(_handle._flushFile));
  }

  @override
  Future<void> close() => _closeStream();
}
