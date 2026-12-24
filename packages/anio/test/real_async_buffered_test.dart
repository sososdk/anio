import 'dart:async';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

final class _SlowAsyncSource implements AsyncSource {
  _SlowAsyncSource(this.data, {this.maxChunk = 1});

  final Buffer data;
  final int maxChunk;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    final count = byteCount < maxChunk ? byteCount : maxChunk;
    return data.read(sink, count);
  }

  @override
  Future<void> close() async {}
}

final class _BufferAsyncSource implements AsyncSource {
  _BufferAsyncSource(this.data);

  final Buffer data;

  @override
  Future<int> read(Buffer sink, int byteCount) async =>
      data.read(sink, byteCount);

  @override
  Future<void> close() async {}
}

final class _RecordingAsyncSink implements AsyncSink {
  final Buffer data = Buffer();
  final List<int> writeSizes = <int>[];
  bool flushed = false;
  bool closed = false;
  Object? writeError;
  Object? closeError;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (writeError != null) throw writeError!;
    writeSizes.add(byteCount);
    data.write(source, byteCount);
  }

  @override
  Future<void> flush() async {
    flushed = true;
  }

  @override
  Future<void> close() async {
    closed = true;
    if (closeError != null) throw closeError!;
  }
}

final class _ControlledAsyncSink implements AsyncSink {
  final Buffer data = Buffer();
  final List<int> writeSizes = <int>[];
  final List<Completer<void>> gates = <Completer<void>>[];

  @override
  Future<void> write(Buffer source, int byteCount) async {
    writeSizes.add(byteCount);
    if (gates.isNotEmpty) {
      final gate = gates.removeAt(0);
      await gate.future;
    }
    data.write(source, byteCount);
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

final class _GatedAsyncSink implements AsyncSink {
  _GatedAsyncSink(this.gate);

  final Completer<void> gate;
  final Buffer data = Buffer();

  @override
  Future<void> write(Buffer source, int byteCount) async {
    await gate.future;
    data.write(source, byteCount);
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

void main() {
  group('RealAsyncBufferedSource', () {
    test('indexOf stops reading at limit', () async {
      final data = Buffer()..writeString('abcdef');
      final buffered = _SlowAsyncSource(data).buffer();
      expect(await buffered.indexOf(0x65, toIndex: 4), -1);
      expect(data.length, 2);
    });

    test('require tracks buffer first', () async {
      final data = Buffer()..writeString('bb');
      final buffered = _SlowAsyncSource(data, maxChunk: 8192).buffer();
      buffered.buffer.writeString('aa');
      await buffered.require(2);
      expect(buffered.buffer.length, 2);
      expect(data.length, 2);
    });

    test('require reads one segment at a time', () async {
      final data = Buffer()
        ..writeString('a' * 8192)
        ..writeString('b' * 8192);
      final buffered = _SlowAsyncSource(data, maxChunk: 8192).buffer();
      await buffered.require(2);
      expect(data.length, 8192);
      expect(buffered.buffer.length, 8192);
    });

    test('skip tracks buffer first', () async {
      final data = Buffer()..writeString('bb');
      final buffered = _SlowAsyncSource(data, maxChunk: 8192).buffer();
      buffered.buffer.writeString('aa');
      await buffered.skip(2);
      expect(buffered.buffer.length, 0);
      expect(data.length, 2);
    });

    test('operations after close', () async {
      final buffered = _SlowAsyncSource(Buffer(), maxChunk: 8192).buffer();
      await buffered.close();
      await expectLater(buffered.indexOf(1), throwsStateError);
      await expectLater(buffered.skip(1), throwsStateError);
      await expectLater(buffered.readByte(), throwsStateError);
      await expectLater(
          buffered.readByteString(byteCount: 10), throwsStateError);
    });

    test('overlapping reads are serialized', () async {
      final controller = StreamController<List<int>>();
      final source = controller.stream.asSource().buffer();
      final first = source.readByte();
      final second = source.readByte();
      final third = source.readUtf8Line();
      final fourth = source.readByte();
      controller.add([1, 2]);
      controller.add('3\n4'.codeUnits);
      expect(await first, 1);
      expect(await second, 2);
      expect(await third, '3');
      expect(await fourth, '4'.codeUnitAt(0));
      await source.close();
      await controller.close();
    });

    test('reads queued behind a pending read fail after close', () async {
      final controller = StreamController<List<int>>();
      final source = controller.stream.asSource().buffer();
      final first = source.readByte();
      final second = source.readByte();
      await Future<void>.delayed(Duration.zero);
      await source.close();
      await expectLater(first, throwsA(isA<EOFException>()));
      await expectLater(second, throwsStateError);
      await controller.close();
    });

    test('close keeps buffered bytes for in-flight reads', () async {
      final buffered =
          _BufferAsyncSource(Buffer()..writeString('abc')).buffer();
      final gate = Completer<void>();
      final sink = _GatedAsyncSink(gate);
      final readFuture = buffered.readAll(sink);
      await Future<void>.delayed(Duration.zero);
      await buffered.close();
      expect(buffered.buffer.length, 3);
      gate.complete();
      expect(await readFuture, 3);
      expect(sink.data.readString(), 'abc');
      await Future<void>.delayed(Duration.zero);
      expect(buffered.buffer.length, 0);
      await expectLater(buffered.readByte(), throwsStateError);
    });

    test('readUtf8Line handles long single-byte chunks', () async {
      const lineLength = 12000;
      final data = Buffer()..writeString('${'a' * lineLength}\r\nnext\n');
      final buffered = _SlowAsyncSource(data, maxChunk: 1).buffer();
      expect(await buffered.readUtf8Line(), 'a' * lineLength);
      expect(await buffered.readUtf8LineStrict(), 'next');
    });

    test('readAll reads one segment at a time', () async {
      final data = Buffer()
        ..writeString('a' * 8192)
        ..writeString('b' * 8192)
        ..writeString('c' * 8192);
      final sink = _RecordingAsyncSink();
      final buffered = _SlowAsyncSource(data, maxChunk: 8192).buffer();
      expect(await buffered.readAll(sink), 8192 * 3);
      expect(sink.writeSizes, [8192, 8192, 8192]);
      expect(
        sink.data.readString(),
        '${'a' * 8192}${'b' * 8192}${'c' * 8192}',
      );
    });

    test('read zero bytes does not refill', () async {
      final data = Buffer()..writeString('abc');
      final sink = Buffer();
      final buffered = _SlowAsyncSource(data, maxChunk: 8192).buffer();
      expect(await buffered.read(sink, 0), 0);
      expect(sink.length, 0);
      expect(buffered.buffer.length, 0);
      expect(data.length, 3);
      final target = Uint8List(1024);
      expect(await buffered.readInto(target, offset: 0, byteCount: 0), 0);
      expect(buffered.buffer.length, 0);
      expect(data.length, 3);
    });

    test('public RealAsyncBufferedSource wraps a source', () async {
      final delegate = _BufferAsyncSource(Buffer()..writeString('abc'));
      final source = RealAsyncBufferedSource(delegate);
      expect(identical(source.source, delegate), isTrue);
      expect(identical((source as AsyncSource).buffer(), source), isTrue);
      expect(
        identical((source.peek() as RealAsyncBufferedSource).source, delegate),
        isFalse,
      );
      expect(await source.readString(), 'abc');
    });
  });

  group('RealAsyncBufferedSink', () {
    test('write methods auto emit complete segments', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeString('a' * 8191);
      expect(sink.data.length, 0);
      await buffered.writeByte(0x62);
      expect(sink.data.length, 8192);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 0);
      await buffered.writeString('c');
      expect(sink.data.length, 8192);
      await buffered.emit();
      expect(sink.data.length, 8193);
      expect(sink.data.readString(), '${'a' * 8191}bc');
    });

    test('write methods auto emit multiple segments and keep tail', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeString('a' * (8192 * 3 - 1));
      expect(sink.data.length, 8192 * 2);
      expect(sink.writeSizes, [8192 * 2]);
      expect(buffered.buffer.length, 8191);
      await buffered.emitCompleteSegments();
      expect(sink.data.length, 8192 * 2);
      expect(buffered.buffer.length, 8191);
    });

    test('flush and emit', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeByte(0x61);
      expect(sink.data.length, 0);
      await buffered.flush();
      expect(buffered.buffer.length, 0);
      expect(sink.data.length, 1);
      expect(sink.flushed, isTrue);

      await buffered.writeString('abc');
      expect(sink.data.length, 1);
      await buffered.emit();
      expect(sink.data.length, 4);
    });

    test('close propagates write and close errors', () async {
      final sink = _RecordingAsyncSink()..writeError = StateError('boom');
      final buffered = sink.buffer();
      await buffered.writeByte(0x61);
      await expectLater(buffered.close(), throwsStateError);
      expect(sink.closed, isTrue);

      final sink2 = _RecordingAsyncSink()
        ..writeError = StateError('first')
        ..closeError = StateError('second');
      final buffered2 = sink2.buffer();
      await buffered2.writeByte(0x61);
      try {
        await buffered2.close();
        fail('expected error');
      } catch (e) {
        expect(e, isA<StateError>());
        expect((e as StateError).message, 'first');
      }
      expect(sink2.closed, isTrue);
    });

    test('operations after close', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeByte(0x61);
      await buffered.close();
      await expectLater(buffered.writeByte(0x61), throwsStateError);
      await expectLater(buffered.writeBytes(Uint8List(10)), throwsStateError);
      await expectLater(buffered.emitCompleteSegments(), throwsStateError);
      await expectLater(buffered.emit(), throwsStateError);
      await expectLater(buffered.flush(), throwsStateError);
    });

    test('writeAll writes one segment at a time', () async {
      final source = Buffer()
        ..writeString('a' * 8192)
        ..writeString('b' * 8192)
        ..writeString('c' * 8192);
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      expect(await buffered.writeAll(_BufferAsyncSource(source)), 8192 * 3);
      expect(sink.writeSizes, [8192, 8192, 8192]);
      expect(buffered.buffer.length, 0);
    });

    test('writeAll leaves partial tail buffered until flush', () async {
      final source = Buffer()..writeString('a' * 8200);
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      expect(await buffered.writeAll(_BufferAsyncSource(source)), 8200);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 8);
      await buffered.flush();
      expect(sink.data.length, 8200);
      expect(buffered.buffer.length, 0);
    });

    test('writeFrom auto emits complete segments', () async {
      final source = Buffer()..writeString('a' * 8200);
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeFrom(_BufferAsyncSource(source), 8200);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 8);
    });

    test('auto emission completes only after delegate write finishes',
        () async {
      final sink = _ControlledAsyncSink();
      final gate = Completer<void>();
      sink.gates.add(gate);
      final buffered = sink.buffer();
      var completed = false;
      final writeFuture = buffered.writeString('a' * 8192).then((_) {
        completed = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 0);
      gate.complete();
      await writeFuture;
      expect(completed, isTrue);
      expect(sink.data.length, 8192);
    });

    test('public RealAsyncBufferedSink wraps a sink', () async {
      final delegate = _RecordingAsyncSink();
      final sink = RealAsyncBufferedSink(delegate);
      expect(identical(sink.sink, delegate), isTrue);
      expect(identical((sink as AsyncSink).buffer(), sink), isTrue);
      await sink.writeString('abc');
      await sink.flush();
      expect(delegate.data.readString(), 'abc');
      expect(delegate.flushed, isTrue);
    });
  });
}
