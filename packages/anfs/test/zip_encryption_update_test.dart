import 'dart:convert';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anfs/zip.dart';
import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart' as anzip;
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:fs_shim/fs_shim.dart' as fs_shim;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';

Future<void> _writeBytes(FileSystem fs, Path path, Uint8List bytes) async {
  await fs.write(path, (sink) async {
    final buffer = Buffer()..writeBytes(bytes);
    await sink.write(buffer, bytes.length);
  });
}

int _countExtraId(Uint8List extra, int targetId) {
  var offset = 0;
  var count = 0;
  while (offset + 4 <= extra.length) {
    final id = extra[offset] | (extra[offset + 1] << 8);
    final size = extra[offset + 2] | (extra[offset + 3] << 8);
    if (offset + 4 + size > extra.length) return count;
    if (id == targetId) count++;
    offset += 4 + size;
  }
  return count;
}

void main() {
  ensureLocationStub();
  late fs_shim.FileSystem memory;
  late FileSystem fs;
  late Path zipPath;

  Path hostPath(String value) => Path.parse(value, context: fs.path);

  Uint8List encryptedSource() =>
      anzip.ZipEncoder(comment: 'old comment').encodeBytes([
        anzip.ZipEntryData.bytes('plain.txt', utf8.encode('plain source')),
        anzip.ZipEntryData.bytes(
          'aes.txt',
          utf8.encode('aes source content'),
          extra: const <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB],
          encryption: const anzip.ZipEncryptionOptions(
            password: 'old-secret',
            encryption: anzip.ZipEncryption.winZipAes256,
          ),
        ),
        anzip.ZipEntryData.bytes(
          'zipcrypto.txt',
          utf8.encode('zipcrypto source content'),
          compression: anzip.ZipCompression.store,
          encryption: const anzip.ZipEncryptionOptions(
            password: 'old-secret',
            encryption: anzip.ZipEncryption.zipCrypto,
          ),
        ),
        anzip.ZipEntryData.directory('dir'),
      ]);

  setUp(() async {
    memory = fs_memory.newFileSystemMemory();
    fs = FileSystem.of(memory);
    zipPath = hostPath('/archive.zip');
  });

  test(
    'updateZip re-encrypts with per-entry options and new source password',
    () async {
      await _writeBytes(fs, zipPath, encryptedSource());
      const target = ZipEncryptionOptions(
        password: 'new-secret',
        encryption: ZipEncryption.winZipAes256,
      );
      await updateZip(fs, zipPath, (rewriter) async {
        await rewriter.copyAll(encryption: target);
        await rewriter.addBytes(
          'added-secret.txt',
          utf8.encode('added secret'),
          encryption: target,
        );
        await rewriter.addBytes('added-plain.txt', utf8.encode('added plain'));
      }, sourcePassword: 'old-secret');

      final reader = await openZipReader(fs, zipPath);
      try {
        expect(reader.comment, 'old comment');
        final aes = (await reader.findEntry('aes.txt'))!;
        expect(aes.isEncrypted, isTrue);
        expect(_countExtraId(aes.extra, 0x9901), 1);
        expect(
          await reader.readBytes(aes, password: 'new-secret'),
          utf8.encode('aes source content'),
        );
        await expectLater(
          reader.readBytes(aes, password: 'old-secret'),
          throwsA(isA<anzip.ZipException>()),
        );
        final zipcrypto = (await reader.findEntry('zipcrypto.txt'))!;
        expect(zipcrypto.isEncrypted, isTrue);
        expect(
          await reader.readBytes(zipcrypto, password: 'new-secret'),
          utf8.encode('zipcrypto source content'),
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('added-secret.txt'))!,
            password: 'new-secret',
          ),
          utf8.encode('added secret'),
        );
        expect(
          await reader.readBytes((await reader.findEntry('added-plain.txt'))!),
          utf8.encode('added plain'),
        );
        expect((await reader.findEntry('dir/'))!.isEncrypted, isFalse);
        expect((await reader.findEntry('dir/'))!.isDirectory, isTrue);
      } finally {
        await reader.close();
      }

      // ZipFileSystem can read the updated encrypted archive.
      final zipFs = await openZip(fs, zipPath, password: 'new-secret');
      try {
        final text = await zipFs.read(
          Path.parse('/aes.txt', context: zipFs.path),
          (source) => source.readString(),
        );
        expect(text, 'aes source content');
      } finally {
        await zipFs.close();
      }
    },
  );

  test(
    'updateZip removes encryption when output encryption is omitted',
    () async {
      await _writeBytes(fs, zipPath, encryptedSource());
      await updateZip(fs, zipPath, (rewriter) async {
        await rewriter.copyAll();
        await rewriter.addBytes('plain-added.txt', utf8.encode('plain added'));
      }, sourcePassword: 'old-secret');

      final reader = await openZipReader(fs, zipPath);
      try {
        for (final name in <String>[
          'plain.txt',
          'aes.txt',
          'zipcrypto.txt',
          'dir/',
          'plain-added.txt',
        ]) {
          final entry = (await reader.findEntry(name))!;
          expect(entry.isEncrypted, isFalse, reason: name);
          expect(_countExtraId(entry.extra, 0x9901), 0, reason: name);
        }
        expect(
          await reader.readBytes((await reader.findEntry('aes.txt'))!),
          utf8.encode('aes source content'),
        );
        expect(
          await reader.readBytes((await reader.findEntry('zipcrypto.txt'))!),
          utf8.encode('zipcrypto source content'),
        );
        expect(
          await reader.readBytes((await reader.findEntry('plain-added.txt'))!),
          utf8.encode('plain added'),
        );
      } finally {
        await reader.close();
      }
    },
  );

  test('updateZip supports mixed per-entry output encryption', () async {
    await _writeBytes(fs, zipPath, encryptedSource());
    const target = ZipEncryptionOptions(
      password: 'mixed-secret',
      encryption: ZipEncryption.winZipAes128,
    );
    await updateZip(fs, zipPath, (rewriter) async {
      await rewriter.copyAll(
        where: (entry) => entry.name == 'aes.txt',
        encryption: target,
      );
      await rewriter.copyAll(where: (entry) => entry.name != 'aes.txt');
      await rewriter.addBytes(
        'private.txt',
        utf8.encode('private'),
        encryption: target,
      );
      await rewriter.addBytes('public.txt', utf8.encode('public'));
    }, sourcePassword: 'old-secret');

    final reader = await openZipReader(fs, zipPath);
    try {
      expect((await reader.findEntry('aes.txt'))!.isEncrypted, isTrue);
      expect((await reader.findEntry('private.txt'))!.isEncrypted, isTrue);
      expect((await reader.findEntry('zipcrypto.txt'))!.isEncrypted, isFalse);
      expect((await reader.findEntry('public.txt'))!.isEncrypted, isFalse);
      expect(
        await reader.readBytes(
          (await reader.findEntry('aes.txt'))!,
          password: 'mixed-secret',
        ),
        utf8.encode('aes source content'),
      );
      expect(
        await reader.readBytes(
          (await reader.findEntry('private.txt'))!,
          password: 'mixed-secret',
        ),
        utf8.encode('private'),
      );
      expect(
        await reader.readBytes((await reader.findEntry('zipcrypto.txt'))!),
        utf8.encode('zipcrypto source content'),
      );
      expect(
        await reader.readBytes((await reader.findEntry('public.txt'))!),
        utf8.encode('public'),
      );
    } finally {
      await reader.close();
    }
  });

  test(
    'updateZip missing or wrong source password leaves archive unchanged',
    () async {
      final original = encryptedSource();
      await _writeBytes(fs, zipPath, original);

      await expectLater(
        updateZip(fs, zipPath, (rewriter) async {
          await rewriter.copyAll();
        }),
        throwsA(isA<anzip.ZipException>()),
      );
      await expectLater(
        updateZip(fs, zipPath, (rewriter) async {
          await rewriter.copyAll();
        }, sourcePassword: 'wrong-password'),
        throwsA(isA<anzip.ZipException>()),
      );

      final reader = await openZipReader(fs, zipPath);
      try {
        expect(
          await reader.readBytes(
            (await reader.findEntry('aes.txt'))!,
            password: 'old-secret',
          ),
          utf8.encode('aes source content'),
        );
      } finally {
        await reader.close();
      }
      // No temporary archive files remain.
      final paths = await fs.list(hostPath('/')).toList();
      expect(
        paths.map((path) => path.name).where((name) => name.contains('.tmp-')),
        isEmpty,
      );
    },
  );
}
