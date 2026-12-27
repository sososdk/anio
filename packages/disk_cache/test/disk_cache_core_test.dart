import 'dart:async';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:disk_cache/disk_cache.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';
import 'src/test_helpers.dart';

void main() {
  ensureLocationStub();

  late FileSystem fs;

  setUp(() {
    fs = newMemoryFileSystem();
  });

  group('open and lifecycle', () {
    test(
      'validates arguments and creates the cache directory and journal',
      () async {
        await expectLater(openCache(fs, maxSize: -1), throwsRangeError);
        await expectLater(openCache(fs, maxEntries: 0), throwsRangeError);
        await expectLater(openCache(fs, valueCount: 0), throwsRangeError);
        await expectLater(openCache(fs, appVersion: -1), throwsRangeError);
        await expectLater(openCache(fs, directory: ''), throwsArgumentError);
        await expectLater(openCache(fs, directory: '/'), throwsArgumentError);

        final cache = await openCache(fs);
        expect(cache.isClosed, isFalse);
        expect(cache.fileSystem, same(fs));
        expect(cache.directory, fsPath(fs, '/cache'));
        expect(cache.maxSize, 1 << 20);
        expect(cache.maxEntries, isNull);
        expect(cache.valueCount, 1);
        expect(cache.appVersion, 1);
        expect(cache.persistReads, isTrue);
        expect(cache.size, 0);
        expect(cache.entryCount, 0);
        expect(cache.entries, isEmpty);

        await cache.close();
        expect(cache.isClosed, isTrue);
        expect(await readJournal(fs), journalHeader());
        expect(await listChildNames(fs), <String>['journal']);
      },
    );

    test('close is idempotent and later operations throw StateError', () async {
      final cache = await openCache(fs);
      await cache.putBytes('a', <int>[1, 2, 3]);
      final first = cache.close();
      final second = cache.close();
      expect(identical(first, second), isTrue);
      await first;
      await second;
      expect(cache.isClosed, isTrue);
      expect(cache.entries.single.key, 'a');
      expect(cache.size, 3);

      await expectLater(cache.get('a'), throwsStateError);
      await expectLater(cache.edit('a'), throwsStateError);
      await expectLater(cache.remove('a'), throwsStateError);
      await expectLater(cache.clear(), throwsStateError);
      await expectLater(cache.flush(), throwsStateError);
      await expectLater(cache.getBytes('a'), throwsStateError);
      await expectLater(cache.putBytes('a', <int>[1]), throwsStateError);
      await expectLater(
        cache.putStream('a', Stream<List<int>>.value(<int>[1])),
        throwsStateError,
      );

      // Reopening the same directory works after close.
      final reopened = await openCache(fs);
      expect(await reopened.getBytes('a'), <int>[1, 2, 3]);
      await reopened.close();
    });

    test('single instance per underlying file system and directory', () async {
      final delegate = fs_memory.newFileSystemMemory();
      final fs1 = FileSystem.of(delegate);
      final fs2 = FileSystem.of(delegate);
      final first = await openCache(fs1, directory: '/shared');

      // Same wrapper and a different wrapper over the same delegate.
      await expectLater(openCache(fs1, directory: '/shared'), throwsStateError);
      await expectLater(openCache(fs2, directory: '/shared'), throwsStateError);
      // Equivalent non-canonical path resolves to the same directory.
      await expectLater(
        openCache(fs2, directory: '/x/../shared'),
        throwsStateError,
      );
      // Forwarding wrapper unwraps to the same underlying file system.
      await expectLater(
        openCache(ForwardingFileSystem(fs1), directory: '/shared'),
        throwsStateError,
      );
      // A different directory is allowed.
      final other = await openCache(fs2, directory: '/other');
      await other.close();
      // A different in-memory file system with the same path is independent.
      final independent = await openCache(
        newMemoryFileSystem(),
        directory: '/shared',
      );
      await independent.close();

      await first.close();
      final reopened = await openCache(fs2, directory: '/shared');
      await reopened.close();
    });

    test('failed open releases the directory registration', () async {
      // A regular file at the cache path makes createDirectories fail.
      await writeFileString(fs, '/cache', 'not a directory');
      await expectLater(openCache(fs), throwsA(isA<FileSystemException>()));
      await fs.delete(fsPath(fs, '/cache'));
      final cache = await openCache(fs);
      await cache.close();
    });
  });

  group('keys and entry metadata', () {
    test('rejects invalid keys with ArgumentError', () async {
      final cache = await openCache(fs);
      final invalid = <String>[
        '',
        'A',
        'UPPER',
        'with space',
        'a/b',
        'a\\b',
        '..',
        'a.b',
        'a'.padRight(121, 'a'),
        '中文',
        'a\nb',
      ];
      for (final key in invalid) {
        await expectLater(cache.get(key), throwsArgumentError, reason: key);
        await expectLater(cache.edit(key), throwsArgumentError, reason: key);
        await expectLater(cache.remove(key), throwsArgumentError, reason: key);
        await expectLater(
          cache.getBytes(key),
          throwsArgumentError,
          reason: key,
        );
        await expectLater(
          cache.putBytes(key, <int>[1]),
          throwsArgumentError,
          reason: key,
        );
      }
      final valid = <String>[
        'a',
        '0',
        'abc_123-xyz',
        'a-b_c',
        'a'.padRight(120, 'z'),
      ];
      for (final key in valid) {
        await cache.putBytes(key, <int>[1]);
        expect(await cache.getBytes(key), <int>[1], reason: key);
      }
      await cache.close();
    });

    test('DiskCacheEntry validates key and lengths and is immutable', () {
      final entry = DiskCacheEntry(key: 'abc', lengths: <int>[1, 2, 3]);
      expect(entry.key, 'abc');
      expect(entry.lengths, <int>[1, 2, 3]);
      expect(entry.valueCount, 3);
      expect(entry.size, 6);
      expect(() => entry.lengths.add(4), throwsUnsupportedError);
      expect(
        () => DiskCacheEntry(key: 'BAD', lengths: <int>[1]),
        throwsArgumentError,
      );
      expect(
        () => DiskCacheEntry(key: 'ok', lengths: <int>[1, -1]),
        throwsRangeError,
      );
    });
  });

  group('editing and snapshots', () {
    test('single value roundtrip through getBytes and putBytes', () async {
      final cache = await openCache(fs);
      expect(await cache.getBytes('missing'), isNull);
      await cache.putBytes('k', <int>[1, 2, 3]);
      expect(cache.entryCount, 1);
      expect(cache.size, 3);
      expect(await cache.getBytes('k'), <int>[1, 2, 3]);
      expect(cache.entries.single.key, 'k');
      expect(cache.entries.single.lengths, <int>[3]);

      final snapshot = await cache.get('k');
      expect(snapshot, isNotNull);
      expect(snapshot!.key, 'k');
      expect(snapshot.valueCount, 1);
      expect(snapshot.length(0), 3);
      expect(snapshot.lengths, <int>[3]);
      expect(snapshot.entry.key, 'k');
      expect(snapshot.entry.lengths, <int>[3]);
      expect(snapshot.source(0), same(snapshot.source(0)));
      expect(() => snapshot.source(1), throwsRangeError);
      expect(() => snapshot.length(-1), throwsRangeError);
      expect(await snapshot.readBytes(0), <int>[1, 2, 3]);
      await snapshot.close();
      await snapshot.close();
      expect(snapshot.isClosed, isTrue);
      expect(() => snapshot.source(0), throwsStateError);
      expect(snapshot.length(0), 3);
      await cache.close();
    });

    test('multi-value entry reads, writes and partial updates', () async {
      final cache = await openCache(fs, valueCount: 3);
      final editor = await cache.edit('multi');
      expect(editor, isNotNull);
      expect(editor!.key, 'multi');
      expect(editor.valueCount, 3);
      await editor.writeBytes(0, <int>[1, 2]);
      await editor.writeBytes(1, <int>[]);
      final sink = await editor.openSink(2);
      await sink.write(
        Buffer()..writeBytes(Uint8List.fromList(<int>[3, 4, 5])),
        3,
      );
      await sink.close();
      await editor.commit();
      expect(cache.entryCount, 1);
      expect(cache.size, 5);

      final snapshot = (await cache.get('multi'))!;
      expect(snapshot.lengths, <int>[2, 0, 3]);
      expect(await snapshot.readBytes(0), <int>[1, 2]);
      expect(await snapshot.readBytes(1), isEmpty);
      expect(await snapshot.readBytes(2), <int>[3, 4, 5]);
      await snapshot.close();

      // Partial edit: only replace index 1, other values keep their contents.
      final partial = await cache.edit('multi');
      expect(partial, isNotNull);
      expect(await cache.get('multi'), isNull); // editing hides the entry
      final old0 = await partial!.openSource(0);
      expect(old0, isNotNull);
      await old0!.close();
      final old = await partial.openSource(1);
      expect(old, isNotNull);
      expect(await old!.buffer().use((b) => b.readByteArray()), isEmpty);
      await old.close();
      await partial.writeBytes(1, <int>[9, 8, 7, 6]);
      // Old source left open is forcibly closed by commit.
      final oldUnclosed = await partial.openSource(2);
      await partial.commit();
      expect(cache.size, 9);
      await expectLater(oldUnclosed!.read(Buffer(), 1), throwsStateError);

      final updated = (await cache.get('multi'))!;
      expect(updated.lengths, <int>[2, 4, 3]);
      expect(await updated.readBytes(0), <int>[1, 2]);
      expect(await updated.readBytes(1), <int>[9, 8, 7, 6]);
      expect(await updated.readBytes(2), <int>[3, 4, 5]);
      await updated.close();
      await cache.close();
    });

    test('new entry must write every index; missing index aborts', () async {
      final cache = await openCache(fs, valueCount: 2);
      final editor = (await cache.edit('new'))!;
      await editor.writeBytes(0, <int>[1]);
      await expectLater(editor.commit(), throwsStateError);
      expect(await cache.get('new'), isNull);
      expect(cache.entryCount, 0);
      expect(cache.size, 0);
      await expectLater(editor.commit(), throwsStateError);
      await expectLater(editor.abort(), throwsStateError);
      await editor.close(); // already aborted, no-op
      await cache.close();
      final journal = await readJournal(fs);
      expect(journal, contains('DIRTY new'));
      expect(journal, contains('REMOVE new'));
      expect(await fileExists(fs, '/cache/new.0.tmp'), isFalse);
      expect(await fileExists(fs, '/cache/new.0'), isFalse);
    });

    test('commit with an open sink aborts and closes the sink', () async {
      final cache = await openCache(fs);
      final editor = (await cache.edit('open'))!;
      final sink = await editor.openSink(0);
      await sink.write(Buffer()..writeBytes(Uint8List.fromList(<int>[1])), 1);
      await expectLater(editor.commit(), throwsStateError);
      expect(await cache.get('open'), isNull);
      expect(cache.entryCount, 0);
      await expectLater(
        sink.write(Buffer()..writeBytes(Uint8List.fromList(<int>[2])), 1),
        throwsStateError,
      );
      await expectLater(sink.flush(), throwsStateError);
      await sink.close(); // already closed by abort
      await cache.close();
      final journal = await readJournal(fs);
      expect(journal, contains('REMOVE open'));
      expect(await fileExists(fs, '/cache/open.0.tmp'), isFalse);
    });

    test(
      'only one open sink per index; reopening truncates and resets',
      () async {
        final cache = await openCache(fs);
        final editor = (await cache.edit('reopen'))!;
        final first = await editor.openSink(0);
        await first.write(
          Buffer()..writeBytes(Uint8List.fromList(<int>[1, 2])),
          2,
        );
        await expectLater(editor.openSink(0), throwsStateError);
        await first.close();
        // Reopen index 0: truncates previous temporary content.
        await editor.writeBytes(0, <int>[3]);
        await editor.commit();
        expect(await cache.getBytes('reopen'), <int>[3]);
        await expectLater(editor.openSink(0), throwsStateError);
        await editor.close(); // committed, no-op
        await cache.close();
      },
    );

    test(
      'openSource returns null for new entries and rejects invalid states',
      () async {
        final cache = await openCache(fs);
        final editor = (await cache.edit('fresh'))!;
        expect(await editor.openSource(0), isNull);
        await expectLater(editor.openSource(1), throwsRangeError);
        await editor.abort();
        await expectLater(editor.openSource(0), throwsStateError);
        await expectLater(editor.openSink(0), throwsStateError);
        await expectLater(editor.writeBytes(0, <int>[1]), throwsStateError);
        await cache.close();
      },
    );

    test('abort keeps an existing value and removes a new entry', () async {
      final cache = await openCache(fs);
      await cache.putBytes('existing', <int>[1, 2]);
      final existing = (await cache.edit('existing'))!;
      await existing.writeBytes(0, <int>[9, 9, 9]);
      await existing.abort();
      expect(await cache.getBytes('existing'), <int>[1, 2]);
      expect(cache.size, 2);
      await expectLater(existing.abort(), throwsStateError);
      await expectLater(existing.commit(), throwsStateError);
      await expectLater(existing.writeBytes(0, <int>[1]), throwsStateError);

      final fresh = (await cache.edit('fresh'))!;
      await fresh.writeBytes(0, <int>[5]);
      await fresh.abort();
      expect(await cache.getBytes('fresh'), isNull);
      expect(cache.entryCount, 1);
      await cache.close();
      final journal = await readJournal(fs);
      expect(journal, contains('CLEAN existing 2'));
      expect(journal, contains('REMOVE fresh'));
      expect(await fileExists(fs, '/cache/existing.0.tmp'), isFalse);
      expect(await fileExists(fs, '/cache/fresh.0.tmp'), isFalse);
    });

    test('editor close and use abort when not committed', () async {
      final cache = await openCache(fs);
      final aborted = (await cache.edit('a'))!;
      await aborted.writeBytes(0, <int>[1]);
      await aborted.close();
      await aborted.close();
      expect(await cache.get('a'), isNull);
      await expectLater(aborted.commit(), throwsStateError);

      // use() commits inside the action.
      final editor = (await cache.edit('b'))!;
      await editor.use((e) async {
        await e.writeBytes(0, <int>[2, 3]);
        await e.commit();
      });
      expect(await cache.getBytes('b'), <int>[2, 3]);

      // use() aborts when the action throws.
      final failing = (await cache.edit('c'))!;
      await expectLater(
        failing.use((e) async {
          await e.writeBytes(0, <int>[4]);
          throw StateError('boom');
        }),
        throwsStateError,
      );
      expect(await cache.get('c'), isNull);
      await cache.close();
    });

    test(
      'writeStream and putStream handle chunks and stream failures',
      () async {
        final cache = await openCache(fs);
        await cache.putStream(
          'stream',
          Stream<List<int>>.fromIterable(<List<int>>[
            <int>[1, 2],
            <int>[],
            <int>[3, 4, 5],
          ]),
        );
        expect(await cache.getBytes('stream'), <int>[1, 2, 3, 4, 5]);

        await expectLater(
          cache.putBytes('bad', <int>[1, 300]),
          throwsRangeError,
        );
        expect(await cache.get('bad'), isNull);

        final controller = StreamController<List<int>>();
        final future = cache.putStream('broken', controller.stream);
        final expectation = expectLater(future, throwsStateError);
        controller.add(<int>[1, 2]);
        controller.addError(StateError('stream failed'));
        await controller.close();
        await expectation;
        expect(await cache.get('broken'), isNull);

        // A failed stream edit of an existing entry keeps the old value.
        await cache.putBytes('keep', <int>[7]);
        final keepController = StreamController<List<int>>();
        final keepFuture = cache.putStream('keep', keepController.stream);
        final keepExpectation = expectLater(keepFuture, throwsStateError);
        keepController.add(<int>[8]);
        keepController.addError(StateError('stream failed'));
        await keepController.close();
        await keepExpectation;
        expect(await cache.getBytes('keep'), <int>[7]);
        await cache.close();
      },
    );

    test('getBytes/putBytes/putStream require valueCount == 1', () async {
      final cache = await openCache(fs, valueCount: 2);
      await expectLater(cache.getBytes('a'), throwsStateError);
      await expectLater(cache.putBytes('a', <int>[1]), throwsStateError);
      await expectLater(
        cache.putStream('a', Stream<List<int>>.value(<int>[1])),
        throwsStateError,
      );
      await cache.close();
    });

    test('duplicate edit returns null; concurrent writes serialize', () async {
      final cache = await openCache(fs);
      final first = (await cache.edit('k'))!;
      expect(await cache.edit('k'), isNull);
      await first.writeBytes(0, <int>[1]);
      await first.commit();

      Future<String> attempt(int value) async {
        try {
          await cache.putBytes('k', <int>[value]);
          return 'ok';
        } catch (_) {
          return 'err';
        }
      }

      final results = await Future.wait(<Future<String>>[
        attempt(2),
        attempt(3),
      ]);
      expect(results.where((r) => r == 'ok').length, 1);
      expect(results.where((r) => r == 'err').length, 1);
      final value = await cache.getBytes('k');
      expect(value, anyOf(equals(<int>[2]), equals(<int>[3])));
      await cache.close();
    });
  });

  group('LRU and limits', () {
    test('evicts least recently used entries by maxSize', () async {
      final cache = await openCache(fs, maxSize: 10);
      await cache.putBytes('a', <int>[1, 1, 1, 1, 1]);
      await cache.putBytes('b', <int>[2, 2, 2, 2, 2]);
      expect(cache.entries.map((e) => e.key), <String>['a', 'b']);
      expect(cache.size, 10);
      // Touch a so b becomes the oldest.
      expect(await cache.getBytes('a'), isNotNull);
      expect(cache.entries.map((e) => e.key), <String>['b', 'a']);
      await cache.putBytes('c', <int>[3, 3, 3, 3, 3]);
      expect(cache.entries.map((e) => e.key), <String>['a', 'c']);
      expect(cache.size, 10);
      expect(await cache.getBytes('b'), isNull);
      expect(await cache.getBytes('a'), isNotNull);
      expect(await cache.getBytes('c'), isNotNull);
      expect(await fileExists(fs, '/cache/b.0'), isFalse);
      await cache.close();
    });

    test(
      'maxEntries counts entries and maxSize == 0 evicts non-empty entries',
      () async {
        final limited = await openCache(fs, maxSize: 100, maxEntries: 1);
        await limited.putBytes('a', <int>[1]);
        await limited.putBytes('b', <int>[2]);
        expect(limited.entryCount, 1);
        expect(limited.entries.single.key, 'b');
        expect(await limited.getBytes('a'), isNull);
        await limited.close();

        final zero = await openCache(newMemoryFileSystem(), maxSize: 0);
        await zero.putBytes('empty', <int>[]);
        expect(zero.entryCount, 1);
        expect(await zero.getBytes('empty'), isEmpty);
        await zero.putBytes('nonempty', <int>[1]);
        expect(zero.entryCount, 0);
        expect(zero.size, 0);
        expect(await zero.get('nonempty'), isNull);
        await zero.close();
      },
    );

    test(
      'entries being edited are skipped by eviction until committed',
      () async {
        final cache = await openCache(fs, maxSize: 5);
        await cache.putBytes('a', <int>[1, 1, 1, 1, 1]);
        final editor = (await cache.edit('a'))!;
        await editor.writeBytes(0, <int>[2, 2, 2]);
        // Trigger trim while a is the only (editing) entry: it cannot be evicted.
        await cache.putBytes('b', <int>[3, 3, 3, 3, 3]);
        expect(await cache.get('b'), isNull);
        expect(await cache.get('a'), isNull); // editing hides a
        await editor.commit();
        expect(cache.entryCount, 1);
        expect(cache.size, 3);
        expect(await cache.getBytes('a'), <int>[2, 2, 2]);
        await cache.close();
      },
    );

    test('flush flushes buffered reads and keeps entries', () async {
      final cache = await openCache(fs, maxSize: 100);
      await cache.putBytes('a', <int>[1, 2, 3, 4]);
      await cache.putBytes('b', <int>[5, 6, 7, 8]);
      expect(await cache.getBytes('a'), <int>[1, 2, 3, 4]);
      await cache.flush();
      expect(cache.entryCount, 2);
      await cache.close();
      final journal = await readJournal(fs);
      expect(journal, contains('READ a'));

      final reopened = await openCache(fs, maxSize: 100);
      expect(reopened.entries.map((e) => e.key), <String>['b', 'a']);
      await reopened.close();
    });

    test('entries getter returns immutable copies', () async {
      final cache = await openCache(fs);
      await cache.putBytes('a', <int>[1, 2]);
      final entries = cache.entries;
      expect(
        () => entries.add(DiskCacheEntry(key: 'b', lengths: <int>[1])),
        throwsUnsupportedError,
      );
      expect(() => entries.first.lengths.add(3), throwsUnsupportedError);
      await cache.putBytes('a', <int>[1, 2, 3]);
      expect(entries.first.lengths, <int>[2]);
      expect(cache.entries.first.lengths, <int>[3]);
      await cache.close();
    });
  });

  group('persistReads', () {
    test('true writes READ records and persists LRU order', () async {
      final cache = await openCache(fs, persistReads: true);
      await cache.putBytes('a', <int>[1]);
      await cache.putBytes('b', <int>[2]);
      expect(await cache.getBytes('a'), <int>[1]);
      await cache.close();
      final journal = await readJournal(fs);
      expect(journal, contains('READ a'));

      final reopened = await openCache(fs, persistReads: true);
      expect(reopened.entries.map((e) => e.key), <String>['b', 'a']);
      await reopened.close();
    });

    test(
      'false does not write READ records but still replays old ones',
      () async {
        final first = await openCache(fs, persistReads: true);
        await first.putBytes('a', <int>[1]);
        await first.putBytes('b', <int>[2]);
        expect(await first.getBytes('a'), <int>[1]);
        await first.close();
        expect(await readJournal(fs), contains('READ a'));

        final second = await openCache(fs, persistReads: false);
        // Old READ a is replayed: b is older than a.
        expect(second.entries.map((e) => e.key), <String>['b', 'a']);
        await second.putBytes('c', <int>[3]);
        expect(await second.getBytes('b'), <int>[2]);
        await second.close();
        final journal = await readJournal(fs);
        // No READ b was written by the second cache instance.
        expect(journal, isNot(contains('READ b')));
        expect(journal, contains('CLEAN c 1'));
      },
    );
  });

  group('remove, zombie, clear and snapshot lifetime', () {
    test('remove removes entries and cancels active editors', () async {
      final cache = await openCache(fs);
      expect(await cache.remove('missing'), isFalse);
      await cache.putBytes('a', <int>[1]);
      expect(await cache.remove('a'), isTrue);
      expect(cache.entryCount, 0);
      expect(cache.size, 0);
      expect(await cache.get('a'), isNull);
      expect(await fileExists(fs, '/cache/a.0'), isFalse);

      // Active editor on an existing entry is detached by remove.
      await cache.putBytes('b', <int>[2]);
      final existingEditor = (await cache.edit('b'))!;
      await existingEditor.writeBytes(0, <int>[9]);
      expect(await cache.remove('b'), isTrue);
      await expectLater(existingEditor.commit(), throwsStateError);
      await expectLater(existingEditor.abort(), throwsStateError);
      expect(await cache.get('b'), isNull);
      expect(await fileExists(fs, '/cache/b.0.tmp'), isFalse);

      // Active editor on a new entry is detached by remove.
      final newEditor = (await cache.edit('c'))!;
      await newEditor.writeBytes(0, <int>[3]);
      expect(await cache.remove('c'), isTrue);
      await expectLater(newEditor.commit(), throwsStateError);
      expect(await cache.get('c'), isNull);
      expect(await fileExists(fs, '/cache/c.0.tmp'), isFalse);
      await cache.close();
    });

    test(
      'removing an entry with open snapshot defers deletion until close',
      () async {
        final cache = await openCache(fs, valueCount: 2);
        final editor = (await cache.edit('z'))!;
        await editor.writeBytes(0, <int>[1, 2]);
        await editor.writeBytes(1, <int>[3]);
        await editor.commit();
        final snapshot = (await cache.get('z'))!;
        expect(await cache.remove('z'), isTrue);
        expect(await cache.remove('z'), isFalse); // already zombie
        expect(cache.entryCount, 0);
        expect(cache.size, 0);
        expect(await cache.get('z'), isNull);
        expect(await cache.edit('z'), isNull); // zombie blocks reuse
        // Snapshot sources are still readable.
        expect(await snapshot.readBytes(0), <int>[1, 2]);
        // Index 1's source is still open: closing index 0 must not delete files.
        await snapshot.source(0).close();
        expect(await fileExists(fs, '/cache/z.0'), isTrue);
        expect(await fileExists(fs, '/cache/z.1'), isTrue);
        await snapshot.source(1).close();
        expect(await fileExists(fs, '/cache/z.0'), isFalse);
        expect(await fileExists(fs, '/cache/z.1'), isFalse);
        // After the last source closes the key can be created again.
        final editor2 = await cache.edit('z');
        expect(editor2, isNotNull);
        await editor2!.writeBytes(0, <int>[5]);
        await editor2.writeBytes(1, <int>[6]);
        await editor2.commit();
        final snapshot2 = (await cache.get('z'))!;
        expect(await snapshot2.readBytes(0), <int>[5]);
        expect(await snapshot2.readBytes(1), <int>[6]);
        await snapshot2.close();
        await cache.close();
      },
    );

    test('edit returns null while a snapshot source is open', () async {
      final cache = await openCache(fs);
      await cache.putBytes('a', <int>[1]);
      final snapshot = (await cache.get('a'))!;
      expect(await cache.edit('a'), isNull);
      expect(await cache.remove('a'), isTrue);
      // zombie: still blocked until the source is closed
      expect(await cache.edit('a'), isNull);
      await snapshot.close();
      final editor = await cache.edit('a');
      expect(editor, isNotNull);
      await editor!.writeBytes(0, <int>[2]);
      await editor.commit();
      expect(await cache.getBytes('a'), <int>[2]);
      await cache.close();
    });

    test(
      'clear removes entries, cancels editors and preserves open snapshots',
      () async {
        final cache = await openCache(fs, valueCount: 1);
        await cache.putBytes('plain', <int>[1]);
        await cache.putBytes('read', <int>[2]);
        final snapshot = (await cache.get('read'))!;
        final editor = (await cache.edit('editing'))!;
        await editor.writeBytes(0, <int>[3]);

        await cache.clear();
        expect(cache.size, 0);
        expect(cache.entryCount, 0);
        expect(cache.entries, isEmpty);
        expect(await cache.get('plain'), isNull);
        expect(await cache.get('editing'), isNull);
        expect(await fileExists(fs, '/cache/plain.0'), isFalse);
        expect(await fileExists(fs, '/cache/editing.0.tmp'), isFalse);
        await expectLater(editor.commit(), throwsStateError);
        await expectLater(editor.abort(), throwsStateError);

        // The open snapshot keeps its value and blocks reuse until closed.
        expect(await cache.edit('read'), isNull);
        expect(await fileExists(fs, '/cache/read.0'), isTrue);
        expect(await snapshot.readBytes(0), <int>[2]);
        await snapshot.close();
        expect(await fileExists(fs, '/cache/read.0'), isFalse);
        final recreated = await cache.edit('read');
        expect(recreated, isNotNull);
        await recreated!.abort();

        // Cache remains usable after clear.
        await cache.putBytes('new', <int>[4]);
        expect(await cache.getBytes('new'), <int>[4]);
        await cache.close();
        final journal = await readJournal(fs);
        expect(journal, isNot(contains('CLEAN plain')));
        expect(journal, contains('CLEAN new 1'));
      },
    );

    test('snapshots remain readable after cache.close()', () async {
      final cache = await openCache(fs);
      await cache.putBytes('a', <int>[1, 2, 3]);
      final snapshot = (await cache.get('a'))!;
      await cache.close();
      expect(await snapshot.readBytes(0), <int>[1, 2, 3]);
      await snapshot.close();
      expect(snapshot.isClosed, isTrue);
    });

    test(
      'zombie source close after cache.close() deletes files quietly',
      () async {
        final cache = await openCache(fs);
        await cache.putBytes('z', <int>[1]);
        final snapshot = (await cache.get('z'))!;
        expect(await cache.remove('z'), isTrue);
        await cache.close();
        // Still open source keeps the zombie entry; closing it cleans files.
        expect(await snapshot.readBytes(0), <int>[1]);
        expect(await fileExists(fs, '/cache/z.0'), isFalse);
        await snapshot.close();
      },
    );
  });

  group('additional lifecycle', () {
    test('cache.close aborts active editors and keeps old values', () async {
      final cache = await openCache(fs);
      await cache.putBytes('existing', <int>[1]);
      final existingEditor = (await cache.edit('existing'))!;
      await existingEditor.writeBytes(0, <int>[9]);
      final newEditor = (await cache.edit('new'))!;
      await newEditor.writeBytes(0, <int>[2]);
      await cache.close();
      await expectLater(existingEditor.commit(), throwsStateError);
      await expectLater(newEditor.commit(), throwsStateError);
      final reopened = await openCache(fs);
      expect(await reopened.getBytes('existing'), <int>[1]);
      expect(await reopened.get('new'), isNull);
      await reopened.close();
    });

    test(
      'multiple snapshots of one key release zombie after last closes',
      () async {
        final cache = await openCache(fs);
        await cache.putBytes('a', <int>[1, 2]);
        final first = (await cache.get('a'))!;
        final second = (await cache.get('a'))!;
        expect(await cache.remove('a'), isTrue);
        expect(await cache.edit('a'), isNull);
        await first.close();
        expect(await cache.edit('a'), isNull); // second snapshot still open
        expect(await fileExists(fs, '/cache/a.0'), isTrue);
        expect(await second.readBytes(0), <int>[1, 2]);
        expect(await fileExists(fs, '/cache/a.0'), isFalse);
        expect(await cache.edit('a'), isNotNull);
        await second.close();
        await cache.close();
      },
    );

    test(
      'closing a single snapshot source releases only that source',
      () async {
        final cache = await openCache(fs, valueCount: 2);
        final editor = (await cache.edit('k'))!;
        await editor.writeBytes(0, <int>[1]);
        await editor.writeBytes(1, <int>[2]);
        await editor.commit();
        final snapshot = (await cache.get('k'))!;
        await snapshot.source(0).close();
        await expectLater(
          snapshot.source(0).read(Buffer(), 1),
          throwsStateError,
        );
        expect(await snapshot.readBytes(1), <int>[2]);
        await expectLater(snapshot.readBytes(1), throwsStateError);
        await snapshot.close();
        await cache.close();
      },
    );

    test('maxEntries counts a multi-value entry as one entry', () async {
      final cache = await openCache(fs, valueCount: 3, maxEntries: 1);
      Future<void> put(String key, int value) async {
        final editor = (await cache.edit(key))!;
        for (var i = 0; i < 3; i++) {
          await editor.writeBytes(i, <int>[value]);
        }
        await editor.commit();
      }

      await put('a', 1);
      expect(cache.entryCount, 1);
      expect(cache.size, 3);
      await put('b', 2);
      expect(cache.entryCount, 1);
      expect(cache.entries.single.key, 'b');
      expect(await cache.get('a'), isNull);
      expect(await fileExists(fs, '/cache/a.0'), isFalse);
      await cache.close();
    });
  });

  group('journal compaction', () {
    test(
      'rebuilds the journal after the redundant operation threshold',
      () async {
        final cache = await openCache(fs, persistReads: true);
        await cache.putBytes('a', <int>[1, 2, 3]);
        for (var i = 0; i < 2000; i++) {
          final snapshot = await cache.get('a');
          expect(snapshot, isNotNull);
          await snapshot!.close();
        }
        await cache.close();
        final journal = await readJournal(fs);
        final lines = journal.split('\n');
        expect(lines.where((line) => line == 'CLEAN a 3').length, 1);
        // The journal was compacted: at most one post-rebuild READ remains.
        expect(lines.where((line) => line == 'READ a').length, 1);
        expect(journal, isNot(contains('DIRTY')));
        final reopened = await openCache(fs, persistReads: true);
        expect(await reopened.getBytes('a'), <int>[1, 2, 3]);
        await reopened.close();
      },
      testOn: 'vm',
    );
  });

  group('review regressions', () {
    test('writeStream failure keeps an existing value after commit', () async {
      final cache = await openCache(fs);
      await cache.putBytes('k', <int>[1, 2]);
      final editor = (await cache.edit('k'))!;
      final controller = StreamController<List<int>>();
      final writing = editor.writeStream(0, controller.stream);
      controller.add(<int>[9]);
      controller.addError(StateError('stream failed'));
      await controller.close();
      await expectLater(writing, throwsStateError);
      await editor.commit();
      expect(await cache.getBytes('k'), <int>[1, 2]);
      expect(await fileExists(fs, '/cache/k.0.tmp'), isFalse);
      await cache.close();
    });

    test(
      'writeStream failure leaves a new entry unwritten and commit aborts',
      () async {
        final cache = await openCache(fs);
        final editor = (await cache.edit('n'))!;
        final controller = StreamController<List<int>>();
        final writing = editor.writeStream(0, controller.stream);
        controller.addError(StateError('stream failed'));
        await controller.close();
        await expectLater(writing, throwsStateError);
        await expectLater(editor.commit(), throwsStateError);
        expect(await cache.getBytes('n'), isNull);
        expect(await fileExists(fs, '/cache/n.0.tmp'), isFalse);
        await cache.close();
      },
    );

    test('writeStream invalid chunk leaves the index unwritten', () async {
      final cache = await openCache(fs);
      await cache.putBytes('k', <int>[1, 2]);
      final editor = (await cache.edit('k'))!;
      await expectLater(
        editor.writeStream(0, Stream<List<int>>.value(<int>[300])),
        throwsRangeError,
      );
      await editor.commit();
      expect(await cache.getBytes('k'), <int>[1, 2]);

      final fresh = (await cache.edit('n'))!;
      await expectLater(
        fresh.writeStream(0, Stream<List<int>>.value(<int>[-1])),
        throwsRangeError,
      );
      await expectLater(fresh.commit(), throwsStateError);
      expect(await cache.getBytes('n'), isNull);
      await cache.close();
    });

    test(
      'close keeps the directory claimed until snapshot sources close',
      () async {
        final cache = await openCache(fs);
        await cache.putBytes('a', <int>[1]);
        final snapshot = (await cache.get('a'))!;
        await cache.close();
        await expectLater(openCache(fs), throwsStateError);
        expect(await snapshot.readBytes(0), <int>[1]);
        await snapshot.close();
        final reopened = await openCache(fs);
        expect(await reopened.getBytes('a'), <int>[1]);
        await reopened.close();
      },
    );

    test(
      'closed cache zombie snapshot cannot affect a later instance',
      () async {
        final cache = await openCache(fs);
        await cache.putBytes('a', <int>[1]);
        final snapshot = (await cache.get('a'))!;
        expect(await cache.remove('a'), isTrue);
        await cache.close();
        await expectLater(openCache(fs), throwsStateError);
        await snapshot.close();
        final reopened = await openCache(fs);
        expect(await reopened.getBytes('a'), isNull);
        expect(reopened.entries, isEmpty);
        await reopened.putBytes('a', <int>[9]);
        expect(await reopened.getBytes('a'), <int>[9]);
        await reopened.close();
      },
    );

    test(
      'edit commit and abort move existing entries to most recently used',
      () async {
        final cache = await openCache(fs, maxSize: 2);
        await cache.putBytes('a', <int>[1]);
        await cache.putBytes('b', <int>[1]);
        expect(cache.entries.map((e) => e.key).toList(), <String>['a', 'b']);
        final commitEditor = (await cache.edit('a'))!;
        await commitEditor.writeBytes(0, <int>[1]);
        await commitEditor.commit();
        expect(cache.entries.map((e) => e.key).toList(), <String>['b', 'a']);
        await cache.close();

        var reopened = await openCache(fs, maxSize: 2);
        expect(reopened.entries.map((e) => e.key).toList(), <String>['b', 'a']);
        final abortEditor = (await reopened.edit('b'))!;
        await abortEditor.abort();
        expect(reopened.entries.map((e) => e.key).toList(), <String>['a', 'b']);
        await reopened.putBytes('c', <int>[1]);
        expect(reopened.entries.map((e) => e.key).toList(), <String>['b', 'c']);
        await reopened.close();

        reopened = await openCache(fs, maxSize: 2);
        expect(reopened.entries.map((e) => e.key).toList(), <String>['b', 'c']);
        await reopened.close();
      },
    );

    test(
      'new entry edit and reads keep journal LRU order across reopen',
      () async {
        final cache = await openCache(fs);
        await cache.putBytes('a', <int>[1]);
        final editor = (await cache.edit('b'))!;
        expect(await cache.getBytes('a'), <int>[1]);
        await editor.writeBytes(0, <int>[2]);
        await editor.commit();
        expect(cache.entries.map((e) => e.key).toList(), <String>['a', 'b']);
        await cache.close();
        final reopened = await openCache(fs);
        expect(reopened.entries.map((e) => e.key).toList(), <String>['a', 'b']);
        await reopened.close();
      },
    );

    test(
      'putBytes and writeBytes snapshot input bytes before yielding',
      () async {
        final cache = await openCache(fs);
        final input = Uint8List.fromList(<int>[1, 2, 3]);
        final putting = cache.putBytes('p', input);
        input[0] = 9;
        await putting;
        expect(await cache.getBytes('p'), <int>[1, 2, 3]);

        final list = <int>[4, 5];
        final puttingList = cache.putBytes('l', list);
        list[0] = 0;
        await puttingList;
        expect(await cache.getBytes('l'), <int>[4, 5]);

        final editor = (await cache.edit('p'))!;
        final buffer = Uint8List.fromList(<int>[6, 7, 8]);
        final writing = editor.writeBytes(0, buffer);
        buffer[0] = 9;
        await writing;
        await editor.commit();
        expect(await cache.getBytes('p'), <int>[6, 7, 8]);
        await cache.close();
      },
    );

    test('putBytes rejects invalid bytes before starting an edit', () async {
      final cache = await openCache(fs);
      await cache.putBytes('a', <int>[1]);
      await expectLater(cache.putBytes('a', <int>[300]), throwsRangeError);
      await expectLater(
        cache.putBytes('bad key', <int>[1]),
        throwsArgumentError,
      );
      expect(await cache.getBytes('a'), <int>[1]);
      final editor = (await cache.edit('a'))!;
      await editor.abort();
      await cache.close();
    });

    test('clear preserves unknown files in the cache directory', () async {
      final cache = await openCache(fs);
      await cache.putBytes('a', <int>[1, 2]);
      await writeFileString(fs, '/cache/notes.txt', 'keep');
      await cache.clear();
      expect(await cache.getBytes('a'), isNull);
      expect(await fileExists(fs, '/cache/a.0'), isFalse);
      expect(await readFileString(fs, '/cache/notes.txt'), 'keep');
      await cache.close();
    });
  });
}
