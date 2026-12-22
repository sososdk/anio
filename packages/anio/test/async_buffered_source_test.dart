import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

Uint8List bytes(List<int> values) => Uint8List.fromList(values);

final class _ChunkedAsyncSource implements AsyncSource {
  _ChunkedAsyncSource(this.chunks, {this.maxChunk = 8192});

  final List<List<int>> chunks;
  final int maxChunk;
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
    final take = byteCount < maxChunk ? byteCount : maxChunk;
    final available = chunk.length - offset;
    final count = take < available ? take : available;
    sink.writeBytes(
      Uint8List.fromList(chunk.sublist(offset, offset + count)),
    );
    offset += count;
    return count;
  }

  @override
  Future<void> close() async {}
}

final class _RecordingAsyncSink implements AsyncSink {
  final Buffer data = Buffer();
  final List<int> writeSizes = <int>[];
  int flushCount = 0;
  int closeCount = 0;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    writeSizes.add(byteCount);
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

AsyncBufferedSource asyncBuffered(List<int> values, {int maxChunk = 8192}) =>
    _ChunkedAsyncSource([values], maxChunk: maxChunk).buffer();

AsyncBufferedSource asyncBufferedUtf8(String text, {int maxChunk = 8192}) =>
    _ChunkedAsyncSource([
      utf8.encode(text),
    ], maxChunk: maxChunk)
        .buffer();

void main() {
  group('AsyncBufferedSource', () {
    test('read bytes and arrays', () async {
      final source = asyncBufferedUtf8('abc');
      expect(await source.readByte(), 0x61);
      expect(await source.readByteArray(byteCount: 2), [0x62, 0x63]);
      await expectLater(source.readByte(), throwsA(isA<EOFException>()));
    });

    test('readByte returns signed bytes', () async {
      final source = asyncBuffered([0xAB, 0xCD]);
      expect(await source.readByte(), -85);
      expect(await source.readByte(), -51);
    });

    test('read integers with endian and segments', () async {
      final source = asyncBuffered([
        0x12,
        0x34,
        0x56,
        0x78,
        0x78,
        0x56,
        0x34,
        0x12,
      ], maxChunk: 1);
      expect(await source.readInt(), 0x12345678);
      expect(await source.readInt(endian: Endian.little), 0x12345678);
      await expectLater(source.readInt(), throwsA(isA<EOFException>()));
    });

    test('readLong with endian', () async {
      final source = asyncBuffered([
        0x00,
        0x00,
        0x12,
        0x34,
        0x56,
        0x78,
        0x12,
        0x34,
        0x34,
        0x12,
        0x78,
        0x56,
        0x34,
        0x12,
        0x00,
        0x00,
      ]);
      expect(await source.readLong(), 0x123456781234);
      expect(await source.readLong(endian: Endian.little), 0x123456781234);
    });

    test('exhausted, request and require', () async {
      final source = asyncBufferedUtf8('abc');
      expect(await source.exhausted(), isFalse);
      expect(await source.request(2), isTrue);
      expect(await source.request(4), isFalse);
      await source.require(3);
      await expectLater(source.require(4), throwsA(isA<EOFException>()));
      expect(await source.readString(byteCount: 3), 'abc');
      expect(await source.exhausted(), isTrue);
    });

    test('readAll writes complete segments and tail', () async {
      final expected = [for (var i = 0; i < 9000; i++) i % 256];
      final source = _ChunkedAsyncSource([
        for (var i = 0; i < 3000; i++)
          [expected[i * 3], expected[i * 3 + 1], expected[i * 3 + 2]],
      ], maxChunk: 3)
          .buffer();
      final sink = _RecordingAsyncSink();
      expect(await source.readAll(sink), 9000);
      expect(sink.writeSizes, [8192, 808]);
      expect(sink.data.readByteArray(), expected);
    });

    test('readAll exhausted', () async {
      final sink = _RecordingAsyncSink();
      expect(await asyncBuffered([]).readAll(sink), 0);
      expect(sink.writeSizes, isEmpty);
    });

    test('readByteString and readString', () async {
      final source = asyncBufferedUtf8('hello, world', maxChunk: 1);
      expect(await source.readByteString(byteCount: 5),
          ByteString.encodeUtf8('hello'));
      expect(await source.readString(), ', world');
      await expectLater(
          source.readString(byteCount: 1), throwsA(isA<EOFException>()));
    });

    test('readString', () async {
      final source = asyncBufferedUtf8('abc');
      expect(await source.readString(encoding: ascii, byteCount: 3), 'abc');
      expect(await source.readString(encoding: ascii), '');
    });

    test('readInto and readFully', () async {
      final source = asyncBufferedUtf8('abcdef');
      final target = Uint8List(10);
      expect(await source.readInto(target, offset: 2, byteCount: 3), 3);
      expect(target.sublist(2, 5), [97, 98, 99]);
      expect(await source.readInto(target, offset: 5), 3);
      expect(await source.readInto(target), -1);
      expect(await source.readInto(target, byteCount: 0), 0);

      final source2 = asyncBufferedUtf8('abc');
      final sink = Buffer();
      await source2.readFully(sink, 2);
      expect(sink.readString(), 'ab');
      await expectLater(
          source2.readFully(sink, 2), throwsA(isA<EOFException>()));
      expect(sink.readString(), 'c');

      final source3 = asyncBufferedUtf8('abc');
      final bytesTarget = Uint8List(4);
      await expectLater(
          source3.readFullyInto(bytesTarget), throwsA(isA<EOFException>()));
      expect(bytesTarget.sublist(0, 3), [97, 98, 99]);
    });

    test('skip and insufficient data', () async {
      final source = asyncBufferedUtf8('abcdef');
      await source.skip(2);
      expect(await source.readString(), 'cdef');
      await expectLater(source.skip(1), throwsA(isA<EOFException>()));
    });

    test('indexOf and bounds', () async {
      final source = asyncBufferedUtf8('abcabc');
      expect(await source.indexOf(0x62), 1);
      expect(await source.indexOf(0x62, fromIndex: 2), 4);
      expect(await source.indexOf(0x62, fromIndex: 1, toIndex: 2), 1);
      await expectLater(source.indexOf(0x62, fromIndex: -1), throwsRangeError);
      await expectLater(
          source.indexOf(0x62, fromIndex: 3, toIndex: 2), throwsRangeError);
    });

    test('indexOfBytes and indexOfElement', () async {
      final source = asyncBufferedUtf8('abc\ndef', maxChunk: 2);
      expect(await source.indexOfBytes(ByteString.encodeUtf8('ef')), 5);
      expect(await source.indexOfElement(ByteString.encodeUtf8('\r\n')), 3);
      expect(await source.indexOfElement(ByteString.encodeUtf8('cb')), 1);
      expect(await source.indexOfElement(ByteString.empty), -1);
      await expectLater(
          source.indexOfBytes(ByteString.empty), throwsArgumentError);
    });

    test('rangeEquals', () async {
      final source = asyncBufferedUtf8('abcdef');
      expect(
          await source.rangeEquals(1, ByteString.encodeUtf8('bcd'),
              bytesOffset: 0, byteCount: 3),
          isTrue);
      expect(
          await source.rangeEquals(0, ByteString.encodeUtf8('z'),
              bytesOffset: 0, byteCount: 1),
          isFalse);
    });

    test('readUtf8Line and strict', () async {
      final source = asyncBufferedUtf8('a\nb\r\nc', maxChunk: 1);
      expect(await source.readUtf8Line(), 'a');
      expect(await source.readUtf8Line(), 'b');
      expect(await source.readUtf8Line(), 'c');
      expect(await source.readUtf8Line(), isNull);

      final strict = asyncBufferedUtf8('a\nb');
      expect(await strict.readUtf8LineStrict(), 'a');
      await expectLater(
          strict.readUtf8LineStrict(), throwsA(isA<EOFException>()));
      final limited = asyncBufferedUtf8('abcdef');
      await expectLater(
          limited.readUtf8LineStrict(limit: 3), throwsA(isA<EOFException>()));
      expect(await limited.readString(byteCount: 3), 'abc');
    });

    test('readUtf8CodePoint', () async {
      final source = asyncBufferedUtf8('€😀a');
      expect(await source.readUtf8CodePoint(), 0x20AC);
      expect(await source.readUtf8CodePoint(), 0x1F600);
      expect(await source.readUtf8CodePoint(), 0x61);
      await expectLater(
          source.readUtf8CodePoint(), throwsA(isA<EOFException>()));
    });

    test('readDecimalLong and hex', () async {
      final source = asyncBufferedUtf8('1234567890abc');
      expect(await source.readDecimalLong(), 1234567890);
      expect(await source.readString(), 'abc');
      final hexSource = asyncBufferedUtf8('1234abcdxyz');
      expect(await hexSource.readHexadecimalUnsignedLong(), 0x1234ABCD);
      expect(await hexSource.readString(), 'xyz');
    });

    test('peek does not consume and becomes invalid', () async {
      final source = asyncBufferedUtf8('abc', maxChunk: 1);
      final peek = source.peek();
      expect(await peek.readString(byteCount: 3), 'abc');
      expect(await source.readString(byteCount: 3), 'abc');
      await expectLater(peek.readByte(), throwsA(isA<StateError>()));
    });

    test('closed source throws', () async {
      final source = asyncBufferedUtf8('abc');
      await source.close();
      await expectLater(source.readByte(), throwsA(isA<StateError>()));
    });

    test('source returning zero throws', () async {
      final source = _ZeroAsyncSource().buffer();
      await expectLater(source.readByte(), throwsA(isA<StateError>()));
    });

    test('readAll collects into buffer', () async {
      final source = asyncBufferedUtf8('abc', maxChunk: 1);
      final sink = _RecordingAsyncSink();
      expect(await source.readAll(sink), 3);
      expect(sink.data.readString(), 'abc');
    });

    test('readUtf8LineStrict handles CRLF across chunks and limits', () async {
      final source = asyncBufferedUtf8('abc\r\ndef\n', maxChunk: 1);
      expect(await source.readUtf8LineStrict(limit: 3), 'abc');
      expect(await source.readUtf8LineStrict(limit: 3), 'def');
    });

    test('readUtf8CodePoint handles malformed and truncated input', () async {
      final truncated = asyncBuffered([0xDF], maxChunk: 1);
      await expectLater(
        truncated.readUtf8CodePoint(),
        throwsA(isA<EOFException>()),
      );
      final malformed = asyncBuffered([0xBF, 0x61], maxChunk: 1);
      expect(await malformed.readUtf8CodePoint(), 0xFFFD);
      expect(await malformed.readUtf8CodePoint(), 0x61);
    });

    test('indexOfBytes and rangeEquals across segments', () async {
      final source = asyncBufferedUtf8('abcdefghij', maxChunk: 2);
      expect(await source.indexOfBytes(ByteString.encodeUtf8('ef')), 4);
      expect(await source.indexOfBytes(ByteString.encodeUtf8('ij')), 8);
      expect(await source.indexOfBytes(ByteString.encodeUtf8('z')), -1);
      expect(
        await source.rangeEquals(
          1,
          ByteString.encodeUtf8('xbcd'),
          bytesOffset: 1,
          byteCount: 3,
        ),
        isTrue,
      );
      expect(
        await source.rangeEquals(
          0,
          ByteString.encodeUtf8('abc'),
          bytesOffset: 1,
        ),
        isFalse,
      );
    });

    test('peek multiple and large', () async {
      final data = 'abcdef${'g' * (8192 * 2)}hij';
      final source = asyncBufferedUtf8(data, maxChunk: 8192);
      expect(await source.readString(byteCount: 3), 'abc');
      final peek1 = source.peek();
      final peek2 = source.peek();
      expect(await peek1.readString(byteCount: 3), 'def');
      expect(await peek2.readString(byteCount: 3), 'def');
      await peek2.skip(8192 * 2);
      expect(await peek2.readString(byteCount: 3), 'hij');
      expect(await peek2.request(1), isFalse);
      expect(await peek1.readString(byteCount: 3), 'ggg');
      expect(await source.readString(byteCount: 3), 'def');
    });

    test('long decimal and hex values across segments', () async {
      final value = '${'0' * (8192 + 1)}1';
      final source = asyncBufferedUtf8(value);
      expect(await source.readDecimalLong(), 1);

      final hexSource = asyncBufferedUtf8(
        '${'a' * (8192 - 8)}FFFFFFFFFFFFFFFF',
      );
      await hexSource.skip(8192 - 8);
      expect(await hexSource.readHexadecimalUnsignedLong(), -1);
    });
  });
}

final class _ZeroAsyncSource implements AsyncSource {
  @override
  Future<int> read(Buffer sink, int byteCount) async => 0;

  @override
  Future<void> close() async {}
}
