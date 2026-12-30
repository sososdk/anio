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

final class _FileSystemProxy implements FileSystem {
  _FileSystemProxy(this._delegate);

  final FileSystem _delegate;

  @override
  p.Context get path => _delegate.path;

  @override
  bool get supportsRandomAccess => _delegate.supportsRandomAccess;

  @override
  Future<Path> canonicalize(Path path) => _delegate.canonicalize(path);

  @override
  Future<AsyncSink> sink(Path file, {bool mustCreate = false}) =>
      _delegate.sink(file, mustCreate: mustCreate);

  @override
  Future<void> delete(Path path, {bool mustExist = false}) =>
      _delegate.delete(path, mustExist: mustExist);

  @override
  Future<void> atomicMove(Path source, Path target) =>
      _delegate.atomicMove(source, target);

  @override
  Future<FileHandle> openReadOnly(Path file) => _delegate.openReadOnly(file);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FailingAtomicMoveFs extends _FileSystemProxy {
  _FailingAtomicMoveFs(super.delegate, this.error);

  final Object error;
  Path? movedSource;
  Path? movedTarget;
  bool? sourceExisted;

  @override
  Future<void> atomicMove(Path source, Path target) async {
    movedSource = source;
    movedTarget = target;
    sourceExisted = await _delegate.exists(source);
    throw error;
  }
}

final class _CollidingTempFs extends _FileSystemProxy {
  _CollidingTempFs(super.delegate);

  final List<Path> attempts = [];

  @override
  Future<AsyncSink> sink(Path file, {bool mustCreate = false}) async {
    if (mustCreate) {
      attempts.add(file);
      if (attempts.length == 1) {
        throw _TestFileSystemException(
          'File already exists',
          status: FileSystemException.statusAlreadyExists,
          path: file.toString(),
        );
      }
    }
    return super.sink(file, mustCreate: mustCreate);
  }
}

final class _TestFileSystemException implements FileSystemException {
  _TestFileSystemException(this.message, {this.status, this.path});

  @override
  final String message;

  @override
  final int? status;

  @override
  final String? path;

  @override
  OSError? get osError => null;
}

final class _FailingCloseFs implements fs_shim.FileSystem {
  _FailingCloseFs(this._delegate, this._error);

  final fs_shim.FileSystem _delegate;
  final Object _error;

  @override
  String get name => _delegate.name;

  @override
  p.Context get path => _delegate.path;

  @override
  bool get supportsLink => _delegate.supportsLink;

  @override
  bool get supportsFileLink => _delegate.supportsFileLink;

  @override
  bool get supportsRandomAccess => _delegate.supportsRandomAccess;

  @override
  fs_shim.Directory get currentDirectory => _delegate.currentDirectory;

  @override
  fs_shim.Directory directory(String path) => _delegate.directory(path);

  @override
  fs_shim.File file(String path) =>
      _FailingCloseFile(_delegate.file(path), _error);

  @override
  Future<fs_shim.FileSystemEntityType> type(
    String path, {
    bool followLinks = true,
  }) => _delegate.type(path, followLinks: followLinks);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FailingCloseFile implements fs_shim.File {
  _FailingCloseFile(this._delegate, this._error);

  final fs_shim.File _delegate;
  final Object _error;

  @override
  String get path => _delegate.path;

  @override
  Future<fs_shim.RandomAccessFile> open({
    fs_shim.FileMode mode = fs_shim.FileMode.read,
  }) async {
    final file = await _delegate.open(mode: mode);
    return _FailingCloseRandomAccessFile(file, _error);
  }

  @override
  fs_shim.FileStreamSink openWrite({
    fs_shim.FileMode mode = fs_shim.FileMode.write,
    Encoding encoding = utf8,
  }) => _delegate.openWrite(mode: mode, encoding: encoding);

  @override
  Future<fs_shim.FileSystemEntity> delete({bool recursive = false}) =>
      _delegate.delete(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FailingCloseRandomAccessFile implements fs_shim.RandomAccessFile {
  _FailingCloseRandomAccessFile(this._delegate, this._error);

  final fs_shim.RandomAccessFile _delegate;
  final Object _error;

  @override
  Future<void> close() async {
    await _delegate.close();
    throw _error;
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
  late Path zipPath;
  const extra = <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB];

  Path hostPath(String value) => Path.parse(value, context: fs.path);

  Uint8List initialZip() {
    return anzip.ZipEncoder(comment: 'initial').encodeBytes([
      anzip.ZipEntryData.bytes(
        'keep.txt',
        utf8.encode('keep'),
        lastModified: DateTime(2024, 1, 2, 3, 4, 6),
        comment: 'keep comment',
        extra: extra,
        externalAttributes: 0x81A00000,
      ),
      anzip.ZipEntryData.bytes(
        'remove.txt',
        utf8.encode('remove'),
        compression: anzip.ZipCompression.store,
      ),
      anzip.ZipEntryData.directory('empty'),
      anzip.ZipEntryData.symlink('link', 'keep.txt'),
    ]);
  }

  Future<Uint8List> readBytes(FileSystem fileSystem, Path path) =>
      fileSystem.read(path, (source) => source.readByteArray());

  Future<List<String>> rootNames(FileSystem fileSystem) async {
    final root = Path.parse('/', context: fileSystem.path);
    final paths = await fileSystem.list(root).toList();
    final names = paths.map((path) => path.name).toList()..sort();
    return names;
  }

  setUp(() async {
    memory = fs_memory.newFileSystemMemory();
    fs = FileSystem.of(memory);
    zipPath = hostPath('/archive.zip');
    await _writeBytes(fs, zipPath, initialZip());
  });

  test(
    'rewrites an archive, replaces it, and removes temporary files',
    () async {
      await updateZip(fs, zipPath, (rewriter) async {
        await rewriter.copyAll(where: (entry) => entry.name != 'remove.txt');
        await rewriter.addBytes(
          'added.txt',
          utf8.encode('added content'),
          extra: extra,
          externalAttributes: 0x81A00000,
        );
        await rewriter.addSource(
          'stream.txt',
          _StreamSource(utf8.encode('stream content')),
        );
        await rewriter.addDirectory('new-dir');
        await rewriter.addSymlink('new-link', 'added.txt');
      }, comment: 'updated comment');

      expect(await rootNames(fs), ['archive.zip']);
      final reader = await openZipReader(fs, zipPath);
      expect(reader.comment, 'updated comment');
      expect((await reader.readEntries()).map((entry) => entry.name), [
        'keep.txt',
        'empty/',
        'link',
        'added.txt',
        'stream.txt',
        'new-dir/',
        'new-link',
      ]);
      final keep = (await reader.findEntry('keep.txt'))!;
      expect(keep.comment, 'keep comment');
      expect(keep.lastModified, DateTime(2024, 1, 2, 3, 4, 6));
      expect(keep.extra, extra);
      expect(keep.externalAttributes, 0x81A00000);
      expect(await reader.readBytes(keep), utf8.encode('keep'));
      expect((await reader.findEntry('remove.txt')), isNull);
      expect((await reader.findEntry('link'))!.isSymlink, isTrue);
      expect(
        await reader.readBytes((await reader.findEntry('link'))!),
        utf8.encode('keep.txt'),
      );
      expect(
        await reader.readBytes((await reader.findEntry('added.txt'))!),
        utf8.encode('added content'),
      );
      expect(
        await reader.readBytes((await reader.findEntry('stream.txt'))!),
        utf8.encode('stream content'),
      );
      expect((await reader.findEntry('new-dir/'))!.isDirectory, isTrue);
      expect((await reader.findEntry('new-link'))!.isSymlink, isTrue);
      await reader.close();
    },
  );

  test('supports build closing the rewriter and relative paths', () async {
    final relativePath = hostPath('archive.zip');
    await updateZip(fs, relativePath, (rewriter) async {
      await rewriter.copyAll(where: (entry) => entry.name == 'keep.txt');
      await rewriter.close();
    }, comment: 'closed by build');

    final reader = await openZipReader(fs, zipPath);
    expect(reader.comment, 'closed by build');
    expect((await reader.readEntries()).map((entry) => entry.name), [
      'keep.txt',
    ]);
    await reader.close();
    expect(await rootNames(fs), ['archive.zip']);
  });

  test('keeps the original archive and cleans up when build fails', () async {
    final original = await readBytes(fs, zipPath);
    final marker = StateError('build failed');
    await expectLater(
      updateZip(fs, zipPath, (rewriter) async {
        await rewriter.addBytes('partial.txt', const <int>[1, 2, 3]);
        throw marker;
      }),
      throwsA(same(marker)),
    );
    expect(await readBytes(fs, zipPath), original);
    expect(await rootNames(fs), ['archive.zip']);

    // Handles were closed, so a subsequent update succeeds.
    await updateZip(fs, zipPath, (rewriter) async {
      await rewriter.copyAll();
      await rewriter.addBytes('after.txt', const <int>[4]);
    });
    final reader = await openZipReader(fs, zipPath);
    expect((await reader.findEntry('after.txt')), isNotNull);
    expect(await reader.readBytes((await reader.findEntry('after.txt'))!), [4]);
    await reader.close();
  });

  test('keeps the original archive when adding a duplicate fails', () async {
    final original = await readBytes(fs, zipPath);
    await expectLater(
      updateZip(fs, zipPath, (rewriter) async {
        await rewriter.copyAll();
        await rewriter.addBytes('keep.txt', const <int>[1]);
      }),
      throwsA(isA<ArgumentError>()),
    );
    expect(await readBytes(fs, zipPath), original);
    expect(await rootNames(fs), ['archive.zip']);
  });

  test('propagates input errors without leaving temporary files', () async {
    final missing = hostPath('/missing.zip');
    await expectLater(
      updateZip(fs, missing, (rewriter) async {
        await rewriter.copyAll();
      }),
      throwsA(isA<FileSystemException>()),
    );
    expect(await rootNames(fs), ['archive.zip']);

    final invalid = hostPath('/invalid.zip');
    await _writeBytes(fs, invalid, Uint8List(64));
    await expectLater(
      updateZip(fs, invalid, (rewriter) async {
        await rewriter.copyAll();
      }),
      throwsA(isA<ZipException>()),
    );
    expect(await rootNames(fs), ['archive.zip', 'invalid.zip']);

    final root = Path.parse('/', context: fs.path);
    await expectLater(
      updateZip(fs, root, (rewriter) async {
        await rewriter.copyAll();
      }),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('works on a backend without random access', () async {
    final restricted = FileSystem.of(_NoRandomAccessFs(memory));
    final restrictedPath = Path.parse('/archive.zip', context: restricted.path);
    expect(restricted.supportsRandomAccess, isFalse);
    await updateZip(restricted, restrictedPath, (rewriter) async {
      await rewriter.copyAll(where: (entry) => entry.name != 'remove.txt');
      await rewriter.addBytes('fallback.txt', utf8.encode('fallback'));
    });
    final reader = await openZipReader(restricted, restrictedPath);
    expect((await reader.findEntry('remove.txt')), isNull);
    expect(
      await reader.readBytes((await reader.findEntry('fallback.txt'))!),
      utf8.encode('fallback'),
    );
    await reader.close();
    expect(await rootNames(restricted), ['archive.zip']);
  });

  test('preserves the archive comment unless overridden or cleared', () async {
    await updateZip(fs, zipPath, (rewriter) async {
      await rewriter.copyAll();
    });
    var reader = await openZipReader(fs, zipPath);
    expect(reader.comment, 'initial');
    await reader.close();

    await updateZip(fs, zipPath, (rewriter) async {
      await rewriter.copyAll();
    }, comment: '');
    reader = await openZipReader(fs, zipPath);
    expect(reader.comment, isNull);
    await reader.close();

    await updateZip(fs, zipPath, (rewriter) async {
      await rewriter.copyAll();
    }, comment: 'changed');
    reader = await openZipReader(fs, zipPath);
    expect(reader.comment, 'changed');
    await reader.close();
  });

  test('cleans up when rewriter construction or finalization fails', () async {
    final original = await readBytes(fs, zipPath);
    await expectLater(
      updateZip(fs, zipPath, (rewriter) async {
        await rewriter.copyAll();
      }, comment: 'x' * 65536),
      throwsA(isA<ArgumentError>()),
    );
    expect(await readBytes(fs, zipPath), original);
    expect(await rootNames(fs), ['archive.zip']);

    final marker = StateError('after close');
    await expectLater(
      updateZip(fs, zipPath, (rewriter) async {
        await rewriter.close();
        throw marker;
      }),
      throwsA(same(marker)),
    );
    expect(await readBytes(fs, zipPath), original);
    expect(await rootNames(fs), ['archive.zip']);
  });

  test(
    'propagates atomicMove failures and removes the temporary file',
    () async {
      final original = await readBytes(fs, zipPath);
      final marker = StateError('move failed');
      final failing = _FailingAtomicMoveFs(fs, marker);

      await expectLater(
        updateZip(failing, zipPath, (rewriter) async {
          await rewriter.copyAll();
          await rewriter.addBytes('moved.txt', utf8.encode('moved'));
        }),
        throwsA(same(marker)),
      );
      expect(failing.movedSource, isNotNull);
      expect(failing.movedSource!.name, startsWith('.archive.zip.tmp-'));
      expect(failing.sourceExisted, isTrue);
      expect(failing.movedTarget?.name, 'archive.zip');
      expect(await readBytes(fs, zipPath), original);
      expect(await rootNames(fs), ['archive.zip']);

      // Handles were closed, so the original archive can still be updated.
      await updateZip(fs, zipPath, (rewriter) async {
        await rewriter.copyAll();
      });
      final reader = await openZipReader(fs, zipPath);
      expect((await reader.findEntry('moved.txt')), isNull);
      await reader.close();
    },
  );

  test('retries temporary file creation when it already exists', () async {
    final colliding = _CollidingTempFs(fs);
    await updateZip(colliding, zipPath, (rewriter) async {
      await rewriter.copyAll();
      await rewriter.addBytes('retried.txt', utf8.encode('retried'));
    });

    expect(colliding.attempts, hasLength(2));
    expect(colliding.attempts[0].name, startsWith('.archive.zip.tmp-'));
    expect(colliding.attempts[1].name, startsWith('.archive.zip.tmp-'));
    expect(
      colliding.attempts[1].toString(),
      isNot(colliding.attempts[0].toString()),
    );
    expect(await rootNames(fs), ['archive.zip']);
    final reader = await openZipReader(fs, zipPath);
    expect(
      await reader.readBytes((await reader.findEntry('retried.txt'))!),
      utf8.encode('retried'),
    );
    await reader.close();
  });

  test(
    'propagates reader close failures and removes the temporary file',
    () async {
      final original = await readBytes(fs, zipPath);
      final marker = StateError('reader close failed');
      final failing = FileSystem.of(_FailingCloseFs(memory, marker));
      final failingPath = Path.parse('/archive.zip', context: failing.path);

      await expectLater(
        updateZip(failing, failingPath, (rewriter) async {
          await rewriter.copyAll();
          await rewriter.addBytes('closed.txt', utf8.encode('closed'));
        }),
        throwsA(same(marker)),
      );
      expect(await readBytes(fs, zipPath), original);
      expect(await rootNames(fs), ['archive.zip']);
    },
  );
}

final class _StreamSource implements AsyncSource {
  _StreamSource(this.bytes);

  final Uint8List bytes;
  int _offset = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_offset >= bytes.length) return -1;
    final remaining = bytes.length - _offset;
    final count = byteCount < remaining ? byteCount : remaining;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {}
}
