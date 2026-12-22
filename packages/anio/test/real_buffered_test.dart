import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

final class _SlowSyncSource implements Source {
  _SlowSyncSource(this.data, {this.maxChunk = 1});

  final Buffer data;
  final int maxChunk;

  @override
  int read(Buffer sink, int byteCount) {
    final count = byteCount < maxChunk ? byteCount : maxChunk;
    return data.read(sink, count);
  }

  @override
  void close() {}
}

final class _RecordingSyncSink implements Sink {
  final Buffer data = Buffer();
  final List<int> writeSizes = <int>[];
  bool flushed = false;
  bool closed = false;
  Object? writeError;
  Object? closeError;

  @override
  void write(Buffer source, int byteCount) {
    if (writeError != null) throw writeError!;
    writeSizes.add(byteCount);
    data.write(source, byteCount);
  }

  @override
  void flush() {
    flushed = true;
  }

  @override
  void close() {
    closed = true;
    if (closeError != null) throw closeError!;
  }
}

void main() {
  group('RealBufferedSource', () {
    test('indexOf stops reading at limit', () {
      final data = Buffer()..writeString('abcdef');
      final buffered = _SlowSyncSource(data).buffer();
      expect(buffered.indexOf(0x65, toIndex: 4), -1);
      expect(data.length, 2);
    });

    test('require tracks buffer first', () {
      final data = Buffer()..writeString('bb');
      final buffered = _SlowSyncSource(data, maxChunk: 8192).buffer();
      buffered.buffer.writeString('aa');
      buffered.require(2);
      expect(buffered.buffer.length, 2);
      expect(data.length, 2);
    });

    test('require includes buffer bytes', () {
      final data = Buffer()..writeString('b');
      final buffered = _SlowSyncSource(data, maxChunk: 8192).buffer();
      buffered.buffer.writeString('a');
      buffered.require(2);
      expect(buffered.buffer.readString(), 'ab');
    });

    test('require reads one segment at a time', () {
      final data = Buffer()
        ..writeString('a' * 8192)
        ..writeString('b' * 8192);
      final buffered = _SlowSyncSource(data, maxChunk: 8192).buffer();
      buffered.require(2);
      expect(data.length, 8192);
      expect(buffered.buffer.length, 8192);
    });

    test('skip reads one segment at a time', () {
      final data = Buffer()
        ..writeString('a' * 8192)
        ..writeString('b' * 8192);
      final buffered = _SlowSyncSource(data, maxChunk: 8192).buffer();
      buffered.skip(2);
      expect(data.length, 8192);
      expect(buffered.buffer.length, 8190);
    });

    test('skip tracks buffer first', () {
      final data = Buffer()..writeString('bb');
      final buffered = _SlowSyncSource(data, maxChunk: 8192).buffer();
      buffered.buffer.writeString('aa');
      buffered.skip(2);
      expect(buffered.buffer.length, 0);
      expect(data.length, 2);
    });

    test('operations after close', () {
      final buffered = _SlowSyncSource(Buffer(), maxChunk: 8192).buffer();
      buffered.close();
      expect(() => buffered.indexOf(1), throwsStateError);
      expect(() => buffered.skip(1), throwsStateError);
      expect(() => buffered.readByte(), throwsStateError);
      expect(() => buffered.readByteString(byteCount: 10), throwsStateError);
    });

    test('readAll reads one segment at a time', () {
      final data = Buffer()
        ..writeString('a' * 8192)
        ..writeString('b' * 8192)
        ..writeString('c' * 8192);
      final sink = _RecordingSyncSink();
      final buffered = _SlowSyncSource(data, maxChunk: 8192).buffer();
      expect(buffered.readAll(sink), 8192 * 3);
      expect(sink.writeSizes, [8192, 8192, 8192]);
      expect(
        sink.data.readString(),
        '${'a' * 8192}${'b' * 8192}${'c' * 8192}',
      );
    });

    test('read zero bytes into buffer does not refill', () {
      final data = Buffer()..writeString('abc');
      final sink = Buffer();
      final buffered = _SlowSyncSource(data, maxChunk: 8192).buffer();
      expect(buffered.read(sink, 0), 0);
      expect(sink.length, 0);
      expect(buffered.buffer.length, 0);
      expect(data.length, 3);
    });

    test('read zero bytes into byte array does not refill', () {
      final data = Buffer()..writeString('abc');
      final target = Uint8List(1024);
      final buffered = _SlowSyncSource(data, maxChunk: 8192).buffer();
      expect(buffered.readInto(target, offset: 0, byteCount: 0), 0);
      expect(buffered.buffer.length, 0);
      expect(data.length, 3);
    });

    test('public RealBufferedSource wraps a source', () {
      final source = RealBufferedSource(Buffer()..writeString('abc'));
      expect(source.readString(), 'abc');
    });

    test('readUtf8Line handles long single-byte chunks', () {
      const lineLength = 50000;
      final data = Buffer()..writeString('${'a' * lineLength}\r\nnext\n');
      final buffered = _SlowSyncSource(data, maxChunk: 1).buffer();
      expect(buffered.readUtf8Line(), 'a' * lineLength);
      expect(buffered.readUtf8LineStrict(), 'next');
    });
  });

  group('RealBufferedSink', () {
    test('emits tail when complete', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeString('a' * 8191);
      expect(sink.data.length, 0);
      buffered.writeByte(0);
      expect(sink.data.length, 8192);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 0);
    });

    test('emits multiple segments', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeString('a' * (8192 * 4 - 1));
      expect(sink.writeSizes, [8192 * 3]);
      expect(sink.data.length, 8192 * 3);
      expect(buffered.buffer.length, 8191);
    });

    test('flush and emit', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeByte(0x61);
      expect(sink.data.length, 0);
      buffered.flush();
      expect(buffered.buffer.length, 0);
      expect(sink.data.length, 1);
      expect(sink.flushed, isTrue);

      buffered.writeString('abc');
      expect(sink.data.length, 1);
      buffered.emit();
      expect(sink.data.length, 4);
    });

    test('complete segments emitted and incomplete not', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeString('a' * (8192 * 3));
      expect(sink.data.length, 8192 * 3);
      expect(buffered.buffer.length, 0);

      final sink2 = _RecordingSyncSink();
      final buffered2 = sink2.buffer();
      buffered2.writeString('a' * (8192 * 3 - 1));
      expect(sink2.data.length, 8192 * 2);
      expect(buffered2.buffer.length, 8191);
      buffered2.emitCompleteSegments();
      expect(sink2.data.length, 8192 * 2);
      expect(buffered2.buffer.length, 8191);
    });

    test('close with exception when writing', () {
      final sink = _RecordingSyncSink()..writeError = StateError('boom');
      final buffered = sink.buffer();
      buffered.writeByte(0x61);
      expect(() => buffered.close(), throwsStateError);
      expect(sink.closed, isTrue);
    });

    test('close with exception when closing', () {
      final sink = _RecordingSyncSink()..closeError = StateError('boom');
      final buffered = sink.buffer();
      buffered.writeByte(0x61);
      expect(() => buffered.close(), throwsStateError);
      expect(sink.closed, isTrue);
    });

    test('close with write and close exceptions reports first', () {
      final sink = _RecordingSyncSink()
        ..writeError = StateError('first')
        ..closeError = StateError('second');
      final buffered = sink.buffer();
      buffered.writeByte(0x61);
      try {
        buffered.close();
        fail('expected error');
      } catch (e) {
        expect(e, isA<StateError>());
        expect((e as StateError).message, 'first');
      }
      expect(sink.closed, isTrue);
    });

    test('operations after close', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeByte(0x61);
      buffered.close();
      expect(() => buffered.writeByte(0x61), throwsStateError);
      expect(() => buffered.writeBytes(Uint8List(10)), throwsStateError);
      expect(() => buffered.emitCompleteSegments(), throwsStateError);
      expect(() => buffered.emit(), throwsStateError);
      expect(() => buffered.flush(), throwsStateError);
    });

    test('writeAll buffers without writing when small', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.buffer.writeString('abc');
      expect(buffered.writeAll(Buffer()..writeString('def')), 3);
      expect(buffered.buffer.length, 6);
      expect(buffered.buffer.readString(), 'abcdef');
      expect(sink.writeSizes, isEmpty);
    });

    test('writeAll exhausted', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      expect(buffered.writeAll(Buffer()), 0);
      expect(buffered.buffer.length, 0);
      expect(sink.writeSizes, isEmpty);
    });

    test('writeAll writes one segment at a time', () {
      final source = Buffer()
        ..writeString('a' * 8192)
        ..writeString('b' * 8192)
        ..writeString('c' * 8192);
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      expect(buffered.writeAll(source), 8192 * 3);
      expect(sink.writeSizes, [8192, 8192, 8192]);
      expect(buffered.buffer.length, 0);
    });

    test('writeAll leaves partial tail buffered until emit', () {
      final source = Buffer()..writeString('a' * 8200);
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      expect(buffered.writeAll(source), 8200);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 8);
      buffered.flush();
      expect(sink.data.length, 8200);
      expect(buffered.buffer.length, 0);
    });

    test('writeFrom auto emits complete segments', () {
      final source = Buffer()..writeString('a' * 8200);
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeFrom(source, 8200);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 8);
    });

    test('public RealBufferedSink wraps a sink', () {
      final delegate = _RecordingSyncSink();
      final sink = RealBufferedSink(delegate);
      sink.writeString('abc');
      sink.flush();
      expect(delegate.data.readString(), 'abc');
      expect(delegate.flushed, isTrue);
    });
  });
}
