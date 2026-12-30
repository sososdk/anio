import 'dart:convert';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anfs/zip.dart';
import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart' as anzip;
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:fs_shim/fs_shim.dart' as fs_shim;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';

final class _NoRandomAccessFs implements fs_shim.FileSystem {
  _NoRandomAccessFs(this._delegate);

  final fs_shim.FileSystem _delegate;

  @override
  bool get supportsRandomAccess => false;

  @override
  bool get supportsLink => _delegate.supportsLink;

  @override
  bool get supportsFileLink => _delegate.supportsFileLink;

  @override
  p.Context get path => _delegate.path;

  @override
  fs_shim.File file(String path) => _delegate.file(path);

  @override
  Future<fs_shim.FileSystemEntityType> type(
    String path, {
    bool followLinks = true,
  }) => _delegate.type(path, followLinks: followLinks);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _RawEntry {
  const _RawEntry(
    this.name,
    this.data, {
    this.versionMadeBy = 0x031E,
    this.externalAttributes = 0,
  });

  final String name;
  final List<int> data;
  final int versionMadeBy;
  final int externalAttributes;
}

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (0xEDB88320 ^ (crc >>> 1)) : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

void _writeU16(BytesBuilder out, int value) {
  out.addByte(value & 0xFF);
  out.addByte((value >>> 8) & 0xFF);
}

void _writeU32(BytesBuilder out, int value) {
  out.addByte(value & 0xFF);
  out.addByte((value >>> 8) & 0xFF);
  out.addByte((value >>> 16) & 0xFF);
  out.addByte((value >>> 24) & 0xFF);
}

Uint8List _rawStoredZip(List<_RawEntry> entries) {
  final out = BytesBuilder(copy: false);
  final central = <_RawEntry>[];
  final offsets = <int>[];
  for (final entry in entries) {
    final name = utf8.encode(entry.name);
    final crc = _crc32(entry.data);
    offsets.add(out.length);
    central.add(entry);
    _writeU32(out, 0x04034B50);
    _writeU16(out, 20);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU32(out, crc);
    _writeU32(out, entry.data.length);
    _writeU32(out, entry.data.length);
    _writeU16(out, name.length);
    _writeU16(out, 0);
    out.add(name);
    out.add(entry.data);
  }
  final centralOffset = out.length;
  for (var i = 0; i < central.length; i++) {
    final entry = central[i];
    final name = utf8.encode(entry.name);
    final crc = _crc32(entry.data);
    _writeU32(out, 0x02014B50);
    _writeU16(out, entry.versionMadeBy);
    _writeU16(out, 20);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU32(out, crc);
    _writeU32(out, entry.data.length);
    _writeU32(out, entry.data.length);
    _writeU16(out, name.length);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU32(out, entry.externalAttributes);
    _writeU32(out, offsets[i]);
    out.add(name);
  }
  final centralSize = out.length - centralOffset;
  _writeU32(out, 0x06054B50);
  _writeU16(out, 0);
  _writeU16(out, 0);
  _writeU16(out, central.length);
  _writeU16(out, central.length);
  _writeU32(out, centralSize);
  _writeU32(out, centralOffset);
  _writeU16(out, 0);
  return out.takeBytes();
}

Future<void> _writeBytes(FileSystem fs, Path path, Uint8List bytes) async {
  await fs.write(path, (sink) async {
    final buffer = Buffer()..writeBytes(bytes);
    await sink.write(buffer, bytes.length);
  });
}

void main() {
  ensureLocationStub();
  late fs_shim.FileSystem memory;
  late FileSystem fs;
  late Path hostZipPath;

  Path hostPath(String value) => Path.parse(value, context: fs.path);

  setUp(() async {
    memory = fs_memory.newFileSystemMemory();
    fs = FileSystem.of(memory);
    hostZipPath = hostPath('/archive.zip');
    final bytes = anzip.ZipEncoder(comment: 'anfs zip').encodeBytes([
      anzip.ZipEntryData.bytes(
        'docs/hello.txt',
        utf8.encode('Hello from anfs zip!'),
        lastModified: DateTime(2024, 1, 2, 3, 4, 6),
      ),
      anzip.ZipEntryData.bytes(
        'docs/empty.txt',
        const <int>[],
        compression: anzip.ZipCompression.store,
      ),
      anzip.ZipEntryData.bytes(
        'top.txt',
        utf8.encode('top level'),
        compression: anzip.ZipCompression.store,
        lastModified: DateTime(2023, 5, 6, 7, 8, 10),
      ),
      anzip.ZipEntryData.directory(
        'empty-dir',
        lastModified: DateTime(2021, 9, 10, 11, 12, 14),
      ),
      anzip.ZipEntryData.bytes('café/文件.txt', utf8.encode('unicode content')),
      anzip.ZipEntryData.bytes(
        'big.bin',
        Uint8List.fromList(List<int>.generate(70000, (i) => i & 0xFF)),
        compression: anzip.ZipCompression.store,
        lastModified: DateTime(2020, 1, 1),
      ),
    ]);
    await _writeBytes(fs, hostZipPath, bytes);
  });

  group('openZipReader and openZip entrypoints', () {
    test('openZipReader reads through the host file system', () async {
      final reader = await fs.openZipReader(hostZipPath);
      expect(reader.comment, 'anfs zip');
      expect((await reader.readEntries()).length, 6);
      expect(
        await reader.readBytes((await reader.findEntry('docs/hello.txt'))!),
        utf8.encode('Hello from anfs zip!'),
      );
      await reader.close();

      final reader2 = await openZipReader(fs, hostZipPath);
      expect((await reader2.findEntry('top.txt')), isNotNull);
      await reader2.close();
    });

    test('openZip provides a read-only posix FileSystem view', () async {
      final zipFs = await fs.openZip(hostZipPath);
      expect(zipFs.path.style, Style.posix);
      expect(zipFs.path.current, '/');
      expect(zipFs.currentDirectory, _zipPath(zipFs, '/'));
      expect(zipFs.supportsLink, isFalse);
      expect(zipFs.supportsFileLink, isFalse);
      expect(zipFs.supportsRandomAccess, isFalse);
      expect(zipFs.isClosed, isFalse);

      Future<FileMetadata?> metadata(String path) =>
          zipFs.metadataOrNull(_zipPath(zipFs, path));
      Future<bool> exists(String path) => zipFs.exists(_zipPath(zipFs, path));

      expect(await exists('/'), isTrue);
      expect(await exists('/docs'), isTrue);
      expect(await exists('/docs/hello.txt'), isTrue);
      expect(await exists('/missing'), isFalse);
      expect(await exists('/docs/hello.txt/child'), isFalse);

      final root = await metadata('/');
      expect(root!.type, FileSystemEntityType.directory);
      expect(root.size, 0);
      expect(root.lastModifiedAtMillis, isNull);

      final docs = await metadata('/docs');
      expect(docs!.type, FileSystemEntityType.directory);
      expect(docs.size, 0);
      expect(docs.lastModifiedAtMillis, isNull);

      final emptyDir = await metadata('/empty-dir');
      expect(emptyDir!.type, FileSystemEntityType.directory);
      expect(
        emptyDir.lastModifiedAtMillis,
        DateTime(2021, 9, 10, 11, 12, 14).millisecondsSinceEpoch,
      );

      final hello = await metadata('/docs/hello.txt');
      expect(hello!.type, FileSystemEntityType.file);
      expect(hello.size, utf8.encode('Hello from anfs zip!').length);
      expect(
        hello.lastModifiedAtMillis,
        DateTime(2024, 1, 2, 3, 4, 6).millisecondsSinceEpoch,
      );
      expect(hello.isRegularFile, isTrue);
      expect(hello.isDirectory, isFalse);
      expect(hello.symlinkTarget, isNull);

      await expectLater(
        zipFs.metadata(_zipPath(zipFs, '/missing')),
        throwsA(isA<FileSystemException>()),
      );
      expect(await metadata('/missing'), isNull);

      final rootChildren = await zipFs
          .list(_zipPath(zipFs, '/'))
          .map((path) => path.toString())
          .toList();
      expect(rootChildren, [
        '/big.bin',
        '/café',
        '/docs',
        '/empty-dir',
        '/top.txt',
      ]);
      final docsChildren = await zipFs
          .list(_zipPath(zipFs, '/docs'))
          .map((path) => path.toString())
          .toList();
      expect(docsChildren, ['/docs/empty.txt', '/docs/hello.txt']);

      final all = await zipFs
          .listRecursively(_zipPath(zipFs, '/'))
          .map((path) => path.toString())
          .toList();
      expect(all, [
        '/big.bin',
        '/café',
        '/café/文件.txt',
        '/docs',
        '/docs/empty.txt',
        '/docs/hello.txt',
        '/empty-dir',
        '/top.txt',
      ]);

      await expectLater(
        zipFs.list(_zipPath(zipFs, '/missing')).toList(),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        zipFs.list(_zipPath(zipFs, '/top.txt')).toList(),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        zipFs.listRecursively(_zipPath(zipFs, '/top.txt')).toList(),
        throwsA(isA<FileSystemException>()),
      );

      final canonical = await zipFs.canonicalize(
        _zipPath(zipFs, 'docs/../docs/hello.txt'),
      );
      expect(canonical.toString(), '/docs/hello.txt');

      final wrongStyle = Path.parse(
        r'C:\archive.zip',
        context: p.Context(style: p.Style.windows, current: r'C:\'),
      );
      await expectLater(
        zipFs.exists(wrongStyle),
        throwsA(isA<FileSystemException>()),
      );

      await zipFs.close();
      await zipFs.close();
      expect(zipFs.isClosed, isTrue);
    });

    test('source and read stream entry contents with verification', () async {
      final zipFs = await fs.openZip(hostZipPath);
      final hello = await zipFs.read(
        _zipPath(zipFs, '/docs/hello.txt'),
        (source) => source.readString(),
      );
      expect(hello, 'Hello from anfs zip!');

      final source = await zipFs.source(_zipPath(zipFs, '/big.bin'));
      final buffer = Buffer();
      var total = 0;
      while (true) {
        final count = await source.read(buffer, 4096);
        if (count == -1) break;
        total += count;
        buffer.clear();
      }
      await source.close();
      expect(total, 70000);

      await expectLater(
        zipFs.source(_zipPath(zipFs, '/docs')),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        zipFs.source(_zipPath(zipFs, '/missing')),
        throwsA(isA<FileSystemException>()),
      );
      await zipFs.close();
    });
  });

  group('ZipFileSystem read-only behavior and lifecycle', () {
    test('write operations fail with read-only FileSystemException', () async {
      final zipFs = await fs.openZip(hostZipPath);
      Path z(String value) => _zipPath(zipFs, value);

      Future<void> expectReadOnly(Future<Object?> future) => expectLater(
        future,
        throwsA(
          isA<FileSystemException>().having(
            (error) => error.message,
            'message',
            contains('read-only'),
          ),
        ),
      );

      await expectReadOnly(zipFs.sink(z('/new.txt')));
      await expectReadOnly(zipFs.appendingSink(z('/new.txt')));
      await expectReadOnly(zipFs.createDirectory(z('/new-dir')));
      await expectReadOnly(zipFs.createDirectories(z('/new-dir/sub')));
      await expectReadOnly(zipFs.atomicMove(z('/top.txt'), z('/moved.txt')));
      await expectReadOnly(zipFs.copy(z('/top.txt'), z('/copy.txt')));
      await expectReadOnly(zipFs.delete(z('/top.txt')));
      await expectReadOnly(zipFs.deleteRecursively(z('/docs')));
      await expectReadOnly(zipFs.createSymlink(z('/link'), z('/top.txt')));
      await expectReadOnly(zipFs.openReadWrite(z('/top.txt')));
      await expectLater(
        zipFs.openReadOnly(z('/top.txt')),
        throwsA(isA<UnsupportedError>()),
      );
      await zipFs.close();
    });

    test(
      'closing invalidates operations, streams and active sources',
      () async {
        final zipFs = await fs.openZip(hostZipPath);
        final source = await zipFs.source(_zipPath(zipFs, '/big.bin'));
        final first = await source.read(Buffer(), 10);
        expect(first, 10);

        await zipFs.close();
        await expectLater(
          source.read(Buffer(), 10),
          throwsA(isA<StateError>()),
        );
        await source.close();
        await expectLater(
          zipFs.exists(_zipPath(zipFs, '/')),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          zipFs.metadataOrNull(_zipPath(zipFs, '/')),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          zipFs.list(_zipPath(zipFs, '/')).toList(),
          throwsA(isA<StateError>()),
        );
        expect(zipFs.path.style, Style.posix);
        expect(zipFs.currentDirectory.toString(), '/');
      },
    );

    test('opens empty archives with only a root directory', () async {
      final emptyPath = hostPath('/empty.zip');
      await _writeBytes(fs, emptyPath, anzip.ZipEncoder().encodeBytes([]));
      final zipFs = await fs.openZip(emptyPath);
      expect(await zipFs.exists(_zipPath(zipFs, '/')), isTrue);
      expect(await zipFs.list(_zipPath(zipFs, '/')).toList(), isEmpty);
      expect(
        await zipFs.listRecursively(_zipPath(zipFs, '/')).toList(),
        isEmpty,
      );
      expect(
        (await zipFs.metadata(_zipPath(zipFs, '/'))).type,
        FileSystemEntityType.directory,
      );
      await zipFs.close();
    });
  });

  group('archive tree validation', () {
    test('duplicate files keep the first entry', () async {
      final bytes = _rawStoredZip(const [
        _RawEntry('dup.txt', [1, 2, 3]),
        _RawEntry('dup.txt', [4, 5, 6]),
      ]);
      final path = hostPath('/dup.zip');
      await _writeBytes(fs, path, bytes);
      final zipFs = await fs.openZip(path);
      final data = await zipFs.read(
        _zipPath(zipFs, '/dup.txt'),
        (source) => source.readByteArray(),
      );
      expect(data, [1, 2, 3]);
      await zipFs.close();
    });

    test('rejects file/directory conflicts in either order', () async {
      for (final entries in <List<_RawEntry>>[
        const [
          _RawEntry('a', [1]),
          _RawEntry('a/b', [2]),
        ],
        const [
          _RawEntry('a/b', [2]),
          _RawEntry('a', [1]),
        ],
        const [
          _RawEntry('a/', []),
          _RawEntry('a', [1]),
        ],
        const [
          _RawEntry('a', [1]),
          _RawEntry('a/', []),
        ],
      ]) {
        final path = hostPath('/conflict.zip');
        await _writeBytes(fs, path, _rawStoredZip(entries));
        await expectLater(fs.openZip(path), throwsA(isA<ZipException>()));
      }
    });

    test('rejects names escaping the archive root', () async {
      final path = hostPath('/escape.zip');
      await _writeBytes(
        fs,
        path,
        _rawStoredZip(const [
          _RawEntry('../outside.txt', [1]),
        ]),
      );
      await expectLater(fs.openZip(path), throwsA(isA<ZipException>()));

      final dotPath = hostPath('/dot.zip');
      await _writeBytes(
        fs,
        dotPath,
        _rawStoredZip(const [
          _RawEntry('.', [1]),
        ]),
      );
      await expectLater(fs.openZip(dotPath), throwsA(isA<ZipException>()));
    });

    test('treats symlink entries as regular files', () async {
      final path = hostPath('/symlink.zip');
      await _writeBytes(
        fs,
        path,
        _rawStoredZip(const [
          _RawEntry(
            'link.txt',
            [116, 97, 114, 103, 101, 116],
            versionMadeBy: 0x031E,
            externalAttributes: 0xA1FF0000,
          ),
        ]),
      );
      final zipFs = await fs.openZip(path);
      final metadata = await zipFs.metadata(_zipPath(zipFs, '/link.txt'));
      expect(metadata.type, FileSystemEntityType.file);
      expect(metadata.isSymlink, isFalse);
      expect(metadata.symlinkTarget, isNull);
      expect(
        await zipFs.read(_zipPath(zipFs, '/link.txt'), (s) => s.readString()),
        'target',
      );
      await zipFs.close();
    });
  });

  group('file system integration and fallback', () {
    test('reads through a backend without random access', () async {
      final restrictedFs = FileSystem.of(_NoRandomAccessFs(memory));
      final restrictedPath = Path.parse(
        '/archive.zip',
        context: restrictedFs.path,
      );
      expect(restrictedFs.supportsRandomAccess, isFalse);

      final reader = await openZipReader(restrictedFs, restrictedPath);
      expect(
        await reader.readBytes((await reader.findEntry('top.txt'))!),
        utf8.encode('top level'),
      );
      await reader.close();

      final zipFs = await restrictedFs.openZip(restrictedPath);
      expect(
        await zipFs.read(_zipPath(zipFs, '/top.txt'), (s) => s.readString()),
        'top level',
      );
      await zipFs.close();
    });

    test('can open and read a ZIP stored inside a ZipFileSystem', () async {
      final nestedPath = hostPath('/nested.zip');
      final innerBytes = anzip.ZipEncoder().encodeBytes([
        anzip.ZipEntryData.bytes('inner.txt', utf8.encode('inner data')),
      ]);
      final outerBytes = anzip.ZipEncoder().encodeBytes([
        anzip.ZipEntryData.bytes('nested.zip', innerBytes),
      ]);
      await _writeBytes(fs, nestedPath, outerBytes);

      final outer = await fs.openZip(nestedPath);
      final innerBytesRead = await outer.read(
        _zipPath(outer, '/nested.zip'),
        (source) => source.readByteArray(),
      );
      final innerPath = hostPath('/inner.zip');
      await _writeBytes(fs, innerPath, innerBytesRead);
      final inner = await fs.openZip(innerPath);
      expect(
        await inner.read(_zipPath(inner, '/inner.txt'), (s) => s.readString()),
        'inner data',
      );
      await inner.close();
      await outer.close();
    });
  });
}

Path _zipPath(ZipFileSystem zipFs, String value) =>
    Path.parse(value, context: zipFs.path);
