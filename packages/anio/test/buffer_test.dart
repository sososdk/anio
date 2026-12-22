import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

Uint8List bytes(List<int> values) => Uint8List.fromList(values);

void main() {
  group('Buffer', () {
    test('read and write UTF-8', () {
      final buffer = Buffer();
      buffer.writeString('ab');
      expect(buffer.length, 2);
      buffer.writeString('cdef');
      expect(buffer.length, 6);
      expect(buffer.readString(byteCount: 4), 'abcd');
      expect(buffer.length, 2);
      expect(buffer.readString(byteCount: 2), 'ef');
      expect(buffer.length, 0);
      expect(
          () => buffer.readString(byteCount: 1), throwsA(isA<EOFException>()));
    });

    test('toString matches ByteString', () {
      expect(Buffer().toString(), '[size=0]');
      expect((Buffer()..writeString('a\r\nb\nc\rd\\e')).toString(),
          '[text=a\\r\\nb\\nc\\rd\\\\e]');
      expect((Buffer()..writeString('Tyrannosaur')).toString(),
          '[text=Tyrannosaur]');
      expect(
          (Buffer()
                ..writeByteString(
                    ByteString.decodeHex('74c999cb8872616ec999cb8c73c3b472')))
              .toString(),
          '[text=təˈranəˌsôr]');
      expect((Buffer()..writeBytes(bytes(List.filled(64, 0)))).toString(),
          '[hex=${'00' * 64}]');
    });

    test('multiple segment buffers', () {
      final buffer = Buffer();
      buffer.writeString('a' * 1000);
      buffer.writeString('b' * 2500);
      buffer.writeString('c' * 5000);
      buffer.writeString('d' * 10000);
      buffer.writeString('e' * 25000);
      buffer.writeString('f' * 50000);

      expect(buffer.readString(byteCount: 999), 'a' * 999);
      expect(buffer.readString(byteCount: 2502), 'a${'b' * 2500}c');
      expect(buffer.readString(byteCount: 4998), 'c' * 4998);
      expect(buffer.readString(byteCount: 10002), 'c${'d' * 10000}e');
      expect(buffer.readString(byteCount: 24998), 'e' * 24998);
      expect(buffer.readString(byteCount: 50001), 'e${'f' * 50000}');
      expect(buffer.length, 0);
    });

    test('write and read across segments', () {
      final sink = Buffer()..writeString('a' * 10);
      final source = Buffer()..writeString('b' * 15);
      expect(source.read(sink, 10), 10);
      expect(sink.length, 20);
      expect(source.length, 5);
      expect(sink.readString(byteCount: 20), '${'a' * 10}${'b' * 10}');
    });

    test('read fewer than requested', () {
      final sink = Buffer()..writeString('a' * 10);
      final source = Buffer()..writeString('b' * 20);
      expect(source.read(sink, 25), 20);
      expect(sink.length, 30);
      expect(source.length, 0);
      expect(sink.readString(), '${'a' * 10}${'b' * 20}');
    });

    test('read returns -1 when empty', () {
      final source = Buffer();
      final sink = Buffer();
      expect(source.read(sink, 1), -1);
      expect(source.read(sink, 0), 0);
      expect(() => source.read(sink, -1), throwsRangeError);
    });

    test('write rejects self', () {
      final buffer = Buffer()..writeString('abc');
      expect(() => buffer.write(buffer, 1), throwsArgumentError);
    });

    test('indexOf with offset', () {
      final buffer = Buffer();
      final half = 4096;
      buffer.writeString('a' * half);
      buffer.writeString('b' * half);
      buffer.writeString('c' * half);
      buffer.writeString('d' * half);
      expect(buffer.indexOf(0x61), 0);
      expect(buffer.indexOf(0x61, fromIndex: half - 1), half - 1);
      expect(buffer.indexOf(0x62, fromIndex: half - 1), half);
      expect(buffer.indexOf(0x63, fromIndex: half - 1), half * 2);
      expect(buffer.indexOf(0x64, fromIndex: half - 1), half * 3);
      expect(buffer.indexOf(0x64, fromIndex: half * 2), half * 3);
      expect(buffer.indexOf(0x64, fromIndex: half * 3), half * 3);
      expect(buffer.indexOf(0x64, fromIndex: half * 4 - 1), half * 4 - 1);
    });

    test('operator [] does not consume', () {
      final buffer = Buffer();
      buffer.writeString('a');
      buffer.writeString('b' * 8192);
      buffer.writeString('c');
      expect(buffer[0], 0x61);
      expect(buffer[0], 0x61);
      expect(buffer[buffer.length - 1], 0x63);
      expect(buffer[buffer.length - 2], 0x62);
      expect(buffer[buffer.length - 3], 0x62);
      expect(() => Buffer()[0], throwsRangeError);
    });

    test('operator [] returns unsigned bytes while readByte is signed', () {
      final buffer = Buffer()..writeByte(0xAB);
      expect(buffer[0], 0xAB);
      expect(buffer.readByte(), -85);
    });

    test('write prefix to empty buffer', () {
      final sink = Buffer();
      final source = Buffer()..writeString('abcd');
      sink.write(source, 2);
      expect(sink.readString(byteCount: 2), 'ab');
    });

    test('equality and hashCode', () {
      final a = Buffer();
      final b = Buffer();
      expect(a, b);
      expect(a.hashCode, b.hashCode);

      final dog = Buffer()..writeString('dog');
      final hotdog = Buffer()..writeString('hotdog');
      expect(dog, isNot(hotdog));
      hotdog.readString(byteCount: 3);
      expect(dog, hotdog);
      expect(dog.hashCode, hotdog.hashCode);
    });

    test('equality spanning segments', () {
      final data = Uint8List(1024 * 1024);
      for (var i = 0; i < data.length; i++) {
        data[i] = (i * 31 + 7) & 0xFF;
      }
      final a = Buffer()..writeBytes(data);
      final b = Buffer()..writeBytes(Uint8List.fromList(data));
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      data[data.length ~/ 2] = (data[data.length ~/ 2] + 1) & 0xFF;
      final c = Buffer()..writeBytes(data);
      expect(a, isNot(c));
    });

    test('readAll writes all buffered bytes', () {
      final source = Buffer()
        ..writeString('a' * 8192)
        ..writeString('b' * 8192)
        ..writeString('c' * 8192);
      final sink = Buffer();
      expect(source.readAll(sink), 8192 * 3);
      expect(source.length, 0);
      expect(sink.readString(), '${'a' * 8192}${'b' * 8192}${'c' * 8192}');
    });

    test('writeAll multiple segments', () {
      final source = Buffer()..writeString('a' * (8192 * 3));
      final sink = Buffer();
      expect(sink.writeAll(source), 8192 * 3);
      expect(source.length, 0);
      expect(sink.readString(), 'a' * (8192 * 3));
    });

    test('copyTo with offset and count', () {
      final source = Buffer()..writeString('party');
      final target = Buffer();
      source.copyTo(target, offset: 1, byteCount: 3);
      expect(target.readString(), 'art');
      expect(source.readString(), 'party');
    });

    test('copyTo on segment boundary', () {
      final as = 'a' * 8192;
      final bs = 'b' * 8192;
      final cs = 'c' * 8192;
      final ds = 'd' * 8192;
      final source = Buffer()
        ..writeString(as)
        ..writeString(bs)
        ..writeString(cs);
      final target = Buffer()..writeString(ds);
      source.copyTo(target,
          offset: as.length, byteCount: bs.length + cs.length);
      expect(target.readString(), '$ds$bs$cs');
    });

    test('copyTo off segment boundary', () {
      final as = 'a' * (8192 - 1);
      final bs = 'b' * (8192 + 2);
      final cs = 'c' * (8192 - 4);
      final ds = 'd' * (8192 + 8);
      final source = Buffer()
        ..writeString(as)
        ..writeString(bs)
        ..writeString(cs);
      final target = Buffer()..writeString(ds);
      source.copyTo(target,
          offset: as.length, byteCount: bs.length + cs.length);
      expect(target.readString(), '$ds$bs$cs');
    });

    test('copyTo source and target can be the same', () {
      final buffer = Buffer()..writeString('party');
      buffer.copyTo(buffer, offset: 1, byteCount: 3);
      expect(buffer.readString(), 'partyart');
    });

    test('copyTo empty source and target', () {
      final source = Buffer();
      final target = Buffer();
      source.copyTo(target);
      expect(target.length, 0);
      final nonEmpty = Buffer()..writeString('abc');
      nonEmpty.copyTo(Buffer());
      expect(nonEmpty.readString(), 'abc');
    });

    test('snapshot reports accurate length', () {
      final buffer = Buffer();
      buffer.writeString('a' * 10);
      expect(buffer.snapshot().length, 10);
      expect(buffer.snapshot(byteCount: 5).utf8(), 'aaaaa');
      expect(buffer.snapshot(byteCount: 0), ByteString.empty);
      expect(() => buffer.snapshot(byteCount: 11), throwsRangeError);
    });

    test('snapshot is independent of later buffer changes', () {
      final buffer = Buffer()..writeString('a' * 10000);
      final snapshot = buffer.snapshot();
      buffer
        ..clear()
        ..writeString('b' * 10000);
      expect(snapshot.length, 10000);
      expect(snapshot.utf8(), 'a' * 10000);
      expect(buffer.readString(), 'b' * 10000);
    });

    test('writeBytes offset and byteCount', () {
      final buffer = Buffer()
        ..writeBytes(bytes([0, 1, 2, 3, 4]), offset: 1, byteCount: 3);
      expect(buffer.readByteArray(), [1, 2, 3]);
      expect(() => buffer.writeBytes(bytes([1]), offset: 2), throwsRangeError);
      expect(
          () => buffer.writeBytes(bytes([1]), byteCount: 2), throwsRangeError);
    });

    test('readFullyInto spans multiple segments', () {
      final data = Uint8List.fromList(List.generate(10000, (i) => i % 256));
      final buffer = Buffer()..writeBytes(data);
      final target = Uint8List(10000);
      buffer.readFullyInto(target);
      expect(target, data);
      expect(buffer.length, 0);
    });

    test('copy content is independent', () {
      final original = Buffer()..writeString('a' * 10000);
      final copy = original.copy();
      original
        ..readString(byteCount: 100)
        ..writeString('tail');
      expect(copy.readString(), 'a' * 10000);
      expect(copy.length, 0);
      copy.writeString('copy');
      expect(copy.length, 4);
      expect(original.length, 9904);
    });

    test('copy shares segments but is independent', () {
      final original = Buffer()..writeString('a' * 10000);
      final copy = original.copy();
      expect(copy.readString(), original.readString());
      final a = Buffer()..writeString('a' * 10000);
      final b = a.copy();
      a.readString(byteCount: 100);
      expect(b.length, 10000);
      b.writeString('tail');
      expect(a.length, 9900);
      expect(b.length, 10004);
    });

    test('completeSegmentByteCount', () {
      expect(Buffer().completeSegmentByteCount(), 0);
      final full = Buffer()..writeString('a' * (8192 * 4));
      expect(full.completeSegmentByteCount(), 8192 * 4);
      final partial = Buffer()..writeString('a' * (8192 * 4 - 10));
      expect(partial.completeSegmentByteCount(), 8192 * 3);
    });

    test('hash helpers', () {
      final buffer = Buffer()..writeString('Kevin');
      expect(buffer.sha1().hex(), 'e043899daa0c7add37bc99792b2c045d6abbc6dc');
      expect(buffer.md5().hex(), 'f1cd318e412b5f7226e5f377a9544ff7');
      expect(buffer.sha256().hex(),
          '0e4dd66217fc8d2e298b78c8cd9392870dcd065d0ff675d0edff5bcd227837e9');
      expect(buffer.sha512().hex(),
          '483676b93c4417198b465083d196ec6a9fab8d004515874b8ff47e041f5f56303cc08179625030b8b5b721c09149a18f0f59e64e7ae099518cea78d3d83167e1');
    });

    test('integer read and write with endian', () {
      final buffer = Buffer();
      buffer.writeShort(0x1234);
      expect(buffer.readShort(), 0x1234);
      buffer.writeShort(0x1234, endian: Endian.little);
      expect(buffer.readShort(endian: Endian.little), 0x1234);
      buffer.writeInt(0x12345678);
      expect(buffer.readInt(), 0x12345678);
      buffer.writeInt(0x12345678, endian: Endian.little);
      expect(buffer.readInt(endian: Endian.little), 0x12345678);
      buffer.writeLong(0x12345678);
      expect(buffer.readLong(), 0x12345678);
      buffer.writeLong(0x12345678, endian: Endian.little);
      expect(buffer.readLong(endian: Endian.little), 0x12345678);
    });

    test('signed byte reading', () {
      final buffer = Buffer()..writeByte(0x80);
      expect(buffer.readByte(), -128);
      buffer.writeByte(0xFF);
      expect(buffer.readByte(), -1);
      buffer.writeByte(0x7F);
      expect(buffer.readByte(), 127);
    });

    test('decimal and hex long', () {
      final buffer = Buffer()..writeDecimalLong(1234567890123456);
      expect(buffer.readDecimalLong(), 1234567890123456);
      buffer.writeHexadecimalUnsignedLong(0x1234ABCD);
      expect(buffer.readHexadecimalUnsignedLong(), 0x1234ABCD);
    });

    test('read and write UTF-8 slices', () {
      final buffer = Buffer()..writeString('Hello, World!', start: 7, end: 12);
      expect(buffer.readString(), 'World');
      buffer.writeString('abcdef', start: 1, end: 5);
      expect(buffer.readString(), 'bcde');
    });

    test('read and write byte strings', () {
      final value = ByteString.encodeUtf8('abcdef');
      final buffer = Buffer()..writeByteString(value, offset: 1, byteCount: 3);
      expect(buffer.readByteString().utf8(), 'bcd');
      expect(buffer.readByteString(byteCount: 0), ByteString.empty);
    });

    test('readByteArray', () {
      final buffer = Buffer()..writeString('abc');
      expect(buffer.readByteArray(byteCount: 3), [97, 98, 99]);
      expect(buffer.readByteArray(), isEmpty);
      final buffer2 = Buffer()..writeString('abc');
      expect(() => buffer2.readByteArray(byteCount: 4),
          throwsA(isA<EOFException>()));
    });

    test('readInto reads at most head segment', () {
      final buffer = Buffer()
        ..writeString('a' * 8192)
        ..writeString('b' * 100);
      final target = Uint8List(9000);
      final first = buffer.readInto(target);
      expect(first, 8192);
      final second = buffer.readInto(target, offset: first);
      expect(second, 100);
      expect(buffer.readInto(target), -1);
    });

    test('readFully and readFullyInto', () {
      final buffer = Buffer()..writeString('abc');
      final sink = Buffer();
      buffer.readFully(sink, 2);
      expect(sink.readString(), 'ab');
      expect(() => buffer.readFully(sink, 2), throwsA(isA<EOFException>()));
      expect(sink.readString(), 'c');

      final buffer2 = Buffer()..writeString('abc');
      final target = Uint8List(4);
      expect(() => buffer2.readFullyInto(target), throwsA(isA<EOFException>()));
      expect(target.sublist(0, 3), [97, 98, 99]);
    });

    test('readUtf8Line and strict', () {
      final buffer = Buffer()..writeString('a\nb\r\nc');
      expect(buffer.readUtf8Line(), 'a');
      expect(buffer.readUtf8Line(), 'b');
      expect(buffer.readUtf8Line(), 'c');
      expect(buffer.readUtf8Line(), isNull);

      final strict = Buffer()..writeString('a\nb');
      expect(strict.readUtf8LineStrict(), 'a');
      expect(() => strict.readUtf8LineStrict(), throwsA(isA<EOFException>()));

      final limited = Buffer()..writeString('abcdef');
      expect(() => limited.readUtf8LineStrict(limit: 3),
          throwsA(isA<EOFException>()));
    });

    test('indexOfBytes and indexOfElement', () {
      final buffer = Buffer()..writeString('hello world');
      expect(buffer.indexOfBytes(ByteString.encodeUtf8('world')), 6);
      expect(buffer.indexOfBytes(ByteString.encodeUtf8('o')),
          buffer.indexOf(0x6F));
      expect(buffer.indexOfElement(ByteString.encodeUtf8('dw')), 6);
      expect(buffer.indexOfElement(ByteString.empty), -1);
      expect(() => buffer.indexOfBytes(ByteString.empty), throwsArgumentError);
    });

    test('rangeEquals', () {
      final buffer = Buffer()..writeString('abcdef');
      expect(
          buffer.rangeEquals(0, ByteString.encodeUtf8('abc'),
              bytesOffset: 0, byteCount: 3),
          isTrue);
      expect(
          buffer.rangeEquals(1, ByteString.encodeUtf8('bcd'),
              bytesOffset: 0, byteCount: 3),
          isTrue);
      expect(
          buffer.rangeEquals(0, ByteString.encodeUtf8('abd'),
              bytesOffset: 0, byteCount: 3),
          isFalse);
    });

    test('peek does not consume', () {
      final buffer = Buffer()..writeString('abc');
      final peek = buffer.peek();
      expect(peek.readString(byteCount: 3), 'abc');
      expect(() => peek.readString(byteCount: 1), throwsA(isA<EOFException>()));
      expect(buffer.readString(byteCount: 3), 'abc');
      expect(() => peek.readByte(), throwsA(isA<StateError>()));
    });

    test('skip', () {
      final buffer = Buffer()..writeString('abcdef');
      buffer.skip(2);
      expect(buffer.readString(), 'cdef');
      expect(() => buffer.skip(5), throwsA(isA<EOFException>()));
    });

    test('Buffer sync methods', () {
      final buffer = Buffer();
      buffer
        ..writeString('hello')
        ..writeInt(42);
      buffer.flush();
      buffer.emit();
      buffer.emitCompleteSegments();
      expect(buffer.readString(byteCount: 5), 'hello');
      expect(buffer.readInt(), 42);
      expect(buffer.exhausted(), isTrue);
      buffer.writeString('abc');
      final target = Buffer();
      expect(buffer.readAll(target), 3);
      expect(target.readString(), 'abc');
      buffer.close();
    });

    test('readFrom and writeTo bridge sync source and sink', () {
      final source = _ChunkedSyncSource([
        [1, 2],
        [3, 4],
      ]);
      final buffer = Buffer();
      expect(buffer.readFrom(source, 2), 2);
      expect(buffer.readByteArray(), [1, 2]);
      expect(buffer.writeAll(source), 2);
      expect(buffer.readByteArray(), [3, 4]);

      final sink = _RecordingSyncSink();
      buffer.writeBytes(bytes([5, 6, 7]));
      buffer.writeTo(sink);
      expect(sink.data.readByteArray(), [5, 6, 7]);
      expect(buffer.length, 0);
    });
  });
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

final class _RecordingSyncSink implements Sink {
  final Buffer data = Buffer();

  @override
  void write(Buffer source, int byteCount) {
    data.write(source, byteCount);
  }

  @override
  void flush() {}

  @override
  void close() {}
}
