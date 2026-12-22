import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

final class _SyncSource implements Source {
  _SyncSource(this.data);

  final Buffer data;
  int closeCount = 0;

  @override
  int read(Buffer sink, int byteCount) => data.read(sink, byteCount);

  @override
  void close() {
    closeCount++;
  }
}

final class _AsyncSource implements AsyncSource {
  _AsyncSource(this.data);

  final Buffer data;
  int closeCount = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async =>
      data.read(sink, byteCount);

  @override
  Future<void> close() async {
    closeCount++;
  }
}

final class _DelayedCloseAsyncSource implements AsyncSource {
  final Completer<void> closeGate = Completer<void>();

  @override
  Future<int> read(Buffer sink, int byteCount) async => -1;

  @override
  Future<void> close() => closeGate.future;
}

/// A minimal UTF-16LE codec whose newline is two bytes wide.
final class _Utf16LeEncoding extends Encoding {
  @override
  String get name => 'utf-16le-test';

  @override
  Converter<String, List<int>> get encoder => const _Utf16LeEncoder();

  @override
  Converter<List<int>, String> get decoder => const _Utf16LeDecoder();
}

final class _Utf16LeEncoder extends Converter<String, List<int>> {
  const _Utf16LeEncoder();

  @override
  Uint8List convert(String input) => Uint8List.fromList([
        for (final unit in input.codeUnits) ...[
          unit & 0xFF,
          (unit >> 8) & 0xFF,
        ],
      ]);
}

final class _Utf16LeDecoder extends Converter<List<int>, String> {
  const _Utf16LeDecoder();

  @override
  String convert(List<int> bytes) => String.fromCharCodes([
        for (var i = 0; i + 1 < bytes.length; i += 2)
          bytes[i] | (bytes[i + 1] << 8),
      ]);
}

final class _SyncSink implements Sink {
  final Buffer data = Buffer();
  int flushCount = 0;
  int closeCount = 0;

  @override
  void write(Buffer source, int byteCount) {
    data.write(source, byteCount);
  }

  @override
  void flush() {
    flushCount++;
  }

  @override
  void close() {
    closeCount++;
  }
}

final class _AsyncSink implements AsyncSink {
  final Buffer data = Buffer();
  int flushCount = 0;
  int closeCount = 0;

  @override
  Future<void> write(Buffer source, int byteCount) async {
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

void main() {
  group('Synchronous interfaces', () {
    test('Source and Sink are synchronous', () {
      final source = _SyncSource(Buffer()..writeString('abc'));
      final sink = _SyncSink();
      expect(source.read(sink.data, 3), 3);
      expect(sink.data.readString(), 'abc');
      sink.flush();
      source.close();
      sink.close();
      expect(sink.flushCount, 1);
      expect(sink.closeCount, 1);
      expect(source.closeCount, 1);
    });

    test('Source.buffer returns RealBufferedSource and delegates', () {
      final source = _SyncSource(Buffer()..writeString('first\nsecond'));
      final buffered = source.buffer();
      expect(buffered, isA<RealBufferedSource>());
      expect(buffered.readLine(), 'first');
      expect(buffered.readLine(), 'second');
      expect(buffered.readLine(), isNull);
    });

    test('Sink.buffer returns RealBufferedSink and delegates', () {
      final sink = _SyncSink();
      final buffered = sink.buffer();
      expect(buffered, isA<RealBufferedSink>());
      buffered.writeString('abc');
      expect(sink.data.length, 0);
      buffered.flush();
      expect(sink.data.readString(), 'abc');
      expect(sink.flushCount, 1);
    });

    test('Buffer implements BufferedSource, BufferedSink and Source, Sink', () {
      final buffer = Buffer();
      expect(buffer, isA<BufferedSource>());
      expect(buffer, isA<BufferedSink>());
      expect(buffer, isA<Source>());
      expect(buffer, isA<Sink>());
      expect(buffer.buffer, same(buffer));
    });

    test('Buffer read and write complete synchronously', () {
      final source = Buffer()..writeString('abc');
      final target = Buffer();
      expect(source.read(target, 3), 3);
      expect(target.readString(), 'abc');

      source.writeString('def');
      final target2 = Buffer();
      target2.write(source, 3);
      expect(target2.readString(), 'def');
      expect(source.length, 0);
    });

    test('Buffer write methods return void and append synchronously', () {
      final buffer = Buffer();
      final result = buffer
        ..writeByte(1)
        ..writeShort(2)
        ..writeInt(3)
        ..writeLong(4)
        ..writeString('x')
        ..writeBytes(Uint8List.fromList([5]))
        ..writeByteString(ByteString.of([6]))
        ..writeDecimalLong(7)
        ..writeHexadecimalUnsignedLong(8)
        ..writeUtf8CodePoint(0x61);
      expect(identical(result, buffer), isTrue);
      expect(buffer.length, greaterThan(0));
    });

    test('string encoding helpers', () {
      final buffer = Buffer();
      buffer.writeString('café', encoding: latin1);
      expect(buffer.readString(encoding: latin1), 'café');

      buffer
        ..writeByte(0xE9)
        ..writeByte(0x0A);
      expect(buffer.readLine(encoding: latin1), 'é');

      buffer
        ..writeByte(0xE8)
        ..writeByte(0x0A);
      expect(buffer.readLineStrict(encoding: latin1, limit: 1), 'è');
    });

    test('empty rangeEquals rejects offsets beyond the end', () {
      expect(Buffer().rangeEquals(0, ByteString.empty, byteCount: 0), isTrue);
      expect(
        Buffer().rangeEquals(10, ByteString.empty, byteCount: 0),
        isFalse,
      );
      final buffer = Buffer()..writeString('abc');
      expect(buffer.rangeEquals(3, ByteString.empty, byteCount: 0), isTrue);
      expect(buffer.rangeEquals(4, ByteString.empty, byteCount: 0), isFalse);
      expect(
        ByteString.encodeUtf8('abc').rangeEquals(3, ByteString.empty, 0, 0),
        isTrue,
      );
      expect(
        ByteString.encodeUtf8('abc').rangeEquals(4, ByteString.empty, 0, 0),
        isFalse,
      );
      final source = _SyncSource(Buffer()).buffer();
      expect(source.rangeEquals(0, ByteString.empty, byteCount: 0), isTrue);
      expect(
        source.rangeEquals(10, ByteString.empty, byteCount: 0),
        isFalse,
      );
    });

    test('empty rangeEquals checks offsets against the whole source', () {
      final source = _SyncSource(Buffer()..writeString('abc')).buffer();
      expect(source.rangeEquals(0, ByteString.empty, byteCount: 0), isTrue);
      expect(source.rangeEquals(3, ByteString.empty, byteCount: 0), isTrue);
      expect(source.rangeEquals(4, ByteString.empty, byteCount: 0), isFalse);
    });

    test('line reads reject encodings without a single-byte newline', () async {
      final encoding = _Utf16LeEncoding();
      Uint8List bytes(String text) => Uint8List.fromList(encoding.encode(text));
      expect(bytes('\n'), [0x0A, 0x00]);
      final data = Buffer()..writeBytes(bytes('a\nb\n'));
      expect(() => data.readLine(encoding: encoding), throwsArgumentError);
      expect(
        () => data.readLineStrict(encoding: encoding),
        throwsArgumentError,
      );
      expect(data.length, 8);
      expect(data.readString(encoding: encoding), 'a\nb\n');

      final source =
          _SyncSource(Buffer()..writeBytes(bytes('a\nb\n'))).buffer();
      expect(() => source.readLine(encoding: encoding), throwsArgumentError);
      expect(
        () => source.readLineStrict(encoding: encoding),
        throwsArgumentError,
      );

      final asyncSource =
          _AsyncSource(Buffer()..writeBytes(bytes('a\nb\n'))).buffer();
      await expectLater(
        asyncSource.readLine(encoding: encoding),
        throwsArgumentError,
      );
      await expectLater(
        asyncSource.readLineStrict(encoding: encoding),
        throwsArgumentError,
      );
    });
  });

  group('Asynchronous interfaces', () {
    test('AsyncSource and AsyncSink use Futures', () async {
      final source = _AsyncSource(Buffer()..writeString('abc'));
      final sink = _AsyncSink();
      final read = source.read(sink.data, 3);
      expect(read, isA<Future<int>>());
      expect(await read, 3);
      expect(sink.data.readString(), 'abc');
      final flush = sink.flush();
      expect(flush, isA<Future<void>>());
      await flush;
      await source.close();
      await sink.close();
      expect(sink.flushCount, 1);
      expect(sink.closeCount, 1);
      expect(source.closeCount, 1);
    });

    test('AsyncSource.buffer returns RealAsyncBufferedSource', () async {
      final source = _AsyncSource(Buffer()..writeString('first\nsecond'));
      final buffered = source.buffer();
      expect(buffered, isA<RealAsyncBufferedSource>());
      expect(await buffered.readLine(), 'first');
      expect(await buffered.readLine(), 'second');
      expect(await buffered.readLine(), isNull);
    });

    test('AsyncSink.buffer returns RealAsyncBufferedSink', () async {
      final sink = _AsyncSink();
      final buffered = sink.buffer();
      expect(buffered, isA<RealAsyncBufferedSink>());
      final write = buffered.writeString('abc');
      expect(write, isA<Future<void>>());
      await write;
      expect(sink.data.length, 0);
      await buffered.flush();
      expect(sink.data.readString(), 'abc');
      expect(sink.flushCount, 1);
    });

    test('AsyncBufferedSource methods return Futures', () async {
      final source = _AsyncSource(
        Buffer()..writeString('first\nsecond\nrest'),
      ).buffer();
      final byteFuture = source.readByte();
      expect(byteFuture, isA<Future<int>>());
      expect(await byteFuture, 0x66);
      final stringFuture = source.readString(byteCount: 4);
      expect(stringFuture, isA<Future<String>>());
      expect(await stringFuture, 'irst');
      expect(await source.readLine(), '');
      expect(await source.readLine(), 'second');
      expect(await source.readString(), 'rest');
    });

    test('AsyncBufferedSource line helpers honor encoding', () async {
      final buffer = Buffer()
        ..writeByte(0xE9)
        ..writeByte(0x0A)
        ..writeByte(0xE8)
        ..writeByte(0x0A);
      final source = _AsyncSource(buffer).buffer();
      expect(await source.readLine(encoding: latin1), 'é');
      expect(
        await source.readLineStrict(encoding: latin1, limit: 1),
        'è',
      );
    });

    test('AsyncBufferedSink write methods return Future<void>', () async {
      final sink = _AsyncSink();
      final buffered = sink.buffer();
      final writeByte = buffered.writeByte(1);
      expect(writeByte, isA<Future<void>>());
      await writeByte;
      final writeShort = buffered.writeShort(2);
      expect(writeShort, isA<Future<void>>());
      await writeShort;
      final writeInt = buffered.writeInt(3);
      expect(writeInt, isA<Future<void>>());
      await writeInt;
      final writeLong = buffered.writeLong(4);
      expect(writeLong, isA<Future<void>>());
      await writeLong;
      final writeString = buffered.writeString('x');
      expect(writeString, isA<Future<void>>());
      await writeString;
      final writeUtf8 = buffered.writeUtf8CodePoint(0x61);
      expect(writeUtf8, isA<Future<void>>());
      await writeUtf8;
      await buffered.flush();
      expect(sink.data.readByte(), 1);
      expect(sink.data.readShort(), 2);
      expect(sink.data.readInt(), 3);
      expect(sink.data.readLong(), 4);
      expect(sink.data.readString(), 'xa');
    });

    test('AsyncBufferedSink writeAll returns Future<int>', () async {
      final sink = _AsyncSink();
      final buffered = sink.buffer();
      final source = _AsyncSource(Buffer()..writeString('abc'));
      final result = buffered.writeAll(source);
      expect(result, isA<Future<int>>());
      expect(await result, 3);
      await buffered.flush();
      expect(sink.data.readString(), 'abc');
    });

    test('AsyncBufferedSource.readAll writes to AsyncSink', () async {
      final source = _AsyncSource(Buffer()..writeString('abc')).buffer();
      final sink = _AsyncSink();
      final result = source.readAll(sink);
      expect(result, isA<Future<int>>());
      expect(await result, 3);
      expect(sink.data.readString(), 'abc');
    });

    test('empty rangeEquals rejects offsets beyond the end', () async {
      final source = _AsyncSource(Buffer()).buffer();
      expect(
        await source.rangeEquals(0, ByteString.empty, byteCount: 0),
        isTrue,
      );
      expect(
        await source.rangeEquals(10, ByteString.empty, byteCount: 0),
        isFalse,
      );
    });

    test('empty rangeEquals checks offsets against the whole source', () async {
      final source = _AsyncSource(Buffer()..writeString('abc')).buffer();
      expect(
        await source.rangeEquals(0, ByteString.empty, byteCount: 0),
        isTrue,
      );
      expect(
        await source.rangeEquals(3, ByteString.empty, byteCount: 0),
        isTrue,
      );
      expect(
        await source.rangeEquals(4, ByteString.empty, byteCount: 0),
        isFalse,
      );
    });

    test('repeated close returns the same future', () async {
      final delegate = _DelayedCloseAsyncSource();
      final source = delegate.buffer();
      final first = source.close();
      final second = source.close();
      expect(identical(first, second), isTrue);
      delegate.closeGate.complete();
      await Future.wait([first, second]);
    });
  });

  group('Future.timeout usage', () {
    test('callers can apply Future.timeout to async reads', () async {
      final controller = StreamController<List<int>>();
      final source = controller.stream.asSource().buffer();
      await expectLater(
        source.readByte().timeout(const Duration(milliseconds: 20)),
        throwsA(isA<TimeoutException>()),
      );
      await source.close();
      await controller.close();
    });
  });
}
