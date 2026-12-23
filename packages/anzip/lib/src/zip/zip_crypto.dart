part of '../../anzip.dart';

enum _ZipEncryptionKind { zipCrypto, winZipAes, unsupported }

extension on ZipEncryption {
  bool get _isAes => this != ZipEncryption.zipCrypto;

  int get _aesStrength => switch (this) {
    ZipEncryption.zipCrypto => 0,
    ZipEncryption.winZipAes128 => 1,
    ZipEncryption.winZipAes192 => 2,
    ZipEncryption.winZipAes256 => 3,
  };
}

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

Uint8List _buildAesExtra({
  required int strength,
  required int compressionMethod,
  int version = 2,
}) {
  final out = BytesBuilder(copy: false);
  _writeUint16(out, _zipAesExtraId);
  _writeUint16(out, 7);
  _writeUint16(out, version);
  out.addByte(0x41);
  out.addByte(0x45);
  out.addByte(strength);
  _writeUint16(out, compressionMethod);
  return out.takeBytes();
}

void _validateEncryptionExtra(Uint8List extra) {
  var offset = 0;
  while (offset < extra.length) {
    if (offset + 4 > extra.length) {
      throw ArgumentError('extra must contain complete extra-field records');
    }
    final id = _readUint16(extra, offset);
    final size = _readUint16(extra, offset + 2);
    if (offset + 4 + size > extra.length) {
      throw ArgumentError('extra field exceeds the extra buffer');
    }
    if (id == _zipAesExtraId) {
      throw ArgumentError(
        'extra must not contain an AES (0x9901) record when encryption is enabled',
      );
    }
    offset += 4 + size;
  }
}

abstract interface class _ZipDecryptor {
  bool get verifyCrc;
  bool get hasAuthentication;
  int get authTagLength;
  void decrypt(Uint8List data, int start, int end);
  void decryptWithoutAuthentication(Uint8List data, int start, int end);
  void authenticateOnly(Uint8List data, int start, int end);
  bool verifyTag(Uint8List tag);
  void dispose();
}

final class _ZipCryptoKeyState {
  _ZipCryptoKeyState(Uint8List password) {
    for (final byte in password) {
      updatePlain(byte);
    }
  }

  static final Uint32List _crcTable = _buildCrcTable();
  final List<int> _keys = <int>[0x12345678, 0x23456789, 0x34567890];

  int nextStreamByte() {
    final temp = (_keys[2] | 2) & 0xFFFF;
    return ((temp * (temp ^ 1)) >>> 8) & 0xFF;
  }

  void updatePlain(int plainByte) {
    _keys[0] = _crcUpdate(_keys[0], plainByte);
    final a = (_keys[1] + (_keys[0] & 0xFF)) & 0xFFFFFFFF;
    _keys[1] = (_mul32(a, 0x08088405) + 1) & 0xFFFFFFFF;
    _keys[2] = _crcUpdate(_keys[2], _keys[1] >>> 24);
  }

  void dispose() {
    _keys.fillRange(0, _keys.length, 0);
  }

  int _crcUpdate(int crc, int byte) =>
      (_crcTable[(crc ^ byte) & 0xFF] ^ (crc >>> 8)) & 0xFFFFFFFF;

  static Uint32List _buildCrcTable() {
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
}

final class _ZipCryptoDecryptor implements _ZipDecryptor {
  _ZipCryptoDecryptor(Uint8List password)
    : _state = _ZipCryptoKeyState(password);

  final _ZipCryptoKeyState _state;

  @override
  bool get verifyCrc => true;

  @override
  bool get hasAuthentication => false;

  @override
  int get authTagLength => 0;

  Uint8List decryptHeader(Uint8List encryptedHeader) {
    final out = Uint8List(encryptedHeader.length);
    for (var i = 0; i < encryptedHeader.length; i++) {
      final plain = encryptedHeader[i] ^ _state.nextStreamByte();
      out[i] = plain;
      _state.updatePlain(plain);
    }
    return out;
  }

  @override
  void decrypt(Uint8List data, int start, int end) {
    for (var i = start; i < end; i++) {
      final plain = data[i] ^ _state.nextStreamByte();
      data[i] = plain;
      _state.updatePlain(plain);
    }
  }

  @override
  void decryptWithoutAuthentication(Uint8List data, int start, int end) {
    decrypt(data, start, end);
  }

  @override
  void authenticateOnly(Uint8List data, int start, int end) {}

  @override
  bool verifyTag(Uint8List tag) => true;

  @override
  void dispose() {
    _state.dispose();
  }
}

final class _AesCtrXor {
  _AesCtrXor(this._aes) {
    _counter[0] = 1;
  }

  final AESEngine _aes;
  final Uint8List _counter = Uint8List(16);
  final Uint8List _keystream = Uint8List(16);
  int _keystreamOffset = 16;

  void xor(Uint8List data, int start, int end) {
    var index = start;
    while (index < end) {
      if (_keystreamOffset == 16) {
        _aes.processBlock(_counter, 0, _keystream, 0);
        incrementAesCtrCounter(_counter);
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

  void dispose() {
    _counter.fillRange(0, _counter.length, 0);
    _keystream.fillRange(0, _keystream.length, 0);
  }
}

final class _WinZipAesDecryptor implements _ZipDecryptor {
  _WinZipAesDecryptor._(this._ctr, this._mac, this._verifyCrc);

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
    return _WinZipAesDecryptor._(_AesCtrXor(aes), mac, verifyCrc);
  }

  final _AesCtrXor _ctr;
  final HMac _mac;
  final bool _verifyCrc;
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
    _ctr.xor(data, start, end);
  }

  @override
  void decryptWithoutAuthentication(Uint8List data, int start, int end) {
    _ctr.xor(data, start, end);
  }

  @override
  void authenticateOnly(Uint8List data, int start, int end) {
    _mac.update(data, start, end - start);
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
    _ctr.dispose();
    // pointycastle AESEngine/HMac do not expose their expanded key/pad buffers
    // for clearing; the explicit clearing above is best-effort.
  }
}

abstract interface class _ZipEncryptor {
  bool get isAes;
  int get aesStrength;
  int get headerLength;
  int get trailerLength;
  Uint8List get header;
  void encrypt(Uint8List data, int start, int end);
  Uint8List finish();
  void dispose();
}

final class _ZipCryptoEncryptor implements _ZipEncryptor {
  _ZipCryptoEncryptor(
    Uint8List password, {
    required int checkByte,
    required Random random,
  }) : _state = _ZipCryptoKeyState(password) {
    final header = Uint8List(12);
    for (var i = 0; i < 11; i++) {
      header[i] = random.nextInt(256);
    }
    header[11] = checkByte & 0xFF;
    for (var i = 0; i < header.length; i++) {
      final plain = header[i];
      header[i] = plain ^ _state.nextStreamByte();
      _state.updatePlain(plain);
    }
    _header = header;
  }

  final _ZipCryptoKeyState _state;
  late final Uint8List _header;

  @override
  bool get isAes => false;

  @override
  int get aesStrength => 0;

  @override
  int get headerLength => 12;

  @override
  int get trailerLength => 0;

  @override
  Uint8List get header => _header;

  @override
  void encrypt(Uint8List data, int start, int end) {
    for (var i = start; i < end; i++) {
      final plain = data[i];
      data[i] = plain ^ _state.nextStreamByte();
      _state.updatePlain(plain);
    }
  }

  @override
  Uint8List finish() => Uint8List(0);

  @override
  void dispose() {
    _state.dispose();
    _header.fillRange(0, _header.length, 0);
  }
}

final class _WinZipAesEncryptor implements _ZipEncryptor {
  _WinZipAesEncryptor(Uint8List password, int strength, Random random)
    : _aesStrength = strength {
    final keyLength = switch (strength) {
      1 => 16,
      2 => 24,
      _ => 32,
    };
    final saltLength = keyLength ~/ 2;
    final salt = Uint8List(saltLength);
    for (var i = 0; i < saltLength; i++) {
      salt[i] = random.nextInt(256);
    }
    final derived = _deriveAesMaterial(password, salt, keyLength);
    final encryptionKey = derived.sublist(0, keyLength);
    final authenticationKey = derived.sublist(keyLength, 2 * keyLength);
    final verifier = Uint8List.fromList(
      Uint8List.sublistView(derived, 2 * keyLength),
    );
    final AESEngine aes;
    final HMac mac;
    try {
      aes = AESEngine()..init(true, KeyParameter(encryptionKey));
      mac = HMac(SHA1Digest(), 64)..init(KeyParameter(authenticationKey));
    } finally {
      derived.fillRange(0, derived.length, 0);
      encryptionKey.fillRange(0, encryptionKey.length, 0);
      authenticationKey.fillRange(0, authenticationKey.length, 0);
    }
    _ctr = _AesCtrXor(aes);
    _mac = mac;
    _header = _concatBytes(<Uint8List>[salt, verifier]);
    _headerLength = _header.length;
  }

  final int _aesStrength;
  late final Uint8List _header;
  late final int _headerLength;
  late final _AesCtrXor _ctr;
  late final HMac _mac;
  bool _disposed = false;

  @override
  bool get isAes => true;

  @override
  int get aesStrength => _aesStrength;

  @override
  int get headerLength => _headerLength;

  @override
  int get trailerLength => 10;

  @override
  Uint8List get header => _header;

  @override
  void encrypt(Uint8List data, int start, int end) {
    _ctr.xor(data, start, end);
    _mac.update(data, start, end - start);
  }

  @override
  Uint8List finish() {
    final full = Uint8List(20);
    _mac.doFinal(full, 0);
    final tag = Uint8List.fromList(Uint8List.sublistView(full, 0, 10));
    full.fillRange(0, full.length, 0);
    return tag;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _ctr.dispose();
    _header.fillRange(0, _header.length, 0);
  }
}

_ZipEncryptor _createZipEncryptor(
  ZipEncryptionOptions options, {
  required int checkByte,
  required Random random,
}) {
  final password = Uint8List.fromList(utf8.encode(options.password));
  try {
    return switch (options.encryption) {
      ZipEncryption.zipCrypto => _ZipCryptoEncryptor(
        password,
        checkByte: checkByte,
        random: random,
      ),
      ZipEncryption.winZipAes128 => _WinZipAesEncryptor(password, 1, random),
      ZipEncryption.winZipAes192 => _WinZipAesEncryptor(password, 2, random),
      ZipEncryption.winZipAes256 => _WinZipAesEncryptor(password, 3, random),
    };
  } finally {
    password.fillRange(0, password.length, 0);
  }
}

final class _ZipEncryptedPayload {
  const _ZipEncryptedPayload({
    required this.body,
    required this.method,
    required this.crcField,
    required this.extra,
    required this.versionNeeded,
  });

  final Uint8List body;
  final int method;
  final int crcField;
  final Uint8List extra;
  final int versionNeeded;
}

_ZipEncryptedPayload _encryptKnownPayload({
  required Uint8List compressed,
  required int crc32,
  required ZipCompression compression,
  required ZipEncryptionOptions encryption,
  required Random random,
}) {
  final encryptor = _createZipEncryptor(
    encryption,
    checkByte: (crc32 >>> 24) & 0xFF,
    random: random,
  );
  try {
    final isAes = encryption.encryption._isAes;
    final ciphertext = Uint8List.fromList(compressed);
    encryptor.encrypt(ciphertext, 0, ciphertext.length);
    final tag = encryptor.finish();
    final body = _concatBytes(<Uint8List>[encryptor.header, ciphertext, tag]);
    return _ZipEncryptedPayload(
      body: body,
      method: isAes ? 99 : compression.method,
      crcField: isAes ? 0 : crc32,
      extra: isAes
          ? _buildAesExtra(
              strength: encryption.encryption._aesStrength,
              compressionMethod: compression.method,
            )
          : Uint8List(0),
      versionNeeded: isAes ? _versionAes : _versionDefault,
    );
  } finally {
    encryptor.dispose();
  }
}
