import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:fs_shim/fs_shim.dart' as fs_shim;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';
import 'src/test_helpers.dart';

final class _FaultSink implements AsyncSink {
  _FaultSink(this._fs, this._inner, {required this.isJournal});

  final _FaultFs _fs;
  final AsyncSink _inner;
  final bool isJournal;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (isJournal && _fs.journalWriteFault) {
      throw TestFsException('journal write failed');
    }
    await _inner.write(source, byteCount);
  }

  @override
  Future<void> flush() async {
    if (isJournal && _fs.journalFlushFault) {
      throw TestFsException('journal flush failed');
    }
    await _inner.flush();
  }

  @override
  Future<void> close() async {
    await _inner.close();
    if (isJournal && _fs.journalCloseFault) {
      throw TestFsException('journal close failed');
    }
  }
}

final class _FaultFs extends ForwardingFileSystem {
  _FaultFs(super.delegate);

  bool journalWriteFault = false;
  bool journalFlushFault = false;
  bool journalCloseFault = false;
  bool appendOpenFault = false;
  TestFsException? Function(Path path)? sinkFault;
  TestFsException? Function(Path path)? sourceFault;
  TestFsException? Function(Path path)? deleteFault;
  TestFsException? Function(Path source, Path target)? atomicMoveFault;

  @override
  Future<AsyncSink> sink(Path file, {bool mustCreate = false}) async {
    final error = sinkFault?.call(file);
    if (error != null) throw error;
    final inner = await super.sink(file, mustCreate: mustCreate);
    return _FaultSink(this, inner, isJournal: false);
  }

  @override
  Future<AsyncSink> appendingSink(Path file, {bool mustExist = false}) async {
    if (appendOpenFault) {
      throw TestFsException('append open failed');
    }
    final inner = await super.appendingSink(file, mustExist: mustExist);
    return _FaultSink(this, inner, isJournal: true);
  }

  @override
  Future<AsyncSource> source(Path file) async {
    final error = sourceFault?.call(file);
    if (error != null) throw error;
    return super.source(file);
  }

  @override
  Future<void> delete(Path path, {bool mustExist = false}) async {
    final error = deleteFault?.call(path);
    if (error != null) throw error;
    await super.delete(path, mustExist: mustExist);
  }

  @override
  Future<void> atomicMove(Path source, Path target) async {
    final error = atomicMoveFault?.call(source, target);
    if (error != null) throw error;
    await super.atomicMove(source, target);
  }
}

void main() {
  ensureLocationStub();

  late fs_shim.FileSystem delegate;
  late FileSystem base;
  late _FaultFs fault;

  setUp(() {
    delegate = fs_memory.newFileSystemMemory();
    base = FileSystem.of(delegate);
    fault = _FaultFs(base);
  });

  FileSystem freshBase() => FileSystem.of(delegate);

  test('edit DIRTY write failure poisons cache and rolls back', () async {
    final cache = await openCache(fault);
    fault.journalWriteFault = true;
    await expectLater(cache.edit('a'), throwsA(isA<TestFsException>()));
    expect(cache.entryCount, 0);
    expect(cache.size, 0);
    await expectLater(cache.get('a'), throwsStateError);
    await expectLater(cache.edit('b'), throwsStateError);
    await cache.close();
    expect(cache.isClosed, isTrue);

    fault.journalWriteFault = false;
    final reopened = await openCache(freshBase());
    expect(reopened.entries, isEmpty);
    await reopened.close();
  });

  test('edit DIRTY flush failure poisons cache and rolls back', () async {
    final cache = await openCache(fault);
    fault.journalFlushFault = true;
    await expectLater(cache.edit('a'), throwsA(isA<TestFsException>()));
    expect(cache.entryCount, 0);
    await expectLater(cache.get('a'), throwsStateError);
    await cache.close();

    fault.journalFlushFault = false;
    final reopened = await openCache(freshBase());
    expect(reopened.entries, isEmpty);
    await reopened.close();
  });

  test(
    'commit CLEAN write failure marks failed and recovery discards DIRTY',
    () async {
      final cache = await openCache(fault);
      await cache.putBytes('a', <int>[1]);
      final editor = (await cache.edit('a'))!;
      await editor.writeBytes(0, <int>[2, 2]);
      fault.journalWriteFault = true;
      await expectLater(editor.commit(), throwsA(isA<TestFsException>()));
      await expectLater(cache.get('a'), throwsStateError);
      await cache.close();
      expect(cache.isClosed, isTrue);

      fault.journalWriteFault = false;
      final reopened = await openCache(freshBase());
      expect(reopened.entries, isEmpty);
      expect(await fileExists(base, '/cache/a.0'), isFalse);
      await reopened.close();
    },
  );

  test(
    'abort journal failure marks failed and recovery discards DIRTY',
    () async {
      final cache = await openCache(fault);
      await cache.putBytes('a', <int>[1]);
      final editor = (await cache.edit('a'))!;
      await editor.writeBytes(0, <int>[9]);
      fault.journalWriteFault = true;
      await expectLater(editor.abort(), throwsA(isA<TestFsException>()));
      await expectLater(editor.commit(), throwsStateError);
      await expectLater(cache.get('a'), throwsStateError);
      await cache.close();

      fault.journalWriteFault = false;
      final reopened = await openCache(freshBase());
      expect(reopened.entries, isEmpty);
      expect(await fileExists(base, '/cache/a.0'), isFalse);
      await reopened.close();
    },
  );

  test('remove journal failure leaves the entry recoverable', () async {
    final cache = await openCache(fault);
    await cache.putBytes('a', <int>[1]);
    fault.journalWriteFault = true;
    await expectLater(cache.remove('a'), throwsA(isA<TestFsException>()));
    await expectLater(cache.get('a'), throwsStateError);
    await cache.close();

    fault.journalWriteFault = false;
    final reopened = await openCache(freshBase());
    expect(await reopened.getBytes('a'), <int>[1]);
    await reopened.close();
  });

  test('zombie final source close REMOVE failure poisons cache', () async {
    final cache = await openCache(fault);
    await cache.putBytes('a', <int>[1]);
    final snapshot = (await cache.get('a'))!;
    expect(await cache.remove('a'), isTrue);
    fault.journalWriteFault = true;
    await expectLater(snapshot.close(), throwsA(isA<TestFsException>()));
    await expectLater(cache.get('a'), throwsStateError);
    await cache.close();

    fault.journalWriteFault = false;
    final reopened = await openCache(freshBase());
    expect(reopened.entries, isEmpty);
    expect(await fileExists(base, '/cache/a.0'), isFalse);
    await reopened.close();
  });

  test(
    'commit atomicMove failure removes a new entry and cleans files',
    () async {
      final cache = await openCache(fault, valueCount: 2);
      fault.atomicMoveFault = (source, target) =>
          target.name == 'k.1' ? TestFsException('move failed') : null;
      final editor = (await cache.edit('k'))!;
      await editor.writeBytes(0, <int>[1]);
      await editor.writeBytes(1, <int>[2]);
      await expectLater(editor.commit(), throwsA(isA<TestFsException>()));
      expect(await cache.get('k'), isNull);
      expect(cache.entryCount, 0);
      expect(cache.size, 0);
      expect(await fileExists(base, '/cache/k.0'), isFalse);
      expect(await fileExists(base, '/cache/k.1'), isFalse);
      expect(await fileExists(base, '/cache/k.0.tmp'), isFalse);
      expect(await fileExists(base, '/cache/k.1.tmp'), isFalse);

      // The cache is still usable for other keys.
      fault.atomicMoveFault = null;
      final other = (await cache.edit('other'))!;
      await other.writeBytes(0, <int>[3]);
      await other.writeBytes(1, <int>[4]);
      await other.commit();
      expect(await cache.get('other'), isNotNull);
      await cache.close();
      expect(await readJournal(base), contains('REMOVE k'));
    },
  );

  test(
    'commit atomicMove failure removes an existing entry and its old value',
    () async {
      final cache = await openCache(fault, valueCount: 2);
      final initial = (await cache.edit('k'))!;
      await initial.writeBytes(0, <int>[1]);
      await initial.writeBytes(1, <int>[2]);
      await initial.commit();
      expect(cache.size, 2);

      fault.atomicMoveFault = (source, target) =>
          target.name == 'k.1' ? TestFsException('move failed') : null;
      final editor = (await cache.edit('k'))!;
      await editor.writeBytes(1, <int>[9, 9, 9]);
      await expectLater(editor.commit(), throwsA(isA<TestFsException>()));
      expect(await cache.get('k'), isNull);
      expect(cache.entryCount, 0);
      expect(cache.size, 0);
      expect(await fileExists(base, '/cache/k.0'), isFalse);
      expect(await fileExists(base, '/cache/k.1'), isFalse);
      expect(await fileExists(base, '/cache/k.1.tmp'), isFalse);
      await cache.close();
      expect(await readJournal(base), contains('REMOVE k'));
    },
  );

  test(
    'open rebuild failure releases registration and leaves no temp file',
    () async {
      fault.atomicMoveFault = (source, target) =>
          target.name == 'journal' ? TestFsException('move failed') : null;
      await expectLater(openCache(fault), throwsA(isA<TestFsException>()));
      expect(await fileExists(base, '/cache/journal.tmp'), isFalse);

      fault.atomicMoveFault = null;
      final cache = await openCache(fault);
      expect(cache.entries, isEmpty);
      await cache.close();
    },
  );

  test(
    'open rebuild failure at journal.bkp keeps the old journal intact',
    () async {
      final first = await openCache(base);
      await first.putBytes('a', <int>[1]);
      await first.close();

      fault.atomicMoveFault = (source, target) =>
          target.name == 'journal.bkp' ? TestFsException('bkp failed') : null;
      await expectLater(openCache(fault), throwsA(isA<TestFsException>()));

      fault.atomicMoveFault = null;
      final reopened = await openCache(freshBase());
      expect(await reopened.getBytes('a'), <int>[1]);
      await reopened.close();
    },
  );

  test(
    'open rebuild failure moving tmp to journal recovers from bkp',
    () async {
      final first = await openCache(base);
      await first.putBytes('a', <int>[1]);
      await first.close();

      fault.atomicMoveFault = (source, target) =>
          target.name == 'journal' ? TestFsException('move failed') : null;
      await expectLater(openCache(fault), throwsA(isA<TestFsException>()));
      expect(await fileExists(base, '/cache/journal'), isFalse);
      expect(await fileExists(base, '/cache/journal.bkp'), isTrue);

      fault.atomicMoveFault = null;
      final reopened = await openCache(freshBase());
      expect(await reopened.getBytes('a'), <int>[1]);
      await reopened.close();
      expect(await fileExists(base, '/cache/journal.bkp'), isFalse);
    },
  );

  test('appendingSink failure during open releases registration', () async {
    fault.appendOpenFault = true;
    await expectLater(openCache(fault), throwsA(isA<TestFsException>()));
    fault.appendOpenFault = false;
    final cache = await openCache(fault);
    await cache.close();
  });

  test(
    'delete failure on remove keeps logical state and open cleans orphans',
    () async {
      final cache = await openCache(fault);
      await cache.putBytes('a', <int>[1]);
      fault.deleteFault = (path) =>
          path.name == 'a.0' ? TestFsException('delete failed') : null;
      await expectLater(cache.remove('a'), throwsA(isA<TestFsException>()));
      expect(await cache.get('a'), isNull);
      expect(cache.entryCount, 0);
      expect(cache.size, 0);
      expect(await fileExists(base, '/cache/a.0'), isTrue);
      await cache.close();

      fault.deleteFault = null;
      final reopened = await openCache(freshBase());
      expect(reopened.entries, isEmpty);
      expect(await fileExists(base, '/cache/a.0'), isFalse);
      await reopened.close();
    },
  );

  test('get source open failure with notFound removes the entry', () async {
    final cache = await openCache(fault, valueCount: 2);
    final editor = (await cache.edit('k'))!;
    await editor.writeBytes(0, <int>[1]);
    await editor.writeBytes(1, <int>[2]);
    await editor.commit();
    fault.sourceFault = (path) => path.name == 'k.1'
        ? TestFsException('missing', status: FileSystemException.statusNotFound)
        : null;
    expect(await cache.get('k'), isNull);
    expect(cache.entryCount, 0);
    expect(cache.size, 0);
    expect(await fileExists(base, '/cache/k.0'), isFalse);
    expect(await fileExists(base, '/cache/k.1'), isFalse);
    await cache.close();
  });

  test(
    'get source open failure with other errors preserves entry and locks',
    () async {
      final cache = await openCache(fault, valueCount: 2);
      final editor = (await cache.edit('k'))!;
      await editor.writeBytes(0, <int>[1]);
      await editor.writeBytes(1, <int>[2]);
      await editor.commit();
      fault.sourceFault = (path) => path.name == 'k.1'
          ? TestFsException(
              'access',
              status: FileSystemException.statusAccessError,
            )
          : null;
      await expectLater(cache.get('k'), throwsA(isA<TestFsException>()));
      expect(cache.entryCount, 1);
      expect(cache.size, 2);

      fault.sourceFault = null;
      final snapshot = (await cache.get('k'))!;
      expect(await snapshot.readBytes(0), <int>[1]);
      expect(await snapshot.readBytes(1), <int>[2]);
      await snapshot.close();
      await cache.close();
    },
  );

  test(
    'clear rebuild failure poisons cache and old journal recovers entries',
    () async {
      final cache = await openCache(fault);
      await cache.putBytes('a', <int>[1]);
      fault.sinkFault = (path) => path.name == 'journal.tmp'
          ? TestFsException('tmp open failed')
          : null;
      await expectLater(cache.clear(), throwsA(isA<TestFsException>()));
      expect(cache.size, 0);
      expect(cache.entryCount, 0);
      await expectLater(cache.get('a'), throwsStateError);
      await expectLater(cache.clear(), throwsStateError);
      await cache.close();

      fault.sinkFault = null;
      final reopened = await openCache(freshBase());
      expect(await reopened.getBytes('a'), <int>[1]);
      await reopened.close();
    },
  );

  test(
    'close abort failure still releases registration and recovers',
    () async {
      final cache = await openCache(fault);
      await cache.putBytes('a', <int>[1]);
      final editor = (await cache.edit('a'))!;
      await editor.writeBytes(0, <int>[2]);
      fault.journalWriteFault = true;
      await expectLater(cache.close(), throwsA(isA<TestFsException>()));
      expect(cache.isClosed, isTrue);

      fault.journalWriteFault = false;
      final reopened = await openCache(freshBase());
      expect(reopened.entries, isEmpty);
      await reopened.close();
    },
  );

  test(
    'close writer close failure reports error and releases registration',
    () async {
      final cache = await openCache(fault);
      await cache.putBytes('a', <int>[1]);
      fault.journalCloseFault = true;
      await expectLater(cache.close(), throwsA(isA<TestFsException>()));
      expect(cache.isClosed, isTrue);

      fault.journalCloseFault = false;
      final reopened = await openCache(freshBase());
      expect(await reopened.getBytes('a'), <int>[1]);
      await reopened.close();
    },
  );

  test(
    'runtime journal rebuild failure poisons cache and recovers on reopen',
    () async {
      final cache = await openCache(fault, persistReads: true);
      await cache.putBytes('a', <int>[1]);
      for (var i = 0; i < 1998; i++) {
        final snapshot = await cache.get('a');
        expect(snapshot, isNotNull);
        await snapshot!.close();
      }
      fault.sinkFault = (path) => path.name == 'journal.tmp'
          ? TestFsException('rebuild sink failed')
          : null;
      await expectLater(cache.get('a'), throwsA(isA<TestFsException>()));
      expect(cache.isClosed, isFalse);
      await expectLater(cache.get('a'), throwsStateError);
      await expectLater(cache.putBytes('b', <int>[2]), throwsStateError);
      await cache.close();
      expect(cache.isClosed, isTrue);

      fault.sinkFault = null;
      final reopened = await openCache(freshBase());
      expect(await reopened.getBytes('a'), <int>[1]);
      await reopened.close();
    },
    testOn: 'vm',
  );

  test(
    'buffered journal write failure poisons cache and recovers on reopen',
    () async {
      final cache = await openCache(fault, persistReads: true);
      await cache.putBytes('a', <int>[1]);
      fault.journalWriteFault = true;
      var failed = false;
      for (var i = 0; i < 1500; i++) {
        try {
          expect(await cache.getBytes('a'), <int>[1]);
        } on TestFsException {
          failed = true;
          break;
        }
      }
      expect(failed, isTrue);
      await expectLater(cache.get('a'), throwsStateError);
      await cache.close();
      expect(cache.isClosed, isTrue);

      fault.journalWriteFault = false;
      final reopened = await openCache(freshBase());
      expect(await reopened.getBytes('a'), <int>[1]);
      await reopened.close();
    },
    testOn: 'vm',
  );
}
