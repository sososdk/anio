part of '../../anio.dart';

/// A synchronous source that hashes the bytes it supplies.
///
/// The [hash] getter returns the hash of the bytes read since creation or the
/// previous [hash] call and resets the hash state.
final class HashingSource with CloseGuard implements Source {
  /// Creates a hashing source that hashes bytes from [source] with [function].
  HashingSource(Source source, HashFunction function)
      : _source = source,
        _function = function,
        _accumulator = function._start();

  /// Creates a hashing source using MD5.
  HashingSource.md5(Source source) : this(source, HashFunction.md5);

  /// Creates a hashing source using SHA-1.
  HashingSource.sha1(Source source) : this(source, HashFunction.sha1);

  /// Creates a hashing source using SHA-256.
  HashingSource.sha256(Source source) : this(source, HashFunction.sha256);

  /// Creates a hashing source using SHA-512.
  HashingSource.sha512(Source source) : this(source, HashFunction.sha512);

  /// Creates a hashing source using HMAC-SHA-1 with [key].
  HashingSource.hmacSha1(Source source, ByteString key)
      : this(source, HashFunction.hmacSha1(key));

  /// Creates a hashing source using HMAC-SHA-256 with [key].
  HashingSource.hmacSha256(Source source, ByteString key)
      : this(source, HashFunction.hmacSha256(key));

  /// Creates a hashing source using HMAC-SHA-512 with [key].
  HashingSource.hmacSha512(Source source, ByteString key)
      : this(source, HashFunction.hmacSha512(key));

  final Source _source;
  final HashFunction _function;
  _DigestAccumulator _accumulator;

  /// Returns the hash of bytes read so far and resets the hash state.
  ///
  /// This getter is not idempotent: each call starts a new hash with zero
  /// bytes.
  ByteString get hash {
    final result = _accumulator.close();
    _accumulator = _function._start();
    return result;
  }

  void _hashRange(Buffer sink, int start, int end) {
    sink._forEachRange(
      start,
      end,
      (data, sliceStart, sliceEnd) =>
          _accumulator.addSlice(data, sliceStart, sliceEnd),
    );
  }

  @override
  int read(Buffer sink, int byteCount) {
    checkOpen();
    final before = sink.length;
    final readCount = _source.read(sink, byteCount);
    if (readCount > 0) _hashRange(sink, before, before + readCount);
    return readCount;
  }

  @override
  void close() {
    if (!beginClose()) return;
    _source.close();
  }
}

/// An asynchronous source that hashes the bytes it supplies.
///
/// The [hash] getter returns the hash of the bytes read since creation or the
/// previous [hash] call and resets the hash state.
final class AsyncHashingSource with CloseGuard implements AsyncSource {
  /// Creates a hashing source that hashes bytes from [source] with [function].
  AsyncHashingSource(AsyncSource source, HashFunction function)
      : _source = source,
        _function = function,
        _accumulator = function._start();

  /// Creates a hashing source using MD5.
  AsyncHashingSource.md5(AsyncSource source) : this(source, HashFunction.md5);

  /// Creates a hashing source using SHA-1.
  AsyncHashingSource.sha1(AsyncSource source) : this(source, HashFunction.sha1);

  /// Creates a hashing source using SHA-256.
  AsyncHashingSource.sha256(AsyncSource source)
      : this(source, HashFunction.sha256);

  /// Creates a hashing source using SHA-512.
  AsyncHashingSource.sha512(AsyncSource source)
      : this(source, HashFunction.sha512);

  /// Creates a hashing source using HMAC-SHA-1 with [key].
  AsyncHashingSource.hmacSha1(AsyncSource source, ByteString key)
      : this(source, HashFunction.hmacSha1(key));

  /// Creates a hashing source using HMAC-SHA-256 with [key].
  AsyncHashingSource.hmacSha256(AsyncSource source, ByteString key)
      : this(source, HashFunction.hmacSha256(key));

  /// Creates a hashing source using HMAC-SHA-512 with [key].
  AsyncHashingSource.hmacSha512(AsyncSource source, ByteString key)
      : this(source, HashFunction.hmacSha512(key));

  final AsyncSource _source;
  final HashFunction _function;
  _DigestAccumulator _accumulator;

  /// Returns the hash of bytes read so far and resets the hash state.
  ///
  /// This getter is not idempotent: each call starts a new hash with zero
  /// bytes.
  ByteString get hash {
    final result = _accumulator.close();
    _accumulator = _function._start();
    return result;
  }

  void _hashRange(Buffer sink, int start, int end) {
    sink._forEachRange(
      start,
      end,
      (data, sliceStart, sliceEnd) =>
          _accumulator.addSlice(data, sliceStart, sliceEnd),
    );
  }

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    checkOpen();
    final before = sink.length;
    final readCount = await _source.read(sink, byteCount);
    if (readCount > 0) _hashRange(sink, before, before + readCount);
    return readCount;
  }

  @override
  Future<void> close() => closeOnce(_source.close);
}
