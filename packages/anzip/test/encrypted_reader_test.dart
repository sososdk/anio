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
      final reader = ZipReader.decodeBytes(_decode(zipCryptoFixtureBase64));
      try {
        final store = reader.entry('zc_store.txt')!;
        final deflate = reader.entry('zc_deflate.txt')!;
        final plain = reader.entry('plain.txt')!;
        final empty = reader.entry('zc_empty.txt')!;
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
            reader.entry('zc_empty_password.txt')!,
            password: '',
          ),
          utf8.encode('zip empty password'),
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
      final reader = ZipReader.decodeBytes(_decode(winZipAesFixtureBase64));
      try {
        final aes128 = reader.entry('aes128_deflate.txt')!;
        final aes192 = reader.entry('aes192_store.txt')!;
        final aes256 = reader.entry('aes256_deflate.txt')!;
        final empty = reader.entry('aes_empty.txt')!;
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
            reader.entry('aes_ae1_deflate.txt')!,
            password: 'aes-password',
          ),
          utf8.encode('aes ae1 deflate payload ' * 100),
        );
        expect(
          await reader.readBytes(
            reader.entry('aes_ae2_store.txt')!,
            password: 'aes-password',
          ),
          utf8.encode('aes ae2 store payload' * 40),
        );
        expect(
          await reader.readBytes(
            reader.entry('aes_empty_password.txt')!,
            password: '',
          ),
          utf8.encode('aes empty password payload'),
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
    final zcReader = ZipReader.decodeBytes(_decode(zipCryptoFixtureBase64));
    final zcEntry = zcReader.entry('zc_store.txt')!;
    await expectLater(zcReader.openRead(zcEntry), throwsA(isA<ZipException>()));
    await expectLater(
      zcReader.readBytes(zcEntry, password: 'wrong-password'),
      throwsA(isA<ZipException>()),
    );
    await expectLater(
      zcReader.readBytes(
        zcReader.entry('zc_deflate.txt')!,
        password: 'wrong-password',
      ),
      throwsA(isA<ZipException>()),
    );
    await zcReader.close();

    final aesReader = ZipReader.decodeBytes(_decode(winZipAesFixtureBase64));
    final aesEntry = aesReader.entry('aes192_store.txt')!;
    await expectLater(
      aesReader.openRead(aesEntry),
      throwsA(isA<ZipException>()),
    );
    await expectLater(
      aesReader.readBytes(aesEntry, password: 'wrong-password'),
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
    var ref = ZipReader.decodeBytes(bytes);
    var local = ref.entry('aes192_store.txt')!.localHeaderOffset;
    await ref.close();
    final nameLength = _u16(bytes, local + 26);
    final extraLength = _u16(bytes, local + 28);
    final dataOffset = local + 30 + nameLength + extraLength;
    // Read compressedSize from central directory.
    var central = _centralOffsetForName(bytes, 'aes192_store.txt');
    final compSize = _u32(bytes, central + 20);
    bytes[dataOffset + compSize - 1] ^= 0x40;
    var reader = ZipReader.decodeBytes(bytes);
    await expectLater(
      reader.readBytes(
        reader.entry('aes192_store.txt')!,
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
    local = ZipReader.decodeBytes(
      bytes,
    ).entry('aes128_deflate.txt')!.localHeaderOffset;
    central = _centralOffsetForName(bytes, 'aes128_deflate.txt');
    final deflateDataOffset =
        local + 30 + _u16(bytes, local + 26) + _u16(bytes, local + 28);
    bytes[deflateDataOffset + _u32(bytes, central + 20) - 1] ^= 0x10;
    reader = ZipReader.decodeBytes(bytes);
    await expectLater(
      reader.readBytes(
        reader.entry('aes128_deflate.txt')!,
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
    local = ZipReader.decodeBytes(
      bytes,
    ).entry('aes192_store.txt')!.localHeaderOffset;
    bytes[local +
            30 +
            _u16(bytes, local + 26) +
            _u16(bytes, local + 28) +
            14] ^=
        0x01;
    reader = ZipReader.decodeBytes(bytes);
    await expectLater(
      reader.readBytes(
        reader.entry('aes192_store.txt')!,
        password: 'aes-password',
      ),
      throwsA(isA<ZipException>()),
    );
    await reader.close();

    // Early close skips authentication.
    final corruptTag = _decode(winZipAesFixtureBase64);
    final corruptLocal = ZipReader.decodeBytes(
      corruptTag,
    ).entry('aes192_store.txt')!.localHeaderOffset;
    final corruptData =
        corruptLocal +
        30 +
        _u16(corruptTag, corruptLocal + 26) +
        _u16(corruptTag, corruptLocal + 28);
    central = _centralOffsetForName(corruptTag, 'aes192_store.txt');
    corruptTag[corruptData + _u32(corruptTag, central + 20) - 1] ^= 0x02;
    reader = ZipReader.decodeBytes(corruptTag);
    final earlySource = await reader.openRead(
      reader.entry('aes192_store.txt')!,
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
    reader = ZipReader.decodeBytes(bytes);
    expect(
      await reader.readBytes(
        reader.entry('aes128_deflate.txt')!,
        password: 'aes-password',
      ),
      utf8.encode('aes 128 deflated payload ' * 200),
    );
    await reader.close();

    // AE-1 still verifies CRC when HMAC passes.
    bytes = _decode(winZipAesFixtureBase64);
    central = _centralOffsetForName(bytes, 'aes192_store.txt');
    _putU32(bytes, central + 16, 0x12345678);
    reader = ZipReader.decodeBytes(bytes);
    await expectLater(
      reader.readBytes(
        reader.entry('aes192_store.txt')!,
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
  });

  test('rejects malformed AES extras', () async {
    Future<void> expectBadAes(
      void Function(Uint8List bytes, int extraStart) patch,
    ) async {
      final bytes = _decode(winZipAesFixtureBase64);
      patch(bytes, _aesExtraStart(bytes, 'aes192_store.txt'));
      final reader = ZipReader.decodeBytes(bytes);
      final entry = reader.entry('aes192_store.txt')!;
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

    // Strong encryption without WinZip AES method 99 is rejected.
    final strong = _decode(zipCryptoFixtureBase64);
    final local = ZipReader.decodeBytes(
      strong,
    ).entry('zc_store.txt')!.localHeaderOffset;
    final central = _centralOffsetForName(strong, 'zc_store.txt');
    _putU16(strong, local + 6, _u16(strong, local + 6) | 0x0040);
    _putU16(strong, central + 8, _u16(strong, central + 8) | 0x0040);
    final strongReader = ZipReader.decodeBytes(strong);
    await expectLater(
      strongReader.readBytes(
        strongReader.entry('zc_store.txt')!,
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
    final truncatedReader = ZipReader.decodeBytes(truncated);
    await expectLater(
      truncatedReader.readBytes(
        truncatedReader.entry('aes192_store.txt')!,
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

    // Local AES extra must match central directory AES parameters.
    final localMismatch = _decode(winZipAesFixtureBase64);
    final localOffset = ZipReader.decodeBytes(
      localMismatch,
    ).entry('aes192_store.txt')!.localHeaderOffset;
    final localExtraStart =
        localOffset + 30 + _u16(localMismatch, localOffset + 26);
    _putU16(localMismatch, localExtraStart + 4, 3);
    final localMismatchReader = ZipReader.decodeBytes(localMismatch);
    await expectLater(
      localMismatchReader.readBytes(
        localMismatchReader.entry('aes192_store.txt')!,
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
    await localMismatchReader.close();

    // Local encryption flag mismatch is rejected.
    final mismatch = _decode(zipCryptoFixtureBase64);
    final mismatchLocal = ZipReader.decodeBytes(
      mismatch,
    ).entry('zc_store.txt')!.localHeaderOffset;
    _putU16(mismatch, mismatchLocal + 6, 0);
    final mismatchReader = ZipReader.decodeBytes(mismatch);
    await expectLater(
      mismatchReader.readBytes(
        mismatchReader.entry('zc_store.txt')!,
        password: 'zip-secret',
      ),
      throwsA(isA<ZipException>()),
    );
    await mismatchReader.close();
  });

  test(
    'ZipRewriter and ZipStreamReader still reject encrypted entries',
    () async {
      final reader = ZipReader.decodeBytes(_decode(winZipAesFixtureBase64));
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
    final zcFixture = buildMultiDiskZip(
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
        zcReader.entry('zc_store.txt')!,
        password: 'zip-secret',
      ),
      utf8.encode('zipcrypto stored payload' * 20),
    );
    await zcReader.close();

    final aesFixture = buildMultiDiskZip(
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
        aesReader.entry('aes128_deflate.txt')!,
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
