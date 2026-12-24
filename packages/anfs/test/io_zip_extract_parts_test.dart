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

final class _MemSink implements AsyncSink {
  final BytesBuilder _b = BytesBuilder(copy: false);

  @override
  Future<void> write(Buffer source, int byteCount) async {
    _b.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}

  Uint8List bytes() => _b.toBytes();
}

void main() {
  late io.Directory tempDir;
  late FileSystem fs;
  late Path base;

  setUp(() async {
    tempDir = await io.Directory.systemTemp.createTemp('anfs_extract_parts_');
    fs = FileSystem.system();
    base = Path.parse(tempDir.path, context: fs.path);
  });

  tearDown(() {
    // Recursive deletion of part files fails on Windows if any part file handle
    // was left open by extractZipParts or openZipReaderParts failure paths.
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<List<Path>> writeWriterParts({
    bool corruptLastPart = false,
    bool includeUnsafe = false,
  }) async {
    final firstSink = _MemSink();
    final sinks = <_MemSink>[firstSink];
    final writer = anzip.ZipWriter(
      firstSink,
      partSize: 240,
      spanningMarker: true,
      openPartSink: (_) {
        final s = _MemSink();
        sinks.add(s);
        return s;
      },
    );
    await writer.addBytes('folder/a.txt', utf8.encode('alpha body ' * 60));
    await writer.addBytes('b.bin', List<int>.generate(900, (i) => i & 0xFF));
    if (includeUnsafe) {
      await writer.addBytes('../escape.txt', utf8.encode('must not extract'));
    }
    await writer.close();

    final partDir = io.Directory(
      '${tempDir.path}${io.Platform.pathSeparator}volumes',
    )..createSync(recursive: true);
    final paths = <Path>[];
    for (var i = 0; i < sinks.length; i++) {
      final name = i < sinks.length - 1
          ? 'archive.z${(i + 1).toString().padLeft(2, '0')}'
          : 'archive.zip';
      final file = io.File('${partDir.path}${io.Platform.pathSeparator}$name');
      var data = sinks[i].bytes();
      if (corruptLastPart && i == sinks.length - 1) {
        data = Uint8List.fromList(data.sublist(0, data.length - 30));
      }
      file.writeAsBytesSync(data);
      paths.add(Path.parse(file.path, context: fs.path));
    }
    return paths;
  }

  test(
    'extracts real multi-disk parts from disk and releases all part handles',
    () async {
      final paths = await writeWriterParts();
      expect(paths.length, greaterThan(2));
      final dest = base.resolve('out');
      await extractZipParts(fs, paths, dest);

      final sep = io.Platform.pathSeparator;
      expect(
        io.File(
          '${dest.toString()}$sep${'folder'}$sep${'a.txt'}',
        ).readAsStringSync(),
        'alpha body ' * 60,
      );
      expect(
        io.File('${dest.toString()}$sep${'b.bin'}').readAsBytesSync(),
        List<int>.generate(900, (i) => i & 0xFF),
      );
      // Handles released: recursive delete in tearDown succeeds on Windows.
    },
  );

  test(
    'extracts real multi-disk unsafe archive fails preflight and releases handles',
    () async {
      final paths = await writeWriterParts(includeUnsafe: true);
      final dest = base.resolve('out_unsafe');
      await expectLater(
        extractZipParts(fs, paths, dest),
        throwsA(isA<ZipException>()),
      );
      expect(io.Directory(dest.toString()).existsSync(), isFalse);
    },
  );

  test(
    'extractZipParts open failure releases previously opened part handles on Windows',
    () async {
      final paths = await writeWriterParts();
      final missingPaths = List<Path>.of(paths)
        ..[1] = base.resolve('missing.z02');
      await expectLater(
        extractZipParts(fs, missingPaths, base.resolve('out_missing')),
        throwsA(isA<FileSystemException>()),
      );
      // Explicitly delete each volume file right now to prove no open handle holds them.
      final partDir = io.Directory(
        '${tempDir.path}${io.Platform.pathSeparator}volumes',
      );
      for (final entity in partDir.listSync()) {
        entity.deleteSync();
      }
      expect(partDir.listSync(), isEmpty);
    },
  );
}
