import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:fs_shim/fs_memory.dart' as memory;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';

Path _p(FileSystem fs, String path) => Path.parse(path, context: fs.path);

final class _CloseCountingFs extends ForwardingFileSystem {
  _CloseCountingFs(super.delegate);

  int closeCount = 0;

  @override
  Future<void> close() async {
    closeCount++;
  }
}

final class _ThrowingListFs extends ForwardingFileSystem {
  _ThrowingListFs(super.delegate);

  bool throwStateError = true;

  @override
  Stream<Path> list(Path directory, {bool followLinks = true}) {
    if (throwStateError) {
      return Stream<Path>.error(StateError('fs closed'));
    }
    return super.list(directory, followLinks: followLinks);
  }
}

final class _RecordingFs extends ForwardingFileSystem {
  _RecordingFs(super.delegate);

  final List<String> events = <String>[];

  @override
  Path onPathParameter(Path path, String functionName, String parameterName) {
    events.add('in:$functionName:$parameterName=$path');
    return super.onPathParameter(path, functionName, parameterName);
  }

  @override
  Path onPathResult(Path path, String functionName) {
    events.add('out:$functionName=$path');
    return super.onPathResult(path, functionName);
  }
}

final class _PrefixMappedFs extends ForwardingFileSystem {
  _PrefixMappedFs(super.delegate);

  late final Context ctx = delegate.path;
  late final String virtualRoot = _p(delegate, '/virtual').toString();
  late final String realRoot = _p(delegate, '/real').toString();

  String _mapPrefix(String value, String from, String to) {
    final sep = ctx.separator;
    if (value == from) return to;
    if (value.startsWith('$from$sep')) {
      return '$to${value.substring(from.length)}';
    }
    return value;
  }

  Path _parse(String value) => Path.parse(value, context: ctx);

  @override
  Path onPathParameter(Path path, String functionName, String parameterName) =>
      _parse(_mapPrefix(path.toString(), virtualRoot, realRoot));

  @override
  Path onPathResult(Path path, String functionName) =>
      _parse(_mapPrefix(path.toString(), realRoot, virtualRoot));
}

void main() {
  ensureLocationStub();
  late FileSystem fs;

  setUp(() {
    fs = FileSystem.of(memory.newFileSystemMemory());
  });

  group('FileSystem.listOrNull extension', () {
    test('returns sorted paths, empty list, or null', () async {
      final dir = _p(fs, '/dir');
      await fs.createDirectory(dir);
      for (final name in <String>['c.txt', 'b.txt', 'a.txt']) {
        final sink = await fs.sink(_p(fs, '/dir/$name'));
        await sink.close();
      }

      final listed = await fs.listOrNull(dir);
      expect(listed, <Path>[
        _p(fs, '/dir/a.txt'),
        _p(fs, '/dir/b.txt'),
        _p(fs, '/dir/c.txt'),
      ]);

      await fs.createDirectory(_p(fs, '/empty'));
      expect(await fs.listOrNull(_p(fs, '/empty')), isEmpty);
      expect(await fs.listOrNull(_p(fs, '/missing')), isNull);
      expect(await fs.listOrNull(_p(fs, '/dir/a.txt')), isNull);
    });

    test('propagates StateError instead of swallowing it as null', () async {
      final broken = _ThrowingListFs(fs);
      await expectLater(
        broken.listOrNull(_p(fs, '/never-there')),
        throwsStateError,
      );

      broken.throwStateError = false;
      expect(await broken.listOrNull(_p(fs, '/never-there')), isNull);
    });
  });

  group('ForwardingFileSystem default forwarding', () {
    test('forwards all FileSystem operations transparently', () async {
      final fwd = ForwardingFileSystem(fs);
      final FileSystem asInterface = fwd;

      expect(fwd.path.style, fs.path.style);
      expect(fwd.supportsLink, fs.supportsLink);
      expect(fwd.supportsFileLink, fs.supportsFileLink);
      expect(fwd.supportsRandomAccess, fs.supportsRandomAccess);
      expect(fwd.currentDirectory, fs.currentDirectory);

      await asInterface.createDirectories(_p(fs, '/a/b'));
      expect(await asInterface.exists(_p(fs, '/a/b')), isTrue);
      expect((await asInterface.metadata(_p(fs, '/a/b'))).isDirectory, isTrue);
      expect(await asInterface.metadataOrNull(_p(fs, '/nope')), isNull);

      final file = _p(fs, '/a/b/file.txt');
      final sink = await fwd.sink(file, mustCreate: true);
      await sink.buffer().use((s) async {
        await s.writeString('hello');
      });
      expect((await fwd.metadata(file)).size, 5);

      final append = await fwd.appendingSink(file, mustExist: true);
      await append.buffer().use((s) async {
        await s.writeString(' world');
      });

      final src = await fwd.source(file);
      final readBuf = Buffer();
      await src.buffer().use((s) async {
        await s.readFully(readBuf, 11);
      });
      expect(readBuf.readString(), 'hello world');
      await src.close();

      await fwd.copy(file, _p(fs, '/a/b/copy.txt'));
      expect((await fwd.metadata(_p(fs, '/a/b/copy.txt'))).size, 11);
      await fwd.atomicMove(_p(fs, '/a/b/copy.txt'), _p(fs, '/a/b/moved.txt'));
      expect(await fwd.exists(_p(fs, '/a/b/copy.txt')), isFalse);
      expect(await fwd.exists(_p(fs, '/a/b/moved.txt')), isTrue);

      expect(
        (await fwd.canonicalize(_p(fs, '/a/b/../b/file.txt'))).toString(),
        contains('file.txt'),
      );

      final children = await fwd.list(_p(fs, '/a/b')).toList();
      expect(children.toSet().length, 2);
      final recursive = await fwd.listRecursively(_p(fs, '/a')).toList();
      expect(recursive, contains(file));

      final ro = await fwd.openReadOnly(file);
      expect(await ro.length(), 11);
      await ro.close();
      final rw = await fwd.openReadWrite(file);
      await rw.close();

      await fwd.delete(file, mustExist: true);
      await fwd.delete(_p(fs, '/a/b/missing'));
      await fwd.deleteRecursively(_p(fs, '/a'), mustExist: true);
      expect(await fwd.exists(_p(fs, '/a')), isFalse);
      await fwd.close(); // No-op for plain FsShimFileSystem delegate.
    });

    test('forwards random access writes and symlink metadata', () async {
      final fwd = ForwardingFileSystem(fs);
      final handle = await fwd.openReadWrite(_p(fs, '/rw.bin'));
      await handle.use((h) async {
        await h.write(0, Buffer()..writeString('abc'), 3);
        await h.flush();
      });
      expect(handle.isClosed, isTrue);
      expect((await fwd.metadata(_p(fs, '/rw.bin'))).size, 3);

      if (fs.supportsLink && fs.supportsFileLink) {
        await fs.createSymlink(_p(fs, '/link'), _p(fs, '/rw.bin'));
        final meta = await fwd.metadataOrNull(
          _p(fs, '/link'),
          followLinks: false,
        );
        expect(meta, isNotNull);
        expect(meta!.symlinkTarget, isNotNull);
      }
    });

    test('close delegates only when delegate is AsyncCloseable', () async {
      final tracking = _CloseCountingFs(fs);
      final wrapper = ForwardingFileSystem(tracking);
      await wrapper.close();
      expect(tracking.closeCount, 1);

      final outer = ForwardingFileSystem(wrapper);
      await outer.use((f) async {
        expect(f, same(outer));
      });
      expect(tracking.closeCount, 2);
    });
  });

  group('ForwardingFileSystem hooks and mapping', () {
    test('calls onPathParameter with expected names', () async {
      final rec = _RecordingFs(fs);
      await rec.exists(_p(fs, '/hello'));
      expect(rec.events.first, startsWith('in:exists:path='));

      rec.events.clear();
      try {
        await rec.atomicMove(_p(fs, '/s'), _p(fs, '/t'));
      } catch (_) {
        // Missing source file is expected on an empty memory FS.
      }
      expect(rec.events.length, 2);
      expect(rec.events[0], 'in:atomicMove:source=${_p(fs, '/s')}');
      expect(rec.events[1], 'in:atomicMove:target=${_p(fs, '/t')}');
    });

    test('prefix mapping hides real paths from results and lists', () async {
      await fs.createDirectory(_p(fs, '/real'));
      final mapped = _PrefixMappedFs(fs);
      final vDir = _p(fs, '/virtual/sub');
      await mapped.createDirectories(vDir);
      expect(await fs.exists(_p(fs, '/real/sub')), isTrue);

      final f1 = _p(fs, '/virtual/sub/b.txt');
      final f2 = _p(fs, '/virtual/sub/a.txt');
      final s1 = await mapped.sink(f1);
      await s1.close();
      final s2 = await mapped.sink(f2);
      await s2.close();

      final listed = await mapped.list(vDir).toList();
      for (final p in listed) {
        expect(p.toString(), startsWith(_p(fs, '/virtual').toString()));
      }

      final nullListed = await mapped.listOrNull(vDir);
      expect(nullListed, <Path>[f2, f1]);
      final FileSystem viaInterface = mapped;
      expect(await viaInterface.listOrNull(vDir), <Path>[f2, f1]);
      expect(await mapped.listOrNull(_p(fs, '/virtual/missing')), isNull);

      final rec = await mapped.listRecursively(_p(fs, '/virtual')).toList();
      expect(rec, contains(vDir));

      final handle = await mapped.openReadWrite(f1);
      expect(await handle.use((h) => h.length()), 0);
      expect(handle.isClosed, isTrue);

      await mapped.copy(f1, _p(fs, '/virtual/sub/copied.txt'));
      await mapped.atomicMove(
        _p(fs, '/virtual/sub/copied.txt'),
        _p(fs, '/virtual/sub/moved.txt'),
      );
      expect(await mapped.exists(_p(fs, '/virtual/sub/moved.txt')), isTrue);

      final canon = await mapped.canonicalize(_p(fs, '/virtual/sub/../sub'));
      expect(canon.toString(), contains('virtual'));

      if (fs.supportsLink && fs.supportsFileLink) {
        final realLink = _p(fs, '/real/sub/ln');
        await fs.createSymlink(realLink, _p(fs, '/real/sub/a.txt'));
        final rawMeta = await fs.metadata(realLink, followLinks: false);
        final meta = await mapped.metadataOrNull(
          _p(fs, '/virtual/sub/ln'),
          followLinks: false,
        );
        expect(meta, isNotNull);
        expect(meta!.isSymlink, isTrue);
        expect(meta.type, rawMeta.type);
        expect(meta.size, rawMeta.size);
        expect(
          meta.symlinkTarget.toString(),
          startsWith(_p(fs, '/virtual').toString()),
        );
      }
    });
  });

  test('FileHandle works with AsyncCloseable.use and error priority', () async {
    final f = _p(fs, '/use.txt');
    await fs.write(f, (s) => s.writeString('012345'));

    final h1 = await fs.openReadOnly(f);
    expect(h1, isA<AsyncCloseable>());
    final len = await h1.use((h) async => h.length());
    expect(len, 6);
    expect(h1.isClosed, isTrue);

    final sentinel = ArgumentError('use action failed');
    Object? caught;
    final h2 = await fs.openReadOnly(f);
    try {
      await h2.use<int>((h) async => throw sentinel);
    } catch (e) {
      caught = e;
    }
    expect(identical(caught, sentinel), isTrue);
    expect(h2.isClosed, isTrue);
  });

  group('ForwardingFileSystem fault injection and parameter names', () {
    Future<FileSystemException> sampleFsError() async {
      try {
        await fs.metadata(_p(fs, '/definitely-missing'));
      } on FileSystemException catch (e) {
        return e;
      }
      throw StateError('expected metadata to fail');
    }

    test(
      'hook errors reach Future/Stream channels and listOrNull rules',
      () async {
        await fs.sink(_p(fs, '/real.txt')).then((s) => s.close());
        final fault = _FaultInjectingFs(fs, paramError: await sampleFsError());
        final FileSystem typed = fault;
        final p = _p(fs, '/some');

        final future = fault.exists(p); // Must not throw synchronously.
        await expectLater(future, throwsA(isA<FileSystemException>()));

        final stream = fault.list(p); // Must not throw synchronously.
        await expectLater(stream.toList(), throwsA(isA<FileSystemException>()));
        await expectLater(
          fault.listRecursively(p).toList(),
          throwsA(isA<FileSystemException>()),
        );

        expect(await fault.listOrNull(p), isNull);
        expect(await typed.listOrNull(p), isNull);
        final sourceFuture = fault.source(p);
        await expectLater(sourceFuture, throwsA(isA<FileSystemException>()));

        // Non-FileSystemException (StateError) propagates via Future.
        fault.paramError = StateError('policy stop');
        final stateFuture = fault.listOrNull(p);
        await expectLater(stateFuture, throwsStateError);
        await expectLater(typed.listOrNull(p), throwsStateError);
        await expectLater(fault.list(p).toList(), throwsStateError);

        // onPathResult errors also surface through Future/Stream/listOrNull.
        fault.paramError = null;
        final existingDir = _p(fs, '/existing-dir');
        await fs.createDirectory(existingDir);
        await fs.write(
          _p(fs, '/existing-dir/child.txt'),
          (s) => s.writeString('x'),
        );
        fault.resultError = StateError('result map failed');
        await expectLater(fault.canonicalize(p), throwsStateError);
        await expectLater(fault.list(existingDir).toList(), throwsStateError);
        final resultListFuture = fault.listOrNull(existingDir);
        await expectLater(resultListFuture, throwsStateError);
      },
    );

    test('parameter names match all 18 interface methods', () async {
      final rec = _RecordingFs(fs);
      await fs.write(_p(fs, '/in.txt'), (s) => s.writeString('x'));

      Future<void> runAndRecord(
        List<String> expectedParams,
        Future<void> Function() body,
      ) async {
        rec.events.clear();
        try {
          await body();
        } catch (_) {}
        final actual = <String>[
          for (final e in rec.events)
            if (e.startsWith('in:')) e.substring(0, e.lastIndexOf('=')),
        ];
        expect(actual, expectedParams, reason: expectedParams.join(', '));
      }

      final file = _p(fs, '/in.txt');
      final dir = _p(fs, '/dir');
      await runAndRecord(<String>['in:exists:path'], () => rec.exists(file));
      await runAndRecord(<String>[
        'in:metadata:path',
      ], () => rec.metadata(file));
      await runAndRecord(<String>[
        'in:metadataOrNull:path',
      ], () => rec.metadataOrNull(file));
      await runAndRecord(<String>[
        'in:list:directory',
      ], () => rec.list(dir).toList());
      await runAndRecord(<String>[
        'in:listRecursively:directory',
      ], () => rec.listRecursively(dir).toList());
      await runAndRecord(<String>['in:source:file'], () async {
        final s = await rec.source(file);
        await s.close();
      });
      await runAndRecord(<String>['in:sink:file'], () async {
        final s = await rec.sink(file);
        await s.close();
      });
      await runAndRecord(<String>['in:appendingSink:file'], () async {
        final s = await rec.appendingSink(file);
        await s.close();
      });
      await runAndRecord(<String>[
        'in:createDirectory:directory',
      ], () => rec.createDirectory(_p(fs, '/newdir')));
      await runAndRecord(<String>[
        'in:createDirectories:directory',
      ], () => rec.createDirectories(_p(fs, '/newdir/a/b')));
      await runAndRecord(<String>[
        'in:atomicMove:source',
        'in:atomicMove:target',
      ], () => rec.atomicMove(_p(fs, '/m1'), _p(fs, '/m2')));
      await runAndRecord(<String>[
        'in:copy:source',
        'in:copy:target',
      ], () => rec.copy(file, _p(fs, '/copied.txt')));
      await runAndRecord(<String>['in:delete:path'], () => rec.delete(file));
      await runAndRecord(<String>[
        'in:deleteRecursively:path',
      ], () => rec.deleteRecursively(dir));
      await runAndRecord(<String>[
        'in:canonicalize:path',
      ], () => rec.canonicalize(file));
      await runAndRecord(<String>[
        'in:createSymlink:source',
        'in:createSymlink:target',
      ], () => rec.createSymlink(_p(fs, '/ln'), file));
      await runAndRecord(<String>['in:openReadOnly:file'], () async {
        final h = await rec.openReadOnly(file);
        await h.close();
      });
      await runAndRecord(<String>['in:openReadWrite:file'], () async {
        final h = await rec.openReadWrite(file);
        await h.close();
      });
    });

    test('flags mustCreate/mustExist/followLinks are forwarded', () async {
      final plain = ForwardingFileSystem(fs);
      final f = _p(fs, '/existing.txt');
      await fs.write(f, (s) => s.writeString('abc'));

      await expectLater(
        plain.sink(f, mustCreate: true),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        plain.delete(_p(fs, '/missing2'), mustExist: true),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        plain.appendingSink(_p(fs, '/missing3'), mustExist: true),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        plain.openReadWrite(_p(fs, '/missing4'), mustExist: true),
        throwsA(isA<FileSystemException>()),
      );

      if (fs.supportsLink && fs.supportsFileLink) {
        await fs.createSymlink(_p(fs, '/flag-ln'), f);
        final noFollow = await plain.metadata(
          _p(fs, '/flag-ln'),
          followLinks: false,
        );
        expect(noFollow.isSymlink, isTrue);
        final follow = await plain.metadata(
          _p(fs, '/flag-ln'),
          followLinks: true,
        );
        expect(follow.isRegularFile, isTrue);
      }
    });
  });
}

final class _FaultInjectingFs extends ForwardingFileSystem {
  _FaultInjectingFs(super.delegate, {this.paramError});

  Object? paramError;
  Object? resultError;

  @override
  Path onPathParameter(Path path, String functionName, String parameterName) {
    final err = paramError;
    if (err != null) throw err;
    return super.onPathParameter(path, functionName, parameterName);
  }

  @override
  Path onPathResult(Path path, String functionName) {
    final err = resultError;
    if (err != null) throw err;
    return super.onPathResult(path, functionName);
  }
}
