import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:fs_shim/fs_shim.dart' as fs_shim;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';

final class _RestrictedFs implements fs_shim.FileSystem {
  _RestrictedFs(this._delegate);

  final fs_shim.FileSystem _delegate;

  @override
  bool get supportsLink => false;

  @override
  bool get supportsFileLink => false;

  @override
  bool get supportsRandomAccess => false;

  @override
  p.Context get path => _delegate.path;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  ensureLocationStub();
  late FileSystem fs;

  Path path(String value) => Path.parse(value, context: fs.path);

  setUp(() {
    fs = FileSystem.of(fs_memory.newFileSystemMemory());
  });

  group('FileHandle', () {
    test('openReadOnly reads at positions', () async {
      final file = path('/data.txt');
      await fs.write(file, (s) => s.writeString('0123456789'));
      final handle = await fs.openReadOnly(file);
      expect(await handle.length(), 10);

      final sink = Buffer();
      expect(await handle.read(0, sink, 4), 4);
      expect(sink.readString(), '0123');

      final sink2 = Buffer();
      expect(await handle.read(6, sink2, 10), 4);
      expect(sink2.readString(), '6789');

      final sink3 = Buffer();
      expect(await handle.read(10, sink3, 1), -1);
      expect(sink3.length, 0);

      final sink4 = Buffer()..writeString('x');
      expect(await handle.read(1, sink4, 0), 0);
      expect(sink4.readString(), 'x');

      final sink5 = Buffer()..writeString('>');
      expect(await handle.read(2, sink5, 2), 2);
      expect(sink5.readString(), '>23');

      await expectLater(handle.read(-1, Buffer(), 1), throwsRangeError);
      await expectLater(handle.read(0, Buffer(), -1), throwsRangeError);
      await handle.close();
      expect(handle.isClosed, isTrue);
      await handle.close();
      await expectLater(handle.read(0, Buffer(), 1), throwsStateError);
      await expectLater(handle.length(), throwsStateError);
    });

    test('openReadOnly rejects writes and resizes', () async {
      final file = path('/readonly.txt');
      await fs.write(file, (s) => s.writeString('abc'));
      final handle = await fs.openReadOnly(file);
      final source = Buffer()..writeString('X');
      await expectLater(handle.write(0, source, 1), throwsStateError);
      expect(source.readString(), 'X');
      await expectLater(handle.resize(0), throwsStateError);
      expect(await handle.length(), 3);
      await handle.close();
    });

    test('openReadOnly rejects missing files and directories', () async {
      await expectLater(
        fs.openReadOnly(path('/missing')),
        throwsA(isA<FileSystemException>()),
      );
      await fs.createDirectories(path('/dir'));
      await expectLater(
        fs.openReadOnly(path('/dir')),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('openReadWrite performs random writes without truncating', () async {
      final file = path('/rw.bin');
      await fs.write(file, (s) => s.writeString('abcdef'));
      final handle = await fs.openReadWrite(file);
      await handle.write(1, Buffer()..writeString('XY'), 2);
      await handle.write(6, Buffer()..writeString('Z'), 1);
      await handle.flush();
      expect(await handle.length(), 7);
      final data = Buffer();
      expect(await handle.read(0, data, 100), 7);
      expect(data.readString(), 'aXYdefZ');

      final source = Buffer()..writeString('12345');
      await handle.write(0, source, 2);
      expect(source.readString(), '345');

      await handle.close();
      final keep = Buffer()..writeString('abc');
      await expectLater(handle.write(0, keep, 3), throwsStateError);
      expect(keep.readString(), 'abc');
    });

    test('openReadWrite creates and honors flags', () async {
      final created = await fs.openReadWrite(
        path('/new.txt'),
        mustCreate: true,
      );
      await created.write(0, Buffer()..writeString('hi'), 2);
      await created.close();
      expect(await fs.read(path('/new.txt'), (s) => s.readString()), 'hi');

      await expectLater(
        fs.openReadWrite(path('/new.txt'), mustCreate: true),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.openReadWrite(path('/missing.txt'), mustExist: true),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.openReadWrite(path('/x'), mustCreate: true, mustExist: true),
        throwsArgumentError,
      );
      await fs.createDirectories(path('/dir'));
      await expectLater(
        fs.openReadWrite(path('/dir')),
        throwsA(isA<FileSystemException>()),
      );

      final existing = await fs.openReadWrite(path('/new.txt'));
      expect(await existing.length(), 2);
      await existing.close();
    });

    test('resize, length and flush', () async {
      final file = path('/resize.bin');
      await fs.write(file, (s) => s.writeString('abcdef'));
      final handle = await fs.openReadWrite(file);
      await handle.resize(3);
      expect(await handle.length(), 3);
      final data = Buffer();
      expect(await handle.read(0, data, 10), 3);
      expect(data.readString(), 'abc');

      await handle.resize(5);
      expect(await handle.length(), 5);
      await handle.flush();
      await expectLater(handle.resize(-1), throwsRangeError);
      await handle.close();
      final bytes = await fs.read(
        path('/resize.bin'),
        (s) => s.readByteString(),
      );
      expect(bytes.length, 5);
      expect(bytes.substring(0, 3).utf8(), 'abc');
    });

    test('operations are serialized in call order', () async {
      final file = path('/serial.bin');
      await fs.write(file, (s) => s.writeString('0123456789'));
      final handle = await fs.openReadWrite(file);
      final read1 = Buffer();
      final read2 = Buffer();
      final read1Future = handle.read(0, read1, 5);
      final read2Future = handle.read(5, read2, 5);
      final writeFuture = handle.write(0, Buffer()..writeString('XXXXX'), 5);
      final lengthFuture = handle.length();
      final read3Future = handle.read(0, Buffer(), 1);
      expect(await read1Future, 5);
      expect(await read2Future, 5);
      await writeFuture;
      expect(await lengthFuture, 10);
      expect(await read3Future, 1);
      expect(read1.readString(), '01234');
      expect(read2.readString(), '56789');
      await handle.close();
    });

    test('close waits for scheduled operations', () async {
      final file = path('/close.txt');
      await fs.write(file, (s) => s.writeString('abc'));
      final handle = await fs.openReadOnly(file);
      final sink = Buffer();
      final readFuture = handle.read(0, sink, 3);
      final closeFuture = handle.close();
      expect(await readFuture, 3);
      await closeFuture;
      expect(sink.readString(), 'abc');
      expect(handle.isClosed, isTrue);
    });

    test(
      'pipelined random writes with one Buffer consume in call order',
      () async {
        final file = path('/pipelined.bin');
        await fs.write(file, (s) => s.writeString('00000000'));
        final handle = await fs.openReadWrite(file);
        final streamSink = handle.sink(fileOffset: 4);
        final data = Buffer()..writeString('ABCDEF');
        final first = handle.write(0, data, 3);
        final second = handle.write(3, data, 3);
        await Future.wait(<Future<void>>[first, second]);
        expect(data.isEmpty, isTrue);
        expect(handle.position(streamSink), 4);
        expect(await fs.read(file, (s) => s.readString()), 'ABCDEF00');
        await streamSink.close();
        await handle.close();
      },
    );

    test(
      'random write validates remaining bytes in queue and recovers',
      () async {
        final file = path('/validate-queued.bin');
        await fs.write(file, (s) => s.writeString('00000000'));
        final handle = await fs.openReadWrite(file);
        final data = Buffer()..writeString('ABCDEF');
        final first = handle.write(0, data, 4);
        final second = handle.write(4, data, 4);
        await first;
        await expectLater(second, throwsRangeError);
        expect(data.length, 2);
        expect(await fs.read(file, (s) => s.readString()), 'ABCD0000');
        await handle.write(4, data, 2);
        expect(data.isEmpty, isTrue);
        expect(await fs.read(file, (s) => s.readString()), 'ABCDEF00');
        await handle.close();
      },
    );

    test(
      'random write validates byteCount after earlier queued read',
      () async {
        final file = path('/read-then-write.bin');
        await fs.write(file, (s) => s.writeString('abcdef'));
        final handle = await fs.openReadWrite(file);
        final data = Buffer();
        final readFuture = handle.read(0, data, 3);
        final writeFuture = handle.write(3, data, 3);
        expect(await readFuture, 3);
        await writeFuture;
        expect(data.isEmpty, isTrue);
        expect(await fs.read(file, (s) => s.readString()), 'abcabc');
        await handle.close();
      },
    );

    test(
      'random write argument errors and zero writes do not consume',
      () async {
        final file = path('/arg-write.bin');
        await fs.write(file, (s) => s.writeString('abcdef'));
        final handle = await fs.openReadWrite(file);
        final data = Buffer()..writeString('XY');
        await expectLater(handle.write(-1, data, 1), throwsRangeError);
        await expectLater(handle.write(0, data, -1), throwsRangeError);
        await expectLater(handle.write(0, data, 5), throwsRangeError);
        await handle.write(0, data, 0);
        expect(data.length, 2);
        expect(await fs.read(file, (s) => s.readString()), 'abcdef');
        await handle.close();
        await expectLater(handle.write(0, data, 0), throwsStateError);
        expect(data.length, 2);

        final readOnly = await fs.openReadOnly(file);
        await expectLater(readOnly.write(0, data, 0), throwsStateError);
        expect(data.length, 2);
        await readOnly.close();
      },
    );

    test('unsupported random access throws UnsupportedError', () async {
      final restricted = FileSystem.of(
        _RestrictedFs(fs_memory.newFileSystemMemory()),
      );
      final file = Path.parse('/x', context: restricted.path);
      await expectLater(
        restricted.openReadOnly(file),
        throwsA(isA<UnsupportedError>()),
      );
      await expectLater(
        restricted.openReadWrite(file),
        throwsA(isA<UnsupportedError>()),
      );
    });
  });
}
