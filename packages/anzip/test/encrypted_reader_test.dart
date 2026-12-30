import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

import 'src/encrypted_fixtures.dart';
import 'src/split_zip_builder.dart';

Uint8List _decode(String value) => base64.decode(value);

int _u16(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

void _putU16(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >>> 8) & 0xFF;
}

void _putU32(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >>> 8) & 0xFF;
  bytes[offset + 2] = (value >>> 16) & 0xFF;
  bytes[offset + 3] = (value >>> 24) & 0xFF;
}

int _centralOffsetForName(Uint8List bytes, String name) {
  final target = utf8.encode(name);
  for (var i = 0; i + 46 <= bytes.length; i++) {
    if (bytes[i] != 0x50 ||
        bytes[i + 1] != 0x4B ||
        bytes[i + 2] != 0x01 ||
        bytes[i + 3] != 0x02) {
      continue;
    }
    final nameLength = _u16(bytes, i + 28);
    if (nameLength == target.length) {
      var matches = true;
      for (var j = 0; j < target.length; j++) {
        if (bytes[i + 46 + j] != target[j]) {
          matches = false;
          break;
        }
      }
      if (matches) return i;
    }
  }
  throw StateError('Central record not found for $name');
}

int _aesExtraStart(Uint8List bytes, String name) {
  final central = _centralOffsetForName(bytes, name);
  return central + 46 + _u16(bytes, central + 28);
}

int _localOffsetForName(Uint8List bytes, String name) =>
    _u32(bytes, _centralOffsetForName(bytes, name) + 42);

int _localExtraStart(Uint8List bytes, String name) {
  final local = _localOffsetForName(bytes, name);
  return local + 30 + _u16(bytes, local + 26);
}

Future<Uint8List> _readSmall(ZipEntrySource source, int chunkSize) async {
  final buffer = Buffer();
  try {
    while (true) {
      final count = await source.read(buffer, chunkSize);
      if (count == -1) break;
    }
    return buffer.readByteArray();
  } finally {
    await source.close();
  }
}

void main() {
  test(
    'reads ZipCrypto Store/Deflate, descriptors, empty, and sibling',
    () async {
      final reader = await ZipReader.openBytes(_decode(zipCryptoFixtureBase64));
      try {
        final store = (await reader.findEntry('zc_store.txt'))!;
        final deflate = (await reader.findEntry('zc_deflate.txt'))!;
        final plain = (await reader.findEntry('plain.txt'))!;
        final empty = (await reader.findEntry('zc_empty.txt'))!;
        expect(store.isEncrypted, isTrue);
        expect(store.compression, ZipCompression.store);
        expect(deflate.isEncrypted, isTrue);
        expect(deflate.compression, ZipCompression.deflate);
        expect(deflate.flags & 0x0008, 0x0008);
        expect(plain.isEncrypted, isFalse);

        expect(
          await reader.readBytes(store, password: 'zip-secret'),
          utf8.encode('zipcrypto stored payload' * 20),
        );
        expect(
          await reader.readBytes(deflate, password: 'zip-secret'),
          utf8.encode('zipcrypto deflated payload ' * 200),
        );
        expect(await reader.readBytes(empty, password: 'zip-secret'), isEmpty);
        expect(
          await reader.readBytes(
            (await reader.findEntry('zc_empty_password.txt'))!,
            password: '',
          ),
          utf8.encode('zip empty password'),
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('zc_utf8_password.txt'))!,
            password: '密码-pässwörd',
          ),
          utf8.encode('zip utf8 password payload' * 2),
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('zc_extra_fields.txt'))!,
            password: 'zip-secret',
          ),
          utf8.encode('zipcrypto with extra fields'),
        );
        expect(
          await reader.readBytes(plain, password: 'wrong'),
          utf8.encode('unencrypted sibling'),
        );

        final source = await reader.openRead(store, password: 'zip-secret');
        expect(
          await _readSmall(source, 13),
          utf8.encode('zipcrypto stored payload' * 20),
        );
        final deflateSource = await reader.openRead(
          deflate,
          password: 'zip-secret',
        );
        expect(
          await _readSmall(deflateSource, 17),
          utf8.encode('zipcrypto deflated payload ' * 200),
        );
      } finally {
        await reader.close();
      }
    },
  );

  test(
    'reads WinZip AES AE-1/AE-2 across key strengths and small reads',
    () async {
      final reader = await ZipReader.openBytes(_decode(winZipAesFixtureBase64));
      try {
        final aes128 = (await reader.findEntry('aes128_deflate.txt'))!;
        final aes192 = (await reader.findEntry('aes192_store.txt'))!;
        final aes256 = (await reader.findEntry('aes256_deflate.txt'))!;
        final empty = (await reader.findEntry('aes_empty.txt'))!;
        expect(aes128.isEncrypted, isTrue);
        expect(aes128.compressionMethod, 99);
        expect(aes128.compression, ZipCompression.deflate);
        expect(aes192.compression, ZipCompression.store);
        expect(aes256.compression, ZipCompression.deflate);
        expect(aes128.flags & 0x0008, 0x0008);

        expect(
          await reader.readBytes(aes128, password: 'aes-password'),
          utf8.encode('aes 128 deflated payload ' * 200),
        );
        expect(
          await reader.readBytes(aes192, password: 'aes-password'),
          utf8.encode('aes 192 stored payload' * 1000),
        );
        expect(
          await reader.readBytes(aes256, password: 'aes-password'),
          utf8.encode('aes 256 deflated payload ' * 180),
        );
        expect(
          await reader.readBytes(empty, password: 'aes-password'),
          isEmpty,
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('aes_ae1_deflate.txt'))!,
            password: 'aes-password',
          ),
          utf8.encode('aes ae1 deflate payload ' * 100),
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('aes_ae2_store.txt'))!,
            password: 'aes-password',
          ),
          utf8.encode('aes ae2 store payload' * 40),
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('aes_empty_password.txt'))!,
            password: '',
          ),
          utf8.encode('aes empty password payload'),
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('aes_extras.txt'))!,
            password: 'aes-password',
          ),
          utf8.encode('aes with surrounding extra fields'),
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('aes_utf8_password.txt'))!,
            password: '密码-pässwörd',
          ),
          utf8.encode('aes utf8 password payload' * 2),
        );

        for (final size in const <int>[1, 7, 15, 16, 17, 31]) {
          expect(
            await _readSmall(
              await reader.openRead(aes192, password: 'aes-password'),
              size,
            ),
            utf8.encode('aes 192 stored payload' * 1000),
          );
        }
      } finally {
        await reader.close();
      }
    },
  );

  test('password errors and missing passwords throw ZipException', () async {
    final zcReader = await ZipReader.openBytes(_decode(zipCryptoFixtureBase64));
    final zcEntry = (await zcReader.findEntry('zc_store.txt'))!;
    await expectLater(zcReader.openRead(zcEntry), throwsA(isA<ZipException>()));
    await expectLater(
      zcReader.readBytes(zcEntry, password: 'wrong-password'),
      throwsA(isA<ZipException>()),
    );
    await expectLater(
      zcReader.readBytes(
        (await zcReader.findEntry('zc_deflate.txt'))!,
        password: 'wrong-password',
      ),
      throwsA(isA<ZipException>()),
    );
    await expectLater(
      zcReader.readBytes(
        (await zcReader.findEntry('zc_utf8_password.txt'))!,
        password: 'wrong-password',
      ),
      throwsA(isA<ZipException>()),
    );
    await zcReader.close();

    final aesReader = await ZipReader.openBytes(
      _decode(winZipAesFixtureBase64),
    );
    final aesEntry = (await aesReader.findEntry('aes192_store.txt'))!;
    await expectLater(
      aesReader.openRead(aesEntry),
      throwsA(isA<ZipException>()),
    );
    await expectLater(
      aesReader.readBytes(aesEntry, password: 'wrong-password'),
      throwsA(isA<ZipException>()),
    );
    await expectLater(
      aesReader.readBytes(
        (await aesReader.findEntry('aes128_deflate.txt'))!,
        password: 'wrong-password',
      ),
      throwsA(isA<ZipException>()),
    );
    await expectLater(
      aesReader.readBytes(
        (await aesReader.findEntry('aes_utf8_password.txt'))!,
        password: 'wrong-password',
      ),
      throwsA(isA<ZipException>()),
    );
    try {
      await aesReader.openRead(aesEntry, password: '');
      fail('Expected empty password to fail for non-empty password');
    } on ZipException catch (error) {
      expect(error.message, isNot('Password required for encrypted entry'));
    }
    await aesReader.close();
  });

  test('AES HMAC, AE-1 CRC, and AE-2 CRC semantics', () async {
    // Tampered authentication tag fails HMAC verification at end of read.
    var bytes = _decode(winZipAesFixtureBase64);
    var ref = await ZipReader.openBytes(bytes);
    var local = (await ref.findEntry('aes192_store.txt'))!.localHeaderOffset;
    await ref.close();
    final nameLength = _u16(bytes, local + 26);
    final extraLength = _u16(bytes, local + 28);
    final dataOffset = local + 30 + nameLength + extraLength;
    // Read compressedSize from central directory.
    var central = _centralOffsetForName(bytes, 'aes192_store.txt');
    final compSize = _u32(bytes, central + 20);
    bytes[dataOffset + compSize - 1] ^= 0x40;
    var reader = await ZipReader.openBytes(bytes);
    await expectLater(
      reader.readBytes(
        (await reader.findEntry('aes192_store.txt'))!,
        password: 'aes-password',
      ),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Encrypted entry authentication failed',
        ),
      ),
    );
    await reader.close();

    // Deflate completion path also verifies HMAC tag.
    bytes = _decode(winZipAesFixtureBase64);
    local = (await (await ZipReader.openBytes(
      bytes,
    )).findEntry('aes128_deflate.txt'))!.localHeaderOffset;
    central = _centralOffsetForName(bytes, 'aes128_deflate.txt');
    final deflateDataOffset =
        local + 30 + _u16(bytes, local + 26) + _u16(bytes, local + 28);
    bytes[deflateDataOffset + _u32(bytes, central + 20) - 1] ^= 0x10;
    reader = await ZipReader.openBytes(bytes);
    await expectLater(
      reader.readBytes(
        (await reader.findEntry('aes128_deflate.txt'))!,
        password: 'aes-password',
      ),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Encrypted entry authentication failed',
        ),
      ),
    );
    await reader.close();

    // Tampered ciphertext also fails HMAC.
    bytes = _decode(winZipAesFixtureBase64);
    local = (await (await ZipReader.openBytes(
      bytes,
    )).findEntry('aes192_store.txt'))!.localHeaderOffset;
    bytes[local +
            30 +
            _u16(bytes, local + 26) +
            _u16(bytes, local + 28) +
            14] ^=
        0x01;
    reader = await ZipReader.openBytes(bytes);
    await expectLater(
      reader.readBytes(
        (await reader.findEntry('aes192_store.txt'))!,
        password: 'aes-password',
      ),
      throwsA(isA<ZipException>()),
    );
    await reader.close();

    // Early close skips authentication.
    final corruptTag = _decode(winZipAesFixtureBase64);
    final corruptLocal = (await (await ZipReader.openBytes(
      corruptTag,
    )).findEntry('aes192_store.txt'))!.localHeaderOffset;
    final corruptData =
        corruptLocal +
        30 +
        _u16(corruptTag, corruptLocal + 26) +
        _u16(corruptTag, corruptLocal + 28);
    central = _centralOffsetForName(corruptTag, 'aes192_store.txt');
    corruptTag[corruptData + _u32(corruptTag, central + 20) - 1] ^= 0x02;
    reader = await ZipReader.openBytes(corruptTag);
    final earlySource = await reader.openRead(
      (await reader.findEntry('aes192_store.txt'))!,
      password: 'aes-password',
    );
    final earlyBuffer = Buffer();
    expect(await earlySource.read(earlyBuffer, 5), 5);
    await earlySource.close();
    await expectLater(earlySource.read(Buffer(), 1), throwsStateError);
    await reader.close();

    // AE-2 ignores non-zero central CRC.
    bytes = _decode(winZipAesFixtureBase64);
    central = _centralOffsetForName(bytes, 'aes128_deflate.txt');
    _putU32(bytes, central + 16, 0x12345678);
    reader = await ZipReader.openBytes(bytes);
    expect(
      await reader.readBytes(
        (await reader.findEntry('aes128_deflate.txt'))!,
        password: 'aes-password',
      ),
      utf8.encode('aes 128 deflated payload ' * 200),
    );
    await reader.close();

    // AE-1 still verifies CRC when HMAC passes.
    bytes = _decode(winZipAesFixtureBase64);
    central = _centralOffsetForName(bytes, 'aes192_store.txt');
    _putU32(bytes, central + 16, 0x12345678);
    reader = await ZipReader.openBytes(bytes);
    await expectLater(
      reader.readBytes(
        (await reader.findEntry('aes192_store.txt'))!,
        password: 'aes-password',
      ),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          contains('CRC32 mismatch'),
        ),
      ),
    );
    await reader.close();

    // Correct password reads the fixture. A colliding wrong password passes
    // the 2-byte verifier but still fails HMAC verification.
    bytes = _decode(winZipAesFixtureBase64);
    reader = await ZipReader.openBytes(bytes);
    final collisionEntry = (await reader.findEntry(
      'aes_verifier_collision.txt',
    ))!;
    expect(
      await reader.readBytes(collisionEntry, password: 'aes-password'),
      utf8.encode('aes verifier collision payload'),
    );
    await expectLater(
      reader.readBytes(collisionEntry, password: 'wrong-1013'),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Encrypted entry authentication failed',
        ),
      ),
    );
    await reader.close();
  });

  test('rejects malformed AES extras', () async {
    Future<void> expectBadAes(
      void Function(Uint8List bytes, int extraStart) patch,
    ) async {
      final bytes = _decode(winZipAesFixtureBase64);
      patch(bytes, _aesExtraStart(bytes, 'aes192_store.txt'));
      final reader = await ZipReader.openBytes(bytes);
      final entry = (await reader.findEntry('aes192_store.txt'))!;
      await expectLater(
        reader.readBytes(entry, password: 'aes-password'),
        throwsA(isA<ZipException>()),
      );
      await reader.close();
    }

    await expectBadAes((b, extra) => _putU16(b, extra + 4, 3));
    await expectBadAes((b, extra) {
      b[extra + 6] = 0x5A;
    });
    await expectBadAes((b, extra) {
      b[extra + 8] = 4;
    });
    await expectBadAes((b, extra) => _putU16(b, extra + 9, 12));
    await expectBadAes((b, extra) => _putU16(b, extra, 0x9902));

    // Structurally valid AES extra with an invalid payload length.
    final badLength = await ZipReader.openBytes(
      _decode(winZipAesFixtureBase64),
    );
    final badLengthEntry = (await badLength.findEntry('aes_bad_length.txt'))!;
    expect(badLengthEntry.isEncrypted, isTrue);
    expect(badLengthEntry.compression, isNull);
    await expectLater(
      badLength.readBytes(badLengthEntry, password: 'aes-password'),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Missing or invalid WinZip AES extra field',
        ),
      ),
    );
    await badLength.close();

    // Duplicate AES extras in either directory are rejected.
    final duplicateCentral = await ZipReader.openBytes(
      _decode(winZipAesFixtureBase64),
    );
    final duplicateCentralEntry = (await duplicateCentral.findEntry(
      'aes_duplicate_central_extra.txt',
    ))!;
    expect(duplicateCentralEntry.isEncrypted, isTrue);
    expect(duplicateCentralEntry.compression, isNull);
    await expectLater(
      duplicateCentral.readBytes(
        duplicateCentralEntry,
        password: 'aes-password',
      ),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Missing or invalid WinZip AES extra field',
        ),
      ),
    );
    await duplicateCentral.close();

    final duplicateLocal = await ZipReader.openBytes(
      _decode(winZipAesFixtureBase64),
    );
    await expectLater(
      duplicateLocal.readBytes(
        (await duplicateLocal.findEntry('aes_duplicate_local_extra.txt'))!,
        password: 'aes-password',
      ),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          contains('Local AES extra field'),
        ),
      ),
    );
    await duplicateLocal.close();

    // Unsupported AES underlying compression method is reported clearly.
    final unsupported = _decode(winZipAesFixtureBase64);
    _putU16(
      unsupported,
      _aesExtraStart(unsupported, 'aes192_store.txt') + 9,
      12,
    );
    _putU16(
      unsupported,
      _localExtraStart(unsupported, 'aes192_store.txt') + 9,
      12,
    );
    final unsupportedReader = await ZipReader.openBytes(unsupported);
    final unsupportedEntry = (await unsupportedReader.findEntry(
      'aes192_store.txt',
    ))!;
    expect(unsupportedEntry.compression, isNull);
    await expectLater(
      unsupportedReader.readBytes(unsupportedEntry, password: 'aes-password'),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Unsupported compression method 12',
        ),
      ),
    );
    await unsupportedReader.close();

    // Strong encryption without WinZip AES method 99 is rejected.
    final strong = _decode(zipCryptoFixtureBase64);
    final local = (await (await ZipReader.openBytes(
      strong,
    )).findEntry('zc_store.txt'))!.localHeaderOffset;
    final central = _centralOffsetForName(strong, 'zc_store.txt');
    _putU16(strong, local + 6, _u16(strong, local + 6) | 0x0040);
    _putU16(strong, central + 8, _u16(strong, central + 8) | 0x0040);
    final strongReader = await ZipReader.openBytes(strong);
    await expectLater(
      strongReader.readBytes(
        (await strongReader.findEntry('zc_store.txt'))!,
        password: 'zip-secret',
      ),
      throwsA(isA<ZipException>()),
    );
    await strongReader.close();

    // Truncated encryption overhead is rejected before decryption.
    final truncated = _decode(winZipAesFixtureBase64);
    final truncatedCentral = _centralOffsetForName(
      truncated,
      'aes192_store.txt',
    );
    _putU32(truncated, truncatedCentral + 20, 5);
    final truncatedReader = await ZipReader.openBytes(truncated);
    await expectLater(
      truncatedReader.readBytes(
        (await truncatedReader.findEntry('aes192_store.txt'))!,
        password: 'aes-password',
      ),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Encrypted entry is truncated',
        ),
      ),
    );
    await truncatedReader.close();

    final truncatedZc = _decode(zipCryptoFixtureBase64);
    _putU32(
      truncatedZc,
      _centralOffsetForName(truncatedZc, 'zc_store.txt') + 20,
      11,
    );
    final truncatedZcReader = await ZipReader.openBytes(truncatedZc);
    await expectLater(
      truncatedZcReader.readBytes(
        (await truncatedZcReader.findEntry('zc_store.txt'))!,
        password: 'zip-secret',
      ),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Encrypted entry is truncated',
        ),
      ),
    );
    await truncatedZcReader.close();

    // Truncated ciphertext/tag is rejected by final authentication.
    final truncatedCipher = _decode(winZipAesFixtureBase64);
    final truncatedCipherCentral = _centralOffsetForName(
      truncatedCipher,
      'aes192_store.txt',
    );
    final compressedSize = _u32(truncatedCipher, truncatedCipherCentral + 20);
    final uncompressedSize = _u32(truncatedCipher, truncatedCipherCentral + 24);
    _putU32(truncatedCipher, truncatedCipherCentral + 20, compressedSize - 1);
    _putU32(truncatedCipher, truncatedCipherCentral + 24, uncompressedSize - 1);
    final truncatedCipherReader = await ZipReader.openBytes(truncatedCipher);
    await expectLater(
      truncatedCipherReader.readBytes(
        (await truncatedCipherReader.findEntry('aes192_store.txt'))!,
        password: 'aes-password',
      ),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Encrypted entry authentication failed',
        ),
      ),
    );
    await truncatedCipherReader.close();

    // Local AES extra must match every central directory AES parameter.
    Future<void> expectLocalAesMismatch(
      void Function(Uint8List bytes, int localExtra) patch,
    ) async {
      final bytes = _decode(winZipAesFixtureBase64);
      final localExtra = _localExtraStart(bytes, 'aes192_store.txt');
      patch(bytes, localExtra);
      final reader = await ZipReader.openBytes(bytes);
      await expectLater(
        reader.readBytes(
          (await reader.findEntry('aes192_store.txt'))!,
          password: 'aes-password',
        ),
        throwsA(
          isA<ZipException>().having(
            (e) => e.message,
            'message',
            contains('Local AES extra field'),
          ),
        ),
      );
      await reader.close();
    }

    await expectLocalAesMismatch((b, extra) => _putU16(b, extra + 4, 2));
    await expectLocalAesMismatch((b, extra) {
      b[extra + 6] = 0x5A;
    });
    await expectLocalAesMismatch((b, extra) {
      b[extra + 8] = 3;
    });
    await expectLocalAesMismatch((b, extra) => _putU16(b, extra + 9, 8));
    await expectLocalAesMismatch((b, extra) => _putU16(b, extra + 2, 6));
    await expectLocalAesMismatch((b, extra) => _putU16(b, extra, 0x9902));

    // Local method and data-descriptor flag mismatches are rejected.
    final localMethod = _decode(zipCryptoFixtureBase64);
    final localMethodOffset = _localOffsetForName(localMethod, 'zc_store.txt');
    _putU16(localMethod, localMethodOffset + 8, 8);
    final localMethodReader = await ZipReader.openBytes(localMethod);
    await expectLater(
      localMethodReader.readBytes(
        (await localMethodReader.findEntry('zc_store.txt'))!,
        password: 'zip-secret',
      ),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          contains('Local header compression method does not match'),
        ),
      ),
    );
    await localMethodReader.close();

    final aesMethodMismatch = _decode(winZipAesFixtureBase64);
    final aesMethodLocal = _localOffsetForName(
      aesMethodMismatch,
      'aes192_store.txt',
    );
    _putU16(aesMethodMismatch, aesMethodLocal + 8, 0);
    final aesMethodReader = await ZipReader.openBytes(aesMethodMismatch);
    await expectLater(
      aesMethodReader.readBytes(
        (await aesMethodReader.findEntry('aes192_store.txt'))!,
        password: 'aes-password',
      ),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          contains('Local header compression method does not match'),
        ),
      ),
    );
    await aesMethodReader.close();

    final descriptorMismatch = _decode(zipCryptoFixtureBase64);
    final descriptorLocal = _localOffsetForName(
      descriptorMismatch,
      'zc_deflate.txt',
    );
    _putU16(
      descriptorMismatch,
      descriptorLocal + 6,
      _u16(descriptorMismatch, descriptorLocal + 6) & ~0x0008,
    );
    final descriptorReader = await ZipReader.openBytes(descriptorMismatch);
    await expectLater(
      descriptorReader.readBytes(
        (await descriptorReader.findEntry('zc_deflate.txt'))!,
        password: 'zip-secret',
      ),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          contains('Local header flags do not match central directory'),
        ),
      ),
    );
    await descriptorReader.close();

    // Local encryption flag mismatch is rejected.
    final mismatch = _decode(zipCryptoFixtureBase64);
    final mismatchLocal = _localOffsetForName(mismatch, 'zc_store.txt');
    _putU16(mismatch, mismatchLocal + 6, 0);
    final mismatchReader = await ZipReader.openBytes(mismatch);
    await expectLater(
      mismatchReader.readBytes(
        (await mismatchReader.findEntry('zc_store.txt'))!,
        password: 'zip-secret',
      ),
      throwsA(isA<ZipException>()),
    );
    await mismatchReader.close();
  });

  test(
    'ZipRewriter and ZipStreamReader still reject encrypted entries',
    () async {
      final reader = await ZipReader.openBytes(_decode(winZipAesFixtureBase64));
      final rewriter = ZipRewriter(reader, _NullSink());
      await expectLater(rewriter.copyAll(), throwsA(isA<ZipException>()));
      await rewriter.close();
      await reader.close();

      final streamReader = ZipStreamReader(
        _ByteSource(_decode(zipCryptoFixtureBase64)),
      );
      await expectLater(streamReader.nextEntry(), throwsA(isA<ZipException>()));
      await streamReader.close();
    },
  );

  test('supports encrypted entries across multi-disk parts', () async {
    final zcFixture = await buildMultiDiskZip(
      sourceArchive: _decode(zipCryptoFixtureBase64),
      partCount: 2,
      splitDataEntries: const <int>{0},
      chunkCuts: const <int>[1],
    );
    final zcReader = await ZipReader.openParts([
      for (final part in zcFixture.parts) ZipRandomAccess.fromBytes(part),
    ]);
    expect(
      await zcReader.readBytes(
        (await zcReader.findEntry('zc_store.txt'))!,
        password: 'zip-secret',
      ),
      utf8.encode('zipcrypto stored payload' * 20),
    );
    await zcReader.close();

    final aesFixture = await buildMultiDiskZip(
      sourceArchive: _decode(winZipAesFixtureBase64),
      partCount: 2,
      splitDataEntries: const <int>{0},
      chunkCuts: const <int>[1],
    );
    final aesReader = await ZipReader.openParts([
      for (final part in aesFixture.parts) ZipRandomAccess.fromBytes(part),
    ]);
    expect(
      await aesReader.readBytes(
        (await aesReader.findEntry('aes128_deflate.txt'))!,
        password: 'aes-password',
      ),
      utf8.encode('aes 128 deflated payload ' * 200),
    );
    await aesReader.close();
  });
}

int _u32(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

final class _NullSink implements AsyncSink {
  @override
  Future<void> write(Buffer source, int byteCount) async =>
      source.skip(byteCount);

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

final class _ByteSource implements AsyncSource {
  _ByteSource(this.bytes);
  final Uint8List bytes;
  int offset = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (offset >= bytes.length) return -1;
    final count = byteCount < 13 ? byteCount : 13;
    final remaining = bytes.length - offset;
    final take = count < remaining ? count : remaining;
    sink.writeBytes(Uint8List.sublistView(bytes, offset, offset + take));
    offset += take;
    return take;
  }

  @override
  Future<void> close() async {}
}
