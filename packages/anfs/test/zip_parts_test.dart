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
import 'src/split_zip_builder.dart';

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
  fs_shim.Directory directory(String path) => _delegate.directory(path);

  @override
  Future<fs_shim.FileSystemEntityType> type(
    String path, {
    bool followLinks = true,
  }) => _delegate.type(path, followLinks: followLinks);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CountingFs implements fs_shim.FileSystem {
  _CountingFs(this._delegate);

  final fs_shim.FileSystem _delegate;
  int openCount = 0;
  int closeCount = 0;

  @override
  bool get supportsRandomAccess => _delegate.supportsRandomAccess;

  @override
  bool get supportsLink => _delegate.supportsLink;

  @override
  bool get supportsFileLink => _delegate.supportsFileLink;

  @override
  p.Context get path => _delegate.path;

  @override
  fs_shim.Directory get currentDirectory => _delegate.currentDirectory;

  @override
  fs_shim.File file(String path) => _CountingFile(_delegate.file(path), this);

  @override
  fs_shim.Directory directory(String path) => _delegate.directory(path);

  @override
  Future<fs_shim.FileSystemEntityType> type(
    String path, {
    bool followLinks = true,
  }) => _delegate.type(path, followLinks: followLinks);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CountingFile implements fs_shim.File {
  _CountingFile(this._delegate, this._owner);

  final fs_shim.File _delegate;
  final _CountingFs _owner;

  @override
  String get path => _delegate.path;

  @override
  Future<fs_shim.RandomAccessFile> open({
    fs_shim.FileMode mode = fs_shim.FileMode.read,
  }) async {
    final file = await _delegate.open(mode: mode);
    _owner.openCount++;
    return _CountingRandomAccessFile(file, _owner);
  }

  @override
  fs_shim.FileStreamSink openWrite({
    fs_shim.FileMode mode = fs_shim.FileMode.write,
    Encoding encoding = utf8,
  }) => _delegate.openWrite(mode: mode, encoding: encoding);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CountingRandomAccessFile implements fs_shim.RandomAccessFile {
  _CountingRandomAccessFile(this._delegate, this._owner);

  final fs_shim.RandomAccessFile _delegate;
  final _CountingFs _owner;

  @override
  Future<void> close() async {
    _owner.closeCount++;
    await _delegate.close();
  }

  @override
  Future<int> length() => _delegate.length();

  @override
  Future<int> readInto(List<int> buffer, [int start = 0, int? end]) =>
      _delegate.readInto(buffer, start, end);

  @override
  Future<fs_shim.RandomAccessFile> setPosition(int position) =>
      _delegate.setPosition(position);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _writeFile(FileSystem fs, Path path, Uint8List bytes) =>
    fs.write(path, (sink) async {
      final buffer = Buffer()..writeBytes(bytes);
      await sink.write(buffer, bytes.length);
    });

void main() {
  ensureLocationStub();

  test('opens multi-part readers and ZipFileSystem views in memory', () async {
    final raw = fs_memory.newFileSystemMemory();
    final fs = FileSystem.of(raw);
    final fixture = await buildMultiDiskZip(
      entries: [
        anzip.ZipEntryData.bytes(
          'a.txt',
          utf8.encode('first part content'),
          compression: anzip.ZipCompression.store,
        ),
        anzip.ZipEntryData.bytes(
          'dir/b.txt',
          utf8.encode('second part content'),
        ),
      ],
      partCount: 2,
      splitDataEntries: const <int>{0},
      chunkCuts: const <int>[1],
      comment: 'anfs split',
    );
    final paths = <Path>[];
    for (var i = 0; i < fixture.parts.length; i++) {
      final path = Path.parse('/archive.z0${i + 1}', context: fs.path);
      await _writeFile(fs, path, fixture.parts[i]);
      paths.add(path);
    }

    final reader = await openZipReaderParts(fs, paths);
    expect(reader.comment, 'anfs split');
    expect(
      await reader.readBytes((await reader.findEntry('a.txt'))!),
      utf8.encode('first part content'),
    );
    expect(
      await reader.readBytes((await reader.findEntry('dir/b.txt'))!),
      utf8.encode('second part content'),
    );
    await reader.close();

    final zipFs = await fs.openZipParts(paths);
    expect(
      await zipFs.exists(Path.parse('/a.txt', context: zipFs.path)),
      isTrue,
    );
    expect(
      await zipFs.read(
        Path.parse('/dir/b.txt', context: zipFs.path),
        (source) => source.readString(),
      ),
      'second part content',
    );
    await zipFs.close();
    await expectLater(
      zipFs.exists(Path.parse('/a.txt', context: zipFs.path)),
      throwsStateError,
    );

    await expectLater(openZipReaderParts(fs, <Path>[]), throwsArgumentError);
  });

  test(
    'closes all opened handles on failure and rejects bad tree builds',
    () async {
      final raw = fs_memory.newFileSystemMemory();
      final plain = FileSystem.of(raw);
      final fixture = await buildMultiDiskZip(
        entries: [
          anzip.ZipEntryData.bytes('data.bin', utf8.encode('payload data')),
        ],
        partCount: 2,
      );

      final paths = <Path>[];
      for (var i = 0; i < fixture.parts.length; i++) {
        final path = Path.parse('/ok$i.zip', context: plain.path);
        await _writeFile(plain, path, fixture.parts[i]);
        paths.add(path);
      }

      final countingRaw = _CountingFs(raw);
      final counting = FileSystem.of(countingRaw);
      final reader = await openZipReaderParts(counting, paths);
      expect(countingRaw.openCount, 2);
      await reader.close();
      expect(countingRaw.closeCount, 2);

      // Corrupt EOCD disk number so parsing fails after both handles open.
      final corruptPath = Path.parse('/corrupt.zip', context: plain.path);
      final corruptBytes = Uint8List.fromList(fixture.parts.last);
      final eocdOffset = fixture.eocdOffsetInLast!;
      corruptBytes[eocdOffset + 4] = 0;
      await _writeFile(plain, corruptPath, corruptBytes);
      final corruptCounting = _CountingFs(raw);
      await expectLater(
        openZipReaderParts(FileSystem.of(corruptCounting), [
          paths[0],
          corruptPath,
        ]),
        throwsA(isA<ZipException>()),
      );
      expect(corruptCounting.openCount, 2);
      expect(corruptCounting.closeCount, 2);

      final missingCounting = _CountingFs(raw);
      final missing = Path.parse('/missing.zip', context: plain.path);
      await expectLater(
        openZipReaderParts(FileSystem.of(missingCounting), [paths[0], missing]),
        throwsA(isA<FileSystemException>()),
      );
      expect(missingCounting.closeCount, missingCounting.openCount);

      final conflictFixture = await buildMultiDiskZip(
        entries: [
          anzip.ZipEntryData.bytes('node', const <int>[1]),
          anzip.ZipEntryData.bytes('node/child.txt', const <int>[2]),
        ],
        partCount: 2,
        chunkCuts: const <int>[1],
      );
      final conflictPaths = <Path>[];
      for (var i = 0; i < conflictFixture.parts.length; i++) {
        final path = Path.parse('/conflict$i.zip', context: plain.path);
        await _writeFile(plain, path, conflictFixture.parts[i]);
        conflictPaths.add(path);
      }
      final treeCounting = _CountingFs(raw);
      await expectLater(
        openZipParts(FileSystem.of(treeCounting), conflictPaths),
        throwsA(isA<anzip.ZipException>()),
      );
      expect(treeCounting.openCount, treeCounting.closeCount);
    },
  );

  test(
    'supports multi-part reads on a backend without random access',
    () async {
      final memory = fs_memory.newFileSystemMemory();
      final restricted = FileSystem.of(_NoRandomAccessFs(memory));
      final fixture = await buildMultiDiskZip(
        entries: [
          anzip.ZipEntryData.bytes(
            'entry.txt',
            utf8.encode('no random access'),
            compression: anzip.ZipCompression.store,
          ),
        ],
        partCount: 2,
        splitDataEntries: const <int>{0},
      );
      final paths = <Path>[];
      for (var i = 0; i < fixture.parts.length; i++) {
        final path = Path.parse('/part$i.zip', context: restricted.path);
        await _writeFile(restricted, path, fixture.parts[i]);
        paths.add(path);
      }
      final zipFs = await openZipParts(restricted, paths);
      expect(
        await zipFs.read(
          Path.parse('/entry.txt', context: zipFs.path),
          (source) => source.readString(),
        ),
        'no random access',
      );
      await zipFs.close();
    },
  );
}
