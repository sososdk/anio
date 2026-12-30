part of '../../anio.dart';

final Uint8List _gzipHeaderBytesFixed =
    Uint8List.fromList(const <int>[0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0, 0]);

/// A sink that compresses bytes into a single-member GZIP stream (RFC 1952).
///
/// The stream header uses fixed defaults matching Okio (`mtime = 0`,
/// `flags = 0`, `XFL = 0`, `OS = 0`). [level] must be in `0..9` (default `6`).
///
/// `write` consumes bytes from the source [Buffer] per chunk after that
/// chunk's compressed output has been written and complete segments emitted
/// downstream. If a downstream write or `flush` fails, this sink enters a
/// failed state and subsequent `write`/`flush` calls throw a [StateError]
/// (do not retry failed writes on the same instance).
///
/// `flush` performs a DEFLATE sync flush without writing the GZIP trailer and
/// flushes the downstream sink; frequent flushing reduces compression ratio.
///
/// `close` finishes the deflate body, writes the CRC-32 and ISIZE trailer, and
/// closes the downstream sink. If finishing or trailer writing fails, the
/// downstream sink is still closed and the first error is rethrown. Closing is
/// idempotent. Do not call methods on this sink concurrently.
final class GzipSink with CloseGuard implements Sink {
  /// Creates a GZIP-compressing sink that writes to [sink].
  GzipSink(Sink sink, {int level = 6})
      : _sink = sink.buffer(),
        _driver = _DeflateCompressorDriver(_checkDeflateLevel(level)),
        _level = _checkDeflateLevel(level);

  final BufferedSink _sink;
  final _DeflateCompressorDriver _driver;
  final int _level;
  final _Crc32 _crc = _Crc32();
  int _inputBytes = 0;
  bool _headerWritten = false;
  bool _failed = false;

  /// Compression level in `0..9`.
  int get level => _level;

  void _checkUsable() {
    checkOpen();
    if (_failed) throw StateError('compression sink failed');
  }

  void _ensureHeader() {
    if (_headerWritten) return;
    _headerWritten = true;
    _sink.writeBytes(_gzipHeaderBytesFixed);
  }

  void _countInput(Uint8List chunk) {
    _crc.add(chunk);
    _inputBytes = (_inputBytes + chunk.length) & 0xFFFFFFFF;
  }

  Uint8List _footerBytes() => Uint8List.fromList(<int>[
        ..._u32LeBytes(_crc.value),
        ..._u32LeBytes(_inputBytes & 0xFFFFFFFF),
      ]);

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
        _countInput(chunk);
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
            _sink.writeBytes(_footerBytes());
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

/// Asynchronous counterpart to [GzipSink].
final class AsyncGzipSink with CloseGuard implements AsyncSink {
  /// Creates an asynchronous GZIP-compressing sink that writes to [sink].
  AsyncGzipSink(AsyncSink sink, {int level = 6})
      : _sink = sink.buffer(),
        _driver = _DeflateCompressorDriver(_checkDeflateLevel(level)),
        _level = _checkDeflateLevel(level);

  final AsyncBufferedSink _sink;
  final _DeflateCompressorDriver _driver;
  final int _level;
  final _Crc32 _crc = _Crc32();
  int _inputBytes = 0;
  bool _headerWritten = false;
  bool _failed = false;

  /// Compression level in `0..9`.
  int get level => _level;

  void _checkUsable() {
    checkOpen();
    if (_failed) throw StateError('compression sink failed');
  }

  Future<void> _ensureHeader() async {
    if (_headerWritten) return;
    _headerWritten = true;
    await _sink.writeBytes(_gzipHeaderBytesFixed);
  }

  void _countInput(Uint8List chunk) {
    _crc.add(chunk);
    _inputBytes = (_inputBytes + chunk.length) & 0xFFFFFFFF;
  }

  Uint8List _footerBytes() => Uint8List.fromList(<int>[
        ..._u32LeBytes(_crc.value),
        ..._u32LeBytes(_inputBytes & 0xFFFFFFFF),
      ]);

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
        _countInput(chunk);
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
                await _sink.writeBytes(_footerBytes());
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

/// `gzip` conversion extension for [Sink].
extension GzipSinkExtension on Sink {
  /// Wraps this sink in a [GzipSink] with compression [level] (`0..9`).
  GzipSink gzip({int level = 6}) => GzipSink(this, level: level);
}

/// `gzip` conversion extension for [AsyncSink].
extension AsyncGzipSinkExtension on AsyncSink {
  /// Wraps this sink in an [AsyncGzipSink] with compression [level] (`0..9`).
  AsyncGzipSink gzip({int level = 6}) => AsyncGzipSink(this, level: level);
}
