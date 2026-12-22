import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

Uint8List bytes(List<int> values) => Uint8List.fromList(values);

final class _RecordingSyncSink implements Sink {
  final Buffer data = Buffer();
  final List<int> writeSizes = <int>[];
  int flushCount = 0;
  int closeCount = 0;
  Object? flushError;
  Object? closeError;

  @override
  void write(Buffer source, int byteCount) {
    writeSizes.add(byteCount);
    data.write(source, byteCount);
  }

  @override
  void flush() {
    flushCount++;
    if (flushError != null) throw flushError!;
  }

  @override
  void close() {
    closeCount++;
    if (closeError != null) throw closeError!;
  }
}

final class _ChunkedSyncSource implements Source {
  _ChunkedSyncSource(this.chunks);

  final List<List<int>> chunks;
  int index = 0;
  int offset = 0;

  @override
  int read(Buffer sink, int byteCount) {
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
  void close() {}
}

void main() {
  group('BufferedSink', () {
    test('writeNothing', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.flush();
      buffered.emit();
      buffered.emitCompleteSegments();
      expect(sink.writeSizes, isEmpty);
      expect(sink.flushCount, 1);
    });

    test('writeBytes', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeBytes(bytes([1, 2, 3]));
      expect(sink.data.length, 0);
      buffered.emit();
      expect(sink.data.readByteArray(), [1, 2, 3]);
    });

    test('writeByteString with offset', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      final value = ByteString.encodeUtf8('abcdef');
      buffered.writeByteString(value, offset: 2, byteCount: 3);
      buffered.flush();
      expect(sink.data.readString(), 'cde');
    });

    test('writeSegmentedByteString', () {
      final data = Uint8List.fromList(
        List<int>.generate(10000, (i) => i % 256),
      );
      final source = Buffer()..writeBytes(data);
      final value = source.readByteString();
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeByteString(value);
      buffered.flush();
      expect(sink.data.readByteArray(), data);
    });

    test('writeSegmentedByteString with offset', () {
      final data = Uint8List.fromList(
        List<int>.generate(10000, (i) => i % 256),
      );
      final source = Buffer()..writeBytes(data);
      final value = source.readByteString();
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeByteString(value, offset: 100, byteCount: 200);
      buffered.flush();
      expect(sink.data.readByteArray(), data.sublist(100, 300));
    });

    test('writeShort, Int, Long with endian', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered
        ..writeShort(0x1234)
        ..writeShort(0x1234, endian: Endian.little)
        ..writeInt(0x12345678)
        ..writeInt(0x12345678, endian: Endian.little)
        ..writeLong(0x12345678)
        ..writeLong(0x12345678, endian: Endian.little)
        ..flush();
      final data = sink.data;
      expect(data.readShort(), 0x1234);
      expect(data.readShort(endian: Endian.little), 0x1234);
      expect(data.readInt(), 0x12345678);
      expect(data.readInt(endian: Endian.little), 0x12345678);
      expect(data.readLong(), 0x12345678);
      expect(data.readLong(endian: Endian.little), 0x12345678);
    });

    test('emit complete segments when buffer reaches segment size', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeString('a' * 8191);
      expect(sink.data.length, 0);
      buffered.writeByte(0x62);
      expect(sink.data.length, 8192);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 0);
      buffered.writeString('c');
      expect(sink.data.length, 8192);
      buffered.emit();
      expect(sink.data.length, 8193);
      expect(sink.data.readString(), '${'a' * 8191}bc');
    });

    test('does not emit before reaching a complete segment', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeString('a' * 8191);
      expect(sink.writeSizes, isEmpty);
      expect(buffered.buffer.length, 8191);
      buffered.flush();
      expect(sink.writeSizes, [8191]);
      expect(buffered.buffer.length, 0);
    });

    test('write from buffer auto emits complete segments', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      final source = Buffer()..writeString('a' * 8200);
      buffered.write(source, 8200);
      expect(source.length, 0);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 8);
      buffered.flush();
      expect(sink.data.length, 8200);
      expect(buffered.buffer.length, 0);
    });

    test('auto emits multiple complete segments', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeString('a' * (8192 * 4 - 1));
      expect(sink.writeSizes, [8192 * 3]);
      expect(sink.data.length, 8192 * 3);
      expect(buffered.buffer.length, 8191);
      buffered.flush();
      expect(sink.data.length, 8192 * 4 - 1);
      expect(buffered.buffer.length, 0);
    });

    test('writeString and substring', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeString('Hello, World!', start: 7, end: 12);
      buffered.writeString('!');
      buffered.flush();
      expect(sink.data.readString(), 'World!');
    });

    test('writeString with encoding and substring', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeString('abcdef', encoding: ascii, start: 1, end: 4);
      buffered.flush();
      expect(sink.data.readString(), 'bcd');
    });

    test('writeFrom reads fully and emits', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      final source = _ChunkedSyncSource([
        [1, 2],
        [3, 4, 5],
      ]);
      buffered.writeFrom(source, 5);
      buffered.flush();
      expect(sink.data.readByteArray(), [1, 2, 3, 4, 5]);
    });

    test('writeFrom propagates EOF', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      final source = _ChunkedSyncSource([
        [1, 2],
      ]);
      expect(() => buffered.writeFrom(source, 3), throwsA(isA<EOFException>()));
    });

    test('writeFrom with zero is no-op', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeFrom(_ChunkedSyncSource(const []), 0);
      buffered.flush();
      expect(sink.writeSizes, isEmpty);
    });

    test('writeAll reads all', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      final source = _ChunkedSyncSource([
        [1, 2],
        [3, 4, 5],
      ]);
      expect(buffered.writeAll(source), 5);
      buffered.flush();
      expect(sink.data.readByteArray(), [1, 2, 3, 4, 5]);
    });

    test('writeAll exhausted source', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      expect(buffered.writeAll(_ChunkedSyncSource(const [])), 0);
      buffered.flush();
      expect(sink.writeSizes, isEmpty);
    });

    test('close emits buffered bytes', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeString('abc');
      buffered.close();
      expect(sink.data.readString(), 'abc');
      expect(sink.closeCount, 1);
      buffered.close();
      expect(sink.closeCount, 1);
    });

    test('flush emits and flushes', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeString('abc');
      buffered.flush();
      expect(sink.data.readString(), 'abc');
      expect(sink.flushCount, 1);
    });

    test('close propagates write and close errors', () {
      final sink = _RecordingSyncSink()..closeError = StateError('close');
      final buffered = sink.buffer();
      buffered.writeString('abc');
      expect(() => buffered.close(), throwsStateError);
      expect(sink.data.readString(), 'abc');
      expect(sink.closeCount, 1);
    });

    test('writeDecimalLong and writeHexadecimalUnsignedLong', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeDecimalLong(0);
      buffered.writeDecimalLong(-1234567890123456);
      buffered.writeHexadecimalUnsignedLong(0x1234ABCD);
      buffered.flush();
      expect(sink.data.readString(), '0-12345678901234561234abcd');
    });

    test('writeUtf8CodePoint', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered
        ..writeUtf8CodePoint(0x24)
        ..writeUtf8CodePoint(0xA2)
        ..writeUtf8CodePoint(0x20AC)
        ..writeUtf8CodePoint(0x1F600)
        ..flush();
      expect(sink.data.readString(), '\$¢€😀');
    });

    test('Buffer itself is a buffered sink', () {
      final buffer = Buffer();
      buffer
        ..writeByte(1)
        ..writeShort(2)
        ..writeInt(3)
        ..writeString('x')
        ..emit()
        ..flush();
      expect(buffer.readByte(), 1);
      expect(buffer.readShort(), 2);
      expect(buffer.readInt(), 3);
      expect(buffer.readString(), 'x');
    });

    test('writeByte truncates to 8 bits', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered.writeByte(0x1FF);
      buffered.flush();
      expect(sink.data.readByte(), -1);
    });

    test('writeString rejects invalid bounds', () {
      final buffered = _RecordingSyncSink().buffer();
      expect(() => buffered.writeString('abc', start: -1), throwsRangeError);
      expect(() => buffered.writeString('abc', start: 2, end: 1),
          throwsRangeError);
      expect(() => buffered.writeString('abc', end: 4), throwsRangeError);
    });

    test('write integer at segment boundary', () {
      final sink = _RecordingSyncSink();
      final buffered = sink.buffer();
      buffered
        ..writeString('a' * (8192 - 4))
        ..writeInt(0x12345678);
      expect(sink.data.length, 8192);
      expect(sink.writeSizes, [8192]);
      expect(buffered.buffer.length, 0);
      sink.data.skip(8192 - 4);
      expect(sink.data.readInt(), 0x12345678);

      final sink2 = _RecordingSyncSink();
      final buffered2 = sink2.buffer();
      buffered2
        ..writeString('a' * (8192 - 2))
        ..writeInt(0x12345678);
      expect(sink2.data.length, 8190);
      expect(sink2.writeSizes, [8190]);
      expect(buffered2.buffer.length, 4);
      expect(sink2.data.readString(), 'a' * (8192 - 2));
      expect(buffered2.buffer.readByteArray(), [0x12, 0x34, 0x56, 0x78]);
    });
  });
}
