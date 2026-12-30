import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anio/compression.dart';
import 'package:test/test.dart';

final class _FailFirstSink implements Sink {
  final out = Buffer();
  bool fail = true;
  int closeCount = 0;

  @override
  void write(Buffer data, int byteCount) {
    if (fail) {
      fail = false;
      throw StateError('rejected');
    }
    out.write(data, byteCount);
  }

  @override
  void flush() {}

  @override
  void close() {
    closeCount++;
  }
}

final class _FailFirstAsyncSink implements AsyncSink {
  final out = Buffer();
  bool fail = true;
  int closeCount = 0;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (fail) {
      fail = false;
      throw StateError('rejected');
    }
    out.write(source, byteCount);
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {
    closeCount++;
  }
}

final class _TailCipherEngine implements CipherEngine {
  _TailCipherEngine(this.tail);

  final Uint8List tail;
  bool _finished = false;

  @override
  Uint8List update(Uint8List input, [int offset = 0, int? length]) {
    if (_finished) throw StateError('finished');
    return Uint8List(0);
  }

  @override
  Uint8List finish() {
    if (_finished) throw StateError('finished');
    _finished = true;
    return tail;
  }

  @override
  void dispose() {}
}

final class _StrictFrameSource implements Source {
  _StrictFrameSource(this.bytes);
  final Buffer bytes;
  int reads = 0;

  @override
  int read(Buffer sink, int byteCount) {
    reads++;
    if (bytes.isEmpty) throw StateError('read past frame');
    return bytes.read(sink, byteCount);
  }

  @override
  void close() {}
}

final class _ThrowOnReadSource implements Source {
  @override
  int read(Buffer sink, int byteCount) =>
      throw StateError('upstream read called');

  @override
  void close() {}
}

final class _SourceAsAsync implements AsyncSource {
  _SourceAsAsync(this.source);
  final Source source;

  @override
  Future<int> read(Buffer sink, int byteCount) async =>
      source.read(sink, byteCount);

  @override
  Future<void> close() async => source.close();
}

final class _ThrowOnReadAsyncSource implements AsyncSource {
  @override
  Future<int> read(Buffer sink, int byteCount) async =>
      throw StateError('upstream read called');

  @override
  Future<void> close() async {}
}

final class _CountingCloseSource implements Source {
  _CountingCloseSource(this.data);
  final Buffer data;
  int closes = 0;

  @override
  int read(Buffer sink, int byteCount) => data.read(sink, byteCount);

  @override
  void close() {
    closes++;
  }
}

final class _CountingCloseAsyncSource implements AsyncSource {
  _CountingCloseAsyncSource(this.data);
  final Buffer data;
  int closes = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async =>
      data.read(sink, byteCount);

  @override
  Future<void> close() async {
    closes++;
  }
}

final class _RequestCheckingSource implements BufferedSource {
  _RequestCheckingSource(this.inner);
  final BufferedSource inner;

  @override
  bool request(int byteCount) => inner.request(byteCount);

  @override
  void close() => inner.close();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

final class _RequestCheckingAsyncSource implements AsyncBufferedSource {
  _RequestCheckingAsyncSource(this.inner);
  final AsyncBufferedSource inner;

  @override
  Future<bool> request(int byteCount) => inner.request(byteCount);

  @override
  Future<void> close() => inner.close();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

final class _ProbeCloseGuard with CloseGuard {
  final gate = Completer<void>();
  late Future<void> reentered;

  Future<void> close() => closeOnce(() {
        reentered = close();
        return gate.future;
      });
}

CipherEngine _ctrEngine() => CipherEngines.aesCtr(
      key: List<int>.filled(16, 1),
      nonce: List<int>.filled(16, 0),
      forEncryption: true,
    );

void main() {
  group('UTF-8 line/code point/codec regressions', () {
    test('strict line limit does not require reading limit bytes', () async {
      final sync = RealBufferedSource(Buffer()..writeString('ok\nnext'));
      expect(sync.readUtf8LineStrict(limit: 80), 'ok');
      sync.close();

      final rawAsync = Buffer()..writeString('ok\nnext');
      final asyncSource = RealAsyncBufferedSource(rawAsync.asAsyncSource());
      expect(await asyncSource.readUtf8LineStrict(limit: 80), 'ok');
      await asyncSource.close();

      final controller = StreamController<List<int>>();
      final live = controller.stream.asSource().buffer();
      controller.add('ok\r\n'.codeUnits);
      expect(
        await live
            .readUtf8LineStrict(limit: 80)
            .timeout(const Duration(seconds: 1)),
        'ok',
      );
      await live.close();
      await controller.close();

      final maxInt = int.parse('9223372036854775807');
      final maxBuffer = Buffer()..writeString('a\n');
      expect(maxBuffer.readUtf8LineStrict(limit: maxInt), 'a');
      expect(
        RealBufferedSource(Buffer()).rangeEquals(
          maxInt,
          ByteString.encodeUtf8('x'),
        ),
        isFalse,
      );
    });

    test(
        'explicit UTF-8 codec settings are honored while default stays tolerant',
        () {
      const strict = Utf8Codec(allowMalformed: false);
      expect(() => ByteString.of([0xFF]).string(strict), throwsFormatException);
      expect(ByteString.decodeHex('EFBBBF41').string(utf8), 'A');
      expect(
        () => (Buffer()..writeByte(0xFF)).readString(encoding: strict),
        throwsFormatException,
      );
      expect((Buffer()..writeByte(0xFF)).readString(), '\uFFFD');

      expect((Buffer()..writeString('\uD800')).readString(), '?');
      final defaultBytes = Buffer()..writeString('\uD800');
      expect(defaultBytes.length, 1);
      final explicitBytes = ByteString.encodeString('\uD800', utf8);
      expect(explicitBytes.length, 3);
      final explicitBuffer = Buffer()..writeString('\uD800', encoding: utf8);
      expect(explicitBuffer.readString(encoding: utf8), '\uFFFD');
    });

    test('code point decoder reports malformed before nominal length',
        () async {
      final sync = RealBufferedSource(
        Buffer()..writeBytes(ByteString.decodeHex('E261').toByteArray()),
      );
      expect(sync.readUtf8CodePoint(), 0xFFFD);
      expect(sync.readByte(), 0x61);
      sync.close();

      final raw = Buffer()
        ..writeBytes(ByteString.decodeHex('F09061').toByteArray());
      final asyncSource = RealAsyncBufferedSource(raw.asAsyncSource());
      expect(await asyncSource.readUtf8CodePoint(), 0xFFFD);
      expect(await asyncSource.readByte(), 0x61);
      await asyncSource.close();

      final truncated = Buffer()
        ..writeBytes(ByteString.decodeHex('E282').toByteArray());
      expect(() => truncated.readUtf8CodePoint(), throwsA(isA<EOFException>()));
      expect(truncated.length, 2);
    });

    test('large maxInt strict limit with short line on sources', () {
      final maxInt = int.parse('9223372036854775807');
      final source = RealBufferedSource(Buffer()..writeString('a\n'));
      expect(source.readUtf8LineStrict(limit: maxInt), 'a');
      source.close();
    });
  });

  group('compression and sink failure regressions', () {
    test('complete raw deflate frame finishes without reading past frame', () {
      final source = _StrictFrameSource(
        Buffer()
          ..writeBytes(Uint8List.fromList([155, 48, 113, 210, 228, 41, 83, 1])),
      );
      final inflater = InflaterSource(source, nowrap: true);
      final out = Buffer();
      expect(inflater.read(out, 64), 6);
      expect(out.readByteArray(), [144, 145, 146, 147, 148, 149]);
      final readsAfterFrame = source.reads;
      expect(inflater.read(out, 64), -1);
      expect(source.reads, readsAfterFrame);
      inflater.close();
    });

    test('async complete raw deflate frame finishes without extra read',
        () async {
      final source = _StrictFrameSource(
        Buffer()
          ..writeBytes(Uint8List.fromList([155, 48, 113, 210, 228, 41, 83, 1])),
      );
      final inflater =
          AsyncInflaterSource(_SourceAsAsync(source), nowrap: true);
      final out = Buffer();
      expect(await inflater.read(out, 64), 6);
      expect(out.readByteArray(), [144, 145, 146, 147, 148, 149]);
      final readsAfterFrame = source.reads;
      expect(await inflater.read(out, 64), -1);
      expect(source.reads, readsAfterFrame);
      await inflater.close();
    });

    test('failed close does not resend rejected output for six wrappers', () {
      final cipherTarget = _FailFirstSink();
      final cipherSink = CipherSink(cipherTarget, _ctrEngine());
      final cipherInput = Buffer()..writeBytes(Uint8List(40000));
      expect(() => cipherSink.write(cipherInput, cipherInput.length),
          throwsStateError);
      cipherTarget.fail = false;
      cipherSink.close();
      expect(cipherTarget.out.length, 0);
      expect(cipherTarget.closeCount, 1);

      final deflateTarget = _FailFirstSink();
      final deflateSink = DeflaterSink(deflateTarget, nowrap: true, level: 0);
      final deflateInput = Buffer()..writeBytes(Uint8List(65536));
      expect(() => deflateSink.write(deflateInput, deflateInput.length),
          throwsStateError);
      deflateTarget.fail = false;
      deflateSink.close();
      expect(deflateTarget.out.length, 0);
      expect(deflateTarget.closeCount, 1);

      final gzipTarget = _FailFirstSink();
      final gzipSink = GzipSink(gzipTarget, level: 0);
      final gzipInput = Buffer()..writeBytes(Uint8List(65536));
      expect(
          () => gzipSink.write(gzipInput, gzipInput.length), throwsStateError);
      gzipTarget.fail = false;
      gzipSink.close();
      expect(gzipTarget.out.length, 0);
      expect(gzipTarget.closeCount, 1);
    });

    test('close-tail downstream write failure is not resent on close', () {
      final deflateTarget = _FailFirstSink();
      final deflateSink = DeflaterSink(deflateTarget, level: 0);
      final input = Buffer()..writeBytes(Uint8List(16 * 1024));
      deflateSink.write(input, input.length);
      expect(deflateTarget.out.length, 0);
      expect(deflateSink.close, throwsStateError);
      expect(deflateTarget.out.length, 0);
      expect(deflateTarget.closeCount, 1);

      final gzipTarget = _FailFirstSink();
      final gzipSink = GzipSink(gzipTarget, level: 0);
      final gzipInput = Buffer()..writeBytes(Uint8List(16 * 1024));
      gzipSink.write(gzipInput, gzipInput.length);
      expect(gzipSink.close, throwsStateError);
      expect(gzipTarget.out.length, 0);
      expect(gzipTarget.closeCount, 1);

      final cipherTarget = _FailFirstSink();
      final cipherSink = CipherSink(
        cipherTarget,
        _TailCipherEngine(Uint8List(16 * 1024)),
      );
      final cipherInput = Buffer()..writeBytes(Uint8List(16));
      cipherSink.write(cipherInput, cipherInput.length);
      expect(cipherSink.close, throwsStateError);
      expect(cipherTarget.out.length, 0);
      expect(cipherTarget.closeCount, 1);
    });

    test('async close-tail downstream write failure is not resent', () async {
      final deflateTarget = _FailFirstAsyncSink();
      final deflateSink = AsyncDeflaterSink(deflateTarget, level: 0);
      final input = Buffer()..writeBytes(Uint8List(16 * 1024));
      await deflateSink.write(input, input.length);
      await expectLater(deflateSink.close(), throwsStateError);
      expect(deflateTarget.out.length, 0);
      expect(deflateTarget.closeCount, 1);

      final gzipTarget = _FailFirstAsyncSink();
      final gzipSink = AsyncGzipSink(gzipTarget, level: 0);
      final gzipInput = Buffer()..writeBytes(Uint8List(16 * 1024));
      await gzipSink.write(gzipInput, gzipInput.length);
      await expectLater(gzipSink.close(), throwsStateError);
      expect(gzipTarget.out.length, 0);
      expect(gzipTarget.closeCount, 1);

      final cipherTarget = _FailFirstAsyncSink();
      final cipherSink = AsyncCipherSink(
        cipherTarget,
        _TailCipherEngine(Uint8List(16 * 1024)),
      );
      final cipherInput = Buffer()..writeBytes(Uint8List(16));
      await cipherSink.write(cipherInput, cipherInput.length);
      await expectLater(cipherSink.close(), throwsStateError);
      expect(cipherTarget.out.length, 0);
      expect(cipherTarget.closeCount, 1);
    });

    test('async failed close does not resend rejected output', () async {
      final cipherTarget = _FailFirstAsyncSink();
      final cipherSink = AsyncCipherSink(cipherTarget, _ctrEngine());
      final cipherInput = Buffer()..writeBytes(Uint8List(40000));
      await expectLater(
          cipherSink.write(cipherInput, cipherInput.length), throwsStateError);
      cipherTarget.fail = false;
      await cipherSink.close();
      expect(cipherTarget.out.length, 0);
      expect(cipherTarget.closeCount, 1);

      final deflateTarget = _FailFirstAsyncSink();
      final deflateSink =
          AsyncDeflaterSink(deflateTarget, nowrap: true, level: 0);
      final deflateInput = Buffer()..writeBytes(Uint8List(65536));
      await expectLater(deflateSink.write(deflateInput, deflateInput.length),
          throwsStateError);
      deflateTarget.fail = false;
      await deflateSink.close();
      expect(deflateTarget.out.length, 0);
      expect(deflateTarget.closeCount, 1);

      final gzipTarget = _FailFirstAsyncSink();
      final gzipSink = AsyncGzipSink(gzipTarget, level: 0);
      final gzipInput = Buffer()..writeBytes(Uint8List(65536));
      await expectLater(
          gzipSink.write(gzipInput, gzipInput.length), throwsStateError);
      gzipTarget.fail = false;
      await gzipSink.close();
      expect(gzipTarget.out.length, 0);
      expect(gzipTarget.closeCount, 1);
    });

    test('ByteQueue and BitReader preserve state on restore/failure', () {
      final queue = ByteQueue()..add(Uint8List.fromList([1]), 0, 1);
      final mark = queue.mark();
      expect(queue.readByte(), 1);
      queue.add(Uint8List.fromList([2, 3]), 0, 2);
      queue.restore(mark);
      expect(queue.length, 3);
      expect(queue.readByte(), 1);
      expect(queue.isEmpty, isFalse);
      expect(queue.readByte(), 2);
      expect(queue.readByte(), 3);
      expect(queue.isEmpty, isTrue);
      expect(queue.length, 0);

      final reader = BitReader()..addInput(Uint8List.fromList([1]), 0, 1);
      expect(reader.bufferedBitCount, 0);
      expect(reader.ensureBits(16), isFalse);
      expect(reader.bufferedBitCount, 0);
    });

    test('large one-shot input and syncFlush round-trip', () {
      final input = Uint8List.fromList(
        List<int>.generate(3 * 1024 * 1024, (i) => (i * 31) & 0xFF),
      );
      final engine = DartDeflateEngine(0)..addInput(input, 0, input.length);
      final compressed = BytesBuilder(copy: false);
      while (true) {
        final out = engine.pump();
        if (out == null) break;
        compressed.add(out);
      }
      engine.close();

      final decoded = <int>[];
      final inflater = DartInflateEngine();
      final compressedBytes = compressed.takeBytes();
      inflater.addInput(compressedBytes, 0, compressedBytes.length);
      while (true) {
        final out = inflater.pump();
        if (out == null) break;
        decoded.addAll(out);
      }
      inflater.close();
      expect(decoded, input);
    });
  });

  group('close, hashing, options regressions', () {
    test('closeOnce reentrant callers receive the same future', () async {
      final guard = _ProbeCloseGuard();
      final first = guard.close();
      expect(identical(first, guard.reentered), isTrue);
      guard.gate.complete();
      await first;
    });

    test('HashingSource and AsyncHashingSource close idempotently', () async {
      final inner = _CountingCloseSource(Buffer()..writeString('abc'));
      final source = HashingSource.md5(inner);
      source.use((s) => s.close());
      expect(inner.closes, 1);
      expect(() => source.read(Buffer(), 1), throwsStateError);
      expect(source.hash.length, 16);

      final innerAsync =
          _CountingCloseAsyncSource(Buffer()..writeString('abc'));
      final asyncSource = AsyncHashingSource.md5(innerAsync);
      await asyncSource.use((s) => s.close());
      expect(innerAsync.closes, 1);
      await expectLater(
        asyncSource.read(Buffer(), 1),
        throwsA(isA<StateError>()),
      );
      expect(asyncSource.hash.length, 16);
    });

    test('empty search range does not touch upstream', () async {
      final sync = RealBufferedSource(_ThrowOnReadSource());
      expect(
        sync.indexOfBytes(
          ByteString.encodeUtf8('ab'),
          fromIndex: 5,
          toIndex: 5,
        ),
        -1,
      );
      sync.close();

      final asyncSource = RealAsyncBufferedSource(_ThrowOnReadAsyncSource());
      expect(
        await asyncSource.indexOfBytes(
          ByteString.encodeUtf8('ab'),
          fromIndex: 5,
          toIndex: 5,
        ),
        -1,
      );
      await asyncSource.close();
    });

    test('empty options and TypedOptions null contracts', () async {
      final inner = RealBufferedSource(Buffer());
      inner.close();
      final custom = _RequestCheckingSource(inner);
      expect(() => custom.select(Options.of([])), throwsStateError);

      final innerAsync = RealAsyncBufferedSource((Buffer()).asAsyncSource());
      await innerAsync.close();
      final customAsync = _RequestCheckingAsyncSource(innerAsync);
      await expectLater(
          customAsync.select(Options.of([])), throwsA(isA<StateError>()));

      expect(
        () =>
            TypedOptions<String?>.of([null], (_) => ByteString.encodeUtf8('a')),
        throwsArgumentError,
      );
    });
  });
}
