@TestOn('vm')
library;

import 'dart:io' as io;
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:test/test.dart';

void main() {
  late io.Directory tempDir;
  late FileSystem fs;
  late Path tempPath;

  setUp(() async {
    tempDir = await io.Directory.systemTemp.createTemp('anfs_test_');
    fs = FileSystem.system();
    tempPath = Path.parse(tempDir.path, context: fs.path);
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('io FileSystem', () {
    test(
      'system file system reports capabilities and current directory',
      () async {
        expect(fs, isA<FsShimFileSystem>());
        expect(fs.supportsLink, isTrue);
        expect(fs.supportsRandomAccess, isTrue);
        expect(system, isA<FsShimFileSystem>());
        expect(fs.path.style, Style.platform);
        expect(
          fs.currentDirectory,
          Path.parse(io.Directory.current.path, context: fs.path),
        );
      },
    );

    test(
      'writes and reads real files through anio sources and sinks',
      () async {
        final file = tempPath / 'hello.txt';
        final sink = await fs.sink(file);
        await sink.write(Buffer()..writeString('hello '), 6);
        await sink.write(Buffer()..writeString('disk'), 4);
        await sink.flush();
        // Flushing an io file sink makes the bytes visible before close.
        expect(io.File(file.toString()).readAsStringSync(), 'hello disk');
        await sink.close();
        expect(io.File(file.toString()).readAsStringSync(), 'hello disk');

        // Read a file created by dart:io.
        io.File(
          file.toString(),
        ).writeAsBytesSync(Uint8List.fromList([1, 2, 3]));
        final source = await fs.source(file);
        final bytes = await source.buffer().readByteString();
        expect(bytes.toList(), [1, 2, 3]);
        await source.close();
      },
    );

    test('appendingSink appends and honors mustExist', () async {
      final file = tempPath / 'append.txt';
      io.File(file.toString()).writeAsStringSync('first');
      final sink = await fs.appendingSink(file);
      await sink.write(Buffer()..writeString('+second'), 7);
      await sink.close();
      expect(io.File(file.toString()).readAsStringSync(), 'first+second');

      await expectLater(
        fs.appendingSink(tempPath / 'missing.txt', mustExist: true),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.sink(file, mustCreate: true),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.sink(tempPath / 'no-parent' / 'file.txt'),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('openReadWrite performs random writes on a real file', () async {
      final file = tempPath / 'rw.bin';
      io.File(file.toString()).writeAsStringSync('abcdef');
      final handle = await fs.openReadWrite(file);
      expect(await handle.length(), 6);
      await handle.write(1, Buffer()..writeString('XY'), 2);
      final out = Buffer();
      expect(await handle.read(0, out, 6), 6);
      expect(out.readString(), 'aXYdef');
      await handle.flush();
      await handle.close();
      expect(io.File(file.toString()).readAsStringSync(), 'aXYdef');

      final readOnly = await fs.openReadOnly(file);
      await expectLater(
        readOnly.write(0, Buffer()..writeString('Z'), 1),
        throwsStateError,
      );
      await expectLater(readOnly.resize(0), throwsStateError);
      await readOnly.close();
    });

    test('file handle serializes concurrent calls on io', () async {
      final file = tempPath / 'concurrent.bin';
      io.File(file.toString()).writeAsStringSync('0123456789');
      final handle = await fs.openReadWrite(file);
      final b1 = Buffer();
      final b2 = Buffer();
      final f1 = handle.read(0, b1, 5);
      final f2 = handle.read(5, b2, 5);
      final f3 = handle.length();
      final f4 = handle.write(0, Buffer()..writeString('XXXXX'), 5);
      expect(await f1, 5);
      expect(await f2, 5);
      expect(await f3, 10);
      await f4;
      expect(b1.readString(), '01234');
      expect(b2.readString(), '56789');
      final b3 = Buffer();
      expect(await handle.read(0, b3, 5), 5);
      expect(b3.readString(), 'XXXXX');
      await handle.close();
    });

    test('copy, atomicMove, list and delete on real files', () async {
      final dir = tempPath / 'dir';
      await fs.createDirectories(dir / 'sub');
      final a = dir / 'a.txt';
      final b = dir / 'b.txt';
      await fs.write(a, (s) async {
        final data = Uint8List(100 * 1024);
        for (var i = 0; i < data.length; i++) {
          data[i] = i & 0xFF;
        }
        await s.writeBytes(data);
      });
      await fs.copy(a, b);
      expect(await fs.metadata(b).then((m) => m.size), 100 * 1024);

      final moved = dir / 'moved.txt';
      await fs.atomicMove(b, moved);
      expect(await fs.exists(b), isFalse);
      expect(await fs.exists(moved), isTrue);

      // Move over an existing file.
      await fs.write(dir / 'sub' / 'target.txt', (s) => s.writeString('old'));
      await fs.atomicMove(moved, dir / 'sub' / 'target.txt');
      expect(await fs.exists(moved), isFalse);
      expect(
        await fs.read(dir / 'sub' / 'target.txt', (s) => s.readString()),
        isNotEmpty,
      );

      final listed = await fs.listRecursively(dir).toList();
      expect(listed, contains(a));
      expect(listed, contains(dir / 'sub'));
      expect(listed, contains(dir / 'sub' / 'target.txt'));

      await fs.deleteRecursively(dir);
      expect(await fs.exists(dir), isFalse);
      await expectLater(
        fs.deleteRecursively(dir, mustExist: true),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('canonicalize and symlinks on io', () async {
      final relative = Path.parse('anfs_relative_probe', context: fs.path);
      final canonical = await fs.canonicalize(relative);
      expect(canonical.isAbsolute, isTrue);
      expect(canonical.name, 'anfs_relative_probe');
      expect(
        canonical.parent,
        Path.parse(io.Directory.current.path, context: fs.path),
      );

      final target = tempPath / 'target.txt';
      final link = tempPath / 'link.txt';
      await fs.write(target, (s) => s.writeString('linked'));
      if (!fs.supportsFileLink) {
        return;
      }
      await fs.createSymlink(link, target);
      final metadata = await fs.metadata(link, followLinks: false);
      expect(metadata.isSymlink, isTrue);
      expect(metadata.symlinkTarget, target);
      expect(await fs.read(link, (s) => s.readString()), 'linked');
      await fs.delete(link);
      expect(await fs.exists(link, followLinks: false), isFalse);
      expect(await fs.exists(target), isTrue);

      // Copying onto a link that points at the source is a no-op.
      await fs.createSymlink(link, target);
      await fs.copy(target, link);
      expect(await fs.read(target, (s) => s.readString()), 'linked');
      expect((await fs.metadata(link, followLinks: false)).isSymlink, isTrue);
    });
  });
}
