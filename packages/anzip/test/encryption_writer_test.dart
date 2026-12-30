import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

final class _CollectingSink implements AsyncSink {
  final BytesBuilder _builder = BytesBuilder(copy: false);
  bool closed = false;
  bool failOnWrite = false;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (failOnWrite) throw StateError('sink failed');
    _builder.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {
    closed = true;
  }

  Uint8List takeBytes() => _builder.takeBytes();
}

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.bytes, {this.chunkSize = 7});

  final Uint8List bytes;
  final int chunkSize;
  int _offset = 0;
  bool failAfterFirstRead = false;
  int reads = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    reads++;
    if (failAfterFirstRead && reads > 1) {
      throw StateError('source failed');
    }
    if (_offset >= bytes.length) return -1;
    var count = byteCount < chunkSize ? byteCount : chunkSize;
    final remaining = bytes.length - _offset;
    if (count > remaining) count = remaining;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {}
}

Uint8List _encodeArchive(List<ZipEntryData> entries, {bool zip64 = false}) =>
    ZipEncoder(zip64: zip64).encodeBytes(entries);

bool _containsExtraId(Uint8List extra, int targetId) {
  var offset = 0;
  while (offset + 4 <= extra.length) {
    final id = extra[offset] | (extra[offset + 1] << 8);
    final size = extra[offset + 2] | (extra[offset + 3] << 8);
    if (offset + 4 + size > extra.length) return false;
    if (id == targetId) return true;
    offset += 4 + size;
  }
  return false;
}

void main() {
  test('ZipEncoder writes per-entry ZipCrypto and WinZip AES AE-2', () async {
    final payload = Uint8List.fromList(
      List<int>.generate(5000, (i) => (i * 31 + i ~/ 7) & 0xFF),
    );
    final bytes = _encodeArchive([
      ZipEntryData.bytes('plain.txt', utf8.encode('plain')),
      ZipEntryData.bytes(
        'zipcrypto_store.bin',
        payload,
        compression: ZipCompression.store,
        encryption: const ZipEncryptionOptions(
          password: 'zip-secret',
          encryption: ZipEncryption.zipCrypto,
        ),
      ),
      ZipEntryData.bytes(
        'zipcrypto_deflate.bin',
        payload,
        encryption: const ZipEncryptionOptions(
          password: 'zip-secret',
          encryption: ZipEncryption.zipCrypto,
        ),
      ),
      ZipEntryData.bytes(
        'aes128_store.bin',
        payload,
        compression: ZipCompression.store,
        encryption: const ZipEncryptionOptions(
          password: 'aes-secret',
          encryption: ZipEncryption.winZipAes128,
        ),
      ),
      ZipEntryData.bytes(
        'aes192_deflate.bin',
        payload,
        encryption: const ZipEncryptionOptions(
          password: 'aes-secret',
          encryption: ZipEncryption.winZipAes192,
        ),
      ),
      ZipEntryData.bytes(
        'aes256_store.bin',
        payload,
        compression: ZipCompression.store,
        encryption: const ZipEncryptionOptions(
          password: 'aes-secret',
          encryption: ZipEncryption.winZipAes256,
        ),
      ),
      ZipEntryData.bytes(
        'aes256_deflate.bin',
        payload,
        encryption: const ZipEncryptionOptions(password: 'aes-secret'),
      ),
      ZipEntryData.directory('dir'),
      ZipEntryData.symlink(
        'link.txt',
        'plain.txt',
        encryption: const ZipEncryptionOptions(
          password: 'aes-secret',
          encryption: ZipEncryption.winZipAes128,
        ),
      ),
    ]);

    final reader = await ZipReader.openBytes(bytes);
    try {
      final plain = (await reader.findEntry('plain.txt'))!;
      expect(plain.isEncrypted, isFalse);
      expect(await reader.readBytes(plain), utf8.encode('plain'));

      final zcStore = (await reader.findEntry('zipcrypto_store.bin'))!;
      expect(zcStore.isEncrypted, isTrue);
      expect(zcStore.compressionMethod, 0);
      expect(zcStore.compression, ZipCompression.store);
      expect(zcStore.flags & 0x0001, 0x0001);
      expect(zcStore.extra, isEmpty);
      expect(await reader.readBytes(zcStore, password: 'zip-secret'), payload);
      expect(await reader.readBytes(zcStore, password: 'zip-secret'), payload);
      expect(zcStore.crc32, isNot(0));

      final zcDeflate = (await reader.findEntry('zipcrypto_deflate.bin'))!;
      expect(zcDeflate.isEncrypted, isTrue);
      expect(zcDeflate.compressionMethod, 8);
      expect(zcDeflate.compression, ZipCompression.deflate);
      expect(
        await reader.readBytes(zcDeflate, password: 'zip-secret'),
        payload,
      );

      for (final name in <String>[
        'aes128_store.bin',
        'aes192_deflate.bin',
        'aes256_store.bin',
        'aes256_deflate.bin',
      ]) {
        final entry = (await reader.findEntry(name))!;
        expect(entry.isEncrypted, isTrue, reason: name);
        expect(entry.compressionMethod, 99, reason: name);
        expect(entry.crc32, 0, reason: name);
        expect(_containsExtraId(entry.extra, 0x9901), isTrue, reason: name);
        expect(entry.flags & 0x0001, 0x0001, reason: name);
        expect(await reader.readBytes(entry, password: 'aes-secret'), payload);
        await expectLater(
          reader.readBytes(entry, password: 'wrong'),
          throwsA(isA<ZipException>()),
        );
        await expectLater(
          reader.readBytes(entry),
          throwsA(isA<ZipException>()),
        );
      }
      expect(
        (await reader.findEntry('aes128_store.bin'))!.compression,
        ZipCompression.store,
      );
      expect(
        (await reader.findEntry('aes192_deflate.bin'))!.compression,
        ZipCompression.deflate,
      );

      final directory = (await reader.findEntry('dir/'))!;
      expect(directory.isDirectory, isTrue);
      expect(directory.isEncrypted, isFalse);

      final link = (await reader.findEntry('link.txt'))!;
      expect(link.isSymlink, isTrue);
      expect(link.isEncrypted, isTrue);
      expect(
        await reader.readBytes(link, password: 'aes-secret'),
        utf8.encode('plain.txt'),
      );
    } finally {
      await reader.close();
    }
  });

  test('ZipEncoder supports empty and UTF-8 passwords and ZIP64 AES', () async {
    final bytes = _encodeArchive([
      ZipEntryData.bytes(
        'empty-password.txt',
        utf8.encode('empty password'),
        compression: ZipCompression.store,
        encryption: const ZipEncryptionOptions(password: ''),
      ),
      ZipEntryData.bytes(
        '密钥.txt',
        utf8.encode('utf8 password'),
        encryption: const ZipEncryptionOptions(
          password: '密码-pässwörd',
          encryption: ZipEncryption.winZipAes192,
        ),
      ),
    ]);
    final reader = await ZipReader.openBytes(bytes);
    try {
      expect(
        await reader.readBytes(
          (await reader.findEntry('empty-password.txt'))!,
          password: '',
        ),
        utf8.encode('empty password'),
      );
      await expectLater(
        reader.readBytes((await reader.findEntry('empty-password.txt'))!),
        throwsA(isA<ZipException>()),
      );
      expect(
        await reader.readBytes(
          (await reader.findEntry('密钥.txt'))!,
          password: '密码-pässwörd',
        ),
        utf8.encode('utf8 password'),
      );
      await expectLater(
        reader.readBytes((await reader.findEntry('密钥.txt'))!, password: '密码'),
        throwsA(isA<ZipException>()),
      );
    } finally {
      await reader.close();
    }

    final zip64 = _encodeArchive([
      ZipEntryData.bytes(
        'zip64.txt',
        utf8.encode('zip64 encrypted'),
        encryption: const ZipEncryptionOptions(password: 'secret'),
      ),
    ], zip64: true);
    final zip64Reader = await ZipReader.openBytes(zip64);
    try {
      final entry = (await zip64Reader.findEntry('zip64.txt'))!;
      expect(entry.isZip64, isTrue);
      expect(entry.versionNeeded, 51);
      expect(entry.compressionMethod, 99);
      expect(
        await zip64Reader.readBytes(entry, password: 'secret'),
        utf8.encode('zip64 encrypted'),
      );
    } finally {
      await zip64Reader.close();
    }
  });

  test(
    'ZipWriter encrypts addBytes/addSource/addSymlink with descriptors',
    () async {
      final data = Uint8List.fromList(
        List<int>.generate(20000, (i) => (i * 17 + i ~/ 5) & 0xFF),
      );
      final cases =
          <({String name, ZipEncryptionOptions encryption, String password})>[
            (
              name: 'zipcrypto',
              encryption: const ZipEncryptionOptions(
                password: 'zip-secret',
                encryption: ZipEncryption.zipCrypto,
              ),
              password: 'zip-secret',
            ),
            (
              name: 'aes128',
              encryption: const ZipEncryptionOptions(
                password: 'aes-secret',
                encryption: ZipEncryption.winZipAes128,
              ),
              password: 'aes-secret',
            ),
            (
              name: 'aes192',
              encryption: const ZipEncryptionOptions(
                password: 'aes-secret',
                encryption: ZipEncryption.winZipAes192,
              ),
              password: 'aes-secret',
            ),
            (
              name: 'aes256',
              encryption: const ZipEncryptionOptions(
                password: 'aes-secret',
                encryption: ZipEncryption.winZipAes256,
              ),
              password: 'aes-secret',
            ),
          ];

      for (final testCase in cases) {
        for (final compression in const <ZipCompression>[
          ZipCompression.store,
          ZipCompression.deflate,
        ]) {
          final sink = _CollectingSink();
          final writer = ZipWriter(sink);
          await writer.addBytes(
            'bytes-${testCase.name}-${compression.name}.bin',
            data,
            compression: compression,
            encryption: testCase.encryption,
            extra: const <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB],
          );
          if (compression == ZipCompression.deflate) {
            await writer.addSource(
              'source-${testCase.name}-${compression.name}.bin',
              _ChunkedSource(data, chunkSize: 97),
              compression: compression,
              encryption: testCase.encryption,
            );
          }
          await writer.addSymlink(
            'link-${testCase.name}-${compression.name}',
            'bytes-${testCase.name}-${compression.name}.bin',
            encryption: testCase.encryption,
          );
          await writer.addBytes(
            'plain-${testCase.name}.txt',
            utf8.encode('plain'),
          );
          await writer.addDirectory('dir');
          await writer.close();

          final bytes = sink.takeBytes();
          final reader = await ZipReader.openBytes(bytes);
          try {
            for (final prefix in <String>[
              'bytes',
              if (compression == ZipCompression.deflate) 'source',
            ]) {
              final name = '$prefix-${testCase.name}-${compression.name}.bin';
              final entry = (await reader.findEntry(name))!;
              expect(entry.isEncrypted, isTrue, reason: name);
              expect(entry.flags & 0x0008, prefix == 'source' ? 0x0008 : 0);
              expect(
                entry.compressionMethod,
                testCase.name == 'zipcrypto' ? compression.method : 99,
                reason: name,
              );
              expect(entry.compression, compression, reason: name);
              expect(
                await reader.readBytes(entry, password: testCase.password),
                data,
                reason: name,
              );
            }
            final link = (await reader.findEntry(
              'link-${testCase.name}-${compression.name}',
            ))!;
            expect(link.isEncrypted, isTrue);
            expect(
              await reader.readBytes(link, password: testCase.password),
              utf8.encode('bytes-${testCase.name}-${compression.name}.bin'),
            );
            expect(
              await reader.readBytes(
                (await reader.findEntry('plain-${testCase.name}.txt'))!,
              ),
              utf8.encode('plain'),
            );
            expect((await reader.findEntry('dir/'))!.isEncrypted, isFalse);
          } finally {
            await reader.close();
          }

          // Stream reader must agree for descriptor entries and known-size entries.
          final streamReader = ZipStreamReader(
            _ChunkedSource(bytes, chunkSize: 19),
            password: testCase.password,
          );
          try {
            var count = 0;
            while (true) {
              final entry = await streamReader.nextEntry();
              if (entry == null) break;
              count++;
              final out = Buffer();
              while (true) {
                final n = await entry.read(out, 37);
                if (n == -1) break;
              }
              final decoded = out.readByteArray();
              if (entry.name.startsWith('bytes-') ||
                  entry.name.startsWith('source-')) {
                expect(decoded, data, reason: entry.name);
              } else if (entry.name.startsWith('link-')) {
                expect(
                  decoded,
                  utf8.encode('bytes-${testCase.name}-${compression.name}.bin'),
                );
              }
            }
            expect(count, compression == ZipCompression.deflate ? 5 : 4);
          } finally {
            await streamReader.close();
          }
        }
      }
    },
  );

  test('ZipWriter writes ZIP64 encrypted entries with descriptors', () async {
    final payload = Uint8List.fromList(
      List<int>.generate(4096, (i) => (i * 19 + i ~/ 3) & 0xFF),
    );
    final sink = _CollectingSink();
    final writer = ZipWriter(sink, zip64: true);
    await writer.addBytes(
      'aes64-known.bin',
      payload,
      encryption: const ZipEncryptionOptions(password: 'shared-secret'),
    );
    await writer.addSource(
      'aes64-stream.bin',
      _ChunkedSource(payload, chunkSize: 61),
      encryption: const ZipEncryptionOptions(password: 'shared-secret'),
    );
    await writer.addBytes(
      'zc64-known.bin',
      payload,
      compression: ZipCompression.store,
      encryption: const ZipEncryptionOptions(
        password: 'shared-secret',
        encryption: ZipEncryption.zipCrypto,
      ),
    );
    await writer.close();
    final bytes = sink.takeBytes();

    final reader = await ZipReader.openBytes(bytes);
    try {
      expect(reader.isZip64, isTrue);
      for (final name in const <String>[
        'aes64-known.bin',
        'aes64-stream.bin',
        'zc64-known.bin',
      ]) {
        final entry = (await reader.findEntry(name))!;
        expect(entry.isZip64, isTrue, reason: name);
        expect(entry.isEncrypted, isTrue, reason: name);
        expect(
          await reader.readBytes(entry, password: 'shared-secret'),
          payload,
          reason: name,
        );
      }
      expect((await reader.findEntry('aes64-known.bin'))!.versionNeeded, 51);
    } finally {
      await reader.close();
    }

    final streamReader = ZipStreamReader(
      _ChunkedSource(bytes, chunkSize: 29),
      password: 'shared-secret',
    );
    try {
      final names = <String>[];
      while (true) {
        final entry = await streamReader.nextEntry();
        if (entry == null) break;
        names.add(entry.name);
        expect(entry.isZip64, isTrue, reason: entry.name);
        final out = Buffer();
        while (await entry.read(out, 71) != -1) {}
        expect(out.readByteArray(), payload, reason: entry.name);
      }
      expect(names, ['aes64-known.bin', 'aes64-stream.bin', 'zc64-known.bin']);
    } finally {
      await streamReader.close();
    }
  });

  test(
    'ZipWriter supports empty and UTF-8 passwords with streaming descriptors',
    () async {
      final sink = _CollectingSink();
      final writer = ZipWriter(sink);
      await writer.addSource(
        'empty.txt',
        _ChunkedSource(utf8.encode('empty password stream')),
        compression: ZipCompression.deflate,
        encryption: const ZipEncryptionOptions(password: ''),
      );
      await writer.addSource(
        'empty-store.txt',
        _ChunkedSource(utf8.encode('empty password stored stream')),
        compression: ZipCompression.store,
        encryption: const ZipEncryptionOptions(password: ''),
      );
      await writer.addSource(
        '密钥.txt',
        _ChunkedSource(utf8.encode('utf8 stream')),
        encryption: const ZipEncryptionOptions(
          password: '密码-pässwörd',
          encryption: ZipEncryption.winZipAes256,
        ),
      );
      await writer.close();
      final bytes = sink.takeBytes();

      final reader = await ZipReader.openBytes(bytes);
      try {
        expect(
          await reader.readBytes(
            (await reader.findEntry('empty.txt'))!,
            password: '',
          ),
          utf8.encode('empty password stream'),
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('empty-store.txt'))!,
            password: '',
          ),
          utf8.encode('empty password stored stream'),
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('密钥.txt'))!,
            password: '密码-pässwörd',
          ),
          utf8.encode('utf8 stream'),
        );
      } finally {
        await reader.close();
      }

      final streamReader = ZipStreamReader(
        _ChunkedSource(bytes, chunkSize: 5),
        password: '',
      );
      try {
        final empty = await streamReader.nextEntry();
        expect(empty, isNotNull);
        expect(empty!.isEncrypted, isTrue);
        final out = Buffer();
        while (await empty.read(out, 3) != -1) {}
        expect(out.readByteArray(), utf8.encode('empty password stream'));
        final storeEntry = await streamReader.nextEntry();
        expect(storeEntry, isNotNull);
        expect(storeEntry!.name, 'empty-store.txt');
        expect(storeEntry.hasDataDescriptor, isTrue);
        final storeOut = Buffer();
        while (await storeEntry.read(storeOut, 3) != -1) {}
        expect(
          storeOut.readByteArray(),
          utf8.encode('empty password stored stream'),
        );
        // Next entry uses a different password, so password '' fails it.
        await expectLater(
          streamReader.nextEntry(),
          throwsA(isA<ZipException>()),
        );
      } finally {
        await streamReader.close();
      }
    },
  );

  test(
    'writer rejects AES extra conflicts and propagates source failures',
    () async {
      const aesExtra = <int>[0x01, 0x99, 0x07, 0x00, 2, 0, 0x41, 0x45, 3, 0, 0];
      final sink = _CollectingSink();
      final writer = ZipWriter(sink);
      expect(
        () => writer.addBytes(
          'conflict.txt',
          utf8.encode('x'),
          extra: aesExtra,
          encryption: const ZipEncryptionOptions(password: 'secret'),
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => writer.addSource(
          'conflict-source.txt',
          _ChunkedSource(utf8.encode('x')),
          extra: aesExtra,
          encryption: const ZipEncryptionOptions(password: 'secret'),
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => writer.addSymlink(
          'conflict-link',
          'target',
          extra: aesExtra,
          encryption: const ZipEncryptionOptions(password: 'secret'),
        ),
        throwsA(isA<ArgumentError>()),
      );
      await writer.close();

      final failingSink = _CollectingSink();
      final failingWriter = ZipWriter(failingSink);
      final failingSource = _ChunkedSource(
        Uint8List.fromList(List<int>.filled(1000, 1)),
        chunkSize: 100,
      )..failAfterFirstRead = true;
      await expectLater(
        failingWriter.addSource(
          'failed.bin',
          failingSource,
          encryption: const ZipEncryptionOptions(password: 'secret'),
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        failingWriter.addBytes('after.txt', const <int>[1]),
        throwsStateError,
      );
      await expectLater(failingWriter.close(), throwsA(isA<StateError>()));
      expect(failingSink.closed, isTrue);
    },
  );
}
