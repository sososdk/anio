import 'dart:async';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

Future<void> _pump() => Future<void>.delayed(Duration.zero);

final class _CollectingSink implements AsyncSink {
  final Buffer data = Buffer();
  bool flushed = false;
  bool closed = false;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    data.write(source, byteCount);
  }

  @override
  Future<void> flush() async {
    flushed = true;
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

final class _BlockingWriteSink implements AsyncSink {
  _BlockingWriteSink(this.writeStarted, this.release);

  final Buffer data = Buffer();
  final Completer<void> writeStarted;
  final Completer<void> release;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    writeStarted.complete();
    await release.future;
    data.write(source, byteCount);
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

void main() {
  group('Pipe', () {
    test('transfers bytes and signals EOF', () async {
      final pipe = Pipe(maxBufferSize: 6);
      final sink = pipe.sink();
      await sink.writeString('abc');
      await sink.emit();

      final source = pipe.source();
      final readBuffer = Buffer();
      expect(await source.read(readBuffer, 6), 3);
      expect(readBuffer.readString(), 'abc');

      await sink.close();
      expect(await source.read(readBuffer, 6), -1);
      await source.close();
    });

    test('sink blocks on slow reader', () async {
      final pipe = Pipe(maxBufferSize: 3);
      final sink = pipe.sink();
      final source = pipe.source();
      await sink.writeString('abcdefghijkl');
      var emitted = false;
      final emitFuture = sink.emit().then((_) {
        emitted = true;
      });
      await _pump();
      expect(emitted, isFalse);

      expect(await source.readString(byteCount: 3), 'abc');
      await _pump();
      expect(emitted, isFalse);

      expect(await source.readString(byteCount: 3), 'def');
      await _pump();
      expect(emitted, isFalse);

      expect(await source.readString(byteCount: 3), 'ghi');
      await _pump();
      expect(emitted, isTrue);

      expect(await source.readString(byteCount: 3), 'jkl');
      await emitFuture;
    });

    test('source blocks on slow writer', () async {
      final pipe = Pipe(maxBufferSize: 100);
      final sink = pipe.sink();
      final source = pipe.source();

      final readFuture = source.readString(byteCount: 3);
      await _pump();
      await sink.writeString('abc');
      await sink.emit();
      expect(await readFuture, 'abc');

      final readFuture2 = source.readString(byteCount: 3);
      await _pump();
      await sink.writeString('def');
      await sink.emit();
      expect(await readFuture2, 'def');
    });

    test('sink write fails by closed reader', () async {
      final pipe = Pipe(maxBufferSize: 3);
      final sink = pipe.sink();
      final source = pipe.source();
      await sink.writeString('abcdef');
      final emitFuture = sink.emit();
      await _pump();
      await source.close();
      await expectLater(emitFuture, throwsStateError);
    });

    test('sink flush does not wait for reader', () async {
      final pipe = Pipe(maxBufferSize: 100);
      final sink = pipe.sink();
      await sink.writeString('abc');
      await sink.flush();
      expect(await pipe.source().readString(byteCount: 3), 'abc');
    });

    test('sink flush fails if reader closed before all data read', () async {
      final pipe = Pipe(maxBufferSize: 100);
      final sink = pipe.sink();
      final source = pipe.source();
      await sink.writeString('abc');
      await sink.emit();
      await source.close();
      await expectLater(sink.flush(), throwsStateError);
    });

    test('sink close fails if reader closed before all data read', () async {
      final pipe = Pipe(maxBufferSize: 100);
      final sink = pipe.sink();
      final source = pipe.source();
      await sink.writeString('abc');
      await sink.emit();
      await source.close();
      await expectLater(sink.close(), throwsStateError);
    });

    test('sink close', () async {
      final pipe = Pipe(maxBufferSize: 100);
      final sink = pipe.sink();
      await sink.close();
      await expectLater(sink.writeString('abc'), throwsStateError);
      await expectLater(sink.flush(), throwsStateError);
    });

    test('sink multiple close', () async {
      final pipe = Pipe(maxBufferSize: 100);
      final sink = pipe.sink();
      await sink.close();
      await sink.close();
    });

    test('sink close does not wait for source read', () async {
      final pipe = Pipe(maxBufferSize: 100);
      final sink = pipe.sink();
      await sink.writeString('abc');
      await sink.close();
      final source = pipe.source();
      expect(await source.readString(), 'abc');
      expect(await source.exhausted(), isTrue);
    });

    test('source close', () async {
      final pipe = Pipe(maxBufferSize: 100);
      final source = pipe.source();
      await source.close();
      await expectLater(source.read(Buffer(), 3), throwsStateError);
    });

    test('source multiple close', () async {
      final pipe = Pipe(maxBufferSize: 100);
      final source = pipe.source();
      await source.close();
      await source.close();
    });

    test('source read unblocked by closed sink', () async {
      final pipe = Pipe(maxBufferSize: 3);
      final source = pipe.source();
      final readBuffer = Buffer();
      final readFuture = source.read(readBuffer, 1 << 30);
      await _pump();
      await pipe.sink().close();
      expect(await readFuture, -1);
      expect(readBuffer.size, 0);
    });

    test('fold writes pipe contents to sink', () async {
      final pipe = Pipe(maxBufferSize: 128);
      final sink = pipe.sink();
      await sink.writeString('hello');
      await sink.close();
      final foldSink = _CollectingSink();
      expect(await pipe.fold(foldSink), 5);
      expect(foldSink.data.readString(), 'hello');
    });

    test('fold unblocks blocked write', () async {
      final pipe = Pipe(maxBufferSize: 4);
      final foldSink = _CollectingSink();
      final foldFuture = pipe.fold(foldSink);

      final sink = pipe.sink();
      await sink.writeString('abcdefgh');
      await sink.emit();
      await sink.close();

      expect(await foldFuture, 8);
      expect(foldSink.data.readString(), 'abcdefgh');
    });

    test('close while folding', () async {
      final pipe = Pipe(maxBufferSize: 100);
      final writeStarted = Completer<void>();
      final release = Completer<void>();
      final foldedSink = _BlockingWriteSink(writeStarted, release);
      final data = [1, 2, 3, 4, 5, 6, 7, 8];

      final pipeSink = pipe.sink();
      await pipeSink.writeBytes(Uint8List.fromList(data));
      await pipeSink.emit();

      final foldFuture = pipe.fold(foldedSink);
      await writeStarted.future;
      await pipeSink.close();
      release.complete();

      expect(await foldFuture, data.length);
      expect(foldedSink.data.readByteArray(), data);
    });

    test('folding twice throws', () async {
      final pipe = Pipe(maxBufferSize: 128);
      await pipe.sink().close();
      expect(await pipe.fold(_CollectingSink()), 0);
      await expectLater(pipe.fold(_CollectingSink()), throwsStateError);
    });

    test('cancel prevents sink write', () async {
      final pipe = Pipe(maxBufferSize: 8);
      pipe.cancel();
      final sink = pipe.sink();
      await sink.writeString('hello world');
      await expectLater(sink.emit(), throwsStateError);
    });

    test('cancel prevents sink flush', () async {
      final pipe = Pipe(maxBufferSize: 8);
      pipe.cancel();
      await expectLater(pipe.sink().flush(), throwsStateError);
    });

    test('sink close after cancel does not throw', () async {
      final pipe = Pipe(maxBufferSize: 8);
      pipe.cancel();
      await pipe.sink().close();
    });

    test('cancel prevents source read', () async {
      final pipe = Pipe(maxBufferSize: 8);
      pipe.cancel();
      final source = pipe.source();
      expect(await source.readByteArray(), isEmpty);
    });

    test('source close after cancel does not throw', () async {
      final pipe = Pipe(maxBufferSize: 8);
      pipe.cancel();
      await pipe.source().close();
    });

    test('closing another sink handle unblocks blocked write', () async {
      final pipe = Pipe(maxBufferSize: 2);
      final sink1 = pipe.sink();
      final sink2 = pipe.sink();
      await sink1.writeString('abcd');
      final emitFuture = sink1.emit();
      final emitExpectation = expectLater(emitFuture, throwsStateError);
      await _pump();
      await sink2.close();
      await emitExpectation;
      expect(sink1.buffer.size, 2);
      expect(await pipe.source().readString(byteCount: 2), 'ab');
    });

    test('cancel clears bytes prefetched by buffered source', () async {
      final pipe = Pipe();
      final sink = pipe.sink();
      await sink.writeString('abc');
      await sink.emit();
      final source = pipe.source();
      expect(await source.readByte(), 0x61);
      pipe.cancel();
      await expectLater(source.readByte(), throwsA(isA<EOFException>()));
      expect(await source.readByteArray(), isEmpty);
    });

    test('cancel rejects writes on existing buffered sink wrapper', () async {
      final pipe = Pipe();
      final sink = pipe.sink();
      await sink.writeString('abc');
      pipe.cancel();
      await expectLater(sink.writeString('def'), throwsStateError);
      await expectLater(sink.flush(), throwsStateError);
      await sink.close();
      expect(sink.buffer.size, 0);
    });

    test('cancel interrupts sink write', () async {
      final pipe = Pipe(maxBufferSize: 4);
      final sink = pipe.sink();
      final source = pipe.source();
      await sink.writeString('abcdefgh');
      final emitFuture = sink.emit();
      await _pump();
      pipe.cancel();
      await expectLater(emitFuture, throwsStateError);
      await source.close();
    });

    test('cancel interrupts source read', () async {
      final pipe = Pipe(maxBufferSize: 8);
      final source = pipe.source();
      final readFuture = source.readByteArray();
      await _pump();
      pipe.cancel();
      expect(await readFuture, isEmpty);
      await pipe.sink().close();
    });

    test('Future.timeout can time out a blocked sink write', () async {
      final pipe = Pipe(maxBufferSize: 3);
      final sink = pipe.sink();
      await sink.writeString('abc');
      await sink.emit();
      await sink.writeString('def');
      final emitFuture = sink.emit();
      final stopwatch = Stopwatch()..start();
      await expectLater(
        emitFuture.timeout(const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()),
      );
      expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(30));
      final source = pipe.source();
      expect(await source.readString(byteCount: 3), 'abc');
      await emitFuture;
      expect(await source.readString(byteCount: 3), 'def');
      await sink.close();
      await source.close();
    });

    test('Future.timeout can time out an empty source read', () async {
      final pipe = Pipe(maxBufferSize: 3);
      final source = pipe.source();
      final buffer = Buffer();
      final readFuture = source.read(buffer, 6);
      final stopwatch = Stopwatch()..start();
      await expectLater(
        readFuture.timeout(const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()),
      );
      expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(30));
      expect(buffer.size, 0);
      pipe.cancel();
      expect(await readFuture, -1);
      await source.close();
    });

    test('large dataset preserves hashes', () async {
      final pipe = Pipe(maxBufferSize: 1000);
      final writer = AsyncHashingSink.sha1(pipe.sink());
      final reader = pipe.source();
      final readerSink = AsyncHashingSink.sha1(asyncBlackholeSink());

      final writeFuture = () async {
        for (var i = 0; i < 32; i++) {
          final chunk = Uint8List(8192);
          for (var j = 0; j < chunk.length; j++) {
            chunk[j] = (i * 31 + j * 7) & 0xFF;
          }
          final buffer = Buffer()..writeBytes(chunk);
          await writer.write(buffer, chunk.length);
        }
        await writer.close();
        return writer.hash;
      }();

      final readFuture = () async {
        final buffer = Buffer();
        while (await reader.read(buffer, 8192) != -1) {
          await readerSink.write(buffer, buffer.size);
        }
        await reader.close();
        return readerSink.hash;
      }();

      final hashes = await Future.wait([writeFuture, readFuture]);
      expect(hashes[0], hashes[1]);
    });
  });
}
