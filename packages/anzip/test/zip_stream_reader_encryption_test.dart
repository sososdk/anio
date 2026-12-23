import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

import 'src/encrypted_fixtures.dart';

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.bytes, {this.chunkSize = 7});

  final Uint8List bytes;
  final int chunkSize;
  int _offset = 0;
  bool closed = false;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (closed) throw StateError('closed');
    if (_offset >= bytes.length) return -1;
    var count = byteCount < chunkSize ? byteCount : chunkSize;
    final remaining = bytes.length - _offset;
    if (count > remaining) count = remaining;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

final class _CollectingSink implements AsyncSink {
  final BytesBuilder _builder = BytesBuilder(copy: false);

  @override
  Future<void> write(Buffer source, int byteCount) async {
    _builder.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}

  Uint8List takeBytes() => _builder.takeBytes();
}

Uint8List _decode(String value) => base64.decode(value);

int _u16(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _u32(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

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

int _localOffsetForName(Uint8List bytes, String name) =>
    _u32(bytes, _centralOffsetForName(bytes, name) + 42);

int _localDataOffset(Uint8List bytes, int localOffset) =>
    localOffset +
    30 +
    _u16(bytes, localOffset + 26) +
    _u16(bytes, localOffset + 28);

Future<Uint8List> _readAll(ZipStreamEntry entry, {int chunkSize = 997}) async {
  final output = Buffer();
  while (true) {
    final count = await entry.read(output, chunkSize);
    if (count == -1) break;
  }
  return output.readByteArray();
}

void main() {
  test('streams ZipCrypto fixture entries across chunk sizes', () async {
    final archive = _decode(zipCryptoFixtureBase64);
    final expected = <String, List<int>>{
      'zc_store.txt': utf8.encode('zipcrypto stored payload' * 20),
      'zc_deflate.txt': utf8.encode('zipcrypto deflated payload ' * 200),
      'plain.txt': utf8.encode('unencrypted sibling'),
      'zc_empty.txt': const <int>[],
    };
    for (final chunkSize in const <int>[1, 7, 17, 16384]) {
      final reader = ZipStreamReader(
        _ChunkedSource(archive, chunkSize: chunkSize),
        password: 'zip-secret',
      );
      try {
        final seen = <String>[];
        while (seen.length < expected.length) {
          final entry = await reader.nextEntry();
          expect(entry, isNotNull, reason: 'chunk $chunkSize');
          seen.add(entry!.name);
          expect(
            entry.isEncrypted,
            entry.name != 'plain.txt',
            reason: 'chunk $chunkSize ${entry.name}',
          );
          if (entry.name == 'zc_store.txt') {
            expect(entry.compressionMethod, 0);
            expect(entry.compression, ZipCompression.store);
            expect(entry.flags & 0x0001, 0x0001);
            expect(entry.compressedSize, 492);
            expect(entry.uncompressedSize, 480);
          } else if (entry.name == 'zc_deflate.txt') {
            expect(entry.compressionMethod, 8);
            expect(entry.compression, ZipCompression.deflate);
            expect(entry.hasDataDescriptor, isTrue);
          }
          final data = await _readAll(
            entry,
            chunkSize: chunkSize == 1 ? 3 : 37,
          );
          expect(
            data,
            expected[entry.name],
            reason: 'chunk $chunkSize ${entry.name}',
          );
          if (entry.name == 'zc_deflate.txt') {
            expect(entry.uncompressedSize, expected[entry.name]!.length);
            expect(entry.compressedSize, isNotNull);
            expect(entry.crc32, isNotNull);
          }
        }
        expect(seen, expected.keys.toList());
        // Next fixture entry uses an empty password and must fail with our password.
        await expectLater(reader.nextEntry(), throwsA(isA<ZipException>()));
      } finally {
        await reader.close();
      }
    }
  });

  test(
    'streams WinZip AES AE-1/AE-2 fixture entries across chunk sizes',
    () async {
      final archive = _decode(winZipAesFixtureBase64);
      final expected = <String, List<int>>{
        'aes128_deflate.txt': utf8.encode('aes 128 deflated payload ' * 200),
        'aes192_store.txt': utf8.encode('aes 192 stored payload' * 1000),
        'aes256_deflate.txt': utf8.encode('aes 256 deflated payload ' * 180),
        'plain.txt': utf8.encode('unencrypted sibling'),
        'aes_empty.txt': const <int>[],
        'aes_ae1_deflate.txt': utf8.encode('aes ae1 deflate payload ' * 100),
        'aes_ae2_store.txt': utf8.encode('aes ae2 store payload' * 40),
      };
      for (final chunkSize in const <int>[1, 7, 17, 16384]) {
        final reader = ZipStreamReader(
          _ChunkedSource(archive, chunkSize: chunkSize),
          password: 'aes-password',
        );
        try {
          final seen = <String>[];
          while (seen.length < expected.length) {
            final entry = await reader.nextEntry();
            expect(entry, isNotNull, reason: 'chunk $chunkSize');
            seen.add(entry!.name);
            expect(
              entry.isEncrypted,
              entry.name != 'plain.txt',
              reason: 'chunk $chunkSize ${entry.name}',
            );
            if (entry.isEncrypted) {
              expect(entry.compressionMethod, 99, reason: entry.name);
              expect(entry.flags & 0x0001, 0x0001, reason: entry.name);
              expect(entry.extra.any((byte) => byte == 0x99), isTrue);
            }
            if (entry.name == 'aes128_deflate.txt') {
              expect(entry.compression, ZipCompression.deflate);
              expect(entry.hasDataDescriptor, isTrue);
            } else if (entry.name == 'aes192_store.txt') {
              expect(entry.compression, ZipCompression.store);
              expect(entry.uncompressedSize, 22000);
            } else if (entry.name == 'aes256_deflate.txt') {
              expect(entry.compression, ZipCompression.deflate);
            }
            final data = await _readAll(
              entry,
              chunkSize: chunkSize == 1 ? 3 : 37,
            );
            expect(
              data,
              expected[entry.name],
              reason: 'chunk $chunkSize ${entry.name}',
            );
            if (entry.name == 'aes128_deflate.txt') {
              expect(entry.uncompressedSize, expected[entry.name]!.length);
              expect(entry.compressedSize, isNotNull);
              expect(entry.crc32, 0);
            } else if (entry.name == 'aes192_store.txt' ||
                entry.name == 'aes_ae1_deflate.txt') {
              expect(entry.crc32, isNotNull);
              expect(entry.crc32, isNot(0));
            } else if (entry.name == 'aes256_deflate.txt' ||
                entry.name == 'aes_ae2_store.txt') {
              expect(entry.crc32, 0);
            }
          }
          expect(seen, expected.keys.toList());
          // Next fixture entry uses an empty password and must fail.
          await expectLater(reader.nextEntry(), throwsA(isA<ZipException>()));
        } finally {
          await reader.close();
        }
      }
    },
  );

  test('stream reader validates passwords and AES CRC semantics', () async {
    final aesArchive = _decode(winZipAesFixtureBase64);
    final missing = ZipStreamReader(_ChunkedSource(aesArchive));
    await expectLater(
      missing.nextEntry(),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Password required for encrypted entry',
        ),
      ),
    );
    await missing.close();

    final wrong = ZipStreamReader(
      _ChunkedSource(aesArchive),
      password: 'wrong-password',
    );
    await expectLater(
      wrong.nextEntry(),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Invalid password',
        ),
      ),
    );
    await wrong.close();

    final zcArchive = _decode(zipCryptoFixtureBase64);
    final zcWrong = ZipStreamReader(
      _ChunkedSource(zcArchive),
      password: 'wrong-password',
    );
    await expectLater(
      zcWrong.nextEntry(),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          'Invalid password',
        ),
      ),
    );
    await zcWrong.close();

    // AE-1 verifies local CRC after HMAC passes.
    final ae1 = Uint8List.fromList(aesArchive);
    final ae1Local = _localOffsetForName(ae1, 'aes192_store.txt');
    final originalCrc = _u32(ae1, ae1Local + 14);
    _putU32(ae1, ae1Local + 14, originalCrc ^ 0x1);
    final ae1Reader = ZipStreamReader(
      _ChunkedSource(ae1),
      password: 'aes-password',
    );
    try {
      await ae1Reader.nextEntry();
      final entry = await ae1Reader.nextEntry();
      expect(entry, isNotNull);
      await expectLater(
        _readAll(entry!),
        throwsA(
          isA<ZipException>().having(
            (e) => e.message,
            'message',
            contains('CRC32 mismatch'),
          ),
        ),
      );
    } finally {
      await ae1Reader.close();
    }

    // AE-2 ignores the local CRC field and relies on HMAC.
    final ae2 = Uint8List.fromList(aesArchive);
    final ae2Local = _localOffsetForName(ae2, 'aes256_deflate.txt');
    _putU32(ae2, ae2Local + 14, 0x12345678);
    final ae2Reader = ZipStreamReader(
      _ChunkedSource(ae2),
      password: 'aes-password',
    );
    try {
      final first = await ae2Reader.nextEntry();
      expect(first, isNotNull);
      await _readAll(first!);
      final second = await ae2Reader.nextEntry();
      expect(second, isNotNull);
      await _readAll(second!);
      final third = await ae2Reader.nextEntry();
      expect(third, isNotNull);
      expect(third!.name, 'aes256_deflate.txt');
      expect(
        await _readAll(third),
        utf8.encode('aes 256 deflated payload ' * 180),
      );
    } finally {
      await ae2Reader.close();
    }
  });

  test('streams ZIP64 encrypted fixture entries', () async {
    final archive = _decode(zip64EncryptedFixtureBase64);
    final reader = ZipStreamReader(
      _ChunkedSource(archive, chunkSize: 13),
      password: 'aes-password',
    );
    try {
      final entry = await reader.nextEntry();
      expect(entry, isNotNull);
      expect(entry!.name, 'aes_zip64_store.txt');
      expect(entry.isZip64, isTrue);
      expect(entry.isEncrypted, isTrue);
      expect(entry.compressionMethod, 99);
      expect(entry.compression, ZipCompression.store);
      expect(
        await _readAll(entry),
        utf8.encode('aes zip64 stored payload ' * 20),
      );
    } finally {
      await reader.close();
    }
  });

  test('streams writer-generated mixed encrypted archives', () async {
    final payload = Uint8List.fromList(
      List<int>.generate(30000, (i) => (i * 13 + i ~/ 11) & 0xFF),
    );
    final sink = _CollectingSink();
    final writer = ZipWriter(sink);
    await writer.addBytes('plain.txt', utf8.encode('plain'));
    await writer.addBytes(
      'aes-known-store.bin',
      payload,
      compression: ZipCompression.store,
      encryption: const ZipEncryptionOptions(password: 'secret'),
    );
    await writer.addBytes(
      'aes-known-deflate.bin',
      payload,
      encryption: const ZipEncryptionOptions(password: 'secret'),
    );
    await writer.addSource(
      'aes-stream-deflate.bin',
      _ChunkedSource(payload, chunkSize: 113),
      encryption: const ZipEncryptionOptions(password: 'secret'),
    );
    await writer.addSource(
      'aes-stream-empty-password.bin',
      _ChunkedSource(utf8.encode('empty password stream')),
      compression: ZipCompression.deflate,
      encryption: const ZipEncryptionOptions(password: ''),
    );
    await writer.addSource(
      '密钥.txt',
      _ChunkedSource(utf8.encode('utf8 stream')),
      encryption: const ZipEncryptionOptions(
        password: '密码-pässwörd',
        encryption: ZipEncryption.winZipAes192,
      ),
    );
    await writer.addDirectory('dir');
    await writer.close();
    final archive = sink.takeBytes();

    Future<void> expectEntry(
      ZipStreamReader reader,
      String name,
      List<int> expected, {
      bool encrypted = false,
    }) async {
      final entry = await reader.nextEntry();
      expect(entry, isNotNull);
      expect(entry!.name, name);
      expect(entry.isEncrypted, encrypted, reason: name);
      expect(await _readAll(entry, chunkSize: 29), expected, reason: name);
    }

    final reader = ZipStreamReader(
      _ChunkedSource(archive, chunkSize: 23),
      password: 'secret',
    );
    try {
      await expectEntry(reader, 'plain.txt', utf8.encode('plain'));
      await expectEntry(
        reader,
        'aes-known-store.bin',
        payload,
        encrypted: true,
      );
      await expectEntry(
        reader,
        'aes-known-deflate.bin',
        payload,
        encrypted: true,
      );
      await expectEntry(
        reader,
        'aes-stream-deflate.bin',
        payload,
        encrypted: true,
      );
      // Next entry uses an empty password.
      await expectLater(reader.nextEntry(), throwsA(isA<ZipException>()));
    } finally {
      await reader.close();
    }

    final emptySink = _CollectingSink();
    final emptyWriter = ZipWriter(emptySink);
    await emptyWriter.addSource(
      'empty.bin',
      _ChunkedSource(utf8.encode('empty password stream')),
      encryption: const ZipEncryptionOptions(password: ''),
    );
    await emptyWriter.close();
    final emptyArchive = emptySink.takeBytes();
    final emptyStream = ZipStreamReader(
      _ChunkedSource(emptyArchive, chunkSize: 5),
      password: '',
    );
    try {
      final entry = await emptyStream.nextEntry();
      expect(entry, isNotNull);
      expect(entry!.isEncrypted, isTrue);
      expect(await _readAll(entry), utf8.encode('empty password stream'));
    } finally {
      await emptyStream.close();
    }

    final utf8Sink = _CollectingSink();
    final utf8Writer = ZipWriter(utf8Sink);
    await utf8Writer.addSource(
      '密钥.txt',
      _ChunkedSource(utf8.encode('utf8 stream')),
      encryption: const ZipEncryptionOptions(
        password: '密码-pässwörd',
        encryption: ZipEncryption.winZipAes192,
      ),
    );
    await utf8Writer.close();
    final utf8Stream = ZipStreamReader(
      _ChunkedSource(utf8Sink.takeBytes(), chunkSize: 7),
      password: '密码-pässwörd',
    );
    try {
      final entry = await utf8Stream.nextEntry();
      expect(entry, isNotNull);
      expect(entry!.isEncrypted, isTrue);
      expect(await _readAll(entry), utf8.encode('utf8 stream'));
    } finally {
      await utf8Stream.close();
    }
  });

  test('defers wrong password failure that passes the AES verifier', () async {
    final archive = _decode(winZipAesFixtureBase64);
    final local = _localOffsetForName(archive, 'aes_verifier_collision.txt');
    final slice = Uint8List.sublistView(archive, local);
    final reader = ZipStreamReader(
      _ChunkedSource(slice, chunkSize: 5),
      password: 'wrong-1013',
    );
    try {
      final entry = await reader.nextEntry();
      expect(entry, isNotNull);
      expect(entry!.name, 'aes_verifier_collision.txt');
      await expectLater(
        _readAll(entry),
        throwsA(
          isA<ZipException>().having(
            (e) => e.message,
            'message',
            'Encrypted entry authentication failed',
          ),
        ),
      );
    } finally {
      await reader.close();
    }
  });

  test('detects tampered encrypted descriptor tags and ciphertext', () async {
    Future<Uint8List> buildArchive() async {
      final sink = _CollectingSink();
      final writer = ZipWriter(sink);
      await writer.addSource(
        'stream.bin',
        _ChunkedSource(utf8.encode('encrypted descriptor payload ' * 100)),
        encryption: const ZipEncryptionOptions(password: 'secret'),
      );
      await writer.addBytes('plain.txt', utf8.encode('plain after'));
      await writer.close();
      return sink.takeBytes();
    }

    // Tampered AES authentication tag at the end of compressed data.
    final tagTampered = await buildArchive();
    final central = _centralOffsetForName(tagTampered, 'stream.bin');
    final compressedSize = _u32(tagTampered, central + 20);
    final local = _localOffsetForName(tagTampered, 'stream.bin');
    final dataStart = _localDataOffset(tagTampered, local);
    tagTampered[dataStart + compressedSize - 1] ^= 0x20;
    final tagReader = ZipStreamReader(
      _ChunkedSource(tagTampered, chunkSize: 3),
      password: 'secret',
    );
    try {
      final entry = await tagReader.nextEntry();
      expect(entry, isNotNull);
      await expectLater(
        _readAll(entry!),
        throwsA(
          isA<ZipException>().having(
            (e) => e.message,
            'message',
            'Encrypted entry authentication failed',
          ),
        ),
      );
    } finally {
      await tagReader.close();
    }

    // Tampered ciphertext must fail decompression/authentication.
    final cipherTampered = await buildArchive();
    final cipherCentral = _centralOffsetForName(cipherTampered, 'stream.bin');
    final cipherCompressedSize = _u32(cipherTampered, cipherCentral + 20);
    final cipherLocal = _localOffsetForName(cipherTampered, 'stream.bin');
    final cipherDataStart = _localDataOffset(cipherTampered, cipherLocal);
    cipherTampered[cipherDataStart + 14 + 5] ^= 0x80;
    final cipherReader = ZipStreamReader(
      _ChunkedSource(cipherTampered, chunkSize: 7),
      password: 'secret',
    );
    try {
      final entry = await cipherReader.nextEntry();
      expect(entry, isNotNull);
      expect(entry!.compressedSize, isNull);
      await expectLater(_readAll(entry), throwsA(isA<ZipException>()));
    } finally {
      await cipherReader.close();
    }
    expect(cipherCompressedSize, greaterThan(24));
  });

  test(
    'partial read then close or nextEntry skips encrypted descriptor verification',
    () async {
      Future<Uint8List> buildArchive({required bool tamperTag}) async {
        final sink = _CollectingSink();
        final writer = ZipWriter(sink);
        await writer.addSource(
          'stream.bin',
          _ChunkedSource(utf8.encode('partial encrypted payload ' * 200)),
          encryption: const ZipEncryptionOptions(password: 'secret'),
        );
        await writer.addBytes('plain.txt', utf8.encode('plain after skip'));
        await writer.close();
        final bytes = sink.takeBytes();
        if (tamperTag) {
          final central = _centralOffsetForName(bytes, 'stream.bin');
          final compressedSize = _u32(bytes, central + 20);
          final local = _localOffsetForName(bytes, 'stream.bin');
          final dataStart = _localDataOffset(bytes, local);
          bytes[dataStart + compressedSize - 1] ^= 0x10;
        }
        return bytes;
      }

      // Partial read then close the entry: tag/descriptor are skipped without
      // verification, and the next entry remains readable.
      final closedArchive = await buildArchive(tamperTag: true);
      final closedReader = ZipStreamReader(
        _ChunkedSource(closedArchive, chunkSize: 11),
        password: 'secret',
      );
      try {
        final secret = await closedReader.nextEntry();
        expect(secret, isNotNull);
        final first = Buffer();
        var firstRead = 0;
        while (firstRead < 7) {
          final count = await secret!.read(first, 7 - firstRead);
          expect(count, greaterThan(0));
          firstRead += count;
        }
        await secret!.close();
        final plain = await closedReader.nextEntry();
        expect(plain, isNotNull);
        expect(plain!.name, 'plain.txt');
        expect(await _readAll(plain), utf8.encode('plain after skip'));
      } finally {
        await closedReader.close();
      }

      // Partial read then nextEntry() skips the rest structurally.
      final skippedArchive = await buildArchive(tamperTag: true);
      final skippedReader = ZipStreamReader(
        _ChunkedSource(skippedArchive, chunkSize: 11),
        password: 'secret',
      );
      try {
        final secret = await skippedReader.nextEntry();
        expect(secret, isNotNull);
        final first = Buffer();
        var firstRead = 0;
        while (firstRead < 7) {
          final count = await secret!.read(first, 7 - firstRead);
          expect(count, greaterThan(0));
          firstRead += count;
        }
        final plain = await skippedReader.nextEntry();
        expect(plain, isNotNull);
        expect(plain!.name, 'plain.txt');
        expect(await _readAll(plain), utf8.encode('plain after skip'));
      } finally {
        await skippedReader.close();
      }
    },
  );

  test('detects tampered AES tag and skips unread encrypted entries', () async {
    // Single encrypted known-size entry with tampered authentication tag.
    final sink = _CollectingSink();
    final writer = ZipWriter(sink);
    await writer.addBytes(
      'secret.bin',
      utf8.encode('secret payload'),
      encryption: const ZipEncryptionOptions(password: 'secret'),
    );
    await writer.close();
    final tampered = sink.takeBytes();
    final central = _centralOffsetForName(tampered, 'secret.bin');
    final compressedSize = _u32(tampered, central + 20);
    final local = _localOffsetForName(tampered, 'secret.bin');
    final dataStart = _localDataOffset(tampered, local);
    tampered[dataStart + compressedSize - 1] ^= 0x40;
    final reader = ZipStreamReader(
      _ChunkedSource(tampered, chunkSize: 3),
      password: 'secret',
    );
    try {
      final entry = await reader.nextEntry();
      expect(entry, isNotNull);
      await expectLater(
        _readAll(entry!),
        throwsA(
          isA<ZipException>().having(
            (e) => e.message,
            'message',
            'Encrypted entry authentication failed',
          ),
        ),
      );
    } finally {
      await reader.close();
    }

    // Skipping unread encrypted descriptor and known-size entries.
    final skipSink = _CollectingSink();
    final skipWriter = ZipWriter(skipSink);
    await skipWriter.addSource(
      'secret-stream.bin',
      _ChunkedSource(utf8.encode('secret stream payload' * 20)),
      encryption: const ZipEncryptionOptions(password: 'secret'),
    );
    await skipWriter.addBytes(
      'secret-known.bin',
      utf8.encode('secret known payload'),
      encryption: const ZipEncryptionOptions(password: 'secret'),
    );
    await skipWriter.addBytes('plain.txt', utf8.encode('plain after secret'));
    await skipWriter.close();
    final skipReader = ZipStreamReader(
      _ChunkedSource(skipSink.takeBytes(), chunkSize: 11),
      password: 'secret',
    );
    try {
      final first = await skipReader.nextEntry();
      expect(first, isNotNull);
      expect(first!.name, 'secret-stream.bin');
      final second = await skipReader.nextEntry();
      expect(second, isNotNull);
      expect(second!.name, 'secret-known.bin');
      final third = await skipReader.nextEntry();
      expect(third, isNotNull);
      expect(third!.name, 'plain.txt');
      expect(await _readAll(third), utf8.encode('plain after secret'));
      expect(await skipReader.nextEntry(), isNull);
    } finally {
      await skipReader.close();
    }
  });
}
