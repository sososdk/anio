@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:disk_cache/disk_cache.dart';
import 'package:fs_shim/fs_shim.dart' as fs_shim;
import 'package:test/test.dart';

String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

Future<void> _writeFile(String path, List<int> bytes) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
}

Future<String> _readText(String path) => File(path).readAsString();

void main() {
  late Directory tempDir;
  late String cachePath;
  final openCaches = <DiskCache>[];

  FileSystem newFs() => FileSystem.system();

  Future<DiskCache> open({
    FileSystem? fileSystem,
    String? directory,
    int maxSize = 1 << 20,
    int? maxEntries,
    int valueCount = 1,
    int appVersion = 1,
    bool persistReads = true,
  }) async {
    final cache = await DiskCache.open(
      fileSystem ?? newFs(),
      directory: directory ?? cachePath,
      maxSize: maxSize,
      maxEntries: maxEntries,
      valueCount: valueCount,
      appVersion: appVersion,
      persistReads: persistReads,
    );
    openCaches.add(cache);
    return cache;
  }

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('disk_cache_test_');
    cachePath = _join(tempDir.path, 'cache');
    openCaches.clear();
  });

  tearDown(() async {
    for (final cache in openCaches) {
      if (!cache.isClosed) {
        try {
          await cache.close();
        } catch (_) {
          // The test may have already exercised a failing close path.
        }
      }
    }
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('persists entries across close and reopen with real files', () async {
    final first = await open();
    await first.putBytes('a', <int>[1, 2, 3]);
    await first.putBytes('b', <int>[4, 5]);
    expect(await first.getBytes('a'), <int>[1, 2, 3]);
    expect(first.entries.map((e) => e.key), <String>['b', 'a']);
    expect(File(_join(cachePath, 'a.0')).existsSync(), isTrue);
    expect(File(_join(cachePath, 'b.0')).existsSync(), isTrue);
    await first.close();

    final journal = await _readText(_join(cachePath, 'journal'));
    expect(journal, startsWith('disk_cache\n1\n1\n1\n\n'));
    expect(journal, contains('CLEAN a 3'));
    expect(journal, contains('CLEAN b 2'));
    expect(journal, contains('READ a'));

    final second = await open();
    expect(second.entries.map((e) => e.key), <String>['b', 'a']);
    expect(second.size, 5);
    expect(await second.getBytes('b'), <int>[4, 5]);
    await second.close();
  });

  test('flush makes buffered journal records visible to dart:io', () async {
    final cache = await open();
    await cache.putBytes('a', <int>[1]);
    expect(await cache.getBytes('a'), <int>[1]);
    await cache.flush();
    final journal = await _readText(_join(cachePath, 'journal'));
    expect(journal, contains('READ a'));
    await cache.close();
  });

  test(
    'multi-value partial edits, abort and openSource on real files',
    () async {
      final cache = await open(valueCount: 2);
      final initial = (await cache.edit('k'))!;
      await initial.writeBytes(0, <int>[1, 2]);
      await initial.writeBytes(1, <int>[3, 4, 5]);
      await initial.commit();
      expect(cache.size, 5);

      final editor = (await cache.edit('k'))!;
      expect(await cache.get('k'), isNull);
      final old = await editor.openSource(1);
      expect(old, isNotNull);
      expect(await old!.buffer().use((b) => b.readByteArray()), <int>[3, 4, 5]);
      // Old clean files are unchanged before commit.
      expect(File(_join(cachePath, 'k.1')).readAsBytesSync(), <int>[3, 4, 5]);
      await old.close();
      await editor.writeBytes(1, <int>[9]);
      final unclosed = await editor.openSource(0);
      await editor.commit();
      await expectLater(unclosed!.read(Buffer(), 1), throwsStateError);

      final snapshot = (await cache.get('k'))!;
      expect(snapshot.lengths, <int>[2, 1]);
      expect(await snapshot.readBytes(0), <int>[1, 2]);
      expect(await snapshot.readBytes(1), <int>[9]);
      await snapshot.close();

      final aborting = (await cache.edit('k'))!;
      await aborting.writeBytes(0, <int>[7, 7, 7]);
      await aborting.abort();
      await expectLater(cache.getBytes('k'), throwsStateError);
      final afterAbort = (await cache.get('k'))!;
      expect(afterAbort.lengths, <int>[2, 1]);
      expect(await afterAbort.readBytes(0), <int>[1, 2]);
      expect(await afterAbort.readBytes(1), <int>[9]);
      await afterAbort.close();
      expect(File(_join(cachePath, 'k.0.tmp')).existsSync(), isFalse);
      await cache.close();
    },
  );

  test(
    'removing with an open snapshot defers deletion until source closes',
    () async {
      final cache = await open();
      await cache.putBytes('k', <int>[1, 2, 3]);
      final snapshot = (await cache.get('k'))!;
      expect(await cache.edit('k'), isNull);
      expect(await cache.remove('k'), isTrue);
      expect(cache.entryCount, 0);
      expect(await cache.get('k'), isNull);
      expect(File(_join(cachePath, 'k.0')).existsSync(), isTrue);
      expect(await snapshot.readBytes(0), <int>[1, 2, 3]);
      // readBytes closed the only source, so the zombie files are gone.
      expect(File(_join(cachePath, 'k.0')).existsSync(), isFalse);
      await snapshot.close();
      await cache.putBytes('k', <int>[9]);
      expect(await cache.getBytes('k'), <int>[9]);
      await cache.close();
    },
  );

  test(
    'clear preserves open snapshots and removes files after close',
    () async {
      final cache = await open();
      await cache.putBytes('a', <int>[1]);
      await cache.putBytes('b', <int>[2]);
      final snapshot = (await cache.get('b'))!;
      await cache.clear();
      expect(cache.entryCount, 0);
      expect(File(_join(cachePath, 'a.0')).existsSync(), isFalse);
      expect(File(_join(cachePath, 'b.0')).existsSync(), isTrue);
      expect(await snapshot.readBytes(0), <int>[2]);
      expect(File(_join(cachePath, 'b.0')).existsSync(), isFalse);
      await snapshot.close();
      await cache.putBytes('c', <int>[3]);
      expect(await cache.getBytes('c'), <int>[3]);
      await cache.close();
    },
  );

  test(
    'single instance detection works across FileSystem.system wrappers',
    () async {
      final first = await open();
      await expectLater(open(), throwsStateError);
      await expectLater(open(fileSystem: newFs()), throwsStateError);
      await expectLater(
        open(fileSystem: FileSystem.of(fs_shim.fileSystemIo)),
        throwsStateError,
      );
      // Equivalent non-canonical path resolves to the same directory.
      await expectLater(
        open(directory: '$cachePath${Platform.pathSeparator}.'),
        throwsStateError,
      );
      final other = await open(directory: _join(tempDir.path, 'other'));
      await other.close();
      await first.close();
      final reopened = await open();
      await reopened.close();
    },
  );

  test(
    'large streaming value roundtrips through putStream and source',
    () async {
      final cache = await open(maxSize: 4 << 20);
      final data = Uint8List(300 * 1024);
      for (var i = 0; i < data.length; i++) {
        data[i] = (i * 31 + 7) & 0xFF;
      }
      final chunks = <List<int>>[];
      for (var offset = 0; offset < data.length; offset += 7000) {
        final end = offset + 7000 < data.length ? offset + 7000 : data.length;
        chunks.add(Uint8List.sublistView(data, offset, end));
      }
      await cache.putStream('big', Stream<List<int>>.fromIterable(chunks));
      expect(cache.size, data.length);
      final snapshot = (await cache.get('big'))!;
      final read = await snapshot
          .source(0)
          .buffer()
          .use((b) => b.readByteArray());
      expect(read, data);
      await snapshot.close();
      await cache.close();
    },
  );

  test('crash-like copy of the directory recovers committed entries and drops '
      'unfinished edits', () async {
    final cache = await open();
    await cache.putBytes('a', <int>[1, 2]);
    await cache.putBytes('b', <int>[3]);
    await cache.close();

    // Copy the cache directory and append an unfinished DIRTY record plus a
    // stale temporary file to simulate a crash during an edit of b.
    final copyPath = _join(tempDir.path, 'copy');
    Directory(copyPath).createSync();
    for (final entity in Directory(cachePath).listSync()) {
      if (entity is File) {
        final name = entity.path.split(Platform.pathSeparator).last;
        entity.copySync(_join(copyPath, name));
      }
    }
    final journalFile = File(_join(copyPath, 'journal'));
    await journalFile.writeAsString(
      'DIRTY b\n',
      mode: FileMode.append,
      flush: true,
    );
    await _writeFile(_join(copyPath, 'b.0.tmp'), <int>[9, 9]);

    final recovered = await open(directory: copyPath, persistReads: false);
    expect(recovered.entries.map((e) => e.key), <String>['a']);
    expect(await recovered.getBytes('a'), <int>[1, 2]);
    expect(await recovered.get('b'), isNull);
    expect(File(_join(copyPath, 'b.0')).existsSync(), isFalse);
    expect(File(_join(copyPath, 'b.0.tmp')).existsSync(), isFalse);
    await recovered.close();
    expect(
      await _readText(_join(copyPath, 'journal')),
      'disk_cache\n1\n1\n1\n\nCLEAN a 2\n',
    );
  });

  test(
    'recovers from corrupt journal and removes unknown files on real fs',
    () async {
      Directory(cachePath).createSync(recursive: true);
      await _writeFile(_join(cachePath, 'a.0'), <int>[1]);
      await _writeFile(_join(cachePath, 'notes.txt'), <int>[1, 2]);
      await _writeFile(_join(cachePath, 'journal'), 'not a journal'.codeUnits);
      final cache = await open();
      expect(cache.entries, isEmpty);
      expect(File(_join(cachePath, 'a.0')).existsSync(), isFalse);
      expect(File(_join(cachePath, 'notes.txt')).existsSync(), isFalse);
      await cache.close();
    },
  );

  test(
    'orphan cleanup keeps unknown files and removes stale cache files',
    () async {
      Directory(cachePath).createSync(recursive: true);
      await _writeFile(_join(cachePath, 'a.0'), <int>[1]);
      await _writeFile(_join(cachePath, 'orphan.0'), <int>[2]);
      await _writeFile(_join(cachePath, 'a.0.tmp'), <int>[3]);
      await _writeFile(_join(cachePath, 'notes.txt'), <int>[4]);
      await _writeFile(
        _join(cachePath, 'journal'),
        'disk_cache\n1\n1\n1\n\nCLEAN a 1\n'.codeUnits,
      );
      final cache = await open();
      expect(await cache.getBytes('a'), <int>[1]);
      expect(File(_join(cachePath, 'orphan.0')).existsSync(), isFalse);
      expect(File(_join(cachePath, 'a.0.tmp')).existsSync(), isFalse);
      expect(File(_join(cachePath, 'notes.txt')).existsSync(), isTrue);
      await cache.close();
    },
  );

  test('maxSize eviction deletes files on real fs', () async {
    final cache = await open(maxSize: 6);
    await cache.putBytes('a', <int>[1, 2, 3]);
    await cache.putBytes('b', <int>[4, 5, 6]);
    expect(await cache.getBytes('a'), <int>[1, 2, 3]);
    await cache.putBytes('c', <int>[7, 8, 9]);
    expect(cache.entries.map((e) => e.key), <String>['a', 'c']);
    expect(cache.size, 6);
    expect(await cache.get('b'), isNull);
    expect(File(_join(cachePath, 'b.0')).existsSync(), isFalse);
    expect(File(_join(cachePath, 'a.0')).existsSync(), isTrue);
    expect(File(_join(cachePath, 'c.0')).existsSync(), isTrue);
    await cache.close();
  });
}
