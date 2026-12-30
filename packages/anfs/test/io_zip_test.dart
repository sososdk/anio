@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anfs/zip.dart';
import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart' as anzip;
import 'package:test/test.dart';

import 'src/encrypted_fixtures.dart';
import 'src/split_zip_builder.dart';

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.data);

  final Uint8List data;
  int _offset = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_offset >= data.length) return -1;
    final remaining = data.length - _offset;
    var count = byteCount < 31 ? byteCount : 31;
    if (count > remaining) count = remaining;
    sink.writeBytes(Uint8List.sublistView(data, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {}
}

void main() {
  late io.Directory tempDir;
  late FileSystem fs;
  late Path tempPath;

  setUp(() async {
    tempDir = await io.Directory.systemTemp.createTemp('anfs_zip_test_');
    fs = FileSystem.system();
    tempPath = Path.parse(tempDir.path, context: fs.path);
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('writes ZIP to a real file sink and reads it through anfs', () async {
    final zipPath = tempPath / 'disk.zip';
    final sink = await fs.sink(zipPath);
    final writer = anzip.ZipWriter(sink, comment: 'written to disk');
    await writer.addBytes('hello.txt', utf8.encode('Hello from disk!'));
    await writer.addSource(
      'streamed.bin',
      _ChunkedSource(
        Uint8List.fromList(List<int>.generate(5000, (i) => i & 0xFF)),
      ),
    );
    await writer.addDirectory('dir');
    await writer.close();

    final reader = await fs.openZipReader(zipPath);
    expect(reader.comment, 'written to disk');
    expect(
      await reader.readBytes((await reader.findEntry('hello.txt'))!),
      utf8.encode('Hello from disk!'),
    );
    expect(
      await reader.readBytes((await reader.findEntry('streamed.bin'))!),
      List<int>.generate(5000, (i) => i & 0xFF),
    );
    await reader.close();

    final zipFs = await fs.openZip(zipPath);
    final zipReader = Path.parse('/hello.txt', context: zipFs.path);
    expect(
      await zipFs.read(zipReader, (source) => source.readString()),
      'Hello from disk!',
    );
    expect(await zipFs.exists(Path.parse('/dir', context: zipFs.path)), isTrue);
    await expectLater(
      zipFs.sink(Path.parse('/new.txt', context: zipFs.path)),
      throwsA(isA<FileSystemException>()),
    );
    await zipFs.close();
    await zipFs.close();
  });

  test('reports missing and invalid files from the host file system', () async {
    await expectLater(
      fs.openZipReader(tempPath / 'missing.zip'),
      throwsA(isA<FileSystemException>()),
    );

    final invalidPath = tempPath / 'invalid.zip';
    await fs.write(invalidPath, (sink) async {
      final bytes = Uint8List(64);
      final buffer = Buffer()..writeBytes(bytes);
      await sink.write(buffer, bytes.length);
    });
    await expectLater(fs.openZip(invalidPath), throwsA(isA<ZipException>()));
  });

  test('updates ZIP on a real file system and cleans up on failure', () async {
    final zipPath = tempPath / 'update.zip';
    final sink = await fs.sink(zipPath);
    final writer = anzip.ZipWriter(sink);
    await writer.addBytes('a.txt', utf8.encode('a'));
    await writer.addBytes('b.txt', utf8.encode('b'));
    await writer.close();

    await updateZip(fs, zipPath, (rewriter) async {
      await rewriter.copyAll(where: (entry) => entry.name != 'b.txt');
      await rewriter.addBytes('c.txt', utf8.encode('c'));
    }, comment: 'updated on disk');

    final reader = await fs.openZipReader(zipPath);
    expect(reader.comment, 'updated on disk');
    expect((await reader.readEntries()).map((entry) => entry.name), [
      'a.txt',
      'c.txt',
    ]);
    expect(
      await reader.readBytes((await reader.findEntry('c.txt'))!),
      utf8.encode('c'),
    );
    await reader.close();

    final before = await io.File(zipPath.toString()).readAsBytes();
    await expectLater(
      updateZip(fs, zipPath, (rewriter) async {
        await rewriter.addBytes('partial.txt', const <int>[1]);
        throw StateError('fail');
      }),
      throwsA(isA<StateError>()),
    );
    expect(await io.File(zipPath.toString()).readAsBytes(), before);
    final remaining = tempDir
        .listSync()
        .map((entity) => entity.uri.pathSegments.last)
        .toList();
    expect(remaining, ['update.zip']);
  });

  test(
    'opens multi-part files on a real file system and closes handles',
    () async {
      final fixture = await buildMultiDiskZip(
        entries: [
          anzip.ZipEntryData.bytes(
            'one.txt',
            utf8.encode('part one data'),
            compression: anzip.ZipCompression.store,
          ),
          anzip.ZipEntryData.bytes('two.txt', utf8.encode('part two data')),
        ],
        partCount: 2,
        splitDataEntries: const <int>{0},
        chunkCuts: const <int>[1],
      );
      final paths = <Path>[];
      for (var i = 0; i < fixture.parts.length; i++) {
        final path = tempPath / 'multi.z0${i + 1}';
        final file = io.File(path.toString());
        await file.writeAsBytes(fixture.parts[i]);
        paths.add(path);
      }

      final reader = await fs.openZipReaderParts(paths);
      expect(
        await reader.readBytes((await reader.findEntry('one.txt'))!),
        utf8.encode('part one data'),
      );
      await reader.close();

      final zipFs = await fs.openZipParts(paths);
      expect(
        await zipFs.read(
          Path.parse('/two.txt', context: zipFs.path),
          (source) => source.readString(),
        ),
        'part two data',
      );
      await zipFs.close();

      for (final path in paths) {
        await io.File(path.toString()).delete();
      }
    },
  );

  test(
    'closes earlier real file handles when a later part is missing',
    () async {
      final firstPath = tempPath / 'only.z01';
      await io.File(firstPath.toString()).writeAsBytes(List<int>.filled(32, 0));
      final missing = tempPath / 'missing.z02';
      await expectLater(
        fs.openZipReaderParts(<Path>[firstPath, missing]),
        throwsA(isA<FileSystemException>()),
      );
      await io.File(firstPath.toString()).delete();
    },
  );

  test('reads encrypted ZIP with password on a real file system', () async {
    final zipPath = tempPath / 'encrypted.zip';
    await io.File(
      zipPath.toString(),
    ).writeAsBytes(base64.decode(winZipAesFixtureBase64));
    final zipFs = await fs.openZip(zipPath, password: 'aes-password');
    expect(
      await zipFs.read(
        Path.parse('/aes256_deflate.txt', context: zipFs.path),
        (source) => source.readString(),
      ),
      'aes 256 deflated payload ' * 180,
    );
    await zipFs.close();
    await io.File(zipPath.toString()).delete();
  });
}
