import 'dart:convert';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anfs/zip.dart';
import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart' as anzip;
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';

final class _ProxyFs implements FileSystem {
  _ProxyFs(this.delegate, {this.linkSupported});

  final FileSystem delegate;
  final bool? linkSupported;

  @override
  p.Context get path => delegate.path;
  @override
  bool get supportsRandomAccess => delegate.supportsRandomAccess;
  @override
  bool get supportsLink => linkSupported ?? delegate.supportsLink;
  @override
  Future<Path> canonicalize(Path path) => delegate.canonicalize(path);
  @override
  Future<FileMetadata?> metadataOrNull(Path path, {bool followLinks = true}) =>
      delegate.metadataOrNull(path, followLinks: followLinks);
  @override
  Future<void> createDirectory(Path directory, {bool mustCreate = false}) =>
      delegate.createDirectory(directory, mustCreate: mustCreate);
  @override
  Future<void> createDirectories(Path directory, {bool mustCreate = false}) =>
      delegate.createDirectories(directory, mustCreate: mustCreate);
  @override
  Future<AsyncSink> sink(Path file, {bool mustCreate = false}) =>
      delegate.sink(file, mustCreate: mustCreate);
  @override
  Future<void> delete(Path path, {bool mustExist = false}) =>
      delegate.delete(path, mustExist: mustExist);
  @override
  Future<void> atomicMove(Path source, Path target) =>
      delegate.atomicMove(source, target);
  @override
  Future<FileHandle> openReadOnly(Path file) => delegate.openReadOnly(file);
  @override
  Future<Path> createSymlink(Path source, Path target) =>
      delegate.createSymlink(source, target);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Exposes a Windows path context over a posix memory FileSystem, translating
/// paths at the FileSystem method boundary so Windows-only guards run on any OS.
final class _WindowsStyleFs implements FileSystem {
  _WindowsStyleFs(this.inner);

  final FileSystem inner;
  final p.Context winCtx = p.windows;

  Path _toWin(Path posixPath) {
    final s = posixPath.toString().replaceAll('/', r'\');
    return Path.parse(s, context: winCtx);
  }

  Path _toPosix(Path winPath) {
    final s = winPath.toString().replaceAll(r'\', '/');
    return Path.parse(s, context: inner.path);
  }

  @override
  p.Context get path => winCtx;
  @override
  bool get supportsRandomAccess => inner.supportsRandomAccess;
  @override
  bool get supportsLink => inner.supportsLink;
  @override
  Future<Path> canonicalize(Path path) async =>
      _toWin(await inner.canonicalize(_toPosix(path)));
  @override
  Future<FileMetadata?> metadataOrNull(Path path, {bool followLinks = true}) =>
      inner.metadataOrNull(_toPosix(path), followLinks: followLinks);
  @override
  Future<void> createDirectory(Path directory, {bool mustCreate = false}) =>
      inner.createDirectory(_toPosix(directory), mustCreate: mustCreate);
  @override
  Future<void> createDirectories(Path directory, {bool mustCreate = false}) =>
      inner.createDirectories(_toPosix(directory), mustCreate: mustCreate);
  @override
  Future<AsyncSink> sink(Path file, {bool mustCreate = false}) =>
      inner.sink(_toPosix(file), mustCreate: mustCreate);
  @override
  Future<void> delete(Path path, {bool mustExist = false}) =>
      inner.delete(_toPosix(path), mustExist: mustExist);
  @override
  Future<void> atomicMove(Path source, Path target) =>
      inner.atomicMove(_toPosix(source), _toPosix(target));
  @override
  Future<FileHandle> openReadOnly(Path file) =>
      inner.openReadOnly(_toPosix(file));
  @override
  Future<Path> createSymlink(Path source, Path target) =>
      inner.createSymlink(_toPosix(source), target);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _writeBytes(FileSystem fs, Path path, List<int> bytes) async {
  final list = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  await fs.write(path, (sink) async {
    await sink.write(Buffer()..writeBytes(list), list.length);
  });
}

Future<Uint8List> _readBytes(FileSystem fs, Path path) =>
    fs.read(path, (source) => source.readByteArray());

Future<void> _expectNoTmpFiles(FileSystem fs, Path dir) async {
  if (!await fs.exists(dir)) return;
  final children = await fs.list(dir).toList();
  for (final child in children) {
    expect(
      child.name.contains('.tmp-'),
      isFalse,
      reason: 'leftover ${child.name}',
    );
  }
}

Uint8List _symlinkBytesEntry(String name, List<int> targetBytes) {
  return anzip.ZipEncoder().encodeBytes(<anzip.ZipEntryData>[
    anzip.ZipEntryData.bytes('first.txt', utf8.encode('first content')),
    anzip.ZipEntryData.bytes(
      name,
      targetBytes,
      compression: anzip.ZipCompression.store,
      externalAttributes: 0xA1FF0000,
    ),
  ]);
}

void main() {
  ensureLocationStub();
  late FileSystem fs;
  late Path zipPath;
  late Path destPath;

  setUp(() {
    fs = FileSystem.of(fs_memory.newFileSystemMemory());
    zipPath = Path.parse('/archive.zip', context: fs.path);
    destPath = Path.parse('/out', context: fs.path);
  });

  Future<void> writeZip(List<anzip.ZipEntryData> entries) async {
    await _writeBytes(fs, zipPath, anzip.ZipEncoder().encodeBytes(entries));
  }

  test(
    'extracts files, implicit parents, empty dirs via top-level and extension',
    () async {
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('a/b/c.txt', utf8.encode('nested')),
        anzip.ZipEntryData.directory('empty-dir'),
      ]);
      await extractZip(fs, zipPath, destPath);
      expect(
        await _readBytes(fs, destPath.resolve('a/b/c.txt')),
        utf8.encode('nested'),
      );
      expect(
        (await fs.metadata(
          destPath.resolve('empty-dir'),
          followLinks: false,
        )).isDirectory,
        isTrue,
      );

      final dest2 = destPath.resolve('second');
      await fs.extractZip(zipPath, dest2);
      expect(
        await _readBytes(fs, dest2.resolve('a/b/c.txt')),
        utf8.encode('nested'),
      );
    },
  );

  test('empty archive creates missing destination root', () async {
    await writeZip(const <anzip.ZipEntryData>[]);
    expect(await fs.exists(destPath), isFalse);
    await extractZip(fs, zipPath, destPath);
    expect(
      (await fs.metadata(destPath, followLinks: false)).isDirectory,
      isTrue,
    );
  });

  test('rejects unsafe entry paths before writing anything', () async {
    for (final bad in <String>[
      '../evil.txt',
      '/abs.txt',
      r'\abs.txt',
      'C:/x.txt',
      './',
    ]) {
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('good.txt', utf8.encode('ok')),
        bad == './'
            ? anzip.ZipEntryData.directory('.')
            : anzip.ZipEntryData.bytes(bad, utf8.encode('bad')),
      ]);
      await expectLater(
        extractZip(fs, zipPath, destPath),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(destPath), isFalse, reason: bad);
    }
  });

  test(
    'rejects file/dir collision and non-directory ancestor before writing',
    () async {
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('first.txt', utf8.encode('1')),
        anzip.ZipEntryData.bytes('same', utf8.encode('file')),
        anzip.ZipEntryData.directory('same'),
      ]);
      await expectLater(
        extractZip(fs, zipPath, destPath),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(destPath), isFalse);

      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('first.txt', utf8.encode('1')),
        anzip.ZipEntryData.bytes('a', utf8.encode('file')),
        anzip.ZipEntryData.bytes('a/b.txt', utf8.encode('child')),
      ]);
      await expectLater(
        extractZip(fs, zipPath, destPath),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(destPath), isFalse);
    },
  );

  test('rejects symlink entries by default before writing files', () async {
    await writeZip(<anzip.ZipEntryData>[
      anzip.ZipEntryData.bytes('first.txt', utf8.encode('data')),
      anzip.ZipEntryData.symlink('link', 'first.txt'),
    ]);
    await expectLater(
      extractZip(fs, zipPath, destPath),
      throwsA(isA<ZipException>()),
    );
    expect(await fs.exists(destPath), isFalse);
  });

  test('creates safe relative symlinks when allowSymlinks is true', () async {
    await writeZip(<anzip.ZipEntryData>[
      anzip.ZipEntryData.bytes('top.txt', utf8.encode('top-content')),
      anzip.ZipEntryData.bytes('sub/file.txt', utf8.encode('sub-content')),
      anzip.ZipEntryData.symlink('top_link.txt', 'top.txt'),
      anzip.ZipEntryData.symlink('sub/up_link.txt', '../top.txt'),
      anzip.ZipEntryData.symlink('sub/local_link.txt', 'file.txt'),
      anzip.ZipEntryData.symlink('sub/root_link', '..'),
    ]);
    await extractZip(fs, zipPath, destPath, allowSymlinks: true);

    final topLink = destPath.resolve('top_link.txt');
    final meta = await fs.metadata(topLink, followLinks: false);
    expect(meta.isSymlink, isTrue);
    expect(meta.symlinkTarget!.isAbsolute, isFalse);
    expect(await _readBytes(fs, topLink), utf8.encode('top-content'));
    // Note: fs_shim IDB memory FS stores raw segments and does not collapse
    // '..' segments when resolving link targets, so verify metadata here;
    // '../top.txt' traversal is verified on real POSIX in io_zip_extract_test.
    final upMeta = await fs.metadata(
      destPath.resolve('sub/up_link.txt'),
      followLinks: false,
    );
    expect(upMeta.isSymlink, isTrue);
    expect(
      await _readBytes(fs, destPath.resolve('sub/local_link.txt')),
      utf8.encode('sub-content'),
    );
    expect(
      (await fs.metadata(
        destPath.resolve('sub/root_link'),
        followLinks: false,
      )).isSymlink,
      isTrue,
    );
  });

  test(
    'rejects invalid or escaping symlink targets before writing anything',
    () async {
      final badTargets = <List<int>>[
        utf8.encode('../outside.txt'),
        utf8.encode('a/../../outside.txt'),
        utf8.encode('/etc/passwd'),
        utf8.encode(r'\server\share'),
        utf8.encode(r'C:\Windows\win.ini'),
        utf8.encode('C:drive.txt'),
        utf8.encode(''),
        utf8.encode('a\x00b'),
        <int>[0xFF, 0xFE, 0xFD],
      ];
      for (final target in badTargets) {
        await _writeBytes(fs, zipPath, _symlinkBytesEntry('link', target));
        await expectLater(
          extractZip(fs, zipPath, destPath, allowSymlinks: true),
          throwsA(isA<ZipException>()),
        );
        expect(await fs.exists(destPath), isFalse, reason: '$target');
      }
    },
  );

  test(
    'throws UnsupportedError for symlinks when FS does not support links',
    () async {
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.symlink('link', 'target.txt'),
      ]);
      final proxy = _ProxyFs(fs, linkSupported: false);
      await expectLater(
        extractZip(proxy, zipPath, destPath, allowSymlinks: true),
        throwsA(isA<UnsupportedError>()),
      );
      expect(await fs.exists(destPath), isFalse);
    },
  );

  test(
    'overwrite false preflight rejects existing target before earlier entries',
    () async {
      await fs.createDirectories(destPath);
      await _writeBytes(
        fs,
        destPath.resolve('existing.txt'),
        utf8.encode('old'),
      );
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('brand-new.txt', utf8.encode('new')),
        anzip.ZipEntryData.bytes('existing.txt', utf8.encode('replacement')),
      ]);
      await expectLater(
        extractZip(fs, zipPath, destPath),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(destPath.resolve('brand-new.txt')), isFalse);
      expect(
        await _readBytes(fs, destPath.resolve('existing.txt')),
        utf8.encode('old'),
      );
    },
  );

  test(
    'allows directory over existing real dir and rejects type conflicts',
    () async {
      await fs.createDirectories(destPath.resolve('keep'));
      await _writeBytes(
        fs,
        destPath.resolve('keep/old.txt'),
        utf8.encode('keep-old'),
      );
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.directory('keep'),
        anzip.ZipEntryData.bytes('keep/new.txt', utf8.encode('new-file')),
      ]);
      await extractZip(fs, zipPath, destPath);
      expect(
        await _readBytes(fs, destPath.resolve('keep/old.txt')),
        utf8.encode('keep-old'),
      );
      expect(
        await _readBytes(fs, destPath.resolve('keep/new.txt')),
        utf8.encode('new-file'),
      );

      // Existing directory vs file entry: never deleted even with overwrite true.
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('keep', utf8.encode('file-over-dir')),
      ]);
      await expectLater(
        extractZip(fs, zipPath, destPath, overwrite: true),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('keep/old.txt')),
        utf8.encode('keep-old'),
      );

      // Existing file vs directory entry.
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.directory('keep/old.txt'),
      ]);
      await expectLater(
        extractZip(fs, zipPath, destPath, overwrite: true),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('keep/old.txt')),
        utf8.encode('keep-old'),
      );
    },
  );

  test('overwrite true replaces regular file without temp leftovers', () async {
    await fs.createDirectories(destPath);
    await _writeBytes(fs, destPath.resolve('a.txt'), utf8.encode('old'));
    await writeZip(<anzip.ZipEntryData>[
      anzip.ZipEntryData.bytes('a.txt', utf8.encode('new-content')),
    ]);
    await extractZip(fs, zipPath, destPath, overwrite: true);
    expect(
      await _readBytes(fs, destPath.resolve('a.txt')),
      utf8.encode('new-content'),
    );
    await _expectNoTmpFiles(fs, destPath);
  });

  test(
    'corrupt entry preserves original file and cleans temp, keeps earlier entries',
    () async {
      await fs.createDirectories(destPath);
      await _writeBytes(
        fs,
        destPath.resolve('bad.bin'),
        utf8.encode('ORIGINAL'),
      );
      final encoder = anzip.ZipEncoder();
      final zipBytes = encoder.encodeBytes(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('good.txt', utf8.encode('GOOD')),
        anzip.ZipEntryData.bytes(
          'bad.bin',
          utf8.encode('corrupt-me-unique-payload'),
          compression: anzip.ZipCompression.store,
        ),
      ]);
      // Flip one byte inside stored payload to break CRC32.
      final needle = utf8.encode('corrupt-me-unique-payload');
      var found = -1;
      for (var i = 0; i + needle.length <= zipBytes.length; i++) {
        var match = true;
        for (var j = 0; j < needle.length; j++) {
          if (zipBytes[i + j] != needle[j]) {
            match = false;
            break;
          }
        }
        if (match) {
          found = i;
          break;
        }
      }
      expect(found, greaterThan(0));
      zipBytes[found] ^= 0xFF;
      await _writeBytes(fs, zipPath, zipBytes);

      await expectLater(
        extractZip(fs, zipPath, destPath, overwrite: true),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('bad.bin')),
        utf8.encode('ORIGINAL'),
      );
      expect(
        await _readBytes(fs, destPath.resolve('good.txt')),
        utf8.encode('GOOD'),
      );
      await _expectNoTmpFiles(fs, destPath);
    },
  );

  test(
    'overwrite true replaces target symlink without writing through it',
    () async {
      final victimPath = Path.parse('/victim.txt', context: fs.path);
      await _writeBytes(fs, victimPath, utf8.encode('VICTIM'));
      await fs.createDirectories(destPath);
      await fs.createSymlink(
        destPath.resolve('link'),
        Path.parse('../victim.txt', context: fs.path),
      );
      expect(
        (await fs.metadata(
          destPath.resolve('link'),
          followLinks: false,
        )).isSymlink,
        isTrue,
      );

      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('link', utf8.encode('NEW-FILE')),
      ]);
      await expectLater(
        extractZip(fs, zipPath, destPath),
        throwsA(isA<ZipException>()),
      );
      expect(await _readBytes(fs, victimPath), utf8.encode('VICTIM'));

      await extractZip(fs, zipPath, destPath, overwrite: true);
      final meta = await fs.metadata(
        destPath.resolve('link'),
        followLinks: false,
      );
      expect(meta.isSymlink, isFalse);
      expect(meta.isDirectory, isFalse);
      expect(
        await _readBytes(fs, destPath.resolve('link')),
        utf8.encode('NEW-FILE'),
      );
      expect(await _readBytes(fs, victimPath), utf8.encode('VICTIM'));
    },
  );

  test(
    'rejects existing symlink ancestor and symlink base directory',
    () async {
      final outsideDir = Path.parse('/outside-dir', context: fs.path);
      await fs.createDirectories(outsideDir);
      await fs.createSymlink(
        destPath,
        outsideDir,
      ); // destPath itself is a symlink
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('evil.txt', utf8.encode('evil')),
      ]);
      await expectLater(
        extractZip(fs, zipPath, destPath),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(outsideDir.resolve('evil.txt')), isFalse);

      // Symlink ancestor inside base.
      final base2 = Path.parse('/base2', context: fs.path);
      await fs.createDirectories(base2);
      await fs.createSymlink(base2.resolve('esc'), outsideDir);
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('esc/evil.txt', utf8.encode('evil')),
      ]);
      await expectLater(
        extractZip(fs, zipPath, base2),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(outsideDir.resolve('evil.txt')), isFalse);
    },
  );

  test('validates maxEntries and maxTotalUncompressedBytes', () async {
    await writeZip(<anzip.ZipEntryData>[
      anzip.ZipEntryData.bytes('a.txt', utf8.encode('12345')),
      anzip.ZipEntryData.bytes('b.txt', utf8.encode('67890')),
    ]);
    await extractZip(
      fs,
      zipPath,
      destPath,
      maxEntries: 2,
      maxTotalUncompressedBytes: 10,
    );
    final dest2 = destPath.resolve('d2');
    await expectLater(
      extractZip(fs, zipPath, dest2, maxEntries: 1),
      throwsA(isA<ZipException>()),
    );
    expect(await fs.exists(dest2), isFalse);
    await expectLater(
      extractZip(fs, zipPath, dest2, maxTotalUncompressedBytes: 9),
      throwsA(isA<ZipException>()),
    );
    expect(await fs.exists(dest2), isFalse);
    await expectLater(
      extractZip(fs, zipPath, dest2, maxEntries: -1),
      throwsArgumentError,
    );
    await expectLater(
      extractZip(fs, zipPath, dest2, maxTotalUncompressedBytes: -1),
      throwsArgumentError,
    );
  });

  test(
    'extracts encrypted entries and handles password errors cleanly',
    () async {
      final sinkBuilder = BytesBuilder();
      final writer = anzip.ZipWriter(_ListSink(sinkBuilder));
      await writer.addBytes(
        'aes.txt',
        utf8.encode('aes-secret-content'),
        encryption: const anzip.ZipEncryptionOptions(
          password: 'pw-enc',
          encryption: anzip.ZipEncryption.winZipAes256,
        ),
      );
      await writer.addBytes(
        'zc.txt',
        utf8.encode('zc-secret-content'),
        encryption: const anzip.ZipEncryptionOptions(
          password: 'pw-enc',
          encryption: anzip.ZipEncryption.zipCrypto,
        ),
      );
      await writer.close();
      await _writeBytes(fs, zipPath, sinkBuilder.takeBytes());

      await extractZip(fs, zipPath, destPath, password: 'pw-enc');
      expect(
        await _readBytes(fs, destPath.resolve('aes.txt')),
        utf8.encode('aes-secret-content'),
      );
      expect(
        await _readBytes(fs, destPath.resolve('zc.txt')),
        utf8.encode('zc-secret-content'),
      );

      // Wrong password with pre-existing target + overwrite true keeps original.
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('plain.txt', utf8.encode('plain')),
      ]);
      final sink2 = BytesBuilder();
      final w3 = anzip.ZipWriter(_ListSink(sink2));
      await w3.addBytes(
        'aes.txt',
        utf8.encode('other'),
        encryption: const anzip.ZipEncryptionOptions(password: 'right-pw'),
      );
      await w3.close();
      await _writeBytes(fs, zipPath, sink2.takeBytes());

      await _writeBytes(
        fs,
        destPath.resolve('aes.txt'),
        utf8.encode('KEEP-ME'),
      );
      await expectLater(
        extractZip(
          fs,
          zipPath,
          destPath,
          overwrite: true,
          password: 'wrong-pw',
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('aes.txt')),
        utf8.encode('KEEP-ME'),
      );
      await _expectNoTmpFiles(fs, destPath);
    },
  );

  test(
    'Windows context guards reject case collisions, ADS, reserved names and trailing dots',
    () async {
      final winFs = _WindowsStyleFs(fs);
      final winZip = Path.parse(r'\archive.zip', context: winFs.path);
      final winDest = Path.parse(r'\out', context: winFs.path);

      Future<void> expectWinReject(List<anzip.ZipEntryData> entries) async {
        await _writeBytes(fs, zipPath, anzip.ZipEncoder().encodeBytes(entries));
        await expectLater(
          extractZip(winFs, winZip, winDest),
          throwsA(isA<ZipException>()),
        );
        expect(await fs.exists(destPath), isFalse);
      }

      await expectWinReject(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('A.txt', utf8.encode('1')),
        anzip.ZipEntryData.bytes('a.txt', utf8.encode('2')),
      ]);
      await expectWinReject(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('Dir', utf8.encode('file')),
        anzip.ZipEntryData.bytes('dir/x.txt', utf8.encode('child')),
      ]);
      for (final name in <String>[
        r'dir\a:b.txt',
        'sub/a:b',
        'CON',
        'NUL.txt',
        'COM1',
        'CONIN\$',
        'CONOUT\$.txt',
        'foo.',
        'foo ',
      ]) {
        await expectWinReject(<anzip.ZipEntryData>[
          anzip.ZipEntryData.bytes(
            name.replaceAll(r'\', '/'),
            utf8.encode('x'),
          ),
        ]);
      }

      // POSIX context allows CON and a:b (non-conflicting names).
      await _writeBytes(
        fs,
        zipPath,
        anzip.ZipEncoder().encodeBytes(<anzip.ZipEntryData>[
          anzip.ZipEntryData.bytes('CON', utf8.encode('posix-ok')),
          anzip.ZipEntryData.bytes('sub/a:b', utf8.encode('ads-ok')),
        ]),
      );
      await extractZip(fs, zipPath, destPath);
      expect(
        await _readBytes(fs, destPath.resolve('CON')),
        utf8.encode('posix-ok'),
      );
      expect(
        await _readBytes(fs, destPath.resolve('sub/a:b')),
        utf8.encode('ads-ok'),
      );
    },
  );

  test(
    'rejects unsafe symlink target segments on Windows path context',
    () async {
      final winFs = _WindowsStyleFs(fs);
      final winZip = Path.parse(r'\archive.zip', context: winFs.path);
      final winDest = Path.parse(r'\out', context: winFs.path);
      for (final target in <String>[
        r'a\..\..\outside',
        r'sub\foo ',
        r'sub\CON',
        r'a\b:c',
        r'C:\Windows',
      ]) {
        await _writeBytes(
          fs,
          zipPath,
          anzip.ZipEncoder().encodeBytes(<anzip.ZipEntryData>[
            anzip.ZipEntryData.symlink('link', target),
          ]),
        );
        await expectLater(
          extractZip(winFs, winZip, winDest, allowSymlinks: true),
          throwsA(isA<ZipException>()),
        );
        expect(await fs.exists(destPath), isFalse, reason: target);
      }
    },
  );

  test(
    'symlink overwrite replaces old link without writing through it',
    () async {
      await fs.createDirectories(destPath);
      final victimFile = destPath.resolve('victim_target.txt');
      final newFile = destPath.resolve('new_target.txt');
      await _writeBytes(fs, victimFile, utf8.encode('VICTIM'));
      await _writeBytes(fs, newFile, utf8.encode('NEW-TARGET'));
      await fs.createSymlink(
        destPath.resolve('link'),
        Path.parse('victim_target.txt', context: fs.path),
      );

      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.symlink('link', 'new_target.txt'),
      ]);
      await expectLater(
        extractZip(fs, zipPath, destPath, allowSymlinks: true),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('link')),
        utf8.encode('VICTIM'),
      );

      await extractZip(
        fs,
        zipPath,
        destPath,
        allowSymlinks: true,
        overwrite: true,
      );
      final linkMeta = await fs.metadata(
        destPath.resolve('link'),
        followLinks: false,
      );
      expect(linkMeta.isSymlink, isTrue);
      expect(
        await _readBytes(fs, destPath.resolve('link')),
        utf8.encode('NEW-TARGET'),
      );
      expect(await _readBytes(fs, victimFile), utf8.encode('VICTIM'));
      expect(await _readBytes(fs, newFile), utf8.encode('NEW-TARGET'));
    },
  );
}

final class _ListSink implements AsyncSink {
  _ListSink(this.builder);
  final BytesBuilder builder;
  @override
  Future<void> write(Buffer source, int byteCount) async {
    builder.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  Future<void> flush() async {}
  @override
  Future<void> close() async {}
}
