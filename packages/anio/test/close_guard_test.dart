import 'dart:async';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

final class _PlainGuard with CloseGuard {
  void ensureOpen([String? message]) {
    if (message == null) {
      checkOpen();
    } else {
      checkOpen(message);
    }
  }

  bool begin() => beginClose();

  void mark() => markClosed();

  Future<void> runClose(Future<void> Function() action) => closeOnce(action);
}

final class _CountingSink with CloseGuard implements Sink {
  int closeCalls = 0;

  void mark() => markClosed();

  @override
  void write(Buffer source, int byteCount) {
    checkOpen();
  }

  @override
  void flush() {
    checkOpen();
  }

  @override
  void close() {
    if (!beginClose()) return;
    closeCalls++;
  }
}

final class _CountingAsyncSink with CloseGuard implements AsyncSink {
  _CountingAsyncSink(this._onClose);

  final Future<void> Function() _onClose;
  int closeCalls = 0;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    checkOpen();
  }

  @override
  Future<void> flush() async {
    checkOpen();
  }

  @override
  Future<void> close() => closeOnce(() async {
        closeCalls++;
        await _onClose();
      });
}

void main() {
  group('CloseGuard', () {
    test('starts open and checkOpen passes', () {
      final guard = _PlainGuard();
      expect(guard.isClosed, isFalse);
      guard.ensureOpen();
    });

    test('checkOpen throws default message when marked closed', () {
      final guard = _PlainGuard()..mark();
      expect(guard.isClosed, isTrue);
      expect(
        guard.ensureOpen,
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'closed'),
        ),
      );
    });

    test('checkOpen throws custom message', () {
      final guard = _PlainGuard()..mark();
      expect(
        () => guard.ensureOpen('accumulator closed'),
        throwsA(
          isA<StateError>()
              .having((e) => e.message, 'message', 'accumulator closed'),
        ),
      );
    });

    test('beginClose returns true once and then false', () {
      final guard = _PlainGuard();
      expect(guard.begin(), isTrue);
      expect(guard.isClosed, isTrue);
      expect(guard.begin(), isFalse);
    });

    test('markClosed sets closed without running close side effects', () {
      final sink = _CountingSink()..mark();
      expect(sink.isClosed, isTrue);
      sink.close();
      expect(sink.closeCalls, 0);
    });

    test('sync close runs once and rejects writes after close', () {
      final sink = _CountingSink();
      sink.write(Buffer(), 0);
      sink.flush();
      sink.close();
      sink.close();
      expect(sink.closeCalls, 1);
      expect(sink.isClosed, isTrue);
      expect(() => sink.write(Buffer(), 0), throwsStateError);
      expect(sink.flush, throwsStateError);
    });

    test('closeOnce runs action once and returns the same future', () async {
      final release = Completer<void>();
      final sink = _CountingAsyncSink(() => release.future);

      final first = sink.close();
      final second = sink.close();
      expect(identical(first, second), isTrue);
      expect(sink.isClosed, isTrue);
      expect(sink.closeCalls, 1);
      await expectLater(sink.write(Buffer(), 0), throwsStateError);
      await expectLater(sink.flush(), throwsStateError);

      release.complete();
      await Future.wait([first, second]);
      await sink.close();
      expect(sink.closeCalls, 1);
    });

    test('closeOnce does not run action when already closed', () async {
      final guard = _PlainGuard()..begin();
      var ran = false;
      await guard.runClose(() async {
        ran = true;
      });
      expect(ran, isFalse);

      final marked = _PlainGuard()..mark();
      await marked.runClose(() async {
        ran = true;
      });
      expect(ran, isFalse);
    });

    test('closeOnce returns the same failed future on retries', () async {
      final guard = _PlainGuard();
      var calls = 0;
      Future<void> fail() async {
        calls++;
        throw StateError('boom');
      }

      final first = guard.runClose(fail);
      await expectLater(first, throwsStateError);
      final second = guard.runClose(fail);
      expect(identical(first, second), isTrue);
      await expectLater(second, throwsStateError);
      expect(calls, 1);
      expect(guard.isClosed, isTrue);
    });

    test('closeOnce converts synchronous throws into failed futures', () async {
      final guard = _PlainGuard();
      final future = guard.runClose(() => throw StateError('sync boom'));
      await expectLater(
        future,
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'sync boom'),
        ),
      );
      expect(guard.isClosed, isTrue);
    });

    test('library implementations expose isClosed', () async {
      final sink = RealBufferedSink(blackholeSink());
      expect(sink.isClosed, isFalse);
      sink.close();
      expect(sink.isClosed, isTrue);

      final source = RealBufferedSource(Buffer()..writeString('abc'));
      expect(source.isClosed, isFalse);
      source.close();
      expect(source.isClosed, isTrue);

      final asyncSink = RealAsyncBufferedSink(asyncBlackholeSink());
      expect(asyncSink.isClosed, isFalse);
      await asyncSink.close();
      expect(asyncSink.isClosed, isTrue);

      final asyncSource = RealAsyncBufferedSource(
        Stream<List<int>>.value('abc'.codeUnits).asSource(),
      );
      expect(asyncSource.isClosed, isFalse);
      await asyncSource.close();
      expect(asyncSource.isClosed, isTrue);
    });
  });
}
