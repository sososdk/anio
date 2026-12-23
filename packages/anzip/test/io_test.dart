@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:anzip/anzip.dart';
import 'package:anzip/io.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('anzip_io_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<File> writeZip(String name, List<ZipEntryData> entries) async {
    final file = File('${tempDir.path}/$name');
    await file.writeAsBytes(
      ZipEncoder(comment: 'io test').encodeBytes(entries),
    );
    return file;
  }

  group('openZipRandomAccess', () {
    test('reads ranges and serializes concurrent reads', () async {
      final file = await writeZip('sample.zip', [
        ZipEntryData.bytes('a.txt', utf8.encode('alpha')),
        ZipEntryData.bytes('b.bin', List<int>.generate(2000, (i) => i & 0xFF)),
      ]);
      final bytes = await file.readAsBytes();
      final input = await openZipRandomAccess(file.path);
      expect(await input.length(), bytes.length);
      expect(await input.read(0, 0), isEmpty);
      expect(await input.read(0, 4), bytes.sublist(0, 4));
      expect(
        await input.read(bytes.length - 10, 10),
        bytes.sublist(bytes.length - 10),
      );
      await expectLater(input.read(0, bytes.length + 1), throwsRangeError);
      await expectLater(input.read(-1, 1), throwsRangeError);
      await expectLater(input.read(0, -1), throwsRangeError);

      final offsets = <int>[0, 3, 17, 1, 30, 2, 100, 5, bytes.length - 7];
      final results = await Future.wait([
        for (final offset in offsets) input.read(offset, bytes.length - offset),
      ]);
      for (var i = 0; i < offsets.length; i++) {
        expect(results[i], bytes.sublist(offsets[i]));
      }

      await input.close();
      await input.close();
      await expectLater(input.length(), throwsStateError);
      await expectLater(input.read(0, 1), throwsStateError);
    });

    test('reports truncated files instead of short reads', () async {
      final file = await writeZip('truncate.zip', [
        ZipEntryData.bytes('a.txt', utf8.encode('some data')),
      ]);
      final originalLength = await file.length();
      final input = await openZipRandomAccess(file.path);
      await file.writeAsBytes(const <int>[]);
      await expectLater(
        input.read(originalLength - 10, 10),
        throwsA(isA<ZipException>()),
      );
      await input.close();
    });

    test('propagates missing-file errors', () async {
      await expectLater(
        openZipRandomAccess('${tempDir.path}/missing.zip'),
        throwsA(isA<FileSystemException>()),
      );
    });
  });

  group('openZipReader', () {
    test('reads Store/Deflate and ZIP64 archives', () async {
      final file = await writeZip('reader.zip', [
        ZipEntryData.bytes('a.txt', utf8.encode('alpha')),
        ZipEntryData.bytes(
          'stored.bin',
          List<int>.generate(500, (i) => i & 0xFF),
          compression: ZipCompression.store,
        ),
        ZipEntryData.directory('empty'),
      ]);
      final reader = await openZipReader(file.path);
      expect(reader.comment, 'io test');
      expect(reader.entries.map((e) => e.name), [
        'a.txt',
        'stored.bin',
        'empty/',
      ]);
      expect(
        await reader.readBytes(reader.entry('a.txt')!),
        utf8.encode('alpha'),
      );
      expect(
        await reader.readBytes(reader.entry('stored.bin')!),
        List<int>.generate(500, (i) => i & 0xFF),
      );
      await reader.close();
      await reader.close();
      await file.delete();

      final zip64File = File('${tempDir.path}/zip64.zip');
      await zip64File.writeAsBytes(
        ZipEncoder(
          zip64: true,
        ).encodeBytes([ZipEntryData.bytes('z.txt', utf8.encode('zip64 data'))]),
      );
      final zip64Reader = await openZipReader(zip64File.path);
      expect(zip64Reader.isZip64, isTrue);
      expect(
        await zip64Reader.readBytes(zip64Reader.entry('z.txt')!),
        utf8.encode('zip64 data'),
      );
      await zip64Reader.close();
    });

    test('reads an empty archive', () async {
      final file = await writeZip('empty.zip', const <ZipEntryData>[]);
      final reader = await openZipReader(file.path);
      expect(reader.entries, isEmpty);
      await reader.close();
    });

    test('closes the handle when parsing fails', () async {
      final file = File('${tempDir.path}/invalid.zip');
      await file.writeAsBytes(List<int>.filled(100, 0));
      await expectLater(openZipReader(file.path), throwsA(isA<ZipException>()));
      await file.delete();
    });
  });
}
