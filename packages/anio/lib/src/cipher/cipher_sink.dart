part of '../../anio.dart';

/// A sink that encrypts (or transforms) bytes with a [CipherEngine].
///
/// `write` feeds source bytes to the engine in chunks of up to 8 KiB and writes
/// produced cipher/plaintext bytes to the downstream buffered sink, emitting
/// complete segments. Source [Buffer] bytes for a chunk are consumed only after
/// that chunk's output has been written and complete segments emitted. If a
/// runtime `write` or `flush` fails (excluding argument range validation and
/// already-closed checks), this sink enters a failed state and subsequent
/// `write`/`flush` calls throw [StateError] (do not retry on a failed cipher
/// sink; unaccepted bytes of the failing chunk remain in source).
///
/// `flush` only flushes already-emitted output bytes downstream: it **does
/// not** emit a partial padded block or authentication tag. Tags and final
/// padding are written by `close()` via [CipherEngine.finish].
///
/// `close` writes `engine.finish()` output then closes the downstream sink.
/// Even if finishing fails, downstream close and [CipherEngine.dispose] still
/// run and the first error is rethrown. Closing is idempotent and integrates
/// with `.use()`. Do not call methods concurrently or drive [engine] directly.
final class CipherSink with CloseGuard implements Sink {
  /// Creates a cipher sink writing to [sink] using [engine].
  CipherSink(Sink sink, this.engine) : _sink = sink.buffer();

  /// The transformation engine used by this sink (do not drive directly).
  final CipherEngine engine;

  final BufferedSink _sink;
  bool _failed = false;

  void _checkUsable() {
    checkOpen();
    if (_failed) throw StateError('cipher sink failed');
  }

  @override
  void write(Buffer source, int byteCount) {
    _checkUsable();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return;
    if (byteCount > source.length) {
      throw RangeError.range(byteCount, 0, source.length, 'byteCount');
    }
    var remaining = byteCount;
    while (remaining > 0) {
      final chunkLen = _min(remaining, 8192);
      try {
        final chunk = _copyBufferPrefix(source, chunkLen);
        final produced = engine.update(chunk, 0, chunkLen);
        if (produced.isNotEmpty) _sink.writeBytes(produced);
        _sink.emitCompleteSegments();
        source.skip(chunkLen);
        remaining -= chunkLen;
      } catch (error, stackTrace) {
        _failed = true;
        Error.throwWithStackTrace(error, stackTrace);
      }
    }
  }

  @override
  void flush() {
    _checkUsable();
    try {
      _sink.flush();
    } catch (error, stackTrace) {
      _failed = true;
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  @override
  void close() {
    if (!beginClose()) return;
    Object? firstError;
    StackTrace? firstStack;
    var discardPending = _failed;
    if (!_failed) {
      Uint8List? tail;
      try {
        tail = engine.finish();
      } catch (error, stackTrace) {
        firstError = error;
        firstStack = stackTrace;
      }
      if (firstError == null && tail != null && tail.isNotEmpty) {
        try {
          _sink.writeBytes(tail);
        } catch (error, stackTrace) {
          discardPending = true;
          firstError = error;
          firstStack = stackTrace;
        }
      }
    }
    try {
      if (discardPending && _sink is RealBufferedSink) {
        _sink._closeWithoutEmitting();
      } else {
        _sink.close();
      }
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStack ??= stackTrace;
    }
    try {
      engine.dispose();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStack ??= stackTrace;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }
}

/// Asynchronous counterpart to [CipherSink].
///
/// Shares all buffering, consumption, failure-state, and close rules of
/// [CipherSink] (`flush` does not emit final tag/padding; `close` runs
/// `finish()` then closes downstream and disposes the engine). Do not call
/// methods concurrently.
final class AsyncCipherSink with CloseGuard implements AsyncSink {
  /// Creates an asynchronous cipher sink writing to [sink] using [engine].
  AsyncCipherSink(AsyncSink sink, this.engine) : _sink = sink.buffer();

  /// The transformation engine used by this sink (do not drive directly).
  final CipherEngine engine;

  final AsyncBufferedSink _sink;
  bool _failed = false;

  void _checkUsable() {
    checkOpen();
    if (_failed) throw StateError('cipher sink failed');
  }

  @override
  Future<void> write(Buffer source, int byteCount) async {
    _checkUsable();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return;
    if (byteCount > source.length) {
      throw RangeError.range(byteCount, 0, source.length, 'byteCount');
    }
    var remaining = byteCount;
    while (remaining > 0) {
      final chunkLen = _min(remaining, 8192);
      try {
        final chunk = _copyBufferPrefix(source, chunkLen);
        final produced = engine.update(chunk, 0, chunkLen);
        if (produced.isNotEmpty) await _sink.writeBytes(produced);
        await _sink.emitCompleteSegments();
        source.skip(chunkLen);
        remaining -= chunkLen;
      } catch (error, stackTrace) {
        _failed = true;
        Error.throwWithStackTrace(error, stackTrace);
      }
    }
  }

  @override
  Future<void> flush() async {
    _checkUsable();
    try {
      await _sink.flush();
    } catch (error, stackTrace) {
      _failed = true;
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  @override
  Future<void> close() => closeOnce(() async {
        Object? firstError;
        StackTrace? firstStack;
        var discardPending = _failed;
        if (!_failed) {
          Uint8List? tail;
          try {
            tail = engine.finish();
          } catch (error, stackTrace) {
            firstError = error;
            firstStack = stackTrace;
          }
          if (firstError == null && tail != null && tail.isNotEmpty) {
            try {
              await _sink.writeBytes(tail);
            } catch (error, stackTrace) {
              discardPending = true;
              firstError = error;
              firstStack = stackTrace;
            }
          }
        }
        try {
          if (discardPending && _sink is RealAsyncBufferedSink) {
            await _sink._closeWithoutEmitting();
          } else {
            await _sink.close();
          }
        } catch (error, stackTrace) {
          firstError ??= error;
          firstStack ??= stackTrace;
        }
        try {
          engine.dispose();
        } catch (error, stackTrace) {
          firstError ??= error;
          firstStack ??= stackTrace;
        }
        if (firstError != null) {
          Error.throwWithStackTrace(firstError, firstStack!);
        }
      });
}

/// `cipherSink` conversion extension for [Sink].
extension CipherSinkExtension on Sink {
  /// Wraps this sink in a [CipherSink] using [engine].
  CipherSink cipherSink(CipherEngine engine) => CipherSink(this, engine);
}

/// `cipherSink` conversion extension for [AsyncSink].
extension AsyncCipherSinkExtension on AsyncSink {
  /// Wraps this sink in an [AsyncCipherSink] using [engine].
  AsyncCipherSink cipherSink(CipherEngine engine) =>
      AsyncCipherSink(this, engine);
}
