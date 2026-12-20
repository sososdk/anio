part of '../../anio.dart';

/// A hash algorithm or keyed HMAC function used for incremental hashing.
sealed class HashFunction {
  HashFunction._();

  /// MD5 (128-bit). Cryptographically broken; use only for compatibility.
  static final HashFunction md5 = _SimpleHashFunction('MD5', crypto.md5);

  /// SHA-1 (160-bit). Cryptographically broken; use only for compatibility.
  static final HashFunction sha1 = _SimpleHashFunction('SHA-1', crypto.sha1);

  /// SHA-256 (256-bit).
  static final HashFunction sha256 = _SimpleHashFunction(
    'SHA-256',
    crypto.sha256,
  );

  /// SHA-512 (512-bit).
  static final HashFunction sha512 = _SimpleHashFunction(
    'SHA-512',
    crypto.sha512,
  );

  /// Creates an HMAC-SHA-1 function using [key].
  ///
  /// Throws an [ArgumentError] if [key] is empty.
  static HashFunction hmacSha1(ByteString key) {
    _checkHmacKey(key);
    return _HmacHashFunction('HMAC-SHA-1', crypto.sha1, key);
  }

  /// Creates an HMAC-SHA-256 function using [key].
  ///
  /// Throws an [ArgumentError] if [key] is empty.
  static HashFunction hmacSha256(ByteString key) {
    _checkHmacKey(key);
    return _HmacHashFunction('HMAC-SHA-256', crypto.sha256, key);
  }

  /// Creates an HMAC-SHA-512 function using [key].
  ///
  /// Throws an [ArgumentError] if [key] is empty.
  static HashFunction hmacSha512(ByteString key) {
    _checkHmacKey(key);
    return _HmacHashFunction('HMAC-SHA-512', crypto.sha512, key);
  }

  static void _checkHmacKey(ByteString key) {
    if (key.isEmpty) {
      throw ArgumentError.value(key, 'key', 'must not be empty');
    }
  }

  /// The human-readable name of this hash function.
  String get name;

  _DigestAccumulator _start();
}

final class _SimpleHashFunction extends HashFunction {
  _SimpleHashFunction(this.name, this._hash) : super._();

  @override
  final String name;
  final crypto.Hash _hash;

  @override
  _DigestAccumulator _start() => _DigestAccumulator(_hash);
}

final class _HmacHashFunction extends HashFunction {
  _HmacHashFunction(this.name, this._hash, ByteString key)
      : _key = key.toBytes(),
        super._();

  @override
  final String name;
  final crypto.Hash _hash;
  final Uint8List _key;

  @override
  _DigestAccumulator _start() => _DigestAccumulator(crypto.Hmac(_hash, _key));
}

final class _DigestCapture implements core.Sink<crypto.Digest> {
  crypto.Digest? digest;

  @override
  void add(crypto.Digest data) {
    digest = data;
  }

  @override
  void close() {}
}

final class _DigestAccumulator {
  _DigestAccumulator(convert.Converter<List<int>, crypto.Digest> converter) {
    _sink = converter.startChunkedConversion(_capture);
  }

  final _DigestCapture _capture = _DigestCapture();
  late final core.Sink<List<int>> _sink;
  bool _closed = false;

  void addSlice(Uint8List data, int start, int end) {
    if (_closed) throw StateError('Hash accumulator is closed');
    if (start == end) return;
    _sink.add(Uint8List.sublistView(data, start, end));
  }

  ByteString close() {
    if (_closed) throw StateError('Hash accumulator is closed');
    _closed = true;
    _sink.close();
    final digest = _capture.digest;
    if (digest == null) {
      throw StateError('Hash function did not produce a digest');
    }
    return ByteString.of(digest.bytes);
  }
}
