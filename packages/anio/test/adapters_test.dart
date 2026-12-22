import 'dart:async';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

final class _RecordingSyncSource implements Source {
  _RecordingSyncSource(this.data);

  final Buffer data;
  int closeCount = 0;

  @override
  int read(Buffer sink, int byteCount) => data.read(sink, byteCount);

  @override
  void close() {
    closeCount++;
  }
}

final class _RecordingAsyncSource implements AsyncSource {
  _RecordingAsyncSource(this.data);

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

final class _RecordingSyncSink implements Sink {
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

final class _RecordingAsyncSink implements AsyncSink {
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
  group('Stream adapters', () {
    test('asSource reads chunks and skips empty chunks', () async {
      final source = Stream<List<int>>.fromIterable([
        [],
        [1, 2],
        [],
        [3, 4, 5],
      ]).asSource();
      final buffer = Buffer();
      expect(await source.read(buffer, 2), 2);
      expect(buffer.readByteArray(), [1, 2]);
      expect(await source.read(buffer, 10), 3);
      expect(buffer.readByteArray(), [3, 4, 5]);
      expect(await source.read(buffer, 10), -1);
      await source.close();
    });

    test('asSource respects byteCount smaller than chunk', () async {
      final source = Stream<List<int>>.value([1, 2, 3, 4]).asSource();
      final buffer = Buffer();
      expect(await source.read(buffer, 2), 2);
      expect(buffer.readByteArray(), [1, 2]);
      expect(await source.read(buffer, 2), 2);
      expect(buffer.readByteArray(), [3, 4]);
      expect(await source.read(buffer, 1), -1);
    });

    test('asSource zero byte read', () async {
      final source = Stream<List<int>>.value([1]).asSource();
      expect(await source.read(Buffer(), 0), 0);
      await source.close();
    });

    test('asSource rejects negative byteCount', () async {
      final source = Stream<List<int>>.value([1]).asSource();
      await expectLater(source.read(Buffer(), -1), throwsRangeError);
      await source.close();
    });

    test('asSource closed state', () async {
      final source = Stream<List<int>>.value([1]).asSource();
      await source.close();
      await expectLater(source.read(Buffer(), 1), throwsStateError);
    });

    test('asSource propagates stream errors', () async {
      final source = Stream<List<int>>.error(StateError('boom')).asSource();
      await expectLater(source.read(Buffer(), 1), throwsStateError);
      await source.close();
    });

    test('asSource propagates errors after reading earlier data', () async {
      final controller = StreamController<List<int>>();
      final source = controller.stream.asSource();
      controller.add([1, 2]);
      controller.addError(StateError('boom'));
      controller.close();
      final buffer = Buffer();
      expect(await source.read(buffer, 2), 2);
      expect(buffer.readByteArray(), [1, 2]);
      await expectLater(source.read(buffer, 2), throwsStateError);
      await source.close();
      await controller.done;
    });

    test('asSource close cancels subscription', () async {
      final controller = StreamController<List<int>>();
      var cancelled = false;
      controller.onCancel = () {
        cancelled = true;
      };
      final source = controller.stream.asSource();
      final readFuture = source.read(Buffer(), 1);
      await Future<void>.delayed(Duration.zero);
      await source.close();
      expect(await readFuture, -1);
      expect(cancelled, isTrue);
      await controller.close();
    });

    test('asSource supports Future.timeout at the call site', () async {
      final controller = StreamController<List<int>>();
      final source = controller.stream.asSource();
      await expectLater(
        source.read(Buffer(), 1).timeout(const Duration(milliseconds: 20)),
        throwsA(isA<TimeoutException>()),
      );
      await source.close();
      await controller.close();
    });

    test('asSink writes bytes and flushes', () async {
      final controller = StreamController<List<int>>();
      final chunks = <List<int>>[];
      controller.stream.listen(chunks.add);
      final sink = controller.sink.asSink();
      final source = Buffer()..writeString('abc');
      await sink.write(source, 3);
      expect(source.length, 0);
      await sink.flush();
      await Future<void>.delayed(Duration.zero);
      expect(chunks, [
        [97, 98, 99],
      ]);
      await sink.close();
      await controller.close();
    });

    test('asSink zero byte write is no-op', () async {
      final controller = StreamController<List<int>>();
      final chunks = <List<int>>[];
      controller.stream.listen(chunks.add);
      final sink = controller.sink.asSink();
      await sink.write(Buffer(), 0);
      await Future<void>.delayed(Duration.zero);
      expect(chunks, isEmpty);
      await sink.close();
      await controller.close();
    });

    test('asSink rejects invalid byteCount and closed state', () async {
      final controller = StreamController<List<int>>();
      controller.stream.listen((_) {});
      final sink = controller.sink.asSink();
      await expectLater(
          sink.write(Buffer()..writeString('a'), 2), throwsRangeError);
      await expectLater(sink.write(Buffer(), -1), throwsRangeError);
      await sink.close();
      await expectLater(sink.write(Buffer(), 0), throwsStateError);
      await expectLater(sink.flush(), throwsStateError);
      await controller.close();
    });

    test('asSink close is idempotent', () async {
      final controller = StreamController<List<int>>();
      controller.stream.listen((_) {});
      final sink = controller.sink.asSink();
      await sink.close();
      await sink.close();
      await controller.close();
    });

    test('asSink write fails after underlying stream sink closes', () async {
      final controller = StreamController<List<int>>();
      controller.stream.listen((_) {});
      final sink = controller.sink.asSink();
      await controller.close();
      await expectLater(
        sink.write(Buffer()..writeString('a'), 1),
        throwsStateError,
      );
    });

    test('asSink write leaves source intact when the stream sink rejects',
        () async {
      final controller = StreamController<List<int>>();
      controller.stream.listen((_) {});
      final sink = controller.sink.asSink();
      final source = Buffer()..writeString('abc');
      await controller.close();
      await expectLater(sink.write(source, 3), throwsStateError);
      expect(source.readString(), 'abc');
    });

    test('asSink partial byteCount leaves the rest in source', () async {
      final controller = StreamController<List<int>>();
      final chunks = <List<int>>[];
      controller.stream.listen(chunks.add);
      final sink = controller.sink.asSink();
      final source = Buffer()..writeString('abc');
      await sink.write(source, 2);
      await Future<void>.delayed(Duration.zero);
      expect(chunks, [
        [97, 98],
      ]);
      expect(source.readString(), 'c');
      await sink.close();
      await controller.close();
    });

    test('buffered asSink keeps bytes when the stream sink is closed',
        () async {
      final controller = StreamController<List<int>>();
      controller.stream.listen((_) {});
      final buffered = controller.sink.asSink().buffer();
      await buffered.writeString('abc');
      await controller.close();
      await expectLater(buffered.flush(), throwsStateError);
      expect(buffered.buffer.readString(), 'abc');
    });

    test('asSource reads many chunks one at a time', () async {
      final chunks = List<List<int>>.generate(5000, (i) => [i & 0xFF]);
      final source = Stream<List<int>>.fromIterable(chunks).asSource();
      final buffer = Buffer();
      for (var i = 0; i < chunks.length; i++) {
        expect(await source.read(buffer, 1), 1);
      }
      expect(buffer.length, chunks.length);
      expect(await source.read(buffer, 1), -1);
      await source.close();
    });
  });

  group('Forwarding', () {
    test('ForwardingSource delegates', () {
      final delegate = _RecordingSyncSource(Buffer()..writeString('abc'));
      final forwarding = ForwardingSource(delegate);
      final buffer = Buffer();
      expect(forwarding.read(buffer, 3), 3);
      expect(buffer.readString(), 'abc');
      forwarding.close();
      expect(delegate.closeCount, 1);
      expect(forwarding.toString(), contains('ForwardingSource'));
    });

    test('ForwardingSink delegates', () {
      final delegate = _RecordingSyncSink();
      final forwarding = ForwardingSink(delegate);
      final source = Buffer()..writeString('abc');
      forwarding.write(source, 3);
      forwarding.flush();
      forwarding.close();
      expect(delegate.data.readString(), 'abc');
      expect(delegate.flushCount, 1);
      expect(delegate.closeCount, 1);
      expect(forwarding.toString(), contains('ForwardingSink'));
    });

    test('AsyncForwardingSource delegates asynchronously', () async {
      final delegate = _RecordingAsyncSource(Buffer()..writeString('abc'));
      final forwarding = AsyncForwardingSource(delegate);
      final buffer = Buffer();
      expect(await forwarding.read(buffer, 3), 3);
      expect(buffer.readString(), 'abc');
      await forwarding.close();
      expect(delegate.closeCount, 1);
      expect(forwarding.toString(), contains('AsyncForwardingSource'));
    });

    test('AsyncForwardingSink delegates asynchronously', () async {
      final delegate = _RecordingAsyncSink();
      final forwarding = AsyncForwardingSink(delegate);
      final source = Buffer()..writeString('abc');
      await forwarding.write(source, 3);
      await forwarding.flush();
      await forwarding.close();
      expect(delegate.data.readString(), 'abc');
      expect(delegate.flushCount, 1);
      expect(delegate.closeCount, 1);
      expect(forwarding.toString(), contains('AsyncForwardingSink'));
    });
  });

  group('Blackhole sinks', () {
    test('sync blackhole discards bytes', () {
      final sink = blackholeSink();
      final source = Buffer()..writeString('abc');
      sink.write(source, 3);
      sink.flush();
      sink.close();
      expect(source.length, 0);
      expect(() => sink.write(Buffer()..writeString('a'), 2), throwsRangeError);
      expect(() => sink.write(Buffer(), -1), throwsRangeError);
    });

    test('async blackhole discards bytes', () async {
      final sink = asyncBlackholeSink();
      final source = Buffer()..writeString('abc');
      await sink.write(source, 3);
      await sink.flush();
      await sink.close();
      expect(source.length, 0);
      await expectLater(
        sink.write(Buffer()..writeString('a'), 2),
        throwsRangeError,
      );
      await expectLater(sink.write(Buffer(), -1), throwsRangeError);
    });
  });

  group('Buffer extensions', () {
    test('buffer returns same object when already buffered', () {
      final Source syncSource = Buffer()..writeString('abc');
      expect(syncSource.buffer(), same(syncSource));
      final asyncSource = _RecordingAsyncSource(Buffer()..writeString('abc'));
      final buffered = asyncSource.buffer();
      expect(buffered, isA<RealAsyncBufferedSource>());
      expect(buffered.buffer, isA<Buffer>());
      final Sink syncSink = Buffer();
      expect(syncSink.buffer(), same(syncSink));
      final asyncSink = _RecordingAsyncSink();
      final asyncBuffered = asyncSink.buffer();
      expect(asyncBuffered, isA<RealAsyncBufferedSink>());
      expect(asyncBuffered.buffer, isA<Buffer>());
    });

    test('Source.asStream reads into stream', () async {
      final source = _RecordingSyncSource(Buffer()..writeString('abcdef'));
      final chunks = await source.asStream(chunkSize: 2).toList();
      expect(chunks, [
        [97, 98],
        [99, 100],
        [101, 102],
      ]);
    });

    test('AsyncSource.asStream reads into stream', () async {
      final source = _RecordingAsyncSource(Buffer()..writeString('abcdef'));
      final chunks = await source.asStream(chunkSize: 3).toList();
      expect(chunks, [
        [97, 98, 99],
        [100, 101, 102],
      ]);
    });

    test('asStream rejects non-positive chunk size', () async {
      final source = Stream<List<int>>.empty().asSource();
      await expectLater(
          source.asStream(chunkSize: 0).toList(), throwsArgumentError);
      final syncSource = _RecordingSyncSource(Buffer()..writeString('a'));
      await expectLater(
          syncSource.asStream(chunkSize: 0).toList(), throwsArgumentError);
    });

    test('readAll forwards through buffer', () async {
      final syncSource = _RecordingSyncSource(Buffer()..writeString('abc'));
      final syncSink = _RecordingSyncSink();
      expect(syncSource.readAll(syncSink), 3);
      expect(syncSink.data.readString(), 'abc');

      final asyncSource = _RecordingAsyncSource(Buffer()..writeString('def'));
      final asyncSink = _RecordingAsyncSink();
      expect(await asyncSource.readAll(asyncSink), 3);
      expect(asyncSink.data.readString(), 'def');
    });
  });
}
