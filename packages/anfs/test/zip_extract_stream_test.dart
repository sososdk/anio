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

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.bytes, {this.chunkSize = 7});

  final Uint8List bytes;
  final int chunkSize;
  int _offset = 0;
  int closeCount = 0;
  int? failAfterBytes;
  Object? closeError;

  bool get closed => closeCount > 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (closed) throw StateError('closed');
    if (failAfterBytes != null && _offset >= failAfterBytes!) {
      throw StateError('source failed');
    }
    if (_offset >= bytes.length) return -1;
    var count = byteCount < chunkSize ? byteCount : chunkSize;
    final remaining = bytes.length - _offset;
    if (count > remaining) count = remaining;
    if (failAfterBytes != null) {
      final allowed = failAfterBytes! - _offset;
      if (allowed <= 0) throw StateError('source failed');
      if (count > allowed) count = allowed;
    }
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {
    closeCount++;
    final error = closeError;
    if (error != null) throw error;
  }
}

final class _BytesSink implements AsyncSink {
  final BytesBuilder _builder = BytesBuilder(copy: false);

  @override
  Future<void> write(Buffer source, int byteCount) async {
    _builder.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}

  Uint8List bytes() => _builder.toBytes();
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FailingMoveFs implements FileSystem {
  _FailingMoveFs(this.delegate);

  final FileSystem delegate;

  @override
  p.Context get path => delegate.path;
  @override
  bool get supportsRandomAccess => delegate.supportsRandomAccess;
  @override
  bool get supportsLink => delegate.supportsLink;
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
  Future<void> atomicMove(Path source, Path target) async {
    // Mirror FsShimFileSystem.atomicMove: an existing target is deleted before
    // the rename that then fails.
    final meta = await delegate.metadataOrNull(target, followLinks: false);
    if (meta != null) await delegate.delete(target);
    throw StateError('move failed');
  }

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

Uint8List _encode(List<anzip.ZipEntryData> entries) =>
    anzip.ZipEncoder().encodeBytes(entries);

Future<Uint8List> _streamedArchive(
  Future<void> Function(anzip.ZipWriter writer) fill, {
  bool zip64 = false,
}) async {
  final sink = _BytesSink();
  final writer = anzip.ZipWriter(sink, zip64: zip64);
  await fill(writer);
  await writer.close();
  return sink.bytes();
}

int _findSignature(Uint8List bytes, int signature, {int from = 0}) {
  for (var i = from; i + 4 <= bytes.length; i++) {
    final value =
        bytes[i] |
        (bytes[i + 1] << 8) |
        (bytes[i + 2] << 16) |
        (bytes[i + 3] << 24);
    if (value == signature) return i;
  }
  return -1;
}

Uint8List _rawLocalArchive({
  required String name,
  required List<int> data,
  required int flags,
  required int method,
  bool signedDescriptor = false,
  int crc32 = 0,
}) {
  final nameBytes = utf8.encode(name);
  final builder = BytesBuilder(copy: false);
  void u16(int value) {
    builder.addByte(value & 0xFF);
    builder.addByte((value >>> 8) & 0xFF);
  }

  void u32(int value) {
    u16(value & 0xFFFF);
    u16((value >>> 16) & 0xFFFF);
  }

  u32(0x04034B50);
  u16(20);
  u16(flags);
  u16(method);
  u16(0);
  u16(0);
  u32(0);
  u32(0);
  u32(0);
  u16(nameBytes.length);
  u16(0);
  builder.add(nameBytes);
  builder.add(data);
  if (signedDescriptor) u32(0x08074B50);
  u32(crc32);
  u32(data.length);
  u32(data.length);
  return builder.toBytes();
}

void main() {
  ensureLocationStub();
  late FileSystem fs;
  late Path destPath;

  setUp(() {
    fs = FileSystem.of(fs_memory.newFileSystemMemory());
    destPath = Path.parse('/out', context: fs.path);
  });

  test(
    'extracts known-size files, dirs, implicit parents and empty archive',
    () async {
      final archive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('a/b/c.txt', utf8.encode('nested')),
        anzip.ZipEntryData.bytes(
          'store.bin',
          List<int>.generate(5000, (i) => i & 0xFF),
          compression: anzip.ZipCompression.store,
        ),
        anzip.ZipEntryData.directory('empty-dir'),
      ]);
      for (final chunkSize in <int>[1, 7, 4096]) {
        final dest = destPath.resolve('run$chunkSize');
        final source = _ChunkedSource(archive, chunkSize: chunkSize);
        await extractZipStream(fs, source, dest);
        expect(
          await _readBytes(fs, dest.resolve('a/b/c.txt')),
          utf8.encode('nested'),
        );
        expect(
          await _readBytes(fs, dest.resolve('store.bin')),
          List<int>.generate(5000, (i) => i & 0xFF),
        );
        expect(
          (await fs.metadata(
            dest.resolve('empty-dir'),
            followLinks: false,
          )).isDirectory,
          isTrue,
        );
        expect(source.closed, isTrue);
        expect(source.closeCount, 1);
        await _expectNoTmpFiles(fs, dest);
      }

      final emptyDest = destPath.resolve('empty-out');
      await fs.extractZipStream(_ChunkedSource(Uint8List(0)), emptyDest);
      expect(
        (await fs.metadata(emptyDest, followLinks: false)).isDirectory,
        isTrue,
      );
    },
  );

  test(
    'extracts Store and Deflate data-descriptor entries including ZIP64',
    () async {
      final storePayload = Uint8List.fromList(
        List<int>.generate(40000, (i) => (i * 31 + 7) & 0xFF),
      );
      final deflatePayload = utf8.encode('deflate descriptor content ' * 200);
      for (final zip64 in <bool>[false, true]) {
        final archive = await _streamedArchive(zip64: zip64, (writer) async {
          await writer.addSource(
            'store.bin',
            _ChunkedSource(storePayload, chunkSize: 31),
            compression: anzip.ZipCompression.store,
          );
          await writer.addSource(
            'deflate.txt',
            _ChunkedSource(deflatePayload, chunkSize: 11),
            compression: anzip.ZipCompression.deflate,
          );
          await writer.addBytes('tail.txt', utf8.encode('after'));
        });
        final dest = destPath.resolve(zip64 ? 'desc-z64' : 'desc-plain');
        await extractZipStream(
          fs,
          _ChunkedSource(archive, chunkSize: 17),
          dest,
        );
        expect(await _readBytes(fs, dest.resolve('store.bin')), storePayload);
        expect(
          await _readBytes(fs, dest.resolve('deflate.txt')),
          deflatePayload,
        );
        expect(
          await _readBytes(fs, dest.resolve('tail.txt')),
          utf8.encode('after'),
        );
        await _expectNoTmpFiles(fs, dest);
      }
    },
  );

  test(
    'extracts encrypted entries and protects existing targets on password failure',
    () async {
      final archive = await _streamedArchive((writer) async {
        await writer.addBytes(
          'aes.txt',
          utf8.encode('aes-secret-content'),
          encryption: const anzip.ZipEncryptionOptions(password: 'pw-enc'),
        );
        await writer.addBytes(
          'zc.txt',
          utf8.encode('zc-secret-content'),
          encryption: const anzip.ZipEncryptionOptions(
            password: 'pw-enc',
            encryption: anzip.ZipEncryption.zipCrypto,
          ),
        );
      });
      await extractZipStream(
        fs,
        _ChunkedSource(archive, chunkSize: 5),
        destPath,
        password: 'pw-enc',
      );
      expect(
        await _readBytes(fs, destPath.resolve('aes.txt')),
        utf8.encode('aes-secret-content'),
      );
      expect(
        await _readBytes(fs, destPath.resolve('zc.txt')),
        utf8.encode('zc-secret-content'),
      );

      final dest2 = destPath.resolve('wrong');
      await fs.createDirectories(dest2);
      await _writeBytes(fs, dest2.resolve('aes.txt'), utf8.encode('KEEP-ME'));
      final source = _ChunkedSource(archive, chunkSize: 5);
      await expectLater(
        extractZipStream(
          fs,
          source,
          dest2,
          overwrite: true,
          password: 'wrong-pw',
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, dest2.resolve('aes.txt')),
        utf8.encode('KEEP-ME'),
      );
      expect(source.closed, isTrue);
      await _expectNoTmpFiles(fs, dest2);
    },
  );

  test(
    'corrupt entry preserves existing target, cleans temp and keeps earlier entries',
    () async {
      final archive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('good.txt', utf8.encode('GOOD')),
        anzip.ZipEntryData.bytes(
          'bad.bin',
          utf8.encode('corrupt-me-unique-payload'),
          compression: anzip.ZipCompression.store,
        ),
      ]);
      final needle = utf8.encode('corrupt-me-unique-payload');
      final found = _findBytes(archive, needle);
      expect(found, greaterThan(0));
      archive[found] ^= 0xFF;

      await fs.createDirectories(destPath);
      await _writeBytes(
        fs,
        destPath.resolve('bad.bin'),
        utf8.encode('ORIGINAL'),
      );
      final source = _ChunkedSource(archive, chunkSize: 3);
      await expectLater(
        extractZipStream(fs, source, destPath, overwrite: true),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('good.txt')),
        utf8.encode('GOOD'),
      );
      expect(
        await _readBytes(fs, destPath.resolve('bad.bin')),
        utf8.encode('ORIGINAL'),
      );
      expect(source.closed, isTrue);
      await _expectNoTmpFiles(fs, destPath);
    },
  );

  test(
    'rejects unsafe paths per entry and rejects conflicts incrementally',
    () async {
      final firstBad = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('../evil.txt', utf8.encode('bad')),
      ]);
      await expectLater(
        extractZipStream(
          fs,
          _ChunkedSource(firstBad),
          destPath.resolve('bad-first'),
        ),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(destPath.resolve('bad-first')), isFalse);

      final laterBad = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('good.txt', utf8.encode('ok')),
        anzip.ZipEntryData.bytes('/abs.txt', utf8.encode('bad')),
      ]);
      await expectLater(
        extractZipStream(fs, _ChunkedSource(laterBad), destPath),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('good.txt')),
        utf8.encode('ok'),
      );
      expect(await fs.exists(destPath.resolve('abs.txt')), isFalse);
      await _expectNoTmpFiles(fs, destPath);

      final duplicate = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('same.txt', utf8.encode('first')),
        anzip.ZipEntryData.bytes('./same.txt', utf8.encode('second')),
      ]);
      await expectLater(
        extractZipStream(
          fs,
          _ChunkedSource(duplicate),
          destPath.resolve('dup'),
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('dup/same.txt')),
        utf8.encode('first'),
      );

      final fileDir = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('a', utf8.encode('file')),
        anzip.ZipEntryData.directory('a'),
      ]);
      await expectLater(
        extractZipStream(fs, _ChunkedSource(fileDir), destPath.resolve('fd')),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('fd/a')),
        utf8.encode('file'),
      );

      final ancestor = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('a/b.txt', utf8.encode('child')),
        anzip.ZipEntryData.bytes('a', utf8.encode('file')),
      ]);
      await expectLater(
        extractZipStream(fs, _ChunkedSource(ancestor), destPath.resolve('anc')),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('anc/a/b.txt')),
        utf8.encode('child'),
      );

      final duplicateDirs = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.directory('d'),
        anzip.ZipEntryData.directory('./d'),
        anzip.ZipEntryData.bytes('d/f.txt', utf8.encode('inside')),
      ]);
      final dirDest = destPath.resolve('dirs');
      await extractZipStream(fs, _ChunkedSource(duplicateDirs), dirDest);
      expect(
        await _readBytes(fs, dirDest.resolve('d/f.txt')),
        utf8.encode('inside'),
      );
    },
  );

  test(
    'treats symlink entries as regular files and never creates links',
    () async {
      final archive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('target.txt', utf8.encode('target body')),
        anzip.ZipEntryData.symlink('link.txt', 'target.txt'),
      ]);
      await extractZipStream(fs, _ChunkedSource(archive), destPath);
      final linkMeta = await fs.metadata(
        destPath.resolve('link.txt'),
        followLinks: false,
      );
      expect(linkMeta.isSymlink, isFalse);
      expect(linkMeta.isDirectory, isFalse);
      expect(
        await _readBytes(fs, destPath.resolve('link.txt')),
        utf8.encode('target.txt'),
      );
    },
  );

  test(
    'enforces existing target, overwrite, type conflicts and symlink safety',
    () async {
      await fs.createDirectories(destPath);
      await _writeBytes(
        fs,
        destPath.resolve('existing.txt'),
        utf8.encode('old'),
      );
      final overwriteFalse = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('brand-new.txt', utf8.encode('new')),
        anzip.ZipEntryData.bytes('existing.txt', utf8.encode('replacement')),
      ]);
      await expectLater(
        extractZipStream(fs, _ChunkedSource(overwriteFalse), destPath),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('brand-new.txt')),
        utf8.encode('new'),
      );
      expect(
        await _readBytes(fs, destPath.resolve('existing.txt')),
        utf8.encode('old'),
      );
      await _expectNoTmpFiles(fs, destPath);

      final overwriteArchive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('existing.txt', utf8.encode('new-content')),
      ]);
      await extractZipStream(
        fs,
        _ChunkedSource(overwriteArchive),
        destPath,
        overwrite: true,
      );
      expect(
        await _readBytes(fs, destPath.resolve('existing.txt')),
        utf8.encode('new-content'),
      );

      // Existing directory vs file entry.
      await fs.createDirectories(destPath.resolve('keep'));
      await _writeBytes(
        fs,
        destPath.resolve('keep/old.txt'),
        utf8.encode('keep-old'),
      );
      final fileOverDir = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('keep', utf8.encode('file-over-dir')),
      ]);
      await expectLater(
        extractZipStream(
          fs,
          _ChunkedSource(fileOverDir),
          destPath,
          overwrite: true,
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('keep/old.txt')),
        utf8.encode('keep-old'),
      );

      // Existing file vs directory entry.
      final dirOverFile = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.directory('keep/old.txt'),
      ]);
      await expectLater(
        extractZipStream(
          fs,
          _ChunkedSource(dirOverFile),
          destPath,
          overwrite: true,
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('keep/old.txt')),
        utf8.encode('keep-old'),
      );

      // Existing symlink target is replaced without writing through it.
      final victimPath = Path.parse('/victim.txt', context: fs.path);
      await _writeBytes(fs, victimPath, utf8.encode('VICTIM'));
      final linkDir = destPath.resolve('links');
      await fs.createDirectories(linkDir);
      await fs.createSymlink(
        linkDir.resolve('link'),
        Path.parse('../../victim.txt', context: fs.path),
      );
      final linkArchive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('link', utf8.encode('NEW-FILE')),
      ]);
      await expectLater(
        extractZipStream(fs, _ChunkedSource(linkArchive), linkDir),
        throwsA(isA<ZipException>()),
      );
      expect(await _readBytes(fs, victimPath), utf8.encode('VICTIM'));
      await extractZipStream(
        fs,
        _ChunkedSource(linkArchive),
        linkDir,
        overwrite: true,
      );
      final meta = await fs.metadata(
        linkDir.resolve('link'),
        followLinks: false,
      );
      expect(meta.isSymlink, isFalse);
      expect(
        await _readBytes(fs, linkDir.resolve('link')),
        utf8.encode('NEW-FILE'),
      );
      expect(await _readBytes(fs, victimPath), utf8.encode('VICTIM'));

      // Existing symlink ancestor and symlink base directory are rejected.
      final outsideDir = Path.parse('/outside-dir', context: fs.path);
      await fs.createDirectories(outsideDir);
      final symlinkBase = Path.parse('/symlink-base', context: fs.path);
      await fs.createSymlink(symlinkBase, outsideDir);
      await expectLater(
        extractZipStream(fs, _ChunkedSource(linkArchive), symlinkBase),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(outsideDir.resolve('link')), isFalse);

      final ancestorBase = Path.parse('/ancestor-base', context: fs.path);
      await fs.createDirectories(ancestorBase);
      await fs.createSymlink(ancestorBase.resolve('esc'), outsideDir);
      final escapeArchive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('esc/evil.txt', utf8.encode('evil')),
      ]);
      await expectLater(
        extractZipStream(fs, _ChunkedSource(escapeArchive), ancestorBase),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(outsideDir.resolve('evil.txt')), isFalse);
    },
  );

  test(
    'validates Windows names, case-folded conflicts and path normalization',
    () async {
      final winFs = _WindowsStyleFs(fs);

      Future<void> expectReject(
        String destName,
        List<anzip.ZipEntryData> entries,
      ) async {
        final archive = _encode(entries);
        await expectLater(
          extractZipStream(
            winFs,
            _ChunkedSource(archive),
            Path.parse('\\$destName', context: winFs.path),
          ),
          throwsA(isA<ZipException>()),
        );
      }

      for (final name in <String>[
        'dir/a:b.txt',
        'sub/a:b',
        'CON',
        'NUL.txt',
        'COM1',
        'CONIN\$',
        'CONOUT\$.txt',
        'foo.',
        'foo ',
      ]) {
        await expectReject('bad_${name.hashCode}', <anzip.ZipEntryData>[
          anzip.ZipEntryData.bytes(
            name.replaceAll(r'\', '/'),
            utf8.encode('x'),
          ),
        ]);
      }

      final caseDup = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('A.txt', utf8.encode('1')),
        anzip.ZipEntryData.bytes('a.txt', utf8.encode('2')),
      ]);
      final dupDest = Path.parse(r'\case-dup', context: winFs.path);
      await expectLater(
        extractZipStream(winFs, _ChunkedSource(caseDup), dupDest),
        throwsA(
          isA<ZipException>().having(
            (e) => e.message,
            'message',
            contains('case-insensitive'),
          ),
        ),
      );
      expect(
        await _readBytes(fs, Path.parse('/case-dup/A.txt', context: fs.path)),
        utf8.encode('1'),
      );

      await expectReject('dir-case', [
        anzip.ZipEntryData.bytes('Dir', utf8.encode('file')),
        anzip.ZipEntryData.bytes('dir/x.txt', utf8.encode('child')),
      ]);

      // Exact duplicate is reported by the case-sensitive tracker first.
      final exactDup = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('same.txt', utf8.encode('1')),
        anzip.ZipEntryData.bytes('./same.txt', utf8.encode('2')),
      ]);
      await expectLater(
        extractZipStream(
          winFs,
          _ChunkedSource(exactDup),
          Path.parse(r'\exact-dup', context: winFs.path),
        ),
        throwsA(
          isA<ZipException>().having(
            (e) => e.message,
            'message',
            contains('duplicate non-directory path'),
          ),
        ),
      );

      // POSIX context allows reserved names and colons.
      final posixArchive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('CON', utf8.encode('posix-ok')),
        anzip.ZipEntryData.bytes('sub/a:b', utf8.encode('ads-ok')),
      ]);
      final posixDest = destPath.resolve('posix');
      await extractZipStream(fs, _ChunkedSource(posixArchive), posixDest);
      expect(
        await _readBytes(fs, posixDest.resolve('CON')),
        utf8.encode('posix-ok'),
      );
      expect(
        await _readBytes(fs, posixDest.resolve('sub/a:b')),
        utf8.encode('ads-ok'),
      );
    },
  );

  test('enforces maxEntries incrementally', () async {
    final archive = _encode(<anzip.ZipEntryData>[
      anzip.ZipEntryData.bytes('a.txt', utf8.encode('1')),
      anzip.ZipEntryData.bytes('b.txt', utf8.encode('2')),
      anzip.ZipEntryData.bytes('c.txt', utf8.encode('3')),
    ]);
    final source = _ChunkedSource(archive);
    await expectLater(
      extractZipStream(fs, source, destPath.resolve('too-many'), maxEntries: 2),
      throwsA(isA<ZipException>()),
    );
    expect(
      await _readBytes(fs, destPath.resolve('too-many/a.txt')),
      utf8.encode('1'),
    );
    expect(
      await _readBytes(fs, destPath.resolve('too-many/b.txt')),
      utf8.encode('2'),
    );
    expect(await fs.exists(destPath.resolve('too-many/c.txt')), isFalse);
    expect(source.closed, isTrue);

    await expectLater(
      extractZipStream(
        fs,
        _ChunkedSource(archive),
        destPath.resolve('zero'),
        maxEntries: 0,
      ),
      throwsA(isA<ZipException>()),
    );
    expect(await fs.exists(destPath.resolve('zero')), isFalse);

    await extractZipStream(
      fs,
      _ChunkedSource(Uint8List(0)),
      destPath.resolve('empty-zero'),
      maxEntries: 0,
    );
    expect(await fs.exists(destPath.resolve('empty-zero')), isTrue);

    await extractZipStream(
      fs,
      _ChunkedSource(archive),
      destPath.resolve('exact'),
      maxEntries: 3,
    );
    expect(await fs.exists(destPath.resolve('exact/c.txt')), isTrue);
  });

  test(
    'enforces maxTotalUncompressedBytes for known and descriptor entries',
    () async {
      final known = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('a.txt', utf8.encode('12345')),
        anzip.ZipEntryData.bytes('b.txt', utf8.encode('67890')),
      ]);
      await expectLater(
        extractZipStream(
          fs,
          _ChunkedSource(known),
          destPath.resolve('known-over'),
          maxTotalUncompressedBytes: 9,
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('known-over/a.txt')),
        utf8.encode('12345'),
      );
      expect(await fs.exists(destPath.resolve('known-over/b.txt')), isFalse);

      await extractZipStream(
        fs,
        _ChunkedSource(known),
        destPath.resolve('known-exact'),
        maxTotalUncompressedBytes: 10,
      );
      expect(
        await _readBytes(fs, destPath.resolve('known-exact/b.txt')),
        utf8.encode('67890'),
      );

      final large = Uint8List.fromList(
        List<int>.generate(50000, (i) => (i * 17) & 0xFF),
      );
      final descriptor = await _streamedArchive((writer) async {
        await writer.addSource(
          'big.bin',
          _ChunkedSource(large, chunkSize: 13),
          compression: anzip.ZipCompression.store,
        );
      });
      final descDest = destPath.resolve('desc-over');
      await fs.createDirectories(descDest);
      await _writeBytes(
        fs,
        descDest.resolve('big.bin'),
        utf8.encode('KEEP-OLD'),
      );
      final descSource = _ChunkedSource(descriptor, chunkSize: 5);
      await expectLater(
        extractZipStream(
          fs,
          descSource,
          descDest,
          overwrite: true,
          maxTotalUncompressedBytes: 1000,
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, descDest.resolve('big.bin')),
        utf8.encode('KEEP-OLD'),
      );
      expect(descSource.closed, isTrue);
      await _expectNoTmpFiles(fs, descDest);

      await extractZipStream(
        fs,
        _ChunkedSource(descriptor),
        destPath.resolve('desc-exact'),
        maxTotalUncompressedBytes: large.length,
      );
      expect(
        await _readBytes(fs, destPath.resolve('desc-exact/big.bin')),
        large,
      );

      // Cumulative budget across a known entry and a descriptor entry.
      final mixed = await _streamedArchive((writer) async {
        await writer.addBytes('first.txt', utf8.encode('12345'));
        await writer.addSource(
          'second.txt',
          _ChunkedSource(utf8.encode('67890'), chunkSize: 2),
          compression: anzip.ZipCompression.store,
        );
      });
      await expectLater(
        extractZipStream(
          fs,
          _ChunkedSource(mixed),
          destPath.resolve('mixed-over'),
          maxTotalUncompressedBytes: 9,
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('mixed-over/first.txt')),
        utf8.encode('12345'),
      );
      expect(
        await fs.exists(destPath.resolve('mixed-over/second.txt')),
        isFalse,
      );
    },
  );

  test(
    'validates negative limits without taking ownership of the source',
    () async {
      final archive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('a.txt', utf8.encode('x')),
      ]);
      for (final call in <Future<void> Function(_ChunkedSource)>[
        (s) =>
            extractZipStream(fs, s, destPath, maxEntries: -1, closeInput: true),
        (s) => extractZipStream(
          fs,
          s,
          destPath,
          maxTotalUncompressedBytes: -1,
          closeInput: true,
        ),
      ]) {
        final source = _ChunkedSource(archive);
        await expectLater(call(source), throwsArgumentError);
        expect(source.closed, isFalse);
        expect(await fs.exists(destPath), isFalse);
      }
    },
  );

  test(
    'closeInput controls source ownership on success, read failure and preflight failure',
    () async {
      final archive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('a.txt', utf8.encode('hello')),
      ]);

      final closedSource = _ChunkedSource(archive);
      await extractZipStream(fs, closedSource, destPath.resolve('closed'));
      expect(closedSource.closeCount, 1);

      final openSource = _ChunkedSource(archive);
      await extractZipStream(
        fs,
        openSource,
        destPath.resolve('open'),
        closeInput: false,
      );
      expect(openSource.closed, isFalse);
      await openSource.close();
      expect(openSource.closed, isTrue);

      // Destination preflight failure still closes owned source.
      final fileDest = destPath.resolve('not-a-dir');
      await _writeBytes(fs, fileDest, utf8.encode('file'));
      final preflightClosed = _ChunkedSource(archive);
      await expectLater(
        extractZipStream(fs, preflightClosed, fileDest),
        throwsA(isA<ZipException>()),
      );
      expect(preflightClosed.closeCount, 1);

      final preflightOpen = _ChunkedSource(archive);
      await expectLater(
        extractZipStream(fs, preflightOpen, fileDest, closeInput: false),
        throwsA(isA<ZipException>()),
      );
      expect(preflightOpen.closed, isFalse);
      await preflightOpen.close();

      // Read failure closes owned source and leaves target untouched.
      final failDest = destPath.resolve('read-fail');
      await fs.createDirectories(failDest);
      await _writeBytes(fs, failDest.resolve('a.txt'), utf8.encode('KEEP'));
      final failingSource = _ChunkedSource(archive)..failAfterBytes = 20;
      await expectLater(
        extractZipStream(fs, failingSource, failDest, overwrite: true),
        throwsA(isA<StateError>()),
      );
      expect(failingSource.closeCount, 1);
      expect(
        await _readBytes(fs, failDest.resolve('a.txt')),
        utf8.encode('KEEP'),
      );
      await _expectNoTmpFiles(fs, failDest);

      final failingOpen = _ChunkedSource(archive)..failAfterBytes = 20;
      await expectLater(
        extractZipStream(
          fs,
          failingOpen,
          failDest,
          overwrite: true,
          closeInput: false,
        ),
        throwsA(isA<StateError>()),
      );
      expect(failingOpen.closed, isFalse);
      await failingOpen.close();
    },
  );

  test(
    'preserves primary errors over close errors and propagates close failures',
    () async {
      final archive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('a.txt', utf8.encode('hello')),
      ]);

      final closeFail = _ChunkedSource(archive)
        ..closeError = StateError('close failed');
      await expectLater(
        extractZipStream(fs, closeFail, destPath.resolve('close-fail')),
        throwsA(isA<StateError>()),
      );
      expect(
        await _readBytes(fs, destPath.resolve('close-fail/a.txt')),
        utf8.encode('hello'),
      );

      final corrupt = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes(
          'bad.txt',
          utf8.encode('corrupt-close'),
          compression: anzip.ZipCompression.store,
        ),
      ]);
      final needle = utf8.encode('corrupt-close');
      final found = _findBytes(corrupt, needle);
      corrupt[found] ^= 0xFF;
      final bothFail = _ChunkedSource(corrupt)
        ..closeError = StateError('close failed');
      await expectLater(
        extractZipStream(fs, bothFail, destPath.resolve('both-fail')),
        throwsA(isA<ZipException>()),
      );
      expect(bothFail.closeCount, 1);
      expect(await fs.exists(destPath.resolve('both-fail/bad.txt')), isFalse);
      await _expectNoTmpFiles(fs, destPath.resolve('both-fail'));
    },
  );

  test('extracts unsigned Store data descriptors via stream', () async {
    final payload = utf8.encode('unsigned descriptor data');
    for (final zip64 in <bool>[false, true]) {
      final signed = await _streamedArchive(zip64: zip64, (writer) async {
        await writer.addSource(
          'unsigned.bin',
          _ChunkedSource(payload, chunkSize: 3),
          compression: anzip.ZipCompression.store,
        );
      });
      final sigOffset = _findSignature(signed, 0x08074B50);
      expect(sigOffset, greaterThan(0));
      final unsigned = Uint8List.fromList(<int>[
        ...signed.sublist(0, sigOffset),
        ...signed.sublist(sigOffset + 4),
      ]);
      final dest = destPath.resolve(zip64 ? 'unsigned-z64' : 'unsigned-32');
      final source = _ChunkedSource(unsigned, chunkSize: 4);
      await extractZipStream(fs, source, dest);
      expect(await _readBytes(fs, dest.resolve('unsigned.bin')), payload);
      expect(source.closed, isTrue);
      await _expectNoTmpFiles(fs, dest);
    }
  });

  test(
    'extracts encrypted Store descriptors and protects existing targets on failure',
    () async {
      final aesPayload = utf8.encode('aes store descriptor body');
      final zcPayload = utf8.encode('zipcrypto store descriptor body');
      final archive = await _streamedArchive((writer) async {
        await writer.addSource(
          'aes.bin',
          _ChunkedSource(aesPayload, chunkSize: 5),
          compression: anzip.ZipCompression.store,
          encryption: const anzip.ZipEncryptionOptions(
            password: 'store-pw',
            encryption: anzip.ZipEncryption.winZipAes256,
          ),
        );
        await writer.addSource(
          'zc.bin',
          _ChunkedSource(zcPayload, chunkSize: 3),
          compression: anzip.ZipCompression.store,
          encryption: const anzip.ZipEncryptionOptions(
            password: 'store-pw',
            encryption: anzip.ZipEncryption.zipCrypto,
          ),
        );
      });
      final dest = destPath.resolve('encrypted-ok');
      await extractZipStream(
        fs,
        _ChunkedSource(archive, chunkSize: 7),
        dest,
        password: 'store-pw',
      );
      expect(await _readBytes(fs, dest.resolve('aes.bin')), aesPayload);
      expect(await _readBytes(fs, dest.resolve('zc.bin')), zcPayload);
      await _expectNoTmpFiles(fs, dest);

      // Wrong password preserves pre-existing target and removes temp files.
      final wrongDest = destPath.resolve('encrypted-wrong');
      await fs.createDirectories(wrongDest);
      await _writeBytes(
        fs,
        wrongDest.resolve('aes.bin'),
        utf8.encode('KEEP-ME'),
      );
      final wrongSource = _ChunkedSource(archive, chunkSize: 11);
      await expectLater(
        extractZipStream(
          fs,
          wrongSource,
          wrongDest,
          overwrite: true,
          password: 'wrong-pw',
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, wrongDest.resolve('aes.bin')),
        utf8.encode('KEEP-ME'),
      );
      expect(wrongSource.closed, isTrue);
      await _expectNoTmpFiles(fs, wrongDest);

      // Tampered AES tag before descriptor fails HMAC before replacing target.
      final tampered = Uint8List.fromList(archive);
      final zr = await anzip.ZipReader.openBytes(archive);
      final firstEntry = (await zr.readEntries()).first;
      final lh = firstEntry.localHeaderOffset;
      final nameLen = tampered[lh + 26] | (tampered[lh + 27] << 8);
      final extraLen = tampered[lh + 28] | (tampered[lh + 29] << 8);
      final firstDataStart = lh + 30 + nameLen + extraLen;
      final tagIndex = firstDataStart + firstEntry.compressedSize - 1;
      await zr.close();
      tampered[tagIndex] ^= 0x40;
      final tamperDest = destPath.resolve('encrypted-tamper');
      await fs.createDirectories(tamperDest);
      await _writeBytes(
        fs,
        tamperDest.resolve('aes.bin'),
        utf8.encode('KEEP2'),
      );
      await expectLater(
        extractZipStream(
          fs,
          _ChunkedSource(tampered, chunkSize: 23),
          tamperDest,
          overwrite: true,
          password: 'store-pw',
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, tamperDest.resolve('aes.bin')),
        utf8.encode('KEEP2'),
      );
      await _expectNoTmpFiles(fs, tamperDest);
    },
  );

  test(
    'accepts complete entries without central directory and stops at central signature',
    () async {
      final archive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('a.txt', utf8.encode('stream-prefix')),
      ]);
      final central = _findSignature(archive, 0x02014B50);
      expect(central, greaterThan(0));
      final prefix = Uint8List.sublistView(archive, 0, central);
      await extractZipStream(
        fs,
        _ChunkedSource(prefix, chunkSize: 3),
        destPath.resolve('prefix'),
      );
      expect(
        await _readBytes(fs, destPath.resolve('prefix/a.txt')),
        utf8.encode('stream-prefix'),
      );

      final withGarbage = Uint8List.fromList(<int>[
        ...archive,
        ...List<int>.filled(100, 0xAB),
      ]);
      await extractZipStream(
        fs,
        _ChunkedSource(withGarbage, chunkSize: 11),
        destPath.resolve('garbage'),
      );
      expect(
        await _readBytes(fs, destPath.resolve('garbage/a.txt')),
        utf8.encode('stream-prefix'),
      );
    },
  );

  test('meters and verifies directory entries with data descriptors', () async {
    final large = Uint8List.fromList(
      List<int>.generate(50000, (i) => i & 0xFF),
    );
    final over = _rawLocalArchive(
      name: 'payload-dir/',
      data: large,
      flags: 0x0008,
      method: 0,
      signedDescriptor: true,
    );
    final source = _ChunkedSource(over, chunkSize: 31);
    final overDest = destPath.resolve('dir-over');
    await expectLater(
      extractZipStream(fs, source, overDest, maxTotalUncompressedBytes: 100),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message,
          'message',
          contains('exceeds the uncompressed size limit'),
        ),
      ),
    );
    expect(source.closed, isTrue);
    expect(await fs.exists(overDest.resolve('payload-dir')), isFalse);
    await _expectNoTmpFiles(fs, overDest);

    final badCrc = _rawLocalArchive(
      name: 'bad-crc-dir/',
      data: utf8.encode('tiny'),
      flags: 0x0008,
      method: 0,
      signedDescriptor: true,
    );
    final crcDest = destPath.resolve('dir-crc');
    await expectLater(
      extractZipStream(fs, _ChunkedSource(badCrc, chunkSize: 3), crcDest),
      throwsA(isA<ZipException>()),
    );
    expect(await fs.exists(crcDest.resolve('bad-crc-dir')), isFalse);
    await _expectNoTmpFiles(fs, crcDest);
  });

  test(
    'treats external-attribute-only directory entries as regular files',
    () async {
      final archive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes(
          'attr-dir',
          const <int>[],
          externalAttributes: 0x10,
        ),
      ]);
      await extractZipStream(fs, _ChunkedSource(archive), destPath);
      final meta = await fs.metadata(
        destPath.resolve('attr-dir'),
        followLinks: false,
      );
      expect(meta.isDirectory, isFalse);
      expect(meta.isRegularFile, isTrue);
      expect(await _readBytes(fs, destPath.resolve('attr-dir')), isEmpty);
    },
  );

  test(
    'atomicMove failure removes temp and may lose deleted target as documented',
    () async {
      final failingFs = _FailingMoveFs(fs);
      await fs.createDirectories(destPath);
      await _writeBytes(fs, destPath.resolve('a.txt'), utf8.encode('ORIGINAL'));
      final archive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('a.txt', utf8.encode('NEW')),
      ]);
      final source = _ChunkedSource(archive);
      await expectLater(
        extractZipStream(failingFs, source, destPath, overwrite: true),
        throwsA(isA<StateError>()),
      );
      // atomicMove deletes the existing target before the failing rename.
      expect(await fs.exists(destPath.resolve('a.txt')), isFalse);
      expect(source.closed, isTrue);
      await _expectNoTmpFiles(fs, destPath);

      final victim = Path.parse('/victim.txt', context: fs.path);
      await _writeBytes(fs, victim, utf8.encode('VICTIM'));
      final linkDir = destPath.resolve('move-links');
      await fs.createDirectories(linkDir);
      await fs.createSymlink(
        linkDir.resolve('link'),
        Path.parse('../../victim.txt', context: fs.path),
      );
      final linkArchive = _encode(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes('link', utf8.encode('NEW')),
      ]);
      final linkSource = _ChunkedSource(linkArchive);
      await expectLater(
        extractZipStream(failingFs, linkSource, linkDir, overwrite: true),
        throwsA(isA<StateError>()),
      );
      expect(await fs.exists(linkDir.resolve('link')), isFalse);
      expect(await _readBytes(fs, victim), utf8.encode('VICTIM'));
      expect(linkSource.closed, isTrue);
      await _expectNoTmpFiles(fs, linkDir);
    },
  );
}

int _findBytes(Uint8List haystack, List<int> needle) {
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    var match = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        match = false;
        break;
      }
    }
    if (match) return i;
  }
  return -1;
}
