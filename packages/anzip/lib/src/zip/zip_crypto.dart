part of '../../anzip.dart';

enum _ZipEncryptionKind { zipCrypto, winZipAes, unsupported }

final class _ZipEncryptionInfo {
  const _ZipEncryptionInfo.zipCrypto()
    : kind = _ZipEncryptionKind.zipCrypto,
      aesVersion = null,
      aesStrength = null,
      aesCompressionMethod = null,
      error = null;

  const _ZipEncryptionInfo.winZipAes({
    required this.aesVersion,
    required this.aesStrength,
    required this.aesCompressionMethod,
  }) : kind = _ZipEncryptionKind.winZipAes,
       error = null;

  const _ZipEncryptionInfo.unsupported(this.error)
    : kind = _ZipEncryptionKind.unsupported,
      aesVersion = null,
      aesStrength = null,
      aesCompressionMethod = null;

  final _ZipEncryptionKind kind;
  final int? aesVersion;
  final int? aesStrength;
  final int? aesCompressionMethod;
  final String? error;
}

_ZipEncryptionInfo? _parseCentralEncryptionInfo({
  required int method,
  required int flags,
  required Uint8List extra,
}) {
  final encrypted =
      (flags & (_flagEncrypted | _flagStrongEncryption)) != 0 || method == 99;
  if (!encrypted) return null;

  if (method == 99) {
    var seen = 0;
    var payloadOffset = 0;
    var payloadLength = 0;
    var offset = 0;
    while (offset < extra.length) {
      if (offset + 4 > extra.length) break;
      final id = _readUint16(extra, offset);
      final size = _readUint16(extra, offset + 2);
      if (offset + 4 + size > extra.length) break;
      if (id == _zipAesExtraId) {
        seen++;
        payloadOffset = offset + 4;
        payloadLength = size;
      }
      offset += 4 + size;
    }
    if (seen != 1 || payloadLength != 7) {
      return const _ZipEncryptionInfo.unsupported(
        'Missing or invalid WinZip AES extra field',
      );
    }
    final version = _readUint16(extra, payloadOffset);
    final vendorA = extra[payloadOffset + 2];
    final vendorB = extra[payloadOffset + 3];
    final strength = extra[payloadOffset + 4];
    final actualMethod = _readUint16(extra, payloadOffset + 5);
    if ((version != 1 && version != 2) ||
        vendorA != 0x41 ||
        vendorB != 0x45 ||
        strength < 1 ||
        strength > 3) {
      return const _ZipEncryptionInfo.unsupported(
        'Unsupported WinZip AES parameters',
      );
    }
    return _ZipEncryptionInfo.winZipAes(
      aesVersion: version,
      aesStrength: strength,
      aesCompressionMethod: actualMethod,
    );
  }

  if ((flags & _flagStrongEncryption) != 0) {
    return const _ZipEncryptionInfo.unsupported(
      'Strong encryption is not supported',
    );
  }
  return const _ZipEncryptionInfo.zipCrypto();
}

bool _constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var difference = 0;
  for (var i = 0; i < a.length; i++) {
    difference |= a[i] ^ b[i];
  }
  return difference == 0;
}

Uint8List _deriveAesMaterial(
  Uint8List password,
  Uint8List salt,
  int keyLength,
) {
  final length = 2 * keyLength + 2;
  final derivator = PBKDF2KeyDerivator(HMac(SHA1Digest(), 64))
    ..init(Pbkdf2Parameters(salt, 1000, length));
  return derivator.process(password);
}

abstract interface class _ZipDecryptor {
  bool get verifyCrc;
  bool get hasAuthentication;
  int get authTagLength;
  void decrypt(Uint8List data, int start, int end);
  void authenticateOnly(Uint8List data, int start, int end);
  bool verifyTag(Uint8List tag);
  void dispose();
}

final class _ZipCryptoDecryptor implements _ZipDecryptor {
  _ZipCryptoDecryptor(Uint8List password) {
    for (final byte in password) {
      _update(byte);
    }
  }

  static final Uint32List _crcTable = _buildZipCryptoCrcTable();
  final List<int> _keys = <int>[0x12345678, 0x23456789, 0x34567890];

  @override
  bool get verifyCrc => true;

  @override
  bool get hasAuthentication => false;

  @override
  int get authTagLength => 0;

  Uint8List decryptHeader(Uint8List encryptedHeader) {
    final out = Uint8List(encryptedHeader.length);
    for (var i = 0; i < encryptedHeader.length; i++) {
      final plain = encryptedHeader[i] ^ _streamByte();
      out[i] = plain;
      _update(plain);
    }
    return out;
  }

  @override
  void decrypt(Uint8List data, int start, int end) {
    for (var i = start; i < end; i++) {
      final plain = data[i] ^ _streamByte();
      data[i] = plain;
      _update(plain);
    }
  }

  void _update(int plainByte) {
    _keys[0] = _crcUpdate(_keys[0], plainByte);
    final a = (_keys[1] + (_keys[0] & 0xFF)) & 0xFFFFFFFF;
    _keys[1] = (_mul32(a, 0x08088405) + 1) & 0xFFFFFFFF;
    _keys[2] = _crcUpdate(_keys[2], _keys[1] >>> 24);
  }

  int _streamByte() {
    final temp = (_keys[2] | 2) & 0xFFFF;
    return ((temp * (temp ^ 1)) >>> 8) & 0xFF;
  }

  int _crcUpdate(int crc, int byte) =>
      (_crcTable[(crc ^ byte) & 0xFF] ^ (crc >>> 8)) & 0xFFFFFFFF;

  static Uint32List _buildZipCryptoCrcTable() {
    final table = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var value = i;
      for (var bit = 0; bit < 8; bit++) {
        value = (value & 1) != 0 ? (0xEDB88320 ^ (value >>> 1)) : (value >>> 1);
      }
      table[i] = value & 0xFFFFFFFF;
    }
    return table;
  }

  static int _mul32(int a, int b) {
    final low = (a & 0xFFFF) * b;
    final high = ((a >>> 16) * b) & 0xFFFF;
    return (low + high * 0x10000) & 0xFFFFFFFF;
  }

  @override
  void authenticateOnly(Uint8List data, int start, int end) {}

  @override
  bool verifyTag(Uint8List tag) => true;

  @override
  void dispose() {
    _keys.fillRange(0, _keys.length, 0);
  }
}

final class _WinZipAesDecryptor implements _ZipDecryptor {
  _WinZipAesDecryptor._(this._aes, this._mac, this._verifyCrc) {
    _counter[0] = 1;
  }

  factory _WinZipAesDecryptor.fromDerived(
    Uint8List derived,
    int keyLength, {
    required bool verifyCrc,
  }) {
    final encryptionKey = derived.sublist(0, keyLength);
    final authenticationKey = derived.sublist(keyLength, 2 * keyLength);
    final AESEngine aes;
    final HMac mac;
    try {
      aes = AESEngine()..init(true, KeyParameter(encryptionKey));
      mac = HMac(SHA1Digest(), 64)..init(KeyParameter(authenticationKey));
    } finally {
      encryptionKey.fillRange(0, encryptionKey.length, 0);
      authenticationKey.fillRange(0, authenticationKey.length, 0);
    }
    return _WinZipAesDecryptor._(aes, mac, verifyCrc);
  }

  final AESEngine _aes;
  final HMac _mac;
  final bool _verifyCrc;
  final Uint8List _counter = Uint8List(16);
  final Uint8List _keystream = Uint8List(16);
  int _keystreamOffset = 16;
  bool _disposed = false;

  @override
  bool get verifyCrc => _verifyCrc;

  @override
  bool get hasAuthentication => true;

  @override
  int get authTagLength => 10;

  @override
  void decrypt(Uint8List data, int start, int end) {
    _mac.update(data, start, end - start);
    _xor(data, start, end);
  }

  @override
  void authenticateOnly(Uint8List data, int start, int end) {
    _mac.update(data, start, end - start);
  }

  void _xor(Uint8List data, int start, int end) {
    var index = start;
    while (index < end) {
      if (_keystreamOffset == 16) {
        _aes.processBlock(_counter, 0, _keystream, 0);
        for (var i = 0; i < 16; i++) {
          final value = (_counter[i] + 1) & 0xFF;
          _counter[i] = value;
          if (value != 0) break;
        }
        _keystreamOffset = 0;
      }
      final available = 16 - _keystreamOffset;
      final remaining = end - index;
      final count = remaining < available ? remaining : available;
      for (var i = 0; i < count; i++) {
        data[index + i] ^= _keystream[_keystreamOffset + i];
      }
      index += count;
      _keystreamOffset += count;
    }
  }

  @override
  bool verifyTag(Uint8List tag) {
    if (_disposed || tag.length != 10) return false;
    final full = Uint8List(20);
    _mac.doFinal(full, 0);
    final expected = Uint8List.sublistView(full, 0, 10);
    final matches = _constantTimeEquals(expected, tag);
    full.fillRange(0, full.length, 0);
    return matches;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _counter.fillRange(0, _counter.length, 0);
    _keystream.fillRange(0, _keystream.length, 0);
    // pointycastle AESEngine/HMac do not expose their expanded key/pad buffers
    // for clearing; the explicit clearing above is best-effort.
  }
}
