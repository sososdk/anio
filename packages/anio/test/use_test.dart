import 'package:anio/anio.dart';
import 'package:test/test.dart';

final class _SyncBox with CloseGuard implements Closeable {
  _SyncBox({this.closeError});

  final Object? closeError;
  int closeCount = 0;

  @override
  void close() {
    if (!beginClose()) return;
    closeCount++;
    final err = closeError;
    if (err != null) throw err;
  }
}

final class _AsyncBox with CloseGuard implements AsyncCloseable {
  _AsyncBox({this.closeError});

  final Object? closeError;
  int closeCount = 0;

  @override
  Future<void> close() => closeOnce(() async {
        closeCount++;
        final err = closeError;
        if (err != null) throw err;
      });
}

final class _SyncResourceSource implements Source {
  _SyncResourceSource(this.closeable);

  final _SyncBox closeable;

  @override
  int read(Buffer sink, int byteCount) => 0;

  @override
  void close() => closeable.close();
}

final class _AsyncResourceSource implements AsyncSource {
  _AsyncResourceSource(this.closeable);

  final _AsyncBox closeable;

  @override
  Future<int> read(Buffer sink, int byteCount) async => -1;

  @override
  Future<void> close() => closeable.close();
}

void main() {
  group('sync Closeable.use', () {
    test('returns R directly without wrapping in Future and closes once', () {
      final box = _SyncBox();
      final int result = box.use((self) {
        expect(self, same(box));
        return 42;
      });
      expect(result, 42);
      expect(box.closeCount, 1);

      final buffer = Buffer()..writeString('abc');
      final len = buffer.use((b) => b.length);
      expect(len, 3);

      // Manual close inside action is harmless for CloseGuard-backed objects.
      final box2 = _SyncBox();
      final r2 = box2.use((b) {
        b.close();
        return 'ok';
      });
      expect(r2, 'ok');
      expect(box2.closeCount, 1);
    });

    test('works on Source and Sink interface static types', () {
      final sBox = _SyncBox();
      final Source source = _SyncResourceSource(sBox);
      final r = source.use((s) => s.runtimeType.toString());
      expect(r, isNotEmpty);
      expect(sBox.closeCount, 1);
    });

    test('propagates close error when action succeeds', () {
      final closeError = StateError('close failed');
      final box = _SyncBox(closeError: closeError);
      try {
        box.use((b) => 123);
        fail('expected close error');
      } catch (e) {
        expect(identical(e, closeError), isTrue);
      }
      expect(box.closeCount, 1);
    });

    test('preserves action error and stack trace when close also fails', () {
      final actionError = ArgumentError('action failed');
      final box = _SyncBox(closeError: StateError('close failed'));
      Object? caught;
      StackTrace? caughtStack;
      try {
        box.use<int>((b) => throw actionError);
      } catch (e, st) {
        caught = e;
        caughtStack = st;
      }
      expect(identical(caught, actionError), isTrue);
      expect(caughtStack, isNotNull);
      expect(caughtStack.toString(), isNotEmpty);
      expect(box.closeCount, 1);
    });
  });

  group('async AsyncCloseable.use', () {
    test('supports sync and async actions and awaits close', () async {
      final box = _AsyncBox();
      final syncResult = await box.use((b) => 'sync');
      expect(syncResult, 'sync');

      final asyncResult = await box2Helper();
      expect(asyncResult, 7);
      expect(box.closeCount, 1);
      expect(box.isClosed, isTrue);
    });

    test('works on AsyncSource and AsyncSink static types', () async {
      final box = _AsyncBox();
      final AsyncSource source = _AsyncResourceSource(box);
      final result = await source.use((s) async {
        final buf = Buffer();
        expect(await s.read(buf, 4), -1);
        return 'done';
      });
      expect(result, 'done');
      expect(box.closeCount, 1);
    });

    test('propagates close error on success and keeps action error otherwise',
        () async {
      final closeError = StateError('async close failed');
      final box1 = _AsyncBox(closeError: closeError);
      try {
        await box1.use((b) async => 1);
        fail('expected close error');
      } catch (e) {
        expect(identical(e, closeError), isTrue);
      }

      final actionError = StateError('async action failed');
      final box2 = _AsyncBox(closeError: StateError('ignored close error'));
      try {
        await box2.use<int>((b) async => throw actionError);
        fail('expected action error');
      } catch (e) {
        expect(identical(e, actionError), isTrue);
      }
      expect(box2.closeCount, 1);
    });
  });
}

Future<int> box2Helper() async {
  final box = _AsyncBox();
  final result = await box.use((b) async {
    await Future<void>.delayed(Duration.zero);
    return 7;
  });
  expect(box.closeCount, 1);
  return result;
}
