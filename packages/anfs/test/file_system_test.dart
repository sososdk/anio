import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:fs_shim/fs_shim.dart' as fs_shim;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';

final class _RestrictedFs implements fs_shim.FileSystem {
  _RestrictedFs(
    this._delegate, {
    this.supportsLinkValue = false,
    this.supportsFileLinkValue = false,
  });

  final fs_shim.FileSystem _delegate;
  final bool supportsLinkValue;
  final bool supportsFileLinkValue;

  @override
  bool get supportsLink => supportsLinkValue;

  @override
  bool get supportsFileLink => supportsFileLinkValue;

  @override
  bool get supportsRandomAccess => false;

  @override
  p.Context get path => _delegate.path;

  @override
  Future<fs_shim.FileSystemEntityType> type(
    String path, {
    bool followLinks = true,
  }) => _delegate.type(path, followLinks: followLinks);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  ensureLocationStub();
  late FileSystem fs;

  Path path(String value) => Path.parse(value, context: fs.path);

  setUp(() {
    fs = FileSystem.of(fs_memory.newFileSystemMemory());
  });

  group('FileSystem basics', () {
    test('wraps an fs_shim file system and exposes capabilities', () {
      final delegate = fs_memory.newFileSystemMemory();
      final wrapped = FileSystem.of(delegate);
      expect(wrapped, isA<FsShimFileSystem>());
      expect((wrapped as FsShimFileSystem).delegate, same(delegate));
      expect(wrapped.path.style, Style.posix);
      expect(wrapped.supportsLink, isTrue);
      expect(wrapped.supportsFileLink, isTrue);
      expect(wrapped.supportsRandomAccess, isTrue);
      expect(wrapped.currentDirectory, path('/'));
    });

    test('exists and metadata', () async {
      final file = path('/dir/file.txt');
      await fs.createDirectories(path('/dir'));
      expect(await fs.exists(file), isFalse);
      expect(await fs.metadataOrNull(file), isNull);
      await expectLater(fs.metadata(file), throwsA(isA<FileSystemException>()));

      await fs.write(file, (sink) => sink.writeString('hello'));
      expect(await fs.exists(file), isTrue);
      final metadata = await fs.metadata(file);
      expect(metadata.isRegularFile, isTrue);
      expect(metadata.isDirectory, isFalse);
      expect(metadata.isSymlink, isFalse);
      expect(metadata.size, 5);
      expect(metadata.lastModifiedAtMillis, isNotNull);
      expect(metadata.createdAtMillis, isNull);
      expect(metadata.lastAccessedMillis, isNull);
      expect(metadata.symlinkTarget, isNull);

      final dirMetadata = await fs.metadata(path('/dir'));
      expect(dirMetadata.isDirectory, isTrue);
      expect(await fs.metadataOrNull(path('/missing')), isNull);
    });

    test('symbolic link metadata and followLinks', () async {
      final target = path('/target.txt');
      final link = path('/link.txt');
      await fs.write(target, (sink) => sink.writeString('abc'));
      await fs.createSymlink(link, target);

      final linkMetadata = await fs.metadata(link, followLinks: false);
      expect(linkMetadata.isSymlink, isTrue);
      expect(linkMetadata.symlinkTarget, target);
      expect(linkMetadata.size, 0);
      expect(linkMetadata.lastModifiedAtMillis, isNull);

      final followed = await fs.metadata(link);
      expect(followed.isRegularFile, isTrue);
      expect(followed.size, 3);
      expect(await fs.exists(link), isTrue);
      expect(await fs.exists(link, followLinks: false), isTrue);

      final broken = path('/broken');
      await fs.createSymlink(broken, path('/missing-target'));
      final brokenMetadata = await fs.metadata(broken, followLinks: false);
      expect(brokenMetadata.isSymlink, isTrue);
      expect(brokenMetadata.symlinkTarget, path('/missing-target'));
      expect(brokenMetadata.size, 0);
      expect(brokenMetadata.lastModifiedAtMillis, isNull);
      expect(await fs.exists(broken), isFalse);
      expect(await fs.exists(broken, followLinks: false), isTrue);
      expect(await fs.metadataOrNull(broken), isNull);
    });
  });

  group('list', () {
    test('lists direct children and descendants', () async {
      await fs.createDirectories(path('/root/sub/deep'));
      await fs.write(path('/root/a.txt'), (s) => s.writeString('a'));
      await fs.write(path('/root/sub/b.txt'), (s) => s.writeString('b'));
      await fs.write(path('/root/sub/deep/c.txt'), (s) => s.writeString('c'));

      final direct = await fs.list(path('/root')).toList();
      expect(direct.toSet(), {path('/root/a.txt'), path('/root/sub')});
      final all = await fs.listRecursively(path('/root')).toList();
      expect(all.toSet(), {
        path('/root/a.txt'),
        path('/root/sub'),
        path('/root/sub/b.txt'),
        path('/root/sub/deep'),
        path('/root/sub/deep/c.txt'),
      });
    });

    test('errors for missing and non-directory paths', () async {
      await expectLater(
        fs.list(path('/missing')).toList(),
        throwsA(isA<FileSystemException>()),
      );
      await fs.write(path('/file'), (s) => s.writeString('x'));
      await expectLater(
        fs.listRecursively(path('/file')).toList(),
        throwsA(isA<FileSystemException>()),
      );
    });
  });

  group('directories', () {
    test('createDirectory requires an existing parent', () async {
      await expectLater(
        fs.createDirectory(path('/a/b')),
        throwsA(isA<FileSystemException>()),
      );
      await fs.createDirectory(path('/a'));
      await fs.createDirectory(path('/a/b'));
      expect(await fs.exists(path('/a/b')), isTrue);
      await fs.createDirectory(path('/a/b'));
      await expectLater(
        fs.createDirectory(path('/a/b'), mustCreate: true),
        throwsA(isA<FileSystemException>()),
      );
      await fs.write(path('/a/file'), (s) => s.writeString('x'));
      await expectLater(
        fs.createDirectory(path('/a/file')),
        throwsA(isA<FileSystemException>()),
      );

      // A link to a directory counts as an existing directory unless
      // mustCreate is set.
      await fs.createSymlink(path('/dir-link'), path('/a/b'));
      await fs.createDirectory(path('/dir-link'));
      await fs.createDirectories(path('/dir-link'));
      await expectLater(
        fs.createDirectory(path('/dir-link'), mustCreate: true),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('createDirectories creates missing parents', () async {
      await fs.createDirectories(path('/x/y/z'));
      expect(await fs.exists(path('/x/y/z')), isTrue);
      await fs.createDirectories(path('/x/y/z'));
      await expectLater(
        fs.createDirectories(path('/x/y/z'), mustCreate: true),
        throwsA(isA<FileSystemException>()),
      );
    });
  });

  group('delete', () {
    test('deletes files, empty directories and links', () async {
      await fs.createDirectories(path('/d'));
      await fs.write(path('/d/file'), (s) => s.writeString('x'));
      await expectLater(
        fs.delete(path('/d')),
        throwsA(isA<FileSystemException>()),
      );
      await fs.delete(path('/d/file'));
      expect(await fs.exists(path('/d/file')), isFalse);
      await fs.delete(path('/d'));
      expect(await fs.exists(path('/d')), isFalse);

      await fs.delete(path('/missing'));
      await expectLater(
        fs.delete(path('/missing'), mustExist: true),
        throwsA(isA<FileSystemException>()),
      );

      final target = path('/target');
      await fs.write(target, (s) => s.writeString('keep'));
      await fs.createSymlink(path('/link'), target);
      await fs.delete(path('/link'));
      expect(await fs.exists(path('/link'), followLinks: false), isFalse);
      expect(await fs.exists(target), isTrue);
    });

    test(
      'deleteRecursively removes contents without following links',
      () async {
        await fs.createDirectories(path('/tree/sub'));
        await fs.write(path('/tree/a.txt'), (s) => s.writeString('a'));
        await fs.write(path('/tree/sub/b.txt'), (s) => s.writeString('b'));
        final outside = path('/outside');
        await fs.write(outside, (s) => s.writeString('keep'));
        await fs.createSymlink(path('/tree/link'), outside);

        await fs.deleteRecursively(path('/tree'));
        expect(await fs.exists(path('/tree')), isFalse);
        expect(await fs.exists(outside), isTrue);
        await fs.deleteRecursively(path('/missing'));
        await expectLater(
          fs.deleteRecursively(path('/missing'), mustExist: true),
          throwsA(isA<FileSystemException>()),
        );
      },
    );
  });

  group('atomicMove', () {
    test('moves and replaces files, directories and links', () async {
      await fs.write(path('/a.txt'), (s) => s.writeString('a'));
      await fs.write(path('/b.txt'), (s) => s.writeString('b'));
      await fs.atomicMove(path('/a.txt'), path('/b.txt'));
      expect(await fs.exists(path('/a.txt')), isFalse);
      expect(await fs.read(path('/b.txt'), (s) => s.readString()), 'a');

      await fs.createDirectories(path('/d1/sub'));
      await fs.write(path('/d1/sub/x.txt'), (s) => s.writeString('x'));
      await fs.createDirectories(path('/d2'));
      await fs.write(path('/d2/old.txt'), (s) => s.writeString('old'));
      await fs.atomicMove(path('/d1'), path('/d2'));
      expect(await fs.exists(path('/d1')), isFalse);
      expect(await fs.exists(path('/d2/old.txt')), isFalse);
      expect(await fs.read(path('/d2/sub/x.txt'), (s) => s.readString()), 'x');

      await fs.createSymlink(path('/link'), path('/b.txt'));
      await fs.atomicMove(path('/link'), path('/link2'));
      expect(await fs.exists(path('/link'), followLinks: false), isFalse);
      final moved = await fs.metadata(path('/link2'), followLinks: false);
      expect(moved.isSymlink, isTrue);

      await fs.atomicMove(path('/b.txt'), path('/b.txt'));
      expect(await fs.exists(path('/b.txt')), isTrue);

      await expectLater(
        fs.atomicMove(path('/missing'), path('/x')),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.atomicMove(path('/missing'), path('/missing')),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.atomicMove(path('/b.txt'), path('/no-parent/x')),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('rejects moving a path into its ancestor or into itself', () async {
      await fs.createDirectories(path('/a/b'));
      await fs.write(path('/a/b/file.txt'), (s) => s.writeString('keep'));
      await expectLater(
        fs.atomicMove(path('/a/b'), path('/a')),
        throwsA(isA<FileSystemException>()),
      );
      expect(await fs.exists(path('/a/b/file.txt')), isTrue);

      await fs.createDirectories(path('/a/b/target'));
      await expectLater(
        fs.atomicMove(path('/a'), path('/a/b/target')),
        throwsA(isA<FileSystemException>()),
      );
      expect(await fs.exists(path('/a/b/file.txt')), isTrue);
      expect(await fs.exists(path('/a/b/target')), isTrue);
    });
  });

  test(
    'resolves symlink targets containing .. after resolved symlink components',
    () async {
      final raw = fs_memory.newFileSystemMemory();
      final localFs = FileSystem.of(raw);
      Path p(String value) => Path.parse(value, context: localFs.path);
      await localFs.createDirectories(p('/a'));
      await localFs.createDirectories(p('/b/sub'));
      await localFs.write(p('/a/target.txt'), (s) => s.writeString('wrong-a'));
      await localFs.write(p('/b/target.txt'), (s) => s.writeString('right-b'));
      await raw.link('/a/link').create('/b/sub');
      await raw.link('/alias').create('/a/link/..');
      expect(await raw.link('/alias').target(), '/a/link/..');

      // `/alias` resolves through `/a/link` to `/b/sub/..`, i.e. `/b`.
      // Moving `/b/target.txt` onto `/alias/target.txt` is therefore a
      // same-path no-op; lexical normalization would resolve `/alias` to
      // `/a` and move the file over `/a/target.txt`.
      await localFs.atomicMove(p('/b/target.txt'), p('/alias/target.txt'));
      expect(
        await localFs.read(p('/a/target.txt'), (s) => s.readString()),
        'wrong-a',
      );
      expect(
        await localFs.read(p('/b/target.txt'), (s) => s.readString()),
        'right-b',
      );

      await localFs.atomicMove(p('/b/target.txt'), p('/alias/out.txt'));
      expect(await localFs.exists(p('/b/target.txt')), isFalse);
      expect(
        await localFs.read(p('/b/out.txt'), (s) => s.readString()),
        'right-b',
      );
      expect(await localFs.exists(p('/a/out.txt')), isFalse);
    },
  );

  test(
    'symlink targets with missing or non-directory components fail',
    () async {
      final raw = fs_memory.newFileSystemMemory();
      final localFs = FileSystem.of(raw);
      Path p(String value) => Path.parse(value, context: localFs.path);
      await localFs.createDirectories(p('/a'));
      await localFs.write(p('/a/target.txt'), (s) => s.writeString('keep-a'));
      await localFs.write(p('/b.txt'), (s) => s.writeString('keep-b'));
      await localFs.write(p('/file'), (s) => s.writeString('regular'));
      await raw.link('/alias-missing').create('/a/missing/..');
      await raw.link('/alias-file').create('/file/..');

      await expectLater(
        localFs.atomicMove(p('/b.txt'), p('/alias-missing/target.txt')),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        localFs.atomicMove(p('/b.txt'), p('/alias-file/target.txt')),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        await localFs.read(p('/a/target.txt'), (s) => s.readString()),
        'keep-a',
      );
      expect(await localFs.read(p('/b.txt'), (s) => s.readString()), 'keep-b');
    },
  );

  test('checks aliases through symbolic-link parent directories', () async {
    final dir = path('/books');
    final file = dir / 'x.txt';
    await fs.createDirectories(dir);
    await fs.write(file, (s) => s.writeString('keep'));
    await fs.write(dir / 'other.txt', (s) => s.writeString('other'));
    await fs.createSymlink(path('/alias'), dir);

    await expectLater(
      fs.atomicMove(path('/alias/x.txt'), dir),
      throwsA(isA<FileSystemException>()),
    );
    expect(await fs.read(file, (s) => s.readString()), 'keep');
    expect(await fs.read(dir / 'other.txt', (s) => s.readString()), 'other');

    await fs.atomicMove(path('/alias/x.txt'), file);
    expect(await fs.read(file, (s) => s.readString()), 'keep');

    await fs.atomicMove(path('/alias/x.txt'), dir / 'moved.txt');
    expect(await fs.exists(file), isFalse);
    expect(await fs.read(dir / 'moved.txt', (s) => s.readString()), 'keep');
  });

  group('copy', () {
    test('copies file bytes and replaces an existing target', () async {
      await fs.write(path('/a.txt'), (s) => s.writeString('hello world'));
      await fs.write(path('/b.txt'), (s) => s.writeString('old'));
      await fs.copy(path('/a.txt'), path('/b.txt'));
      expect(
        await fs.read(path('/b.txt'), (s) => s.readString()),
        'hello world',
      );

      await fs.write(path('/big.bin'), (s) async {
        final data = Uint8List(200 * 1024);
        for (var i = 0; i < data.length; i++) {
          data[i] = i & 0xFF;
        }
        await s.writeBytes(data);
      });
      await fs.copy(path('/big.bin'), path('/big-copy.bin'));
      final copied = await fs.read(
        path('/big-copy.bin'),
        (s) => s.readByteString(),
      );
      expect(copied.length, 200 * 1024);
      expect(copied[0], 0);
      expect(copied[255], 255);

      await fs.copy(path('/a.txt'), path('/a.txt'));
      expect(
        await fs.read(path('/a.txt'), (s) => s.readString()),
        'hello world',
      );

      await expectLater(
        fs.copy(path('/missing'), path('/x')),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.copy(path('/missing'), path('/missing')),
        throwsA(isA<FileSystemException>()),
      );
      await fs.createDirectories(path('/dir'));
      await expectLater(
        fs.copy(path('/dir'), path('/x')),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.copy(path('/a.txt'), path('/dir')),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.copy(path('/a.txt'), path('/no-parent/x')),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('does not corrupt the source when the target links to it', () async {
      final source = path('/source.txt');
      final link = path('/link.txt');
      await fs.write(source, (s) => s.writeString('source data'));
      await fs.createSymlink(link, source);
      await fs.copy(source, link);
      expect(await fs.read(source, (s) => s.readString()), 'source data');
      final metadata = await fs.metadata(link, followLinks: false);
      expect(metadata.isSymlink, isTrue);
    });

    test(
      'detects same-file aliases through symlink directories and source links',
      () async {
        final dir = path('/data');
        final file = dir / 'file.txt';
        await fs.createDirectories(dir);
        await fs.write(file, (s) => s.writeString('payload'));
        await fs.createSymlink(path('/dir-link'), dir);
        await fs.createSymlink(path('/file-link'), file);

        await fs.copy(file, path('/dir-link/file.txt'));
        expect(await fs.read(file, (s) => s.readString()), 'payload');
        await fs.copy(path('/file-link'), file);
        expect(await fs.read(file, (s) => s.readString()), 'payload');
        await fs.copy(file, path('/file-link'));
        expect(await fs.read(file, (s) => s.readString()), 'payload');
      },
    );
  });

  group('canonicalize and symlinks', () {
    test(
      'canonicalize resolves relative paths against currentDirectory',
      () async {
        final result = await fs.canonicalize(path('a/./b/../c'));
        expect(result, path('/a/c'));
        expect(await fs.canonicalize(path('/x/../y')), path('/y'));
        expect(await fs.exists(result), isFalse);
      },
    );

    test('unsupported capabilities throw UnsupportedError', () async {
      final restricted = FileSystem.of(
        _RestrictedFs(fs_memory.newFileSystemMemory()),
      );
      final link = Path.parse('/link', context: restricted.path);
      final target = Path.parse('/target', context: restricted.path);
      await expectLater(
        restricted.createSymlink(link, target),
        throwsA(isA<UnsupportedError>()),
      );
      await expectLater(
        restricted.openReadOnly(target),
        throwsA(isA<UnsupportedError>()),
      );
      await expectLater(
        restricted.openReadWrite(target),
        throwsA(isA<UnsupportedError>()),
      );

      final memory = fs_memory.newFileSystemMemory();
      final writer = FileSystem.of(memory);
      await writer.write(
        Path.parse('/file.txt', context: writer.path),
        (s) => s.writeString('x'),
      );
      final noFileLinks = FileSystem.of(
        _RestrictedFs(
          memory,
          supportsLinkValue: true,
          supportsFileLinkValue: false,
        ),
      );
      final file = Path.parse('/file.txt', context: noFileLinks.path);
      final linkPath = Path.parse('/link', context: noFileLinks.path);
      await expectLater(
        noFileLinks.createSymlink(linkPath, file),
        throwsA(isA<UnsupportedError>()),
      );
    });
  });
}
