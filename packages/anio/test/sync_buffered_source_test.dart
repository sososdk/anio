import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

Uint8List bytes(List<int> values) => Uint8List.fromList(values);

final class _BufferSyncSource implements Source {
  _BufferSyncSource(this.data, {this.maxChunk = 8192});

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

  @override
  void write(Buffer source, int byteCount) {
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
  }
}

BufferedSource buffered(List<int> values, {int chunk = 8192}) =>
    _BufferSyncSource(Buffer()..writeBytes(bytes(values)), maxChunk: chunk)
        .buffer();

BufferedSource bufferedUtf8(String text, {int chunk = 8192}) =>
    _BufferSyncSource(Buffer()..writeString(text), maxChunk: chunk).buffer();

void main() {
  group('BufferedSource', () {
    test('read bytes and byte arrays', () {
      final source = bufferedUtf8('abc');
      expect(source.readByte(), 0x61);
      expect(source.readByteArray(byteCount: 2), [0x62, 0x63]);
      expect(() => source.readByte(), throwsA(isA<EOFException>()));
    });

    test('readByte returns signed bytes', () {
      final source = buffered([0xAB, 0xCD]);
      expect(source.readByte(), -85);
      expect(source.readByte(), -51);
    });

    test('readByte too short throws', () {
      final source = buffered([]);
      expect(() => source.readByte(), throwsA(isA<EOFException>()));
    });

    test('readShort and endian', () {
      final source = buffered([0x12, 0x34, 0x34, 0x12]);
      expect(source.readShort(), 0x1234);
      expect(source.readShort(endian: Endian.little), 0x1234);
      expect(() => source.readShort(), throwsA(isA<EOFException>()));
    });

    test('readInt and endian', () {
      final source = buffered([0x12, 0x34, 0x56, 0x78, 0x78, 0x56, 0x34, 0x12]);
      expect(source.readInt(), 0x12345678);
      expect(source.readInt(endian: Endian.little), 0x12345678);
      expect(() => source.readInt(), throwsA(isA<EOFException>()));
    });

    test('readLong and endian', () {
      final source = buffered([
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
      expect(source.readLong(), 0x123456781234);
      expect(source.readLong(endian: Endian.little), 0x123456781234);
      expect(() => source.readLong(), throwsA(isA<EOFException>()));
    });

    test('integers split across segments', () {
      final source = buffered([0x12, 0x34, 0x56, 0x78], chunk: 1);
      expect(source.readInt(), 0x12345678);
    });

    test('exhausted and request', () {
      final source = bufferedUtf8('abc');
      expect(source.exhausted(), isFalse);
      expect(source.request(2), isTrue);
      expect(source.request(4), isFalse);
      expect(source.readString(byteCount: 3), 'abc');
      expect(source.exhausted(), isTrue);
    });

    test('require', () {
      final source = bufferedUtf8('abc');
      source.require(3);
      expect(() => source.require(4), throwsA(isA<EOFException>()));
    });

    test('readAll writes complete segments and tail', () {
      final chunks = List.generate(3000, (i) {
        final base = i * 3;
        return [base % 256, (base + 1) % 256, (base + 2) % 256];
      });
      final expected = [for (final c in chunks) ...c];
      final source = _BufferSyncSource(
        Buffer()..writeBytes(bytes(expected)),
        maxChunk: 3,
      ).buffer();
      final sink = _RecordingSyncSink();
      expect(source.readAll(sink), expected.length);
      expect(sink.writeSizes, [8192, expected.length - 8192]);
      expect(sink.data.readByteArray(), expected);
    });

    test('readAll with empty source', () {
      final sink = _RecordingSyncSink();
      expect(buffered([]).readAll(sink), 0);
      expect(sink.writeSizes, isEmpty);
    });

    test('readByteArray partial and too short', () {
      final source = bufferedUtf8('abc');
      expect(source.readByteArray(byteCount: 3), [97, 98, 99]);
      expect(() => source.readByteArray(byteCount: 1),
          throwsA(isA<EOFException>()));
      final source2 = bufferedUtf8('abc');
      expect(() => source2.readByteArray(byteCount: 4),
          throwsA(isA<EOFException>()));
    });

    test('readByteString partial and too short', () {
      final source = bufferedUtf8('abc');
      expect(source.readByteString(byteCount: 2).utf8(), 'ab');
      expect(source.readByteString().utf8(), 'c');
      expect(source.readByteString(), ByteString.empty);
      expect(() => source.readByteString(byteCount: 1),
          throwsA(isA<EOFException>()));
    });

    test('readString spanning segments and errors', () {
      final source = bufferedUtf8('hello, world', chunk: 1);
      expect(source.readString(byteCount: 5), 'hello');
      expect(source.readString(), ', world');
      expect(
          () => source.readString(byteCount: 1), throwsA(isA<EOFException>()));
    });

    test('readString with encoding', () {
      final source = bufferedUtf8('abc');
      expect(source.readString(encoding: ascii, byteCount: 3), 'abc');
      expect(source.readString(encoding: ascii), '');
    });

    test('readInto offset and count', () {
      final source = bufferedUtf8('abcdef');
      final target = Uint8List(10);
      expect(source.readInto(target, offset: 2, byteCount: 3), 3);
      expect(target.sublist(2, 5), [97, 98, 99]);
      expect(source.readInto(target, offset: 5), 3);
      expect(source.readInto(target), -1);
      expect(source.readInto(target, offset: 0, byteCount: 0), 0);
    });

    test('readFully and readFullyInto', () {
      final source = bufferedUtf8('abc');
      final sink = Buffer();
      source.readFully(sink, 2);
      expect(sink.readString(), 'ab');
      expect(() => source.readFully(sink, 2), throwsA(isA<EOFException>()));
      expect(sink.readString(), 'c');

      final source2 = bufferedUtf8('abc');
      final target = Uint8List(4);
      expect(() => source2.readFullyInto(target), throwsA(isA<EOFException>()));
      expect(target.sublist(0, 3), [97, 98, 99]);
    });

    test('skip and insufficient data', () {
      final source = bufferedUtf8('abcdef');
      source.skip(2);
      expect(source.readString(), 'cdef');
      expect(() => source.skip(1), throwsA(isA<EOFException>()));
    });

    test('indexOf and bounds', () {
      final source = bufferedUtf8('abcabc');
      expect(source.indexOf(0x62), 1);
      expect(source.indexOf(0x62, fromIndex: 2), 4);
      expect(source.indexOf(0x62, fromIndex: 1, toIndex: 2), 1);
      expect(source.indexOf(0x62, fromIndex: 1, toIndex: 1), -1);
      expect(() => source.indexOf(0x62, fromIndex: -1), throwsRangeError);
      expect(() => source.indexOf(0x62, fromIndex: 3, toIndex: 2),
          throwsRangeError);
    });

    test('indexOfBytes across segment boundaries', () {
      final source = bufferedUtf8('abcdefghij', chunk: 2);
      expect(source.indexOfBytes(ByteString.encodeUtf8('ef')), 4);
      expect(source.indexOfBytes(ByteString.encodeUtf8('ij')), 8);
      expect(source.indexOfBytes(ByteString.encodeUtf8('z')), -1);
      expect(() => source.indexOfBytes(ByteString.empty), throwsArgumentError);
    });

    test('indexOfElement', () {
      final source = bufferedUtf8('abc\ndef', chunk: 2);
      expect(source.indexOfElement(ByteString.encodeUtf8('\r\n')), 3);
      expect(source.indexOfElement(ByteString.encodeUtf8('cb')), 1);
      expect(source.indexOfElement(ByteString.empty), -1);
      expect(source.indexOfElement(ByteString.encodeUtf8('z')), -1);
    });

    test('rangeEquals', () {
      final source = bufferedUtf8('abcdef');
      expect(
          source.rangeEquals(1, ByteString.encodeUtf8('bcd'),
              bytesOffset: 0, byteCount: 3),
          isTrue);
      expect(
          source.rangeEquals(0, ByteString.encodeUtf8('z'),
              bytesOffset: 0, byteCount: 1),
          isFalse);
      expect(
          source.rangeEquals(0, ByteString.encodeUtf8(''),
              bytesOffset: 0, byteCount: 0),
          isTrue);
    });

    test('readUtf8Line', () {
      final source = bufferedUtf8('a\nb\r\nc', chunk: 1);
      expect(source.readUtf8Line(), 'a');
      expect(source.readUtf8Line(), 'b');
      expect(source.readUtf8Line(), 'c');
      expect(source.readUtf8Line(), isNull);
    });

    test('readUtf8LineStrict', () {
      final source = bufferedUtf8('a\nb');
      expect(source.readUtf8LineStrict(), 'a');
      expect(() => source.readUtf8LineStrict(), throwsA(isA<EOFException>()));
      final source2 = bufferedUtf8('\n');
      expect(source2.readUtf8LineStrict(), '');
      final source3 = bufferedUtf8('abcdef');
      expect(() => source3.readUtf8LineStrict(limit: 3),
          throwsA(isA<EOFException>()));
      expect(source3.readString(byteCount: 3), 'abc');
    });

    test('readUtf8LineStrict limit with CRLF', () {
      final source = bufferedUtf8('abc\r\ndef\n');
      expect(source.readUtf8LineStrict(limit: 3), 'abc');
      expect(source.readUtf8LineStrict(limit: 3), 'def');
    });

    test('readUtf8LineStrict non-positive limit', () {
      final source = bufferedUtf8('abc');
      expect(() => source.readUtf8LineStrict(limit: -1), throwsRangeError);
      expect(() => source.readUtf8LineStrict(limit: 0),
          throwsA(isA<EOFException>()));
    });

    test('readUtf8CodePoint', () {
      final source = bufferedUtf8('€😀a');
      expect(source.readUtf8CodePoint(), 0x20AC);
      expect(source.readUtf8CodePoint(), 0x1F600);
      expect(source.readUtf8CodePoint(), 0x61);
      expect(() => source.readUtf8CodePoint(), throwsA(isA<EOFException>()));
    });

    test('readDecimalLong', () {
      final source = bufferedUtf8('1234567890abc');
      expect(source.readDecimalLong(), 1234567890);
      expect(source.readString(), 'abc');
      final source2 = bufferedUtf8('-1234567890123456');
      expect(source2.readDecimalLong(), -1234567890123456);
      expect(() => bufferedUtf8('x').readDecimalLong(), throwsFormatException);
      expect(
          () => buffered([]).readDecimalLong(), throwsA(isA<EOFException>()));
    });

    test('readHexadecimalUnsignedLong', () {
      final source = bufferedUtf8('1234abcdxyz');
      expect(source.readHexadecimalUnsignedLong(), 0x1234ABCD);
      expect(source.readString(), 'xyz');
      expect(() => bufferedUtf8('x').readHexadecimalUnsignedLong(),
          throwsFormatException);
      expect(() => buffered([]).readHexadecimalUnsignedLong(),
          throwsA(isA<EOFException>()));
    });

    test('peek does not consume and becomes invalid', () {
      final source = bufferedUtf8('abc', chunk: 1);
      final peek = source.peek();
      expect(peek.readString(byteCount: 3), 'abc');
      expect(source.readString(byteCount: 3), 'abc');
      expect(() => peek.readByte(), throwsA(isA<StateError>()));
    });

    test('close makes source invalid', () {
      final source = bufferedUtf8('abc');
      source.close();
      expect(() => source.readByte(), throwsA(isA<StateError>()));
    });

    test('source returning zero throws state error', () {
      final source = _ZeroSource().buffer();
      expect(() => source.readByte(), throwsA(isA<StateError>()));
    });

    test('readAll batches complete segments', () {
      final chunks = List.generate(3000, (i) {
        final base = i * 3;
        return [base % 256, (base + 1) % 256, (base + 2) % 256];
      });
      final expected = [for (final c in chunks) ...c];
      final raw = _BufferSyncSource(
        Buffer()..writeBytes(bytes(expected)),
        maxChunk: 3,
      );
      final sink = _RecordingSyncSink();
      expect(raw.readAll(sink), expected.length);
      expect(sink.writeSizes, [8192, expected.length - 8192]);
      expect(sink.data.readByteArray(), expected);
    });

    test('read returns -1 on exhausted source', () {
      final source = buffered([]);
      final sink = Buffer();
      expect(source.read(sink, 1), -1);
      expect(source.read(sink, 0), 0);
      expect(sink.length, 0);
    });

    test('indexOfBytes at segment boundary and no wrap-around', () {
      final text = '${'a' * 8191}bc';
      final source = bufferedUtf8(text, chunk: 1);
      expect(source.indexOfBytes(ByteString.encodeUtf8('bc')), 8191);
      final source2 = bufferedUtf8('ab', chunk: 1);
      expect(source2.indexOfBytes(ByteString.encodeUtf8('ba')), -1);
    });

    test('indexOfElement with fromIndex', () {
      final source = bufferedUtf8('aaa', chunk: 1);
      expect(source.indexOfElement(ByteString.encodeUtf8('a')), 0);
      expect(
          source.indexOfElement(ByteString.encodeUtf8('a'), fromIndex: 1), 1);
      expect(
          source.indexOfElement(ByteString.encodeUtf8('a'), fromIndex: 2), 2);
    });

    test('request and require across segments', () {
      final source = bufferedUtf8('a${'b' * 8192}c', chunk: 8192);
      expect(source.request(8194), isTrue);
      expect(source.request(8195), isFalse);
      source.require(8194);
      expect(source.readString(byteCount: 8194), 'a${'b' * 8192}c');
      expect(() => source.require(1), throwsA(isA<EOFException>()));
    });

    test('readInto with not enough bytes', () {
      final source = bufferedUtf8('abc');
      final target = Uint8List(5);
      expect(source.readInto(target, offset: 0, byteCount: 5), 3);
      expect(target.sublist(0, 3), [97, 98, 99]);
      expect(source.readInto(target, offset: 3, byteCount: 2), -1);
    });

    test('readString partial and entire', () {
      final source = bufferedUtf8('abcdef', chunk: 1);
      expect(source.readString(byteCount: 2), 'ab');
      expect(source.readString(), 'cdef');
      expect(source.readString(), '');
    });

    test('peek multiple and large', () {
      final data = 'abcdef${'g' * (8192 * 2)}hij';
      final source = bufferedUtf8(data, chunk: 8192);
      expect(source.readString(byteCount: 3), 'abc');
      final peek1 = source.peek();
      final peek2 = source.peek();
      expect(peek1.readString(byteCount: 3), 'def');
      expect(peek2.readString(byteCount: 3), 'def');
      peek2.skip(8192 * 2);
      expect(peek2.readString(byteCount: 3), 'hij');
      expect(peek2.request(1), isFalse);
      expect(peek1.readString(byteCount: 3), 'ggg');
      expect(source.readString(byteCount: 3), 'def');
    });

    test('peek invalid message', () {
      final source = bufferedUtf8('abcdefghi');
      expect(source.readString(byteCount: 3), 'abc');
      final peek = source.peek();
      expect(peek.readString(byteCount: 3), 'def');
      expect(source.readString(byteCount: 3), 'def');
      try {
        peek.readString();
        fail('expected state error');
      } on StateError catch (e) {
        expect(e.message,
            'Peek source is invalid because upstream source was used');
      }
    });
  });
}

final class _ZeroSource implements Source {
  @override
  int read(Buffer sink, int byteCount) => 0;

  @override
  void close() {}
}
