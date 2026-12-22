import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

Uint8List bytes(List<int> values) => Uint8List.fromList(values);

final class _RecordingAsyncSink implements AsyncSink {
  final Buffer data = Buffer();
  final List<int> writeSizes = <int>[];
  int flushCount = 0;
  int closeCount = 0;
  Object? flushError;
  Object? closeError;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    writeSizes.add(byteCount);
    data.write(source, byteCount);
  }

  @override
  Future<void> flush() async {
    flushCount++;
    if (flushError != null) throw flushError!;
  }

  @override
  Future<void> close() async {
    closeCount++;
    if (closeError != null) throw closeError!;
  }
}

final class _ControlledAsyncSink implements AsyncSink {
  final Buffer data = Buffer();
  final List<int> writeSizes = <int>[];
  final List<Completer<void>> gates = <Completer<void>>[];
  int flushCount = 0;
  int closeCount = 0;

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
  Future<void> flush() async {
    flushCount++;
  }

  @override
  Future<void> close() async {
    closeCount++;
  }
}

final class _ChunkedAsyncSource implements AsyncSource {
  _ChunkedAsyncSource(this.chunks);

  final List<List<int>> chunks;
  int index = 0;
  int offset = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    while (index < chunks.length && offset >= chunks[index].length) {
      index++;
      offset = 0;
    }
    if (index >= chunks.length) return -1;
    final chunk = chunks[index];
    final take =
        byteCount < chunk.length - offset ? byteCount : chunk.length - offset;
    sink.writeBytes(Uint8List.fromList(chunk.sublist(offset, offset + take)));
    offset += take;
    return take;
  }

  @override
  Future<void> close() async {}
}

final class _FailingAsyncSource implements AsyncSource {
  @override
  Future<int> read(Buffer sink, int byteCount) async {
    throw StateError('boom');
  }

  @override
  Future<void> close() async {}
}

final class _ZeroAsyncSource implements AsyncSource {
  @override
  Future<int> read(Buffer sink, int byteCount) async => 0;

  @override
  Future<void> close() async {}
}

final class _FlakyAsyncSink implements AsyncSink {
  final Buffer data = Buffer();
  final List<int> writeSizes = <int>[];
  bool failNext = false;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (failNext) {
      failNext = false;
      throw StateError('boom');
    }
    writeSizes.add(byteCount);
    data.write(source, byteCount);
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

void main() {
  group('AsyncBufferedSink', () {
    test('write nothing and flush', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.flush();
      await buffered.emit();
      await buffered.emitCompleteSegments();
      expect(sink.writeSizes, isEmpty);
      expect(sink.flushCount, 1);
    });

    test('buffered writes are emitted on flush', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeString('Hello, World!', start: 7, end: 12);
      await buffered.writeByte(0x21);
      expect(sink.data.length, 0);
      expect(buffered.buffer.length, 6);
      await buffered.flush();
      expect(sink.data.readString(), 'World!');
      expect(buffered.buffer.length, 0);
    });

    test('write integers and endian', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeShort(0x1234);
      await buffered.writeShort(0x1234, endian: Endian.little);
      await buffered.writeInt(0x12345678);
      await buffered.writeInt(0x12345678, endian: Endian.little);
      await buffered.writeLong(0x12345678);
      await buffered.writeLong(0x12345678, endian: Endian.little);
      await buffered.flush();
      final data = sink.data;
      expect(data.readShort(), 0x1234);
      expect(data.readShort(endian: Endian.little), 0x1234);
      expect(data.readInt(), 0x12345678);
      expect(data.readInt(endian: Endian.little), 0x12345678);
      expect(data.readLong(), 0x12345678);
      expect(data.readLong(endian: Endian.little), 0x12345678);
    });

    test('write bytes, byte strings and strings', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      final value = ByteString.encodeUtf8('abcdef');
      await buffered.writeBytes(bytes([1, 2, 3]));
      await buffered.writeByteString(value, offset: 1, byteCount: 3);
      await buffered.writeString('abcdef', encoding: ascii, start: 2, end: 4);
      await buffered.flush();
      final data = sink.data;
      expect(data.readByteArray(), [1, 2, 3, 98, 99, 100, 99, 100]);
    });

    test('emitCompleteSegments writes complete segments only', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeString('a' * 8192);
      expect(sink.data.length, 8192);
      expect(buffered.buffer.length, 0);
      await buffered.writeString('bc');
      expect(buffered.buffer.length, 2);
      await buffered.emitCompleteSegments();
      expect(sink.data.length, 8192);
      expect(buffered.buffer.length, 2);
      await buffered.flush();
      expect(sink.data.readString(), '${'a' * 8192}bc');
    });

    test('explicit emitCompleteSegments handles manual buffer content',
        () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      buffered.buffer.writeString('a' * 8192);
      buffered.buffer.writeString('bc');
      await buffered.emitCompleteSegments();
      expect(sink.data.length, 8192);
      expect(buffered.buffer.length, 2);
      expect(buffered.buffer.readString(), 'bc');
    });

    test('write methods auto emit when buffer reaches segment size', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeString('a' * 8191);
      expect(sink.data.length, 0);
      expect(buffered.buffer.length, 8191);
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

    test('write from buffer auto emits complete segments', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      final source = Buffer()..writeString('a' * 8200);
      await buffered.write(source, 8200);
      expect(source.length, 0);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 8);
      await buffered.flush();
      expect(sink.data.length, 8200);
      expect(buffered.buffer.length, 0);
    });

    test('writeFrom auto emits complete segments', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      final source = _ChunkedAsyncSource([
        [for (var i = 0; i < 8200; i++) i % 256],
      ]);
      await buffered.writeFrom(source, 8200);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 8);
      await buffered.flush();
      expect(sink.data.length, 8200);
    });

    test('writeAll propagates source errors', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await expectLater(
        buffered.writeAll(_FailingAsyncSource()),
        throwsStateError,
      );
    });

    test('writeFrom and writeAll reject sources returning zero', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await expectLater(
        buffered.writeFrom(_ZeroAsyncSource(), 1),
        throwsStateError,
      );
      await expectLater(
        buffered.writeAll(_ZeroAsyncSource()),
        throwsStateError,
      );
    });

    test('failed auto emission retains bytes for retry', () async {
      final sink = _FlakyAsyncSink()..failNext = true;
      final buffered = sink.buffer();
      await expectLater(
        buffered.writeString('a' * 8192),
        throwsStateError,
      );
      expect(buffered.buffer.length, 8192);
      await buffered.flush();
      expect(sink.data.length, 8192);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 0);
    });

    test('failed flush retains bytes for retry', () async {
      final sink = _FlakyAsyncSink()..failNext = true;
      final buffered = sink.buffer();
      await buffered.writeString('abc');
      await expectLater(buffered.flush(), throwsStateError);
      expect(buffered.buffer.length, 3);
      expect(buffered.buffer.snapshot().utf8(), 'abc');
      await buffered.flush();
      expect(sink.data.readString(), 'abc');
      expect(buffered.buffer.length, 0);
    });

    test('writeAll runs in call order with writes and flush', () async {
      final sink = _ControlledAsyncSink();
      final gate = Completer<void>();
      sink.gates.add(gate);
      final buffered = sink.buffer();
      final write1 = buffered.writeString('a' * 8192);
      final writeAllFuture = buffered.writeAll(
        _ChunkedAsyncSource([
          [1, 2, 3],
        ]),
      );
      final write2 = buffered.writeString('z');
      final flushFuture = buffered.flush();
      gate.complete();
      expect(await writeAllFuture, 3);
      await Future.wait([write1, write2, flushFuture]);
      expect(sink.writeSizes, [8192, 4]);
      expect(sink.data.readByteArray(byteCount: 8192), List.filled(8192, 97));
      expect(sink.data.readByteArray(), [1, 2, 3, 122]);
      expect(buffered.buffer.length, 0);
    });

    test('close waits for pending auto emission', () async {
      final sink = _ControlledAsyncSink();
      final gate = Completer<void>();
      sink.gates.add(gate);
      final buffered = sink.buffer();
      final writeFuture = buffered.writeString('a' * 8192);
      final closeFuture = buffered.close();
      await Future<void>.delayed(Duration.zero);
      expect(sink.closeCount, 0);
      gate.complete();
      await Future.wait([writeFuture, closeFuture]);
      expect(sink.data.length, 8192);
      expect(sink.closeCount, 1);
    });

    test('writes after flush are not included in earlier flush', () async {
      final sink = _ControlledAsyncSink();
      final gate = Completer<void>();
      sink.gates.add(gate);
      final buffered = sink.buffer();
      final write1 = buffered.writeString('a' * 8192);
      final flushFuture = buffered.flush();
      final write2 = buffered.writeString('b' * 100);
      gate.complete();
      await Future.wait([write1, flushFuture, write2]);
      expect(sink.writeSizes, [8192]);
      expect(sink.data.readString(), 'a' * 8192);
      expect(buffered.buffer.readString(), 'b' * 100);
    });

    test('write methods auto emit multiple complete segments', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeString('a' * (8192 * 4 - 1));
      expect(sink.writeSizes, [8192 * 3]);
      expect(sink.data.length, 8192 * 3);
      expect(buffered.buffer.length, 8191);
      await buffered.flush();
      expect(sink.data.length, 8192 * 4 - 1);
      expect(buffered.buffer.length, 0);
    });

    test('write integer at segment boundary', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeString('a' * (8192 - 4));
      await buffered.writeInt(0x12345678);
      expect(sink.data.length, 8192);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 0);
      sink.data.skip(8192 - 4);
      expect(sink.data.readInt(), 0x12345678);

      final sink2 = _RecordingAsyncSink();
      final buffered2 = sink2.buffer();
      await buffered2.writeString('a' * (8192 - 2));
      await buffered2.writeInt(0x12345678);
      expect(sink2.data.length, 8190);
      expect(sink2.writeSizes, [8190]);
      expect(buffered2.buffer.length, 4);
      expect(sink2.data.readString(), 'a' * (8192 - 2));
      expect(buffered2.buffer.readByteArray(), [0x12, 0x34, 0x56, 0x78]);
    });

    test('write future waits for auto emission to finish', () async {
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
      expect(sink.data.length, 0);
      expect(buffered.buffer.length, 0);
      gate.complete();
      await writeFuture;
      expect(completed, isTrue);
      expect(sink.data.length, 8192);
    });

    test('concurrent writes preserve order through auto emission', () async {
      final sink = _ControlledAsyncSink();
      final gate1 = Completer<void>();
      final gate2 = Completer<void>();
      sink.gates.addAll([gate1, gate2]);
      final buffered = sink.buffer();
      final write1 = buffered.writeString('a' * 8192);
      final write2 = buffered.writeString('b' * 8192);
      await Future<void>.delayed(Duration.zero);
      expect(sink.writeSizes, [8192]);
      gate1.complete();
      await Future<void>.delayed(Duration.zero);
      expect(sink.writeSizes, [8192, 8192]);
      gate2.complete();
      await Future.wait([write1, write2]);
      expect(sink.data.readString(), '${'a' * 8192}${'b' * 8192}');
      expect(buffered.buffer.length, 0);
    });

    test('async write buffers bytes', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      final source = Buffer()..writeString('abc');
      await buffered.write(source, 3);
      expect(sink.data.length, 0);
      expect(buffered.buffer.length, 3);
      expect(source.length, 0);
      await buffered.flush();
      expect(sink.data.readString(), 'abc');
    });

    test('writeFrom reads fully and emits', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      final source = _ChunkedAsyncSource([
        [1, 2],
        [3, 4, 5],
      ]);
      await buffered.writeFrom(source, 5);
      expect(buffered.buffer.length, 5);
      await buffered.flush();
      expect(sink.data.readByteArray(), [1, 2, 3, 4, 5]);
    });

    test('writeFrom propagates EOF', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      final source = _ChunkedAsyncSource([
        [1, 2],
      ]);
      await expectLater(
          buffered.writeFrom(source, 3), throwsA(isA<EOFException>()));
    });

    test('writeFrom zero is no-op', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeFrom(_ChunkedAsyncSource(const []), 0);
      await buffered.flush();
      expect(sink.writeSizes, isEmpty);
    });

    test('writeAll reads all', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      final source = _ChunkedAsyncSource([
        [1, 2],
        [3, 4, 5],
      ]);
      expect(await buffered.writeAll(source), 5);
      await buffered.flush();
      expect(sink.data.readByteArray(), [1, 2, 3, 4, 5]);
    });

    test('writeAll auto emits complete segments while streaming', () async {
      final expected = [for (var i = 0; i < 9000; i++) i % 256];
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      final source = _ChunkedAsyncSource([
        for (var i = 0; i < 3000; i++)
          [expected[i * 3], expected[i * 3 + 1], expected[i * 3 + 2]],
      ]);
      expect(await buffered.writeAll(source), 9000);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 808);
      await buffered.flush();
      expect(sink.data.readByteArray(), expected);
    });

    test('writeAll exhausted', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      expect(await buffered.writeAll(_ChunkedAsyncSource(const [])), 0);
      await buffered.flush();
      expect(sink.writeSizes, isEmpty);
    });

    test('close emits buffered bytes and is idempotent', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeString('abc');
      await buffered.close();
      expect(sink.data.readString(), 'abc');
      expect(sink.closeCount, 1);
      await buffered.close();
      expect(sink.closeCount, 1);
    });

    test('flush propagates errors and close still emits', () async {
      final sink = _RecordingAsyncSink()..flushError = StateError('flush');
      final buffered = sink.buffer();
      await buffered.writeString('abc');
      await expectLater(buffered.flush(), throwsStateError);
      expect(sink.data.readString(), 'abc');
      await buffered.close();
      expect(sink.closeCount, 1);
    });

    test('closed sink rejects writes and flush', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.close();
      await expectLater(buffered.writeByte(1), throwsStateError);
      await expectLater(buffered.flush(), throwsStateError);
      await expectLater(buffered.write(Buffer(), 0), throwsStateError);
    });

    test('decimal and hex long writes', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeDecimalLong(0);
      await buffered.writeDecimalLong(-1234567890123456);
      await buffered.writeHexadecimalUnsignedLong(0x1234ABCD);
      await buffered.flush();
      expect(sink.data.readString(), '0-12345678901234561234abcd');
    });

    test('writeUtf8CodePoint', () async {
      final sink = _RecordingAsyncSink();
      final buffered = sink.buffer();
      await buffered.writeUtf8CodePoint(0x24);
      await buffered.writeUtf8CodePoint(0xA2);
      await buffered.writeUtf8CodePoint(0x20AC);
      await buffered.writeUtf8CodePoint(0x1F600);
      await buffered.flush();
      expect(sink.data.readString(), '\$¢€😀');
    });
  });
}
