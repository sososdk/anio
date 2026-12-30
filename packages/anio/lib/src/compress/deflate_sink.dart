part of '../../anio.dart';

/// A sink that compresses bytes to DEFLATE (RFC 1951) or zlib (RFC 1950).
///
/// By default this sink writes a zlib wrapper (2-byte header and Adler-32
/// trailer); pass `nowrap: true` to write a raw DEFLATE stream without wrapper
/// bytes. [level] must be in `0..9` (`0` stored blocks, `1..9` LZ77 search
/// depth, default `6`).
///
/// `write` consumes bytes from the source [Buffer] only for chunks that were
/// fed to the compressor and whose compressed output was accepted by the
/// downstream sink. If a downstream write fails, this sink enters a failed
/// state and subsequent `write`/`flush` calls throw a [StateError] (failed
/// compression writes must not be retried on the same instance, because the
/// compressor state has advanced).
///
/// `flush` performs a DEFLATE sync flush (emitting all currently buffered input
/// without finishing the stream) and then flushes the downstream sink. Frequent
/// flushing reduces compression ratio.
///
/// `close` finishes the DEFLATE stream and writes any trailer before closing
/// the downstream sink. If finishing or writing the trailer fails, the
/// downstream sink is still closed and the first error is rethrown. Closing is
/// idempotent. Do not call methods on this sink concurrently.
final class DeflaterSink with CloseGuard implements Sink {
  /// Creates a compressing sink that writes to [sink].
  DeflaterSink(Sink sink, {int level = 6, bool nowrap = false})
      : _sink = sink.buffer(),
        _driver = _DeflateCompressorDriver(_checkDeflateLevel(level)),
        _level = _checkDeflateLevel(level),
        _nowrap = nowrap;

  final BufferedSink _sink;
  final _DeflateCompressorDriver _driver;
  final int _level;
  final bool _nowrap;
  final _Adler32 _adler = _Adler32();
  bool _headerWritten = false;
  bool _failed = false;

  /// Compression level in `0..9`.
  int get level => _level;

  /// Whether a raw DEFLATE stream without zlib wrapper is produced.
  bool get nowrap => _nowrap;

  void _checkUsable() {
    checkOpen();
    if (_failed) throw StateError('compression sink failed');
  }

  void _ensureHeader() {
    if (_headerWritten) return;
    _headerWritten = true;
    if (!_nowrap) _sink.writeBytes(_zlibHeaderBytes(_level));
  }

  @override
  void write(Buffer source, int byteCount) {
    _checkUsable();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return;
    if (byteCount > source.length) {
      throw RangeError.range(byteCount, 0, source.length, 'byteCount');
    }
    try {
      _ensureHeader();
      var remaining = byteCount;
      while (remaining > 0) {
        final chunkLen = _min(remaining, 8192);
        final chunk = source.snapshot(byteCount: chunkLen).toByteArray();
        final compressed = _driver.feedAndDrain(chunk);
        if (compressed.isNotEmpty) _sink.writeBytes(compressed);
        _sink.emitCompleteSegments();
        _adler.add(chunk);
        source.skip(chunkLen);
        remaining -= chunkLen;
      }
    } catch (error, stackTrace) {
      _failed = true;
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  @override
  void flush() {
    _checkUsable();
    try {
      _ensureHeader();
      final flushed = _driver.syncFlushBytes();
      if (flushed.isNotEmpty) _sink.writeBytes(flushed);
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
      try {
        _ensureHeader();
      } catch (error, stackTrace) {
        discardPending = true;
        firstError = error;
        firstStack = stackTrace;
      }
      if (firstError == null) {
        Uint8List? tail;
        try {
          tail = _driver.finishAndDrain();
        } catch (error, stackTrace) {
          firstError = error;
          firstStack = stackTrace;
        }
        if (firstError == null && tail != null) {
          try {
            if (tail.isNotEmpty) _sink.writeBytes(tail);
            if (!_nowrap) _sink.writeBytes(_u32BeBytes(_adler.value));
          } catch (error, stackTrace) {
            discardPending = true;
            firstError = error;
            firstStack = stackTrace;
          }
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
      _driver.dispose();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStack ??= stackTrace;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }
}

/// Asynchronous counterpart to [DeflaterSink].
final class AsyncDeflaterSink with CloseGuard implements AsyncSink {
  /// Creates an asynchronous compressing sink that writes to [sink].
  AsyncDeflaterSink(
    AsyncSink sink, {
    int level = 6,
    bool nowrap = false,
  })  : _sink = sink.buffer(),
        _driver = _DeflateCompressorDriver(_checkDeflateLevel(level)),
        _level = _checkDeflateLevel(level),
        _nowrap = nowrap;

  final AsyncBufferedSink _sink;
  final _DeflateCompressorDriver _driver;
  final int _level;
  final bool _nowrap;
  final _Adler32 _adler = _Adler32();
  bool _headerWritten = false;
  bool _failed = false;

  /// Compression level in `0..9`.
  int get level => _level;

  /// Whether a raw DEFLATE stream without zlib wrapper is produced.
  bool get nowrap => _nowrap;

  void _checkUsable() {
    checkOpen();
    if (_failed) throw StateError('compression sink failed');
  }

  Future<void> _ensureHeader() async {
    if (_headerWritten) return;
    _headerWritten = true;
    if (!_nowrap) await _sink.writeBytes(_zlibHeaderBytes(_level));
  }

  @override
  Future<void> write(Buffer source, int byteCount) async {
    _checkUsable();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return;
    if (byteCount > source.length) {
      throw RangeError.range(byteCount, 0, source.length, 'byteCount');
    }
    try {
      await _ensureHeader();
      var remaining = byteCount;
      while (remaining > 0) {
        final chunkLen = _min(remaining, 8192);
        final chunk = source.snapshot(byteCount: chunkLen).toByteArray();
        final compressed = _driver.feedAndDrain(chunk);
        if (compressed.isNotEmpty) await _sink.writeBytes(compressed);
        await _sink.emitCompleteSegments();
        _adler.add(chunk);
        source.skip(chunkLen);
        remaining -= chunkLen;
      }
    } catch (error, stackTrace) {
      _failed = true;
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  @override
  Future<void> flush() async {
    _checkUsable();
    try {
      await _ensureHeader();
      final flushed = _driver.syncFlushBytes();
      if (flushed.isNotEmpty) await _sink.writeBytes(flushed);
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
          try {
            await _ensureHeader();
          } catch (error, stackTrace) {
            discardPending = true;
            firstError = error;
            firstStack = stackTrace;
          }
          if (firstError == null) {
            Uint8List? tail;
            try {
              tail = _driver.finishAndDrain();
            } catch (error, stackTrace) {
              firstError = error;
              firstStack = stackTrace;
            }
            if (firstError == null && tail != null) {
              try {
                if (tail.isNotEmpty) await _sink.writeBytes(tail);
                if (!_nowrap) {
                  await _sink.writeBytes(_u32BeBytes(_adler.value));
                }
              } catch (error, stackTrace) {
                discardPending = true;
                firstError = error;
                firstStack = stackTrace;
              }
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
          _driver.dispose();
        } catch (error, stackTrace) {
          firstError ??= error;
          firstStack ??= stackTrace;
        }
        if (firstError != null) {
          Error.throwWithStackTrace(firstError, firstStack!);
        }
      });
}

/// `deflate` conversion extension for [Sink].
extension DeflateSinkExtension on Sink {
  /// Wraps this sink in a [DeflaterSink].
  DeflaterSink deflate({int level = 6, bool nowrap = false}) =>
      DeflaterSink(this, level: level, nowrap: nowrap);
}

/// `deflate` conversion extension for [AsyncSink].
extension AsyncDeflateSinkExtension on AsyncSink {
  /// Wraps this sink in an [AsyncDeflaterSink].
  AsyncDeflaterSink deflate({int level = 6, bool nowrap = false}) =>
      AsyncDeflaterSink(this, level: level, nowrap: nowrap);
}
