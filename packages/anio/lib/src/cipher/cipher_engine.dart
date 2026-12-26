part of '../../anio.dart';

/// A streaming symmetric cipher transformation engine.
///
/// Implementations transform bytes incrementally via [update] and complete
/// via [finish]. Block and authenticated modes may buffer input internally and
/// emit fewer bytes from [update] than supplied (or nothing until [finish]).
///
/// A [CipherEngine] instance is single-use and **not thread-safe**:
/// - [finish] may be called at most once (and not after a failure or dispose);
///   after [finish] completes or fails, `update`/`finish` throw [StateError].
/// - [dispose] is idempotent and releases internal buffers; after [dispose],
///   `update`/`finish` throw [StateError].
///
/// Typically created with [CipherEngines] factories, but custom implementations
/// can be passed to `CipherSource` and `CipherSink`.
abstract interface class CipherEngine {
  /// Processes `[offset, offset + length)` of [input] and returns any output
  /// produced so far.
  ///
  /// When [length] is omitted, processes through the end of [input]. Throws
  /// [RangeError] for out-of-range offsets/counts without changing state, and
  /// [StateError] if the engine is already finished, failed, or disposed.
  Uint8List update(Uint8List input, [int offset = 0, int? length]);

  /// Completes the stream, returning final output bytes (such as a padding
  /// block or authentication tag) or verifying the trailer and returning final
  /// plaintext bytes.
  ///
  /// Authentication tag or padding failures throw [CipherException] (a subtype
  /// of [IOException]) and permanently fail the engine.
  Uint8List finish();

  /// Releases internal buffers and marks the engine disposed.
  ///
  /// Calling [dispose] multiple times is safe. Does not perform [finish].
  /// Built-in engines zero buffers they own on a best-effort basis; underlying
  /// PointyCastle cipher internals are not guaranteed to be wiped.
  void dispose();
}

/// An engine processing failure such as an authentication tag mismatch,
/// invalid PKCS#7 padding, or malformed ciphertext length.
///
/// Factory parameter validation failures (invalid key/IV/nonce lengths or byte
/// values outside `0..255`) throw [ArgumentError] or [RangeError] instead.
class CipherException extends IOException {
  /// Creates a [CipherException] with an optional [message] and underlying
  /// [cause].
  const CipherException([super.message, this.cause]);

  /// The underlying cause of this failure, or `null`.
  final Object? cause;

  @override
  String toString() {
    final base =
        message == null ? 'CipherException' : 'CipherException: $message';
    return cause == null ? base : '$base (cause: $cause)';
  }
}

/// Built-in factories for common [CipherEngine] implementations.
///
/// All factories validate key/IV/nonce lengths and byte values (`0..255`) and
/// defensively copy key/IV/nonce/AAD inputs. Invalid lengths throw
/// [ArgumentError] and out-of-range byte values throw [RangeError].
///
/// Security notes:
/// - Prefer authenticated encryption ([aesGcm]) over unauthenticated modes.
///   [aesCbcPkcs7] padding checks do not authenticate ciphertext (padding
///   oracle risk); [aesCtr] and [chacha20] provide no integrity protection.
/// - Never reuse a key/nonce pair with [aesGcm] (catastrophic security loss),
///   and avoid reusing key/IV pairs with [aesCtr] or [chacha20] for different
///   plaintexts.
final class CipherEngines {
  CipherEngines._();

  /// AES in standard big-endian counter (CTR) mode.
  ///
  /// [key] must be 16, 24, or 32 bytes; [nonce] (initial counter block) must be
  /// 16 bytes and is used as the first counter block, then incremented as a
  /// big-endian 128-bit integer. CTR output length equals input length and
  /// [CipherEngine.finish] returns an empty list.
  static CipherEngine aesCtr({
    required List<int> key,
    required List<int> nonce,
    required bool forEncryption,
  }) {
    final k = _copyCipherBytes(key, 'key', allowedLengths: _aesKeyLengths);
    final n = _copyCipherBytes(nonce, 'nonce', exactLength: 16);
    final cipher = SICStreamCipher(AESEngine())
      ..init(
        forEncryption,
        ParametersWithIV<KeyParameter>(KeyParameter(k), n),
      );
    return _StreamCipherEngine(cipher);
  }

  /// AES in CBC mode with PKCS#7 padding.
  ///
  /// [key] must be 16, 24, or 32 bytes; [iv] must be 16 bytes.
  ///
  /// On decryption, the last complete block is held back until
  /// [CipherEngine.finish] so
  /// padding is validated with a fixed 16-iteration check before the final
  /// plaintext block is returned. Invalid alignment or padding throws
  /// [CipherException] with a generic message.
  static CipherEngine aesCbcPkcs7({
    required List<int> key,
    required List<int> iv,
    required bool forEncryption,
  }) {
    final k = _copyCipherBytes(key, 'key', allowedLengths: _aesKeyLengths);
    final v = _copyCipherBytes(iv, 'iv', exactLength: 16);
    final cipher = CBCBlockCipher(AESEngine())
      ..init(
        forEncryption,
        ParametersWithIV<KeyParameter>(KeyParameter(k), v),
      );
    return _AesCbcPkcs7Engine(cipher, forEncryption, k);
  }

  /// ChaCha20 stream cipher per RFC 7539 (20 rounds).
  ///
  /// [key] must be 32 bytes; [nonce] must be 12 bytes. The 32-bit block counter
  /// starts at **0** (matching PointyCastle's raw stream cipher state; to use a
  /// protocol that starts at counter 1 such as RFC 8439 AEAD payload, skip the
  /// first 64 keystream bytes externally or supply a custom engine). Output
  /// length equals input length and `finish()` returns an empty list.
  static CipherEngine chacha20({
    required List<int> key,
    required List<int> nonce,
    required bool forEncryption,
  }) {
    final k = _copyCipherBytes(key, 'key', exactLength: 32);
    final n = _copyCipherBytes(nonce, 'nonce', exactLength: 12);
    final cipher = ChaCha7539Engine()
      ..init(
        forEncryption,
        ParametersWithIV<KeyParameter>(KeyParameter(k), n),
      );
    return _StreamCipherEngine(cipher);
  }

  /// AES-GCM authenticated encryption/decryption with a 16-byte tag.
  ///
  /// [key] must be 16, 24, or 32 bytes; [nonce] must be non-empty (12 bytes is
  /// recommended and fastest; other lengths use GHASH derivation). [aad] is
  /// optional additional authenticated data (copied defensively).
  ///
  /// Encryption appends the 16-byte authentication tag at `finish()`.
  /// Decryption holds back tag bytes and verifies the tag at `finish()` before
  /// releasing the final plaintext bytes. Wrong tags, altered AAD, or
  /// ciphertext shorter than 16 bytes throw [CipherException].
  static CipherEngine aesGcm({
    required List<int> key,
    required List<int> nonce,
    List<int> aad = const <int>[],
    required bool forEncryption,
  }) {
    final k = _copyCipherBytes(key, 'key', allowedLengths: _aesKeyLengths);
    final n = _copyCipherBytes(nonce, 'nonce', nonEmpty: true);
    final a = _copyCipherBytes(aad, 'aad');
    return _GcmCipherEngine(forEncryption, k, n, a);
  }
}

const Set<int> _aesKeyLengths = <int>{16, 24, 32};

Uint8List _copyCipherBytes(
  List<int> values,
  String name, {
  Set<int>? allowedLengths,
  int? exactLength,
  bool nonEmpty = false,
}) {
  if (exactLength != null && values.length != exactLength) {
    throw ArgumentError.value(
        values.length, name, 'must be $exactLength bytes long');
  }
  if (allowedLengths != null && !allowedLengths.contains(values.length)) {
    throw ArgumentError.value(values.length, name,
        'must have length in ${allowedLengths.toList()..sort()}');
  }
  if (nonEmpty && values.isEmpty) {
    throw ArgumentError.value(values.length, name, 'must not be empty');
  }
  for (var i = 0; i < values.length; i++) {
    final v = values[i];
    if (v < 0 || v > 255) {
      throw RangeError.range(v, 0, 255, '$name[$i]');
    }
  }
  return Uint8List.fromList(values);
}

/// Shared lifecycle state for single-use [CipherEngine] implementations.
abstract class _EngineState implements CipherEngine {
  bool _ended = false;
  bool _disposed = false;

  void checkUsable() {
    if (_disposed) throw StateError('cipher engine is disposed');
    if (_ended) throw StateError('cipher engine is finished or failed');
  }

  void markDone() => _ended = true;

  void markFailed() => _ended = true;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    clearBuffers();
  }

  void clearBuffers();
}

int _checkedLength(Uint8List input, int offset, int? length) {
  final len = length ?? (input.length - offset);
  RangeError.checkValidRange(offset, offset + len, input.length);
  return len;
}

final class _StreamCipherEngine extends _EngineState {
  _StreamCipherEngine(this._cipher);

  final StreamCipher _cipher;

  @override
  Uint8List update(Uint8List input, [int offset = 0, int? length]) {
    checkUsable();
    final len = _checkedLength(input, offset, length);
    if (len == 0) return Uint8List(0);
    final out = Uint8List(len);
    try {
      _cipher.processBytes(input, offset, len, out, 0);
    } catch (_) {
      markFailed();
      rethrow;
    }
    return out;
  }

  @override
  Uint8List finish() {
    checkUsable();
    markDone();
    return Uint8List(0);
  }

  @override
  void clearBuffers() {}
}

Uint8List _inc32(Uint8List block) {
  final out = Uint8List.fromList(block);
  var carry = 1;
  for (var i = 15; i >= 12 && carry != 0; i--) {
    final sum = out[i] + carry;
    out[i] = sum & 0xFF;
    carry = sum >>> 8;
  }
  return out;
}

/// GF(2^128) multiplication per NIST SP800-38D Algorithm 1.
Uint8List _gfMul(Uint8List x, Uint8List vInit) {
  final z = Uint8List(16);
  final v = Uint8List.fromList(vInit);
  for (var i = 0; i < 128; i++) {
    final bit = 1 << (7 - (i & 7));
    if ((x[i >>> 3] & bit) != 0) {
      for (var j = 0; j < 16; j++) {
        z[j] ^= v[j];
      }
    }
    final lsb = v[15] & 1;
    var carry = 0;
    for (var j = 0; j < 16; j++) {
      final nextCarry = v[j] & 1;
      v[j] = (v[j] >>> 1) | (carry << 7);
      carry = nextCarry;
    }
    if (lsb != 0) v[0] ^= 0xe1;
  }
  return z;
}

Uint8List _ghashBlock(Uint8List y, Uint8List block, Uint8List h) {
  final x = Uint8List(16);
  for (var i = 0; i < 16; i++) {
    x[i] = y[i] ^ block[i];
  }
  return _gfMul(x, h);
}

Uint8List _ghashPartial(Uint8List y, Uint8List partial, Uint8List h) {
  final padded = Uint8List(16);
  if (partial.isNotEmpty) padded.setRange(0, partial.length, partial);
  return _ghashBlock(y, padded, h);
}

void _putU32Be(Uint8List out, int offset, int v) {
  out[offset] = (v >>> 24) & 0xFF;
  out[offset + 1] = (v >>> 16) & 0xFF;
  out[offset + 2] = (v >>> 8) & 0xFF;
  out[offset + 3] = v & 0xFF;
}

Uint8List _lengthBlock(int aadBytes, int cipherBytes) {
  final out = Uint8List(16);
  _putU32Be(out, 0, (aadBytes * 8) ~/ 0x100000000);
  _putU32Be(out, 4, (aadBytes * 8) % 0x100000000);
  _putU32Be(out, 8, (cipherBytes * 8) ~/ 0x100000000);
  _putU32Be(out, 12, (cipherBytes * 8) % 0x100000000);
  return out;
}

/// NIST SP800-38D AES-GCM built directly on the AES block cipher primitive.
///
/// Implemented locally rather than via PointyCastle's chunked AEAD wrapper so
/// output is strictly independent of input chunk sizes, partial blocks are
/// buffered correctly, and tag verification runs before releasing final bytes.
final class _GcmCipherEngine extends _EngineState {
  _GcmCipherEngine(this._forEncryption, Uint8List keyCopy, Uint8List nonceCopy,
      Uint8List aadCopy)
      : _aes = AESEngine()..init(true, KeyParameter(keyCopy)),
        _keyCopy = keyCopy,
        _aadCopy = aadCopy {
    _h = Uint8List(16);
    _aes.processBlock(Uint8List(16), 0, _h, 0);

    final j0 = Uint8List(16);
    if (nonceCopy.length == 12) {
      j0.setRange(0, 12, nonceCopy);
      j0[15] = 1;
    } else {
      var y = Uint8List(16);
      for (var off = 0; off < nonceCopy.length; off += 16) {
        final end = off + 16 < nonceCopy.length ? off + 16 : nonceCopy.length;
        final block = Uint8List(16)..setRange(0, end - off, nonceCopy, off);
        y = _ghashBlock(y, block, _h);
      }
      // Pad length block: 64 zero bits then 64-bit nonce bit length.
      final nb = _lengthBlock(0, 0);
      final nonceBits = nonceCopy.length * 8;
      _putU32Be(nb, 8, nonceBits ~/ 0x100000000);
      _putU32Be(nb, 12, nonceBits % 0x100000000);
      y = _ghashBlock(y, nb, _h);
      j0.setAll(0, y);
    }

    _tagMask = Uint8List(16);
    _aes.processBlock(j0, 0, _tagMask, 0);
    _ctr = _inc32(j0);
    _aadBytes = aadCopy.length;

    var gy = Uint8List(16);
    for (var off = 0; off < aadCopy.length; off += 16) {
      final end = off + 16 < aadCopy.length ? off + 16 : aadCopy.length;
      final block = Uint8List(16)..setRange(0, end - off, aadCopy, off);
      gy = _ghashBlock(gy, block, _h);
    }
    _ghash = gy;
  }

  final BlockCipher _aes;
  final bool _forEncryption;
  final Uint8List _keyCopy;
  final Uint8List _aadCopy;
  late final Uint8List _h;
  late final Uint8List _tagMask;
  late Uint8List _ctr;
  late Uint8List _ghash;
  late final int _aadBytes;

  int _cipherBytes = 0;
  Uint8List _encPending = Uint8List(0);
  Uint8List _decPending = Uint8List(0);

  Uint8List _xorBlock(Uint8List block16) {
    final stream = Uint8List(16);
    _aes.processBlock(_ctr, 0, stream, 0);
    _ctr = _inc32(_ctr);
    final out = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      out[i] = block16[i] ^ stream[i];
    }
    return out;
  }

  Uint8List _xorPartial(Uint8List bytes) {
    final stream = Uint8List(16);
    _aes.processBlock(_ctr, 0, stream, 0);
    final out = Uint8List(bytes.length);
    for (var i = 0; i < bytes.length; i++) {
      out[i] = bytes[i] ^ stream[i];
    }
    return out;
  }

  @override
  Uint8List update(Uint8List input, [int offset = 0, int? length]) {
    checkUsable();
    final len = _checkedLength(input, offset, length);
    if (len == 0) return Uint8List(0);

    try {
      final out = BytesBuilder(copy: false);
      if (_forEncryption) {
        final combined = Uint8List(_encPending.length + len)
          ..setRange(0, _encPending.length, _encPending)
          ..setRange(
              _encPending.length, _encPending.length + len, input, offset);
        var pos = 0;
        while (combined.length - pos >= 16) {
          final block = Uint8List.sublistView(combined, pos, pos + 16);
          final c = _xorBlock(block);
          _ghash = _ghashBlock(_ghash, c, _h);
          _cipherBytes += 16;
          out.add(c);
          pos += 16;
        }
        final nextPending = combined.sublist(pos);
        _encPending.fillRange(0, _encPending.length, 0);
        combined.fillRange(0, combined.length, 0);
        _encPending = nextPending;
      } else {
        final combined = Uint8List(_decPending.length + len)
          ..setRange(0, _decPending.length, _decPending)
          ..setRange(
              _decPending.length, _decPending.length + len, input, offset);
        final availCipher = combined.length - 16;
        final fullBytes = availCipher >= 16 ? (availCipher ~/ 16) * 16 : 0;
        for (var pos = 0; pos < fullBytes; pos += 16) {
          final c = Uint8List.sublistView(combined, pos, pos + 16);
          _ghash = _ghashBlock(_ghash, c, _h);
          final p = _xorBlock(c);
          _cipherBytes += 16;
          out.add(p);
        }
        final nextPending = combined.sublist(fullBytes);
        _decPending.fillRange(0, _decPending.length, 0);
        combined.fillRange(0, combined.length, 0);
        _decPending = nextPending;
      }
      return out.takeBytes();
    } catch (_) {
      markFailed();
      rethrow;
    }
  }

  @override
  Uint8List finish() {
    checkUsable();
    try {
      if (_forEncryption) {
        final out = BytesBuilder(copy: false);
        if (_encPending.isNotEmpty) {
          final cPart = _xorPartial(_encPending);
          _ghash = _ghashPartial(_ghash, cPart, _h);
          _cipherBytes += cPart.length;
          out.add(cPart);
          _encPending.fillRange(0, _encPending.length, 0);
          _encPending = Uint8List(0);
        }
        _ghash = _ghashBlock(_ghash, _lengthBlock(_aadBytes, _cipherBytes), _h);
        final tag = Uint8List(16);
        for (var i = 0; i < 16; i++) {
          tag[i] = _ghash[i] ^ _tagMask[i];
        }
        out.add(tag);
        markDone();
        return out.takeBytes();
      }

      if (_decPending.length < 16) {
        markFailed();
        throw CipherException(
            'GCM ciphertext too short (less than 16-byte tag)');
      }
      final remC = _decPending.length - 16;
      final tag = Uint8List.fromList(_decPending.sublist(remC));
      var pPart = Uint8List(0);
      if (remC > 0) {
        final cPart = Uint8List.sublistView(_decPending, 0, remC);
        _ghash = _ghashPartial(_ghash, cPart, _h);
        _cipherBytes += remC;
        pPart = _xorPartial(cPart); // kept local; never exposed on failure
      }
      _ghash = _ghashBlock(_ghash, _lengthBlock(_aadBytes, _cipherBytes), _h);
      var tagDiff = 0;
      for (var i = 0; i < 16; i++) {
        final expected = _ghash[i] ^ _tagMask[i];
        tagDiff |= expected ^ tag[i];
      }
      _decPending.fillRange(0, _decPending.length, 0);
      _decPending = Uint8List(0);
      if (tagDiff != 0) {
        pPart.fillRange(0, pPart.length, 0);
        markFailed();
        throw CipherException('Authentication tag check failed');
      }
      markDone();
      return pPart;
    } catch (_) {
      markFailed();
      rethrow;
    }
  }

  @override
  void clearBuffers() {
    _keyCopy.fillRange(0, _keyCopy.length, 0);
    _aadCopy.fillRange(0, _aadCopy.length, 0);
    _encPending.fillRange(0, _encPending.length, 0);
    _decPending.fillRange(0, _decPending.length, 0);
    _h.fillRange(0, _h.length, 0);
    _tagMask.fillRange(0, _tagMask.length, 0);
    _ctr.fillRange(0, _ctr.length, 0);
    _ghash.fillRange(0, _ghash.length, 0);
    _encPending = Uint8List(0);
    _decPending = Uint8List(0);
  }
}

final class _AesCbcPkcs7Engine extends _EngineState {
  _AesCbcPkcs7Engine(this._cipher, this._forEncryption, this._keyCopy);

  final CBCBlockCipher _cipher;
  final bool _forEncryption;
  final Uint8List _keyCopy;
  Uint8List _buf = Uint8List(0);

  @override
  Uint8List update(Uint8List input, [int offset = 0, int? length]) {
    checkUsable();
    final len = _checkedLength(input, offset, length);
    if (len == 0) return Uint8List(0);

    final combined = Uint8List(_buf.length + len)
      ..setRange(0, _buf.length, _buf)
      ..setRange(_buf.length, _buf.length + len, input, offset);

    try {
      if (_forEncryption) {
        // _buf is always 0..15 bytes on entry.
        final fullBytes = combined.length - (combined.length % 16);
        final out = Uint8List(fullBytes);
        for (var o = 0; o < fullBytes; o += 16) {
          _cipher.processBlock(combined, o, out, o);
        }
        final nextBuf = combined.sublist(fullBytes);
        _buf.fillRange(0, _buf.length, 0);
        combined.fillRange(0, combined.length, 0);
        _buf = nextBuf;
        return out;
      }
      // Decryption: retain last full block plus remainder (16..31 bytes in
      // _buf once combined.length >= 16).
      final fullBlocks = combined.length ~/ 16;
      final blocksNow = fullBlocks > 0 ? fullBlocks - 1 : 0;
      final byteCount = blocksNow * 16;
      final out = Uint8List(byteCount);
      for (var o = 0; o < byteCount; o += 16) {
        _cipher.processBlock(combined, o, out, o);
      }
      final nextBuf = combined.sublist(byteCount);
      _buf.fillRange(0, _buf.length, 0);
      combined.fillRange(0, combined.length, 0);
      _buf = nextBuf;
      return out;
    } catch (_) {
      markFailed();
      rethrow;
    }
  }

  @override
  Uint8List finish() {
    checkUsable();
    try {
      if (_forEncryption) {
        final pad = 16 - _buf.length; // 1..16
        final last = Uint8List(16)..setAll(0, _buf);
        last.fillRange(_buf.length, 16, pad);
        final out = Uint8List(16);
        _cipher.processBlock(last, 0, out, 0);
        last.fillRange(0, 16, 0);
        _buf.fillRange(0, _buf.length, 0);
        _buf = Uint8List(0);
        markDone();
        return out;
      }

      if (_buf.length != 16) {
        markFailed();
        throw CipherException(
            'Invalid CBC ciphertext length (not a multiple of 16)');
      }
      final block = Uint8List(16);
      _cipher.processBlock(_buf, 0, block, 0);
      _buf.fillRange(0, _buf.length, 0);
      _buf = Uint8List(0);

      final p = block[15];
      final validRange = p >= 1 && p <= 16;
      var diff = 0;
      for (var i = 0; i < 16; i++) {
        final active = i < p ? 1 : 0;
        diff |= (block[15 - i] ^ p) * active;
      }
      if (!validRange || diff != 0) {
        block.fillRange(0, 16, 0);
        markFailed();
        throw CipherException('Invalid PKCS#7 padding');
      }
      final result = block.sublist(0, 16 - p);
      block.fillRange(0, 16, 0);
      markDone();
      return result;
    } catch (_) {
      markFailed();
      rethrow;
    }
  }

  @override
  void clearBuffers() {
    _buf.fillRange(0, _buf.length, 0);
    _buf = Uint8List(0);
    _keyCopy.fillRange(0, _keyCopy.length, 0);
  }
}
