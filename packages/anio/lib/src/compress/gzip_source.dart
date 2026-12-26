part of '../../anio.dart';

const int _gzFlagFhcrc = 0x02;
const int _gzFlagFextra = 0x04;
const int _gzFlagFname = 0x08;
const int _gzFlagFcomment = 0x10;

/// A source that decompresses a single-member GZIP stream (RFC 1952).
///
/// Validates the fixed header (including compression method 8), optional
/// `FHCRC` header checksum, `FEXTRA`, `FNAME`, and `FCOMMENT` fields, and
/// verifies the trailing CRC-32 and ISIZE before returning `-1`. Reading to
/// end guarantees checksum verification.
///
/// This source is strictly single-member: any extra bytes after the trailer
/// (including another concatenated GZIP member) cause `read` to throw
/// [IOException] instead of returning `-1`. Reserved flag bits are ignored as
/// in Okio. Header optional fields use O(1) extra memory.
///
/// Malformed data, header/checksum/size mismatches, and trailing bytes throw
/// [IOException]; truncated streams throw [EOFException] (an [IOException]
/// subtype). After any read failure (including upstream I/O errors) the source
/// enters a failed state and subsequent `read` calls throw a [StateError] (do
/// not retry reads on the same instance). Closing before EOF skips
/// verification and closes the upstream source. Do not call methods
/// concurrently on this source.
final class GzipSource with CloseGuard implements Source {
  /// Creates a GZIP-decompressing source reading from [source].
  GzipSource(Source source) : _upstream = source.buffer();

  final BufferedSource _upstream;
  final _SyncInflateDriver _driver = _SyncInflateDriver();
  final _Crc32 _bodyCrc = _Crc32();
  final _Crc32 _headerCrc = _Crc32();
  int _bodyBytes = 0;
  bool _headerChecked = false;
  bool _streamDone = false;
  bool _failed = false;

  void _ensureHeader() {
    if (_headerChecked) return;
    final fixed = Uint8List(10);
    for (var i = 0; i < 10; i++) {
      fixed[i] = _readByteSync(_upstream);
    }
    if (fixed[0] != 0x1f || fixed[1] != 0x8b) {
      throw IOException('Invalid gzip magic header');
    }
    if (fixed[2] != 8) {
      throw IOException('Unsupported gzip compression method: ${fixed[2]}');
    }
    final flags = fixed[3];
    final hasCrc = (flags & _gzFlagFhcrc) != 0;
    if (hasCrc) _headerCrc.add(fixed);

    if ((flags & _gzFlagFextra) != 0) {
      final x0 = _readByteSync(_upstream);
      final x1 = _readByteSync(_upstream);
      if (hasCrc) {
        _headerCrc.addByte(x0);
        _headerCrc.addByte(x1);
      }
      final xlen = x0 | (x1 << 8);
      if (hasCrc) {
        for (var i = 0; i < xlen; i++) {
          _headerCrc.addByte(_readByteSync(_upstream));
        }
      } else {
        _upstream.skip(xlen);
      }
    }
    if ((flags & _gzFlagFname) != 0) {
      if (hasCrc) {
        var b = 0;
        do {
          b = _readByteSync(_upstream);
          _headerCrc.addByte(b);
        } while (b != 0);
      } else {
        _skipNullTerminatedSync(_upstream, 'FNAME');
      }
    }
    if ((flags & _gzFlagFcomment) != 0) {
      if (hasCrc) {
        var b = 0;
        do {
          b = _readByteSync(_upstream);
          _headerCrc.addByte(b);
        } while (b != 0);
      } else {
        _skipNullTerminatedSync(_upstream, 'FCOMMENT');
      }
    }
    if (hasCrc) {
      final h0 = _readByteSync(_upstream);
      final h1 = _readByteSync(_upstream);
      final expected = h0 | (h1 << 8);
      if (expected != (_headerCrc.value & 0xFFFF)) {
        throw IOException('gzip header CRC16 (FHCRC) mismatch');
      }
    }
    _headerChecked = true;
  }

  void _onPlaintext(Uint8List chunk) {
    _bodyCrc.add(chunk);
    _bodyBytes = (_bodyBytes + chunk.length) & 0xFFFFFFFF;
  }

  void _refill() {
    if (_streamDone) return;
    _ensureHeader();
    while (_driver.out.isEmpty && !_streamDone) {
      if (_driver.engineFinished) {
        final trailer = <int>[
          for (var i = 0; i < 8; i++) _driver.readTrailerByte(_upstream),
        ];
        final crc = _readLe32(trailer, 0);
        final size = _readLe32(trailer, 4);
        if (crc != _bodyCrc.value) {
          throw IOException('gzip CRC32 mismatch');
        }
        if (size != (_bodyBytes & 0xFFFFFFFF)) {
          throw IOException('gzip ISIZE mismatch');
        }
        if (_driver.backlog.isNotEmpty || !_upstream.exhausted()) {
          throw IOException('gzip finished without exhausting source');
        }
        _streamDone = true;
        break;
      }
      _driver.step(_upstream, _onPlaintext);
    }
  }

  @override
  int read(Buffer sink, int byteCount) {
    checkOpen();
    if (_failed) throw StateError('gzip source failed');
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

  @override
  void close() {
    if (!beginClose()) return;
    _driver.engine.close();
    _upstream.close();
  }
}

void _skipNullTerminatedSync(BufferedSource upstream, String fieldName) {
  while (true) {
    if (!upstream.request(1)) {
      throw EOFException('Unterminated gzip header field: $fieldName');
    }
    final zeroIdx = upstream.buffer.indexOf(0);
    if (zeroIdx != -1) {
      upstream.skip(zeroIdx + 1);
      return;
    }
    upstream.skip(upstream.buffer.length);
  }
}

/// Asynchronous counterpart to [GzipSource].
///
/// Error and failure-state semantics match [GzipSource]: any failure during
/// a `read` (including upstream I/O errors) puts this instance into a failed
/// state, after which `read` throws [StateError]. Do not call methods
/// concurrently on this source.
final class AsyncGzipSource with CloseGuard implements AsyncSource {
  /// Creates an asynchronous GZIP-decompressing source reading from [source].
  AsyncGzipSource(AsyncSource source) : _upstream = source.buffer();

  final AsyncBufferedSource _upstream;
  final _AsyncInflateDriver _driver = _AsyncInflateDriver();
  final _Crc32 _bodyCrc = _Crc32();
  final _Crc32 _headerCrc = _Crc32();
  int _bodyBytes = 0;
  bool _headerChecked = false;
  bool _streamDone = false;
  bool _failed = false;

  Future<void> _ensureHeader() async {
    if (_headerChecked) return;
    final fixed = Uint8List(10);
    for (var i = 0; i < 10; i++) {
      fixed[i] = await _readByteAsync(_upstream);
    }
    if (fixed[0] != 0x1f || fixed[1] != 0x8b) {
      throw IOException('Invalid gzip magic header');
    }
    if (fixed[2] != 8) {
      throw IOException('Unsupported gzip compression method: ${fixed[2]}');
    }
    final flags = fixed[3];
    final hasCrc = (flags & _gzFlagFhcrc) != 0;
    if (hasCrc) _headerCrc.add(fixed);

    if ((flags & _gzFlagFextra) != 0) {
      final x0 = await _readByteAsync(_upstream);
      final x1 = await _readByteAsync(_upstream);
      if (hasCrc) {
        _headerCrc.addByte(x0);
        _headerCrc.addByte(x1);
      }
      final xlen = x0 | (x1 << 8);
      if (hasCrc) {
        for (var i = 0; i < xlen; i++) {
          _headerCrc.addByte(await _readByteAsync(_upstream));
        }
      } else {
        await _upstream.skip(xlen);
      }
    }
    if ((flags & _gzFlagFname) != 0) {
      if (hasCrc) {
        var b = 0;
        do {
          b = await _readByteAsync(_upstream);
          _headerCrc.addByte(b);
        } while (b != 0);
      } else {
        await _skipNullTerminatedAsync(_upstream, 'FNAME');
      }
    }
    if ((flags & _gzFlagFcomment) != 0) {
      if (hasCrc) {
        var b = 0;
        do {
          b = await _readByteAsync(_upstream);
          _headerCrc.addByte(b);
        } while (b != 0);
      } else {
        await _skipNullTerminatedAsync(_upstream, 'FCOMMENT');
      }
    }
    if (hasCrc) {
      final h0 = await _readByteAsync(_upstream);
      final h1 = await _readByteAsync(_upstream);
      final expected = h0 | (h1 << 8);
      if (expected != (_headerCrc.value & 0xFFFF)) {
        throw IOException('gzip header CRC16 (FHCRC) mismatch');
      }
    }
    _headerChecked = true;
  }

  Future<void> _skipNullTerminatedAsync(
      AsyncBufferedSource upstream, String fieldName) async {
    while (true) {
      if (!await upstream.request(1)) {
        throw EOFException('Unterminated gzip header field: $fieldName');
      }
      final zeroIdx = upstream.buffer.indexOf(0);
      if (zeroIdx != -1) {
        await upstream.skip(zeroIdx + 1);
        return;
      }
      await upstream.skip(upstream.buffer.length);
    }
  }

  void _onPlaintext(Uint8List chunk) {
    _bodyCrc.add(chunk);
    _bodyBytes = (_bodyBytes + chunk.length) & 0xFFFFFFFF;
  }

  Future<void> _refill() async {
    if (_streamDone) return;
    await _ensureHeader();
    while (_driver.out.isEmpty && !_streamDone) {
      if (_driver.engineFinished) {
        final trailer = <int>[
          for (var i = 0; i < 8; i++) await _driver.readTrailerByte(_upstream),
        ];
        final crc = _readLe32(trailer, 0);
        final size = _readLe32(trailer, 4);
        if (crc != _bodyCrc.value) {
          throw IOException('gzip CRC32 mismatch');
        }
        if (size != (_bodyBytes & 0xFFFFFFFF)) {
          throw IOException('gzip ISIZE mismatch');
        }
        if (_driver.backlog.isNotEmpty || !await _upstream.exhausted()) {
          throw IOException('gzip finished without exhausting source');
        }
        _streamDone = true;
        break;
      }
      await _driver.step(_upstream, _onPlaintext);
    }
  }

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    checkOpen();
    if (_failed) throw StateError('gzip source failed');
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

  @override
  Future<void> close() => closeOnce(() async {
        _driver.engine.close();
        await _upstream.close();
      });
}

/// `gzip` conversion extension for [Source].
extension GzipSourceExtension on Source {
  /// Wraps this source in a [GzipSource].
  GzipSource gzip() => GzipSource(this);
}

/// `gzip` conversion extension for [AsyncSource].
extension AsyncGzipSourceExtension on AsyncSource {
  /// Wraps this source in an [AsyncGzipSource].
  AsyncGzipSource gzip() => AsyncGzipSource(this);
}
