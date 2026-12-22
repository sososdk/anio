part of '../../anio.dart';

/// A synchronous sink that hashes the bytes written to it.
///
/// The [hash] getter returns the hash of the bytes written since creation or
/// the previous [hash] call and resets the hash state. Only bytes accepted by
/// the delegate sink are hashed, so a failed write can be retried without
/// hashing the same bytes twice.
final class HashingSink with CloseGuard implements Sink {
  /// Creates a hashing sink that forwards bytes to [sink] while hashing them
  /// with [function].
  HashingSink(Sink sink, HashFunction function)
      : _sink = sink,
        _function = function,
        _accumulator = function._start();

  /// Creates a hashing sink using MD5.
  HashingSink.md5(Sink sink) : this(sink, HashFunction.md5);

  /// Creates a hashing sink using SHA-1.
  HashingSink.sha1(Sink sink) : this(sink, HashFunction.sha1);

  /// Creates a hashing sink using SHA-256.
  HashingSink.sha256(Sink sink) : this(sink, HashFunction.sha256);

  /// Creates a hashing sink using SHA-512.
  HashingSink.sha512(Sink sink) : this(sink, HashFunction.sha512);

  /// Creates a hashing sink using HMAC-SHA-1 with [key].
  HashingSink.hmacSha1(Sink sink, ByteString key)
      : this(sink, HashFunction.hmacSha1(key));

  /// Creates a hashing sink using HMAC-SHA-256 with [key].
  HashingSink.hmacSha256(Sink sink, ByteString key)
      : this(sink, HashFunction.hmacSha256(key));

  /// Creates a hashing sink using HMAC-SHA-512 with [key].
  HashingSink.hmacSha512(Sink sink, ByteString key)
      : this(sink, HashFunction.hmacSha512(key));

  final Sink _sink;
  final HashFunction _function;
  _DigestAccumulator _accumulator;

  /// Returns the hash of bytes written so far and resets the hash state.
  ///
  /// This getter is not idempotent: each call starts a new hash with zero
  /// bytes.
  ByteString get hash {
    final result = _accumulator.close();
    _accumulator = _function._start();
    return result;
  }

  @override
  void write(Buffer source, int byteCount) {
    checkOpen();
    RangeError.checkValidRange(0, byteCount, source.length);
    final bytes = byteCount == 0 ? null : _copyBufferPrefix(source, byteCount);
    final before = source.length;
    try {
      _sink.write(source, byteCount);
    } finally {
      if (bytes != null) {
        final accepted = _min(byteCount, before - source.length);
        if (accepted > 0) _accumulator.addSlice(bytes, 0, accepted);
      }
    }
  }

  @override
  void flush() {
    checkOpen();
    _sink.flush();
  }

  @override
  void close() {
    if (!beginClose()) return;
    _sink.close();
  }
}

/// An asynchronous sink that hashes the bytes written to it.
///
/// The [hash] getter returns the hash of the bytes written since creation or
/// the previous [hash] call and resets the hash state. Only bytes accepted by
/// the delegate sink are hashed, so a failed write can be retried without
/// hashing the same bytes twice.
final class AsyncHashingSink with CloseGuard implements AsyncSink {
  /// Creates a hashing sink that forwards bytes to [sink] while hashing them
  /// with [function].
  AsyncHashingSink(AsyncSink sink, HashFunction function)
      : _sink = sink,
        _function = function,
        _accumulator = function._start();

  /// Creates a hashing sink using MD5.
  AsyncHashingSink.md5(AsyncSink sink) : this(sink, HashFunction.md5);

  /// Creates a hashing sink using SHA-1.
  AsyncHashingSink.sha1(AsyncSink sink) : this(sink, HashFunction.sha1);

  /// Creates a hashing sink using SHA-256.
  AsyncHashingSink.sha256(AsyncSink sink) : this(sink, HashFunction.sha256);

  /// Creates a hashing sink using SHA-512.
  AsyncHashingSink.sha512(AsyncSink sink) : this(sink, HashFunction.sha512);

  /// Creates a hashing sink using HMAC-SHA-1 with [key].
  AsyncHashingSink.hmacSha1(AsyncSink sink, ByteString key)
      : this(sink, HashFunction.hmacSha1(key));

  /// Creates a hashing sink using HMAC-SHA-256 with [key].
  AsyncHashingSink.hmacSha256(AsyncSink sink, ByteString key)
      : this(sink, HashFunction.hmacSha256(key));

  /// Creates a hashing sink using HMAC-SHA-512 with [key].
  AsyncHashingSink.hmacSha512(AsyncSink sink, ByteString key)
      : this(sink, HashFunction.hmacSha512(key));

  final AsyncSink _sink;
  final HashFunction _function;
  _DigestAccumulator _accumulator;

  /// Returns the hash of bytes written so far and resets the hash state.
  ///
  /// This getter is not idempotent: each call starts a new hash with zero
  /// bytes.
  ByteString get hash {
    final result = _accumulator.close();
    _accumulator = _function._start();
    return result;
  }

  @override
  Future<void> write(Buffer source, int byteCount) async {
    checkOpen();
    RangeError.checkValidRange(0, byteCount, source.length);
    final bytes = byteCount == 0 ? null : _copyBufferPrefix(source, byteCount);
    final before = source.length;
    try {
      await _sink.write(source, byteCount);
    } finally {
      if (bytes != null) {
        final accepted = _min(byteCount, before - source.length);
        if (accepted > 0) _accumulator.addSlice(bytes, 0, accepted);
      }
    }
  }

  @override
  Future<void> flush() async {
    checkOpen();
    await _sink.flush();
  }

  @override
  Future<void> close() => closeOnce(_sink.close);
}
