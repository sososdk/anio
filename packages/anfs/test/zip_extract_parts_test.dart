import 'dart:convert';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anfs/zip.dart';
import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart' as anzip;
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';
import 'src/split_zip_builder.dart';

final class _PartBufferSink implements AsyncSink {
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

Future<void> _writeBytes(FileSystem fs, Path path, List<int> bytes) async {
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  await fs.write(path, (sink) async {
    await sink.write(Buffer()..writeBytes(data), data.length);
  });
}

Future<Uint8List> _readBytes(FileSystem fs, Path path) =>
    fs.read(path, (source) => source.readByteArray());

List<Path> _partNames(Path dir, int count) => <Path>[
  for (var i = 0; i < count; i++)
    i < count - 1
        ? dir.resolve('archive.z${(i + 1).toString().padLeft(2, '0')}')
        : dir.resolve('archive.zip'),
];

int _uniqueCounter = 0;

Future<List<Path>> _buildZipWriterParts(
  FileSystem fs, {
  int partSize = 220,
  bool zip64 = false,
  bool spanningMarker = false,
  required Future<void> Function(anzip.ZipWriter writer) fill,
}) async {
  final firstSink = _PartBufferSink();
  final sinks = <_PartBufferSink>[firstSink];
  final writer = anzip.ZipWriter(
    firstSink,
    partSize: partSize,
    zip64: zip64,
    spanningMarker: spanningMarker,
    openPartSink: (_) {
      final s = _PartBufferSink();
      sinks.add(s);
      return s;
    },
  );
  await fill(writer);
  await writer.close();

  final uniqueDir = Path.parse('/parts_p${_uniqueCounter++}', context: fs.path);
  await fs.createDirectories(uniqueDir);
  final names = _partNames(uniqueDir, sinks.length);
  for (var i = 0; i < sinks.length; i++) {
    await _writeBytes(fs, names[i], sinks[i].bytes());
  }
  return names;
}

void main() {
  ensureLocationStub();
  late FileSystem fs;

  setUp(() {
    fs = FileSystem.of(fs_memory.newFileSystemMemory());
  });

  Path hp(String s) => Path.parse(s, context: fs.path);

  Future<List<Path>> writeFixtureParts(
    MultiDiskFixture fixture, {
    String dir = '/parts',
  }) async {
    final partDir = hp(dir);
    await fs.createDirectories(partDir);
    final names = _partNames(partDir, fixture.parts.length);
    for (var i = 0; i < fixture.parts.length; i++) {
      await _writeBytes(fs, names[i], fixture.parts[i]);
    }
    return names;
  }

  test(
    'extracts multi-part fixture with split data, marker and zip64 via both APIs',
    () async {
      final entries = <anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes(
          'nested/hello.txt',
          utf8.encode('cross part payload content ' * 30),
        ),
        anzip.ZipEntryData.bytes(
          'second.bin',
          List<int>.generate(600, (i) => i % 251),
        ),
        anzip.ZipEntryData.directory('empty-dir'),
      ];
      for (final cfg in <({bool zip64, bool marker})>[
        (zip64: false, marker: false),
        (zip64: true, marker: true),
      ]) {
        final dest1 = hp(cfg.zip64 ? '/out1_z64' : '/out1_plain');
        final fixture = await buildMultiDiskZip(
          entries: entries,
          partCount: 5,
          splitDataEntries: const <int>{0, 1},
          zip64: cfg.zip64,
          spanningMarker: cfg.marker,
          comment: 'split-comment',
        );
        final paths = await writeFixtureParts(
          fixture,
          dir: cfg.zip64 ? '/parts_z64' : '/parts_plain',
        );
        await extractZipParts(fs, paths, dest1);
        expect(
          await _readBytes(fs, dest1.resolve('nested/hello.txt')),
          utf8.encode('cross part payload content ' * 30),
        );
        expect(
          await _readBytes(fs, dest1.resolve('second.bin')),
          List<int>.generate(600, (i) => i % 251),
        );
        expect(
          (await fs.metadata(
            dest1.resolve('empty-dir'),
            followLinks: false,
          )).isDirectory,
          isTrue,
        );

        final destExt = hp(cfg.zip64 ? '/out_ext_z64' : '/out_ext_plain');
        await fs.extractZipParts(paths, destExt);
        expect(
          await _readBytes(fs, destExt.resolve('nested/hello.txt')),
          utf8.encode('cross part payload content ' * 30),
        );
      }
    },
  );

  test(
    'extracts real ZipWriter multi-volume output including Store descriptors',
    () async {
      final bigPayload = List<int>.generate(
        3000,
        (i) => (i * 19 + i ~/ 11) & 0xFF,
      );
      final paths = await _buildZipWriterParts(
        fs,
        partSize: 180,
        spanningMarker: true,
        fill: (writer) async {
          await writer.addBytes(
            'store_small.txt',
            utf8.encode('small content'),
          );
          // Known-size deflate and stream store with descriptor crossing parts.
          final src = Stream<List<int>>.fromIterable(<List<int>>[
            Uint8List.fromList(bigPayload.sublist(0, 1000)),
            Uint8List.fromList(bigPayload.sublist(1000)),
          ]);
          await writer.addSource(
            'stream.bin',
            src.asSource(),
            compression: anzip.ZipCompression.deflate,
          );
          await writer.addBytes('empty.txt', utf8.encode(''));
        },
      );
      // Expect >= 2 parts and all part files exist and are non-empty.
      expect(paths.length, greaterThan(1));
      for (final pth in paths) {
        expect(await fs.exists(pth), isTrue);
        expect((await fs.metadata(pth)).size, greaterThan(0));
      }
      final dest = hp('/out_writer_parts');
      await extractZipParts(fs, paths, dest);
      expect(
        await _readBytes(fs, dest.resolve('store_small.txt')),
        utf8.encode('small content'),
      );
      expect(await _readBytes(fs, dest.resolve('stream.bin')), bigPayload);
      expect(await _readBytes(fs, dest.resolve('empty.txt')), isEmpty);
    },
  );

  test(
    'multi-part safety preflight rejects unsafe paths and conflicts with zero writes',
    () async {
      final badPaths = await _buildZipWriterParts(
        fs,
        partSize: 160,
        fill: (writer) async {
          await writer.addBytes('good.txt', utf8.encode('ok'));
          await writer.addBytes('../evil.txt', utf8.encode('bad'));
        },
      );
      final dest = hp('/out_unsafe');
      await expectLater(
        extractZipParts(fs, badPaths, dest),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(dest), isFalse);

      final conflictPaths = await _buildZipWriterParts(
        fs,
        partSize: 160,
        fill: (writer) async {
          await writer.addBytes('node', utf8.encode('file'));
          await writer.addBytes('node/child.txt', utf8.encode('child'));
        },
      );
      await expectLater(
        extractZipParts(fs, conflictPaths, dest),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(dest), isFalse);
    },
  );

  test(
    'multi-part symlink policy, limits and password work like extractZip',
    () async {
      final linkPaths = await _buildZipWriterParts(
        fs,
        partSize: 180,
        fill: (writer) async {
          await writer.addBytes('target.txt', utf8.encode('link target data'));
          await writer.addSymlink('link.txt', 'target.txt');
        },
      );
      final dest = hp('/out_links_parts');
      await expectLater(
        extractZipParts(fs, linkPaths, dest),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(dest), isFalse);
      await extractZipParts(fs, linkPaths, dest, allowSymlinks: true);
      expect(
        (await fs.metadata(
          dest.resolve('link.txt'),
          followLinks: false,
        )).isSymlink,
        isTrue,
      );

      final encPaths = await _buildZipWriterParts(
        fs,
        partSize: 190,
        fill: (writer) async {
          await writer.addBytes(
            'secret.txt',
            utf8.encode('multi-part encrypted secret body'),
            encryption: const anzip.ZipEncryptionOptions(password: 'parts-pw'),
          );
        },
      );
      final encDest = hp('/out_enc_parts');
      await extractZipParts(fs, encPaths, encDest, password: 'parts-pw');
      expect(
        await _readBytes(fs, encDest.resolve('secret.txt')),
        utf8.encode('multi-part encrypted secret body'),
      );

      final badDest = hp('/out_bad_pw');
      await fs.createDirectories(badDest);
      await _writeBytes(fs, badDest.resolve('secret.txt'), utf8.encode('ORIG'));
      await expectLater(
        extractZipParts(
          fs,
          encPaths,
          badDest,
          password: 'wrong',
          overwrite: true,
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await _readBytes(fs, badDest.resolve('secret.txt')),
        utf8.encode('ORIG'),
      );

      await expectLater(
        extractZipParts(fs, linkPaths, hp('/lim1'), maxEntries: 1),
        throwsA(isA<ZipException>()),
      );
      await expectLater(
        extractZipParts(
          fs,
          linkPaths,
          hp('/lim2'),
          maxTotalUncompressedBytes: -2,
        ),
        throwsArgumentError,
      );
    },
  );

  test(
    'multi-part part argument, empty part and missing part errors leave dest clean',
    () async {
      final paths = await _buildZipWriterParts(
        fs,
        partSize: 180,
        fill: (writer) async {
          await writer.addBytes(
            'data.txt',
            Uint8List.fromList(
              List<int>.generate(900, (i) => (i * 37 + (i >> 4)) & 0xFF),
            ),
          );
        },
      );
      final dest = hp('/out_errors_parts');
      await expectLater(
        extractZipParts(fs, const <Path>[], dest),
        throwsArgumentError,
      );
      expect(await fs.exists(dest), isFalse);

      // Empty part file.
      await _writeBytes(fs, paths[1], const <int>[]);
      await expectLater(
        extractZipParts(fs, paths, dest),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(dest), isFalse);

      // Missing part file: error propagates and dest untouched.
      final restoredPaths = await _buildZipWriterParts(
        fs,
        partSize: 180,
        fill: (writer) async {
          await writer.addBytes(
            'data.txt',
            Uint8List.fromList(
              List<int>.generate(900, (i) => (i * 37 + (i >> 4)) & 0xFF),
            ),
          );
        },
      );
      final missingPaths = List<Path>.of(restoredPaths);
      missingPaths[1] = hp('/does-not-exist.z02');
      await expectLater(
        extractZipParts(fs, missingPaths, dest),
        throwsA(isA<FileSystemException>()),
      );
      expect(await fs.exists(dest), isFalse);
    },
  );

  test(
    'single-disk extractZip still rejects multi-disk final zip part',
    () async {
      final paths = await _buildZipWriterParts(
        fs,
        partSize: 160,
        fill: (writer) async {
          await writer.addBytes(
            'data.txt',
            Uint8List.fromList(
              List<int>.generate(900, (i) => (i * 53 + (i >> 3)) & 0xFF),
            ),
          );
        },
      );
      expect(paths.length, greaterThan(1));
      final lastPart = paths.last;
      final dest = hp('/out_single_reject');
      await expectLater(
        extractZip(fs, lastPart, dest),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(dest), isFalse);
    },
  );

  test(
    'multi-part overwrite false preflight rejects existing target before earlier entries',
    () async {
      final paths = await _buildZipWriterParts(
        fs,
        partSize: 160,
        fill: (writer) async {
          await writer.addBytes('brand_new.txt', utf8.encode('new entry'));
          await writer.addBytes('exists.txt', utf8.encode('archive version'));
        },
      );
      final dest = hp('/out_multi_overwrite_false');
      await fs.createDirectories(dest);
      await _writeBytes(
        fs,
        dest.resolve('exists.txt'),
        utf8.encode('PRE-EXISTING'),
      );

      await expectLater(
        extractZipParts(fs, paths, dest),
        throwsA(isA<ZipException>()),
      );
      expect(await fs.exists(dest.resolve('brand_new.txt')), isFalse);
      expect(
        await _readBytes(fs, dest.resolve('exists.txt')),
        utf8.encode('PRE-EXISTING'),
      );
    },
  );
}
