part of '../../anio.dart';

/// A source that decompresses DEFLATE (RFC 1951) or zlib (RFC 1950) bytes.
///
/// By default reads a zlib-wrapped stream (validating header and Adler-32
/// trailer; preset dictionaries are rejected with [IOException]). Pass
/// `nowrap: true` for a raw DEFLATE stream with no trailer.
///
/// Reading to end (`read` returns `-1`) guarantees the Adler-32 trailer has
/// been verified. Checksum failures, malformed streams, and header errors throw
/// [IOException]; truncated streams throw [EOFException] (also an
/// [IOException]). After any read failure (including upstream I/O errors) this
/// source enters a failed state and subsequent `read` calls throw a [StateError]
/// (do not retry reads on the same instance). Closing before end of stream
/// skips checksum verification. Do not call methods concurrently on this
/// source.
final class InflaterSource with CloseGuard implements Source {
  /// Creates a decompressing source reading from [source].
  InflaterSource(Source source, {bool nowrap = false})
      : _upstream = source.buffer(),
        _ownsUpstreamBuffer = source is! BufferedSource,
        _nowrap = nowrap;

  final BufferedSource _upstream;
  final bool _ownsUpstreamBuffer;
  final bool _nowrap;
  final _SyncInflateDriver _driver = _SyncInflateDriver();
  final _Adler32 _adler = _Adler32();
  bool _headerChecked = false;
  bool _streamDone = false;
  bool _failed = false;

  /// Whether raw DEFLATE without a zlib wrapper is expected.
  bool get nowrap => _nowrap;

  void _ensureHeader() {
    if (_headerChecked) return;
    if (!_nowrap) {
      final cmf = _readByteSync(_upstream);
      final flg = _readByteSync(_upstream);
      _validateZlibHeader(cmf, flg);
    }
    _headerChecked = true;
  }

  void _refill() {
    if (_streamDone) return;
    _ensureHeader();
    while (_driver.out.isEmpty && !_streamDone) {
      if (_driver.engineFinished) {
        if (!_nowrap) {
          final trailer = <int>[
            for (var i = 0; i < 4; i++) _driver.readTrailerByte(_upstream),
          ];
          final expected = _readBe32(trailer, 0);
          if (expected != _adler.value) {
            throw IOException(
              'zlib Adler-32 mismatch: expected 0x${expected.toRadixString(16)} '
              'but computed 0x${_adler.value.toRadixString(16)}',
            );
          }
        }
        _streamDone = true;
        break;
      }
      _driver.step(_upstream, _adler.add);
    }
  }

  @override
  int read(Buffer sink, int byteCount) {
    checkOpen();
    if (_failed) throw StateError('inflater source failed');
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;
    try {
      _refill();
    } catch (error, stackTrace) {
      _failed = true;
      Error.throwWithStackTrace(error, stackTrace);
    }
    if (_driver.out.isNotEmpty) return _driver.out.read(sink, byteCount);
    return -1;
  }

  /// Returns trailing bytes already consumed from the upstream source by
  /// this inflater but not used for the frame or its trailer.
  ///
  /// Only callable after `read` has returned `-1` (throws [StateError] before
  /// completion or after [close]) and performs no I/O:
  ///
  /// - If a raw [Source] was passed (this wrapper owns an internal buffered
  ///   source), the returned bytes combine engine leftover with unread bytes
  ///   in that internal buffer, so **no bytes pulled from the raw source are
  ///   lost** and repeated calls return empty afterwards.
  /// - If a [BufferedSource] was passed, that shared source's own buffer is
  ///   left untouched; remaining bytes stay readable directly from the
  ///   caller's [BufferedSource]. The returned leftover bytes precede any
  ///   remaining upstream bytes.
  Uint8List takeRemainingCompressed() {
    checkOpen();
    if (!_streamDone) throw StateError('stream not finished');
    final builder = BytesBuilder(copy: false)
      ..add(_driver.backlog.readByteArray());
    if (_ownsUpstreamBuffer) {
      builder.add(_upstream.buffer.readByteArray());
    }
    return builder.takeBytes();
  }

  @override
  void close() {
    if (!beginClose()) return;
    _driver.engine.close();
    _upstream.close();
  }
}

/// Asynchronous counterpart to [InflaterSource].
///
/// Error and failure-state semantics match [InflaterSource]: any failure
/// during a `read` (including upstream errors) puts this instance in a failed
/// state, after which `read` throws [StateError]. Do not call methods
/// concurrently.
final class AsyncInflaterSource with CloseGuard implements AsyncSource {
  /// Creates an asynchronous decompressing source reading from [source].
  AsyncInflaterSource(AsyncSource source, {bool nowrap = false})
      : _upstream = source.buffer(),
        _ownsUpstreamBuffer = source is! AsyncBufferedSource,
        _nowrap = nowrap;

  final AsyncBufferedSource _upstream;
  final bool _ownsUpstreamBuffer;
  final bool _nowrap;
  final _AsyncInflateDriver _driver = _AsyncInflateDriver();
  final _Adler32 _adler = _Adler32();
  bool _headerChecked = false;
  bool _streamDone = false;
  bool _failed = false;

  /// Whether raw DEFLATE without a zlib wrapper is expected.
  bool get nowrap => _nowrap;

  Future<void> _ensureHeader() async {
    if (_headerChecked) return;
    if (!_nowrap) {
      final cmf = await _readByteAsync(_upstream);
      final flg = await _readByteAsync(_upstream);
      _validateZlibHeader(cmf, flg);
    }
    _headerChecked = true;
  }

  Future<void> _refill() async {
    if (_streamDone) return;
    await _ensureHeader();
    while (_driver.out.isEmpty && !_streamDone) {
      if (_driver.engineFinished) {
        if (!_nowrap) {
          final trailer = <int>[
            for (var i = 0; i < 4; i++)
              await _driver.readTrailerByte(_upstream),
          ];
          final expected = _readBe32(trailer, 0);
          if (expected != _adler.value) {
            throw IOException(
              'zlib Adler-32 mismatch: expected 0x${expected.toRadixString(16)} '
              'but computed 0x${_adler.value.toRadixString(16)}',
            );
          }
        }
        _streamDone = true;
        break;
      }
      await _driver.step(_upstream, _adler.add);
    }
  }

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    checkOpen();
    if (_failed) throw StateError('inflater source failed');
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;
    try {
      await _refill();
    } catch (error, stackTrace) {
      _failed = true;
      Error.throwWithStackTrace(error, stackTrace);
    }
    if (_driver.out.isNotEmpty) return _driver.out.read(sink, byteCount);
    return -1;
  }

  /// Returns trailing bytes already consumed from upstream by this inflater
  /// without performing I/O, with the same ownership rules as
  /// [InflaterSource.takeRemainingCompressed].
  ///
  /// Only callable after `read` has completed with `-1` (throws [StateError]
  /// before completion or after [close]). For a raw [AsyncSource] input it
  /// includes both engine leftover and unread bytes in the internal buffered
  /// source so no pulled tail bytes are lost; for a caller-supplied
  /// [AsyncBufferedSource] the caller's buffer is left intact.
  Uint8List takeRemainingCompressed() {
    checkOpen();
    if (!_streamDone) throw StateError('stream not finished');
    final builder = BytesBuilder(copy: false)
      ..add(_driver.backlog.readByteArray());
    if (_ownsUpstreamBuffer) {
      builder.add(_upstream.buffer.readByteArray());
    }
    return builder.takeBytes();
  }

  @override
  Future<void> close() => closeOnce(() async {
        _driver.engine.close();
        await _upstream.close();
      });
}

/// `inflate` conversion extension for [Source].
extension InflateSourceExtension on Source {
  /// Wraps this source in an [InflaterSource].
  InflaterSource inflate({bool nowrap = false}) =>
      InflaterSource(this, nowrap: nowrap);
}

/// `inflate` conversion extension for [AsyncSource].
extension AsyncInflateSourceExtension on AsyncSource {
  /// Wraps this source in an [AsyncInflaterSource].
  AsyncInflaterSource inflate({bool nowrap = false}) =>
      AsyncInflaterSource(this, nowrap: nowrap);
}
