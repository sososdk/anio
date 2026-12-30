import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:fs_shim/fs_shim.dart' as fs_shim;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';

final class _StringSource implements AsyncSource {
  _StringSource(this.data);

  final String data;
  int _offset = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_offset >= data.length) return -1;
    final end = (_offset + byteCount) < data.length
        ? _offset + byteCount
        : data.length;
    final part = data.substring(_offset, end);
    sink.writeBytes(Uint8List.fromList(utf8.encode(part)));
    final count = end - _offset;
    _offset = end;
    return count;
  }

  @override
  Future<void> close() async {}
}

final class _FaultInjection {
  Object? lengthError;
  Object? closeError;
  bool fileClosed = false;
  Completer<void>? writeGate;
  Completer<void>? writeEntered;
}

final class _FaultRaf implements fs_shim.RandomAccessFile {
  _FaultRaf(this.delegate, this.faults);

  final fs_shim.RandomAccessFile delegate;
  final _FaultInjection faults;

  @override
  Future<void> close() async {
    final error = faults.closeError;
    faults.fileClosed = true;
    await delegate.close();
    if (error != null) throw error;
  }

  @override
  Future<int> length() async {
    final error = faults.lengthError;
    if (error != null) throw error;
    return delegate.length();
  }

  @override
  Future<fs_shim.RandomAccessFile> setPosition(int position) =>
      delegate.setPosition(position);

  @override
  Future<int> readInto(List<int> buffer, [int start = 0, int? end]) =>
      delegate.readInto(buffer, start, end);

  @override
  Future<fs_shim.RandomAccessFile> writeFrom(
    List<int> buffer, [
    int start = 0,
    int? end,
  ]) async {
    final gate = faults.writeGate;
    if (gate != null) {
      final entered = faults.writeEntered;
      if (entered != null && !entered.isCompleted) entered.complete();
      await gate.future;
    }
    return delegate.writeFrom(buffer, start, end);
  }

  @override
  Future<fs_shim.RandomAccessFile> truncate(int length) =>
      delegate.truncate(length);

  @override
  Future<fs_shim.RandomAccessFile> flush() => delegate.flush();

  @override
  String get path => delegate.path;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FaultFile implements fs_shim.File {
  _FaultFile(this.delegate, this.faults);

  final fs_shim.File delegate;
  final _FaultInjection faults;

  @override
  Future<fs_shim.RandomAccessFile> open({
    fs_shim.FileMode mode = fs_shim.FileMode.read,
  }) async {
    final raf = await delegate.open(mode: mode);
    return _FaultRaf(raf, faults);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FaultFs implements fs_shim.FileSystem {
  _FaultFs(this.delegate, this.faults);

  final fs_shim.FileSystem delegate;
  final _FaultInjection faults;

  @override
  p.Context get path => delegate.path;

  @override
  bool get supportsRandomAccess => delegate.supportsRandomAccess;

  @override
  Future<fs_shim.FileSystemEntityType> type(
    String path, {
    bool followLinks = true,
  }) => delegate.type(path, followLinks: followLinks);

  @override
  fs_shim.File file(String path) => _FaultFile(delegate.file(path), faults);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  ensureLocationStub();
  late FileSystem fs;

  Path path(String value) => Path.parse(value, context: fs.path);

  Future<void> writeFile(Path file, String content) async {
    await fs.write(file, (sink) => sink.writeString(content));
  }

  Future<String> readFile(Path file) =>
      fs.read(file, (source) => source.readString());

  setUp(() {
    fs = FileSystem.of(fs_memory.newFileSystemMemory());
  });

  test('source reads sequentially from default and custom offsets', () async {
    final file = path('/data.txt');
    await writeFile(file, '0123456789');
    final handle = await fs.openReadOnly(file);
    final first = handle.source();
    final second = handle.source(fileOffset: 6);
    expect(handle.position(first), 0);
    expect(handle.position(second), 6);

    final b1 = Buffer();
    expect(await first.read(b1, 4), 4);
    expect(b1.readString(), '0123');
    expect(handle.position(first), 4);

    final b2 = Buffer();
    expect(await second.read(b2, 20), 4);
    expect(b2.readString(), '6789');
    expect(handle.position(second), 10);

    final b3 = Buffer();
    expect(await first.read(b3, 20), 6);
    expect(b3.readString(), '456789');
    expect(handle.position(first), 10);
    expect(await first.read(Buffer(), 1), -1);
    expect(await first.read(Buffer(), 0), 0);
    expect(handle.position(first), 10);

    // Random access does not disturb stream positions.
    final random = Buffer();
    expect(await handle.read(0, random, 2), 2);
    expect(random.readString(), '01');
    expect(handle.position(first), 10);
    expect(handle.position(second), 10);

    await first.close();
    await second.close();
    await handle.close();
  });

  test('source validation and close semantics', () async {
    final file = path('/data.txt');
    await writeFile(file, 'abc');
    final handle = await fs.openReadOnly(file);
    expect(() => handle.source(fileOffset: -1), throwsRangeError);

    final source = handle.source();
    final close1 = source.close();
    final close2 = source.close();
    expect(identical(close1, close2), isTrue);
    await close1;
    await expectLater(source.read(Buffer(), 1), throwsStateError);
    await expectLater(source.close(), completes);

    // Closing a stream does not close the handle.
    expect(handle.isClosed, isFalse);
    final buf = Buffer();
    expect(await handle.read(0, buf, 3), 3);
    expect(buf.readString(), 'abc');
    await handle.close();
    expect(handle.isClosed, isTrue);
    expect(() => handle.source(), throwsStateError);
  });

  test(
    'sink writes sequentially without truncating and preserves source',
    () async {
      final file = path('/sink.txt');
      await writeFile(file, 'abcdef');
      final handle = await fs.openReadWrite(file);
      expect(() => handle.sink(fileOffset: -1), throwsRangeError);

      final sink = handle.sink(fileOffset: 1);
      expect(handle.position(sink), 1);
      final first = Buffer()..writeString('XY');
      await sink.write(first, 2);
      expect(first.isEmpty, isTrue);
      expect(handle.position(sink), 3);
      expect(await readFile(file), 'aXYdef');

      await sink.write(Buffer()..writeString('Z'), 1);
      expect(handle.position(sink), 4);
      expect(await readFile(file), 'aXYZef');

      final tooMany = Buffer()..writeString('Q');
      await expectLater(sink.write(tooMany, 2), throwsRangeError);
      expect(tooMany.readString(), 'Q');

      final zero = Buffer()..writeString('R');
      await sink.write(zero, 0);
      expect(zero.readString(), 'R');
      await sink.flush();

      await sink.close();
      expect(handle.isClosed, isFalse);
      final afterClose = Buffer()..writeString('S');
      await expectLater(sink.write(afterClose, 1), throwsStateError);
      expect(afterClose.readString(), 'S');
      await handle.close();
    },
  );

  test('read-only handle rejects sink and appendingSink', () async {
    final file = path('/readonly.txt');
    await writeFile(file, 'abc');
    final handle = await fs.openReadOnly(file);
    expect(() => handle.sink(), throwsStateError);
    await expectLater(handle.appendingSink(), throwsStateError);
    await handle.close();
  });

  test(
    'appendingSink captures length and reserves a stream reference',
    () async {
      final file = path('/append.txt');
      await writeFile(file, 'abc');
      final handle = await fs.openReadWrite(file);
      final appendFuture = handle.appendingSink();
      final closeFuture = handle.close();
      final append = await appendFuture;
      expect(handle.position(append), 3);
      await append.write(Buffer()..writeString('+end'), 4);
      await append.close();
      await closeFuture;
      expect(await readFile(file), 'abc+end');

      final handle2 = await fs.openReadWrite(file);
      final append2 = await handle2.appendingSink();
      await handle2.write(0, Buffer()..writeString('Z'), 1);
      await append2.write(Buffer()..writeString('!'), 1);
      await append2.close();
      await handle2.close();
      expect(await readFile(file), 'Zbc+end!');
    },
  );

  test('concurrent stream reads and writes are serialized', () async {
    final file = path('/concurrent.txt');
    await writeFile(file, '0123456789');
    final handle = await fs.openReadWrite(file);
    final source = handle.source();
    final b1 = Buffer();
    final b2 = Buffer();
    final b3 = Buffer();
    final f1 = source.read(b1, 3);
    final f2 = source.read(b2, 3);
    final f3 = source.read(b3, 4);
    expect(await f1, 3);
    expect(await f2, 3);
    expect(await f3, 4);
    expect(b1.readString(), '012');
    expect(b2.readString(), '345');
    expect(b3.readString(), '6789');

    final sink = handle.sink();
    final s1 = Buffer()..writeString('AAA');
    final s2 = Buffer()..writeString('BB');
    final s3 = Buffer()..writeString('C');
    final w1 = sink.write(s1, 3);
    final w2 = sink.write(s2, 2);
    final w3 = sink.write(s3, 1);
    await Future.wait(<Future<void>>[w1, w2, w3]);
    expect(s1.isEmpty, isTrue);
    expect(s2.isEmpty, isTrue);
    expect(s3.isEmpty, isTrue);
    expect(await readFile(file), 'AAABBC6789');
    expect(handle.position(sink), 6);
    await source.close();
    await sink.close();
    await handle.close();
  });

  test('streams and random access share one serialized queue', () async {
    final file = path('/shared.txt');
    await writeFile(file, '0123456789');
    final handle = await fs.openReadWrite(file);
    final source = handle.source();
    final sink = handle.sink(fileOffset: 5);
    final sourceBuf = Buffer();
    final randomBuf = Buffer();
    final fWrite = handle.write(0, Buffer()..writeString('XX'), 2);
    final fRead = source.read(sourceBuf, 4);
    final fSink = sink.write(Buffer()..writeString('YY'), 2);
    final fRandom = handle.read(2, randomBuf, 2);
    final fLength = handle.length();
    await Future.wait(<Future<void>>[fWrite, fRead, fSink, fRandom, fLength]);
    expect(sourceBuf.readString(), 'XX23');
    expect(randomBuf.readString(), '23');
    expect(await fLength, 10);
    expect(await readFile(file), 'XX234YY789');
    expect(handle.position(source), 4);
    expect(handle.position(sink), 7);
    await source.close();
    await sink.close();
    await handle.close();
  });

  test(
    'handle close defers physical close and existing streams continue',
    () async {
      final file = path('/deferred.txt');
      await writeFile(file, 'abcdef');
      final handle = await fs.openReadWrite(file);
      final source = handle.source();
      final sink = handle.sink(fileOffset: 6);
      final close1 = handle.close();
      final close2 = handle.close();
      expect(identical(close1, close2), isTrue);
      await close1;
      expect(handle.isClosed, isTrue);
      await expectLater(handle.length(), throwsStateError);
      expect(() => handle.source(), throwsStateError);

      final sourceBuf = Buffer();
      expect(await source.read(sourceBuf, 3), 3);
      expect(sourceBuf.readString(), 'abc');
      await sink.write(Buffer()..writeString('Z'), 1);
      await sink.flush();
      expect(handle.position(source), 3);
      expect(handle.position(sink), 7);

      await source.close();
      await sink.close();
      expect(await readFile(file), 'abcdefZ');
    },
  );

  test(
    'closing all streams before handle close lets handle own release',
    () async {
      final file = path('/close-order.txt');
      await writeFile(file, 'abc');
      final handle = await fs.openReadWrite(file);
      final source = handle.source();
      await source.close();
      final sink = handle.sink();
      await sink.write(Buffer()..writeString('X'), 1);
      await sink.close();
      // Handle still open and usable after streams closed.
      final buf = Buffer();
      expect(await handle.read(0, buf, 3), 3);
      expect(buf.readString(), 'Xbc');
      final queued = Buffer();
      final readFuture = handle.read(0, queued, 3);
      final closeFuture = handle.close();
      expect(await readFuture, 3);
      await closeFuture;
      expect(handle.isClosed, isTrue);
      expect(queued.readString(), 'Xbc');
    },
  );

  test(
    'stream close waits for accepted operations and is idempotent',
    () async {
      final file = path('/stream-close.txt');
      await writeFile(file, 'abcdef');
      final handle = await fs.openReadWrite(file);
      final source = handle.source();
      final out = Buffer();
      final readFuture = source.read(out, 3);
      final sourceClose = source.close();
      final sourceCloseAgain = source.close();
      expect(identical(sourceClose, sourceCloseAgain), isTrue);
      expect(await readFuture, 3);
      await sourceClose;
      expect(out.readString(), 'abc');
      expect(handle.isClosed, isFalse);
      await expectLater(source.read(Buffer(), 1), throwsStateError);

      final sink = handle.sink(fileOffset: 6);
      final data = Buffer()..writeString('XYZ');
      final writeFuture = sink.write(data, 3);
      final sinkClose = sink.close();
      await writeFuture;
      await sinkClose;
      expect(data.isEmpty, isTrue);
      expect(await readFile(file), 'abcdefXYZ');
      await expectLater(
        sink.write(Buffer()..writeString('Q'), 1),
        throwsStateError,
      );
      await handle.close();
    },
  );

  test('position and reposition work for raw sources and sinks', () async {
    final file = path('/position.txt');
    await writeFile(file, '0123456789');
    final handle = await fs.openReadWrite(file);
    final source = handle.source();
    expect(handle.position(source), 0);
    final buf = Buffer();
    expect(await source.read(buf, 3), 3);
    expect(buf.readString(), '012');
    expect(handle.position(source), 3);
    await handle.reposition(source, 8);
    expect(handle.position(source), 8);
    final tail = Buffer();
    expect(await source.read(tail, 5), 2);
    expect(tail.readString(), '89');
    expect(handle.position(source), 10);
    await handle.reposition(source, 2);
    final middle = Buffer();
    expect(await source.read(middle, 3), 3);
    expect(middle.readString(), '234');
    await handle.reposition(source, 20);
    expect(await source.read(Buffer(), 1), -1);
    expect(handle.position(source), 20);
    await expectLater(handle.reposition(source, -1), throwsRangeError);

    final sink = handle.sink(fileOffset: 2);
    await sink.write(Buffer()..writeString('AB'), 2);
    expect(handle.position(sink), 4);
    await handle.reposition(sink, 0);
    expect(handle.position(sink), 0);
    await sink.write(Buffer()..writeString('CD'), 2);
    expect(handle.position(sink), 2);
    expect(await readFile(file), 'CDAB456789');
    await expectLater(handle.reposition(sink, -1), throwsRangeError);

    await source.close();
    await sink.close();
    expect(() => handle.position(source), throwsStateError);
    await expectLater(handle.reposition(source, 0), throwsStateError);
    await expectLater(handle.reposition(source, -1), throwsStateError);
    await expectLater(handle.reposition(sink, -1), throwsStateError);
    await handle.close();
  });

  test('position and reposition work for buffered sources', () async {
    final file = path('/buffered-source.txt');
    await writeFile(file, '0123456789');
    final handle = await fs.openReadOnly(file);
    final buffered = handle.source().buffer();
    expect(handle.position(buffered), 0);
    expect(await buffered.request(4), isTrue);
    expect(handle.position(buffered), 0);
    expect(await buffered.readByte(), 0x30);
    expect(handle.position(buffered), 1);

    await handle.reposition(buffered, 4);
    expect(handle.position(buffered), 4);
    expect(await buffered.readByte(), 0x34);
    expect(handle.position(buffered), 5);

    await handle.reposition(buffered, 8);
    expect(handle.position(buffered), 8);
    expect(await buffered.readByte(), 0x38);
    expect(await buffered.readByte(), 0x39);
    expect(handle.position(buffered), 10);

    // Target before the buffered range clears the buffer and moves the cursor.
    await handle.reposition(buffered, 2);
    expect(handle.position(buffered), 2);
    expect(await buffered.readString(byteCount: 3), '234');
    expect(handle.position(buffered), 5);

    // Target beyond EOF is allowed; subsequent reads return EOF.
    await handle.reposition(buffered, 20);
    expect(handle.position(buffered), 20);
    expect(await buffered.read(Buffer(), 1), -1);
    expect(handle.position(buffered), 20);
    await handle.reposition(buffered, 0);
    expect(await buffered.readString(byteCount: 2), '01');
    await expectLater(handle.reposition(buffered, -1), throwsRangeError);

    await buffered.close();
    expect(() => handle.position(buffered), throwsStateError);
    await expectLater(handle.reposition(buffered, 0), throwsStateError);
    await handle.close();
  });

  test('position and reposition work for buffered sinks', () async {
    final file = path('/buffered-sink.txt');
    await writeFile(file, 'abcdefghij');
    final handle = await fs.openReadWrite(file);
    final buffered = handle.sink(fileOffset: 2).buffer();
    expect(handle.position(buffered), 2);
    await buffered.writeString('XY');
    expect(handle.position(buffered), 4);
    expect(await readFile(file), 'abcdefghij');

    await handle.reposition(buffered, 0);
    expect(handle.position(buffered), 0);
    expect(await readFile(file), 'abXYefghij');

    await buffered.writeString('12');
    expect(handle.position(buffered), 2);
    await buffered.emit();
    expect(handle.position(buffered), 2);
    expect(await readFile(file), '12XYefghij');

    await buffered.writeString('Z');
    expect(handle.position(buffered), 3);
    await handle.reposition(buffered, 6);
    expect(handle.position(buffered), 6);
    expect(await readFile(file), '12ZYefghij');

    await buffered.writeString('Q');
    await buffered.emit();
    expect(handle.position(buffered), 7);
    expect(await readFile(file), '12ZYefQhij');
    await expectLater(handle.reposition(buffered, -1), throwsRangeError);

    await buffered.close();
    expect(() => handle.position(buffered), throwsStateError);
    await expectLater(handle.reposition(buffered, 0), throwsStateError);
    await handle.close();
  });

  test('rejects foreign, peek, nested and unknown streams', () async {
    final file1 = path('/one.txt');
    final file2 = path('/two.txt');
    await writeFile(file1, 'abcdef');
    await writeFile(file2, 'abcdef');
    final handle1 = await fs.openReadWrite(file1);
    final handle2 = await fs.openReadWrite(file2);

    final source1 = handle1.source();
    final buffered1 = source1.buffer();
    final peek = buffered1.peek();
    final nestedSource = RealAsyncBufferedSource(buffered1);
    final foreignBuffered = RealAsyncBufferedSource(_StringSource('abcdef'));
    final sink1 = handle1.sink();
    final bufferedSink1 = sink1.buffer();
    final nestedSink = RealAsyncBufferedSink(bufferedSink1);
    final source2 = handle2.source();

    expect(() => handle1.position(peek), throwsArgumentError);
    expect(() => handle1.position(nestedSource), throwsArgumentError);
    expect(() => handle1.position(foreignBuffered), throwsArgumentError);
    expect(() => handle1.position(source2), throwsArgumentError);
    expect(() => handle1.position(nestedSink), throwsArgumentError);
    expect(() => handle1.position(Object()), throwsArgumentError);
    expect(() => handle2.position(source1), throwsArgumentError);
    await expectLater(handle1.reposition(peek, 0), throwsArgumentError);
    await expectLater(handle1.reposition(nestedSource, 0), throwsArgumentError);
    await expectLater(
      handle1.reposition(foreignBuffered, 0),
      throwsArgumentError,
    );
    await expectLater(handle1.reposition(source2, 0), throwsArgumentError);
    await expectLater(handle1.reposition(nestedSink, 0), throwsArgumentError);
    await expectLater(handle1.reposition(Object(), 0), throwsArgumentError);

    await buffered1.close();
    await bufferedSink1.close();
    await source2.close();
    await handle1.close();
    await handle2.close();
  });

  test('buffered streams continue after handle close until closed', () async {
    final file = path('/buffered-close.txt');
    await writeFile(file, 'abc');
    final handle = await fs.openReadWrite(file);
    final bufferedSink = handle.sink().buffer();
    final bufferedSource = handle.source().buffer();
    await handle.close();
    expect(handle.isClosed, isTrue);

    await bufferedSink.writeString('XY');
    expect(handle.position(bufferedSink), 2);
    await bufferedSink.emit();
    expect(handle.position(bufferedSink), 2);
    await bufferedSink.close();

    expect(await bufferedSource.readString(), 'XYc');
    expect(handle.position(bufferedSource), 3);
    await bufferedSource.close();
    expect(await readFile(file), 'XYc');
  });

  test('buffered reposition orders pending wrapper operations first', () async {
    final file = path('/buffered-pending.txt');
    await writeFile(file, '0123456789');
    final handle = await fs.openReadOnly(file);
    for (final target in <int>[0, 2]) {
      final buffered = handle.source().buffer();
      expect(await buffered.request(4), isTrue);
      final pendingRead = buffered.readByte();
      await handle.reposition(buffered, target);
      expect(await pendingRead, 0x30);
      expect(handle.position(buffered), target);
      expect(await buffered.readByte(), target == 0 ? 0x30 : 0x32);
      await buffered.close();
    }
    await handle.close();
  });

  test('pipelined sink writes with one Buffer consume in call order', () async {
    final file = path('/one-buffer.txt');
    await writeFile(file, '');
    final handle = await fs.openReadWrite(file);
    final sink = handle.sink();
    final data = Buffer()..writeString('ABCDEF');
    final first = sink.write(data, 3);
    final second = sink.write(data, 3);
    await Future.wait(<Future<void>>[first, second]);
    expect(data.isEmpty, isTrue);
    expect(await readFile(file), 'ABCDEF');
    expect(handle.position(sink), 6);
    await sink.close();
    await handle.close();
  });

  test('sink failure preserves remaining source and position', () async {
    final file = path('/sink-fail.txt');
    await writeFile(file, '00000000');
    final handle = await fs.openReadWrite(file);
    final sink = handle.sink();
    final data = Buffer()..writeString('ABCDEF');
    final first = sink.write(data, 4);
    final second = sink.write(data, 4);
    await first;
    await expectLater(second, throwsRangeError);
    expect(data.length, 2);
    expect(handle.position(sink), 4);
    expect(await readFile(file), 'ABCD0000');
    await sink.write(data, 2);
    expect(data.isEmpty, isTrue);
    expect(handle.position(sink), 6);
    expect(await readFile(file), 'ABCDEF00');
    await sink.close();
    await handle.close();
  });

  test(
    'random write and sink writes consume one Buffer in queue order',
    () async {
      final file = path('/mixed-consume.txt');
      await writeFile(file, '0000000000');
      final handle = await fs.openReadWrite(file);
      final sink = handle.sink();
      final data = Buffer()..writeString('ABCDEF');
      final w1 = sink.write(data, 2);
      final w2 = handle.write(6, data, 2);
      final w3 = sink.write(data, 2);
      await Future.wait(<Future<void>>[w1, w2, w3]);
      expect(data.isEmpty, isTrue);
      expect(handle.position(sink), 4);
      expect(await readFile(file), 'ABEF00CD00');
      await sink.close();
      await handle.close();
    },
  );

  test(
    'zero-byte writes complete without queuing behind pending writes',
    () async {
      final innerDelegate = fs_memory.newFileSystemMemory();
      final innerFs = FileSystem.of(innerDelegate);
      final innerPath = Path.parse('/zero-gate.bin', context: innerFs.path);
      await innerFs.write(innerPath, (sink) => sink.writeString('abcd'));
      final gate = Completer<void>();
      final entered = Completer<void>();
      final faults = _FaultInjection()
        ..writeGate = gate
        ..writeEntered = entered;
      final faultFs = FileSystem.of(_FaultFs(innerDelegate, faults));
      final file = Path.parse('/zero-gate.bin', context: faultFs.path);
      final handle = await faultFs.openReadWrite(file);
      final blockedSource = Buffer()..writeString('Z');
      final blocked = handle.write(0, blockedSource, 1);
      await entered.future;

      final zeroRandomSource = Buffer()..writeString('X');
      final zeroSinkSource = Buffer()..writeString('Y');
      final zeroRandom = handle.write(0, zeroRandomSource, 0);
      final sink = handle.sink();
      final zeroSink = sink.write(zeroSinkSource, 0);
      final winner = await Future.any<String>(<Future<String>>[
        Future.wait(<Future<void>>[zeroRandom, zeroSink]).then((_) => 'zero'),
        Future<void>.delayed(
          const Duration(milliseconds: 50),
        ).then((_) => 'timeout'),
      ]);
      gate.complete();
      await blocked;
      await zeroRandom;
      await zeroSink;
      await sink.close();
      await handle.close();

      expect(winner, 'zero');
      expect(zeroRandomSource.length, 1);
      expect(zeroSinkSource.length, 1);
      expect(blockedSource.isEmpty, isTrue);
    },
  );

  test(
    'physical close errors follow handle and last-stream ownership',
    () async {
      final innerDelegate = fs_memory.newFileSystemMemory();
      final innerFs = FileSystem.of(innerDelegate);
      final innerPath = Path.parse('/fault.bin', context: innerFs.path);
      await innerFs.write(innerPath, (sink) => sink.writeString('abcdef'));

      final closeNoStream = StateError('close-no-stream');
      final faults1 = _FaultInjection()..closeError = closeNoStream;
      final faultFs1 = FileSystem.of(_FaultFs(innerDelegate, faults1));
      final h1 = await faultFs1.openReadOnly(
        Path.parse('/fault.bin', context: faultFs1.path),
      );
      final hClose1 = h1.close();
      final hClose1Again = h1.close();
      expect(identical(hClose1, hClose1Again), isTrue);
      await expectLater(hClose1, throwsA(same(closeNoStream)));
      expect(faults1.fileClosed, isTrue);

      final closeLastStream = StateError('close-last-stream');
      final faults2 = _FaultInjection()..closeError = closeLastStream;
      final faultFs2 = FileSystem.of(_FaultFs(innerDelegate, faults2));
      final h2 = await faultFs2.openReadOnly(
        Path.parse('/fault.bin', context: faultFs2.path),
      );
      final s1 = h2.source();
      final s2 = h2.source();
      await h2.close();
      expect(faults2.fileClosed, isFalse);
      await s1.close(); // Non-last stream does not close the underlying file.
      expect(faults2.fileClosed, isFalse);
      final lastClose = s2.close();
      await expectLater(lastClose, throwsA(same(closeLastStream)));
      expect(faults2.fileClosed, isTrue);
    },
  );

  test('appendingSink length failure releases reservation and close', () async {
    final innerDelegate = fs_memory.newFileSystemMemory();
    final innerFs = FileSystem.of(innerDelegate);
    final innerPath = Path.parse('/fault-append.bin', context: innerFs.path);
    await innerFs.write(innerPath, (sink) => sink.writeString('abcdef'));

    final lengthErr = StateError('length-boom');
    final faults1 = _FaultInjection()..lengthError = lengthErr;
    final faultFs1 = FileSystem.of(_FaultFs(innerDelegate, faults1));
    final h1 = await faultFs1.openReadWrite(
      Path.parse('/fault-append.bin', context: faultFs1.path),
    );
    await expectLater(h1.appendingSink(), throwsA(same(lengthErr)));
    expect(faults1.fileClosed, isFalse);
    await h1.close();
    expect(faults1.fileClosed, isTrue);

    final lengthErr2 = StateError('length-boom-2');
    final closeErr2 = StateError('close-boom-2');
    final faults2 = _FaultInjection()
      ..lengthError = lengthErr2
      ..closeError = closeErr2;
    final faultFs2 = FileSystem.of(_FaultFs(innerDelegate, faults2));
    final h2 = await faultFs2.openReadWrite(
      Path.parse('/fault-append.bin', context: faultFs2.path),
    );
    final appendFuture = h2.appendingSink();
    final appendExpectation = expectLater(
      appendFuture,
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          allOf(contains('length-boom-2'), contains('close-boom-2')),
        ),
      ),
    );
    await h2.close();
    await appendExpectation;
    expect(faults2.fileClosed, isTrue);
  });
}
