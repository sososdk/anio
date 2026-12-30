import 'package:anfs/anfs.dart';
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

  Future<void> prepareDirectory() async {
    await fs.createDirectories(fsPath(fs, '/cache'));
  }

  group('replay and compaction', () {
    test('cleans stale journal.bkp on open when journal exists', () async {
      await prepareDirectory();
      await writeFileBytes(fs, '/cache/a.0', <int>[1, 2]);
      await writeJournal(fs, '${journalHeader()}CLEAN a 2\n');
      await writeFileString(
        fs,
        '/cache/journal.bkp',
        '${journalHeader()}CLEAN old 1\n',
      );

      final cache = await openCache(fs);
      expect(cache.entries.map((entry) => entry.key), <String>['a']);
      expect(await fileExists(fs, '/cache/journal.bkp'), isFalse);
      await cache.close();
    });

    test(
      'restores a compact CLEAN-only journal with multiple values',
      () async {
        await prepareDirectory();
        await writeFileBytes(fs, '/cache/a.0', <int>[1, 2]);
        await writeFileBytes(fs, '/cache/a.1', <int>[3]);
        await writeJournal(fs, '${journalHeader(valueCount: 2)}CLEAN a 2 1\n');

        final cache = await openCache(fs, valueCount: 2, persistReads: false);
        expect(cache.entries.map((e) => e.key), <String>['a']);
        expect(cache.entries.single.lengths, <int>[2, 1]);
        expect(cache.size, 3);
        final snapshot = (await cache.get('a'))!;
        expect(await snapshot.readBytes(0), <int>[1, 2]);
        expect(await snapshot.readBytes(1), <int>[3]);
        await snapshot.close();
        await cache.close();
        expect(
          await readJournal(fs),
          '${journalHeader(valueCount: 2)}CLEAN a 2 1\n',
        );
      },
    );

    test(
      'replays READ lines for LRU order and writes compact journal on open',
      () async {
        await prepareDirectory();
        await writeFileBytes(fs, '/cache/a.0', <int>[1]);
        await writeFileBytes(fs, '/cache/b.0', <int>[2]);
        await writeFileBytes(fs, '/cache/c.0', <int>[3]);
        await writeJournal(
          fs,
          '${journalHeader()}CLEAN a 1\nCLEAN b 1\nCLEAN c 1\nREAD a\n',
        );

        final cache = await openCache(fs);
        expect(cache.entries.map((e) => e.key), <String>['b', 'c', 'a']);
        await cache.close();
        expect(
          await readJournal(fs),
          '${journalHeader()}'
          'CLEAN b 1\n'
          'CLEAN c 1\n'
          'CLEAN a 1\n',
        );
      },
    );

    test('ignores READ and REMOVE lines for missing keys', () async {
      await prepareDirectory();
      await writeFileBytes(fs, '/cache/a.0', <int>[1]);
      await writeJournal(
        fs,
        '${journalHeader()}CLEAN a 1\nREAD missing\nREMOVE other\n',
      );
      final cache = await openCache(fs);
      expect(cache.entries.map((e) => e.key), <String>['a']);
      await cache.close();
    });

    test(
      'replays completed DIRTY -> CLEAN and repeated CLEAN updates',
      () async {
        await prepareDirectory();
        await writeFileBytes(fs, '/cache/a.0', <int>[1, 2, 3]);
        await writeJournal(
          fs,
          '${journalHeader()}CLEAN a 1\nDIRTY a\nCLEAN a 3\nCLEAN a 3\n',
        );
        final cache = await openCache(fs);
        expect(cache.entries.single.lengths, <int>[3]);
        expect(await cache.getBytes('a'), <int>[1, 2, 3]);
        await cache.close();
      },
    );

    test('tolerates CRLF line endings', () async {
      await prepareDirectory();
      await writeFileBytes(fs, '/cache/a.0', <int>[1]);
      await writeJournal(fs, 'disk_cache\r\n1\r\n1\r\n1\r\n\r\nCLEAN a 1\r\n');
      final cache = await openCache(fs, persistReads: false);
      expect(await cache.getBytes('a'), <int>[1]);
      await cache.close();
      expect(await readJournal(fs), '${journalHeader()}CLEAN a 1\n');
    });
  });

  group('crash recovery', () {
    test(
      'unfinished DIRTY discards the entry and its old and temporary files',
      () async {
        await prepareDirectory();
        await writeFileBytes(fs, '/cache/a.0', <int>[1]);
        await writeFileBytes(fs, '/cache/a.0.tmp', <int>[2, 2]);
        await writeFileBytes(fs, '/cache/b.0.tmp', <int>[3]);
        await writeJournal(
          fs,
          '${journalHeader()}CLEAN a 1\nDIRTY a\nDIRTY b\n',
        );

        final cache = await openCache(fs);
        expect(cache.entries, isEmpty);
        expect(cache.size, 0);
        expect(await fileExists(fs, '/cache/a.0'), isFalse);
        expect(await fileExists(fs, '/cache/a.0.tmp'), isFalse);
        expect(await fileExists(fs, '/cache/b.0.tmp'), isFalse);
        await cache.close();
        expect(await readJournal(fs), journalHeader());
      },
    );

    test(
      'drops entries whose clean files are missing or have wrong lengths',
      () async {
        await prepareDirectory();
        await writeFileBytes(fs, '/cache/b.0', <int>[9]);
        await writeFileBytes(fs, '/cache/c.0', <int>[1, 2, 3]);
        await writeJournal(
          fs,
          '${journalHeader()}CLEAN a 2\nCLEAN b 1\nCLEAN c 2\n',
        );
        // a.0 is missing; c.0 has length 3 instead of 2.
        final cache = await openCache(fs, persistReads: false);
        expect(cache.entries.map((e) => e.key), <String>['b']);
        expect(cache.size, 1);
        expect(await fileExists(fs, '/cache/c.0'), isFalse);
        expect(await cache.getBytes('b'), <int>[9]);
        await cache.close();
        expect(await readJournal(fs), '${journalHeader()}CLEAN b 1\n');
      },
    );

    test(
      'truncated final line is discarded while earlier records survive',
      () async {
        await prepareDirectory();
        await writeFileBytes(fs, '/cache/a.0', <int>[1]);
        await writeFileBytes(fs, '/cache/b.0', <int>[2]);
        await writeFileBytes(fs, '/cache/c.0.tmp', <int>[3]);
        await writeJournal(
          fs,
          '${journalHeader()}CLEAN a 1\nCLEAN b 1\nDIRTY c',
        );
        // The last line has no trailing newline and is discarded; c has no
        // committed CLEAN record, so its file is orphaned and removed.
        final cache = await openCache(fs);
        expect(cache.entries.map((e) => e.key), <String>['a', 'b']);
        expect(await fileExists(fs, '/cache/b.0'), isTrue);
        expect(await fileExists(fs, '/cache/c.0.tmp'), isFalse);
        await cache.close();
        expect(
          await readJournal(fs),
          '${journalHeader()}'
          'CLEAN a 1\n'
          'CLEAN b 1\n',
        );
      },
    );

    test('corrupt headers and lines reset the cache directory', () async {
      final corruptJournals = <String>[
        '',
        'disk_cache\n',
        'libcore.io.DiskLruCache\n1\n1\n1\n\n',
        'disk_cache\n2\n1\n1\n\n',
        'disk_cache\n1\n2\n1\n\n',
        'disk_cache\n1\n1\n2\n\n',
        'disk_cache\n1\n1\n1\nnot-blank\n',
        '${journalHeader()}BOGUS a\n',
        '${journalHeader()}CLEAN a\n',
        '${journalHeader()}CLEAN a 1 2\n',
        '${journalHeader()}CLEAN a -1\n',
        '${journalHeader()}CLEAN a x\n',
        '${journalHeader()}CLEAN BAD 1\n',
        '${journalHeader()}DIRTY\n',
        '${journalHeader()}DIRTY a extra\n',
        '${journalHeader()}READ\n',
        '${journalHeader()}CLEAN a 1\n\n',
      ];
      for (final journal in corruptJournals) {
        final testFs = newMemoryFileSystem();
        await testFs.createDirectories(fsPath(testFs, '/cache'));
        await writeFileBytes(testFs, '/cache/a.0', <int>[1]);
        await writeFileString(testFs, '/cache/notes.txt', 'keep?');
        await writeFileString(testFs, '/cache/journal', journal);
        final cache = await openCache(testFs);
        expect(cache.entries, isEmpty, reason: journal);
        expect(cache.size, 0, reason: journal);
        // The directory is reset, including unknown files.
        expect(
          await fileExists(testFs, '/cache/notes.txt'),
          isFalse,
          reason: journal,
        );
        expect(
          await fileExists(testFs, '/cache/a.0'),
          isFalse,
          reason: journal,
        );
        await cache.close();
        expect(await readJournal(testFs), journalHeader(), reason: journal);
      }
    });

    test('changing appVersion or valueCount resets the cache', () async {
      final first = await openCache(fs, appVersion: 1, valueCount: 1);
      await first.putBytes('a', <int>[1]);
      await first.close();

      final newVersion = await openCache(fs, appVersion: 2, valueCount: 1);
      expect(newVersion.entries, isEmpty);
      expect(await fileExists(fs, '/cache/a.0'), isFalse);
      await newVersion.putBytes('a', <int>[2]);
      await newVersion.close();

      final newValueCount = await openCache(fs, appVersion: 2, valueCount: 2);
      expect(newValueCount.entries, isEmpty);
      expect(await fileExists(fs, '/cache/a.0'), isFalse);
      await newValueCount.close();
      expect(
        await readJournal(fs),
        journalHeader(appVersion: 2, valueCount: 2),
      );
    });
  });

  group('journal backup and temporary files', () {
    test('recovers journal.bkp when journal is missing', () async {
      await prepareDirectory();
      await writeFileBytes(fs, '/cache/a.0', <int>[1]);
      await writeFileString(
        fs,
        '/cache/journal.bkp',
        '${journalHeader()}CLEAN a 1\n',
      );
      final cache = await openCache(fs);
      expect(await cache.getBytes('a'), <int>[1]);
      await cache.close();
      expect(await listChildNames(fs), <String>['a.0', 'journal']);
    });

    test(
      'journal takes precedence over journal.bkp and bkp is removed',
      () async {
        await prepareDirectory();
        await writeFileBytes(fs, '/cache/a.0', <int>[1]);
        await writeFileBytes(fs, '/cache/b.0', <int>[2]);
        await writeFileString(
          fs,
          '/cache/journal.bkp',
          '${journalHeader()}CLEAN a 1\n',
        );
        await writeJournal(fs, '${journalHeader()}CLEAN b 1\n');

        final cache = await openCache(fs);
        expect(cache.entries.map((e) => e.key), <String>['b']);
        expect(await fileExists(fs, '/cache/a.0'), isFalse);
        expect(await fileExists(fs, '/cache/journal.bkp'), isFalse);
        await cache.close();
        expect(await listChildNames(fs), <String>['b.0', 'journal']);
      },
    );

    test('a directory at the journal path triggers a reset', () async {
      await prepareDirectory();
      await fs.createDirectories(fsPath(fs, '/cache/journal'));
      await writeFileString(fs, '/cache/journal/inside.txt', 'x');
      await writeFileBytes(fs, '/cache/a.0', <int>[1]);
      final cache = await openCache(fs);
      expect(cache.entries, isEmpty);
      expect(await fileExists(fs, '/cache/a.0'), isFalse);
      await cache.close();
      expect(await readJournal(fs), journalHeader());
    });

    test('stale journal.tmp is deleted on open', () async {
      await prepareDirectory();
      await writeFileBytes(fs, '/cache/a.0', <int>[1]);
      await writeJournal(fs, '${journalHeader()}CLEAN a 1\n');
      await writeFileString(fs, '/cache/journal.tmp', 'garbage');
      final cache = await openCache(fs);
      expect(await cache.getBytes('a'), <int>[1]);
      await cache.close();
      expect(await fileExists(fs, '/cache/journal.tmp'), isFalse);
    });
  });

  group('orphan cleanup and unknown files', () {
    test(
      'removes orphan cache files and temporary files, keeps unknown files',
      () async {
        await prepareDirectory();
        await writeFileBytes(fs, '/cache/a.0', <int>[1]);
        await writeFileBytes(fs, '/cache/a.0.tmp', <int>[2]);
        await writeFileBytes(fs, '/cache/orphan.0', <int>[3]);
        await writeFileBytes(fs, '/cache/orphan.0.tmp', <int>[4]);
        await writeFileString(fs, '/cache/notes.txt', 'keep');
        await writeFileBytes(fs, '/cache/key.00', <int>[5]);
        await writeFileBytes(fs, '/cache/key.1', <int>[6]);
        await writeFileString(fs, '/cache/weird.0.tmp.tmp', 'keep');
        await fs.createDirectories(fsPath(fs, '/cache/subdir'));
        await writeFileString(fs, '/cache/subdir/file', 'keep');
        await writeJournal(fs, '${journalHeader()}CLEAN a 1\n');

        final cache = await openCache(fs);
        expect(cache.entries.map((e) => e.key), <String>['a']);
        expect(await fileExists(fs, '/cache/a.0'), isTrue);
        expect(await fileExists(fs, '/cache/a.0.tmp'), isFalse);
        expect(await fileExists(fs, '/cache/orphan.0'), isFalse);
        expect(await fileExists(fs, '/cache/orphan.0.tmp'), isFalse);
        expect(await fileExists(fs, '/cache/notes.txt'), isTrue);
        expect(await fileExists(fs, '/cache/key.00'), isTrue);
        expect(await fileExists(fs, '/cache/key.1'), isTrue);
        expect(await fileExists(fs, '/cache/weird.0.tmp.tmp'), isTrue);
        expect(await fileExists(fs, '/cache/subdir/file'), isTrue);
        await cache.close();
      },
    );

    test(
      'a directory occupying an entry path invalidates the entry but is kept',
      () async {
        await prepareDirectory();
        await fs.createDirectories(fsPath(fs, '/cache/a.0'));
        await writeJournal(fs, '${journalHeader()}CLEAN a 1\n');

        final cache = await openCache(fs);
        expect(cache.entries, isEmpty);
        expect(
          (await fs.metadata(fsPath(fs, '/cache/a.0'))).isDirectory,
          isTrue,
        );
        await cache.close();
      },
    );
  });

  group('trim at open and runtime validation', () {
    test('trims entries at open according to maxSize and maxEntries', () async {
      await prepareDirectory();
      await writeFileBytes(fs, '/cache/a.0', <int>[1, 1, 1, 1, 1]);
      await writeFileBytes(fs, '/cache/b.0', <int>[2, 2, 2, 2, 2]);
      await writeFileBytes(fs, '/cache/c.0', <int>[3, 3, 3, 3, 3]);
      await writeJournal(
        fs,
        '${journalHeader()}CLEAN a 5\nCLEAN b 5\nCLEAN c 5\n',
      );

      final bySize = await openCache(fs, maxSize: 5);
      expect(bySize.entries.map((e) => e.key), <String>['c']);
      expect(bySize.size, 5);
      expect(await fileExists(fs, '/cache/a.0'), isFalse);
      expect(await fileExists(fs, '/cache/b.0'), isFalse);
      await bySize.close();
      expect(await readJournal(fs), '${journalHeader()}CLEAN c 5\n');

      // Recreate entries to test maxEntries trimming at open.
      await writeFileBytes(fs, '/cache/a.0', <int>[1, 1, 1, 1, 1]);
      await writeFileBytes(fs, '/cache/b.0', <int>[2, 2, 2, 2, 2]);
      await writeJournal(
        fs,
        '${journalHeader()}CLEAN a 5\nCLEAN b 5\nCLEAN c 5\n',
      );
      final byEntries = await openCache(fs, maxSize: 100, maxEntries: 1);
      expect(byEntries.entries.map((e) => e.key), <String>['c']);
      expect(await fileExists(fs, '/cache/a.0'), isFalse);
      expect(await fileExists(fs, '/cache/b.0'), isFalse);
      await byEntries.close();
    });

    test(
      'runtime get removes an entry whose file disappeared or changed size',
      () async {
        final cache = await openCache(fs);
        await cache.putBytes('a', <int>[1, 2]);
        await cache.putBytes('b', <int>[3, 4]);

        // External deletion of a's file.
        await fs.delete(fsPath(fs, '/cache/a.0'));
        expect(await cache.get('a'), isNull);
        expect(cache.entryCount, 1);
        expect(cache.size, 2);

        // External size mismatch on b's file.
        await writeFileBytes(fs, '/cache/b.0', <int>[3, 4, 5]);
        expect(await cache.get('b'), isNull);
        expect(cache.entryCount, 0);
        expect(cache.size, 0);
        expect(await fileExists(fs, '/cache/b.0'), isFalse);
        await cache.close();
        final journal = await readJournal(fs);
        expect(journal, contains('REMOVE a'));
        expect(journal, contains('REMOVE b'));
      },
    );
  });
}
