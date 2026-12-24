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

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.bytes);

  final Uint8List bytes;
  static const int chunkSize = 23;
  int _offset = 0;
  bool closed = false;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (closed) throw StateError('closed');
    if (_offset >= bytes.length) return -1;
    var count = byteCount < chunkSize ? byteCount : chunkSize;
    final remaining = bytes.length - _offset;
    if (count > remaining) count = remaining;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

void main() {
  late io.Directory tempDir;
  late FileSystem fs;
  late Path base;

  setUp(() async {
    tempDir = await io.Directory.systemTemp.createTemp('anfs_extract_stream_');
    fs = FileSystem.system();
    base = Path.parse(tempDir.path, context: fs.path);
  });

  tearDown(() {
    // Recursive deletion fails on Windows if a file source handle was leaked.
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> writeStreamedArchive(Path path) async {
    final payload = Uint8List.fromList(
      List<int>.generate(20000, (i) => (i * 13 + 5) & 0xFF),
    );
    final sink = await fs.sink(path);
    final writer = anzip.ZipWriter(sink);
    await writer.addSource(
      'folder/data.bin',
      _ChunkedSource(payload),
      compression: anzip.ZipCompression.store,
    );
    await writer.addSource(
      'folder/notes.txt',
      _ChunkedSource(utf8.encode('streamed disk content ' * 20)),
      compression: anzip.ZipCompression.deflate,
    );
    await writer.close();
  }

  test(
    'streams a real file source to disk and releases the source handle',
    () async {
      final zipPath = base.resolve('archive.zip');
      await writeStreamedArchive(zipPath);
      final dest = base.resolve('out');
      final source = await fs.source(zipPath);
      await extractZipStream(fs, source, dest);
      final sep = io.Platform.pathSeparator;
      expect(
        io.File(
          '${dest.toString()}$sep${'folder'}$sep${'data.bin'}',
        ).readAsBytesSync(),
        List<int>.generate(20000, (i) => (i * 13 + 5) & 0xFF),
      );
      expect(
        io.File(
          '${dest.toString()}$sep${'folder'}$sep${'notes.txt'}',
        ).readAsStringSync(),
        'streamed disk content ' * 20,
      );
      expect(io.Directory(dest.toString()).listSync().length, 1);
      // tearDown recursive delete verifies no handle remains open.
    },
  );

  test(
    'closeInput false leaves a real file source open for the caller',
    () async {
      final zipPath = base.resolve('archive.zip');
      await writeStreamedArchive(zipPath);
      final dest = base.resolve('out');
      final source = await fs.source(zipPath);
      await extractZipStream(fs, source, dest, closeInput: false);
      await source.close();
      expect(
        io.File(
          '${dest.toString()}${io.Platform.pathSeparator}folder'
          '${io.Platform.pathSeparator}notes.txt',
        ).existsSync(),
        isTrue,
      );
    },
  );

  test(
    'real disk failure preserves existing file and rejects symlink ancestors',
    () async {
      final zipPath = base.resolve('archive.zip');
      await writeStreamedArchive(zipPath);
      final dest = base.resolve('out');
      final dataPath = io.File(
        '${dest.toString()}${io.Platform.pathSeparator}folder'
        '${io.Platform.pathSeparator}data.bin',
      );
      await fs.createDirectories(dest.resolve('folder'));
      await fs.write(dest.resolve('folder/data.bin'), (sink) async {
        await sink.writeString('KEEP-ME');
      });

      final source = await fs.source(zipPath);
      await expectLater(
        extractZipStream(fs, source, dest),
        throwsA(isA<ZipException>()),
      );
      expect(dataPath.readAsStringSync(), 'KEEP-ME');

      if (!io.Platform.isWindows) {
        final outside = io.Directory(
          '${tempDir.path}${io.Platform.pathSeparator}outside',
        )..createSync();
        final baseDir = io.Directory(
          '${tempDir.path}${io.Platform.pathSeparator}base2',
        )..createSync();
        io.Link(
          '${baseDir.path}${io.Platform.pathSeparator}esc',
        ).createSync(outside.path);
        final unsafeArchive = anzip.ZipEncoder().encodeBytes(
          <anzip.ZipEntryData>[
            anzip.ZipEntryData.bytes('esc/evil.txt', utf8.encode('evil')),
          ],
        );
        final unsafeSource = _ChunkedSource(unsafeArchive);
        await expectLater(
          extractZipStream(
            fs,
            unsafeSource,
            Path.parse(baseDir.path, context: fs.path),
          ),
          throwsA(isA<ZipException>()),
        );
        expect(outside.listSync(), isEmpty);
        expect(unsafeSource.closed, isTrue);
      }
    },
  );
}
