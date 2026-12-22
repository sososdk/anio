import 'dart:async';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

void main() {
  group('OperationQueue', () {
    test('starts the first operation immediately', () async {
      final queue = OperationQueue();
      var started = false;
      final future = queue.schedule(() async {
        started = true;
      });
      expect(started, isTrue);
      await future;
    });

    test('completes with the result of the operation', () async {
      final queue = OperationQueue();
      expect(await queue.schedule(() async => 42), 42);
    });

    test('runs later operations after earlier ones finish', () async {
      final queue = OperationQueue();
      final gate = Completer<void>();
      final order = <String>[];
      final first = queue.schedule(() async {
        order.add('first');
        await gate.future;
      });
      var secondStarted = false;
      final second = queue.schedule(() async {
        secondStarted = true;
        order.add('second');
      });
      final third = queue.schedule(() async => order.add('third'));
      await Future<void>.delayed(Duration.zero);
      expect(order, ['first']);
      expect(secondStarted, isFalse);

      gate.complete();
      await Future.wait([first, second, third]);
      expect(order, ['first', 'second', 'third']);
    });

    test('queued operations complete with their own results', () async {
      final queue = OperationQueue();
      final gate = Completer<void>();
      final first = queue.schedule(() => gate.future);
      final results = [
        for (var i = 0; i < 10; i++) queue.schedule(() async => i * i),
      ];
      gate.complete();
      await first;
      expect(await Future.wait(results), [for (var i = 0; i < 10; i++) i * i]);
    });

    test(
        'an operation scheduled after the previous one finished starts at once',
        () async {
      final queue = OperationQueue();
      await queue.schedule(() async {});
      var started = false;
      final next = queue.schedule(() async {
        started = true;
      });
      expect(started, isTrue);
      await next;
    });

    test('a failing operation does not stop later operations', () async {
      final queue = OperationQueue();
      final order = <String>[];
      final failing = queue.schedule(() async {
        order.add('first');
        throw StateError('boom');
      });
      final later = queue.schedule(() async => order.add('second'));
      await expectLater(failing, throwsStateError);
      await later;
      expect(order, ['first', 'second']);
    });

    test('a failing queued operation does not stop later operations', () async {
      final queue = OperationQueue();
      final gate = Completer<void>();
      final first = queue.schedule(() => gate.future);
      final failing = queue.schedule<int>(() async {
        throw StateError('boom');
      });
      final later = queue.schedule(() async => 'ok');
      gate.complete();
      await first;
      await expectLater(failing, throwsStateError);
      expect(await later, 'ok');
    });

    test('a synchronous throw completes the future without queuing', () async {
      final queue = OperationQueue();
      final failing = queue.schedule(() => throw StateError('sync boom'));
      var ran = false;
      final next = queue.schedule(() async {
        ran = true;
      });
      expect(ran, isTrue);
      await expectLater(
        failing,
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'sync boom'),
        ),
      );
      await next;
    });

    test('a synchronous throw while queued completes the future', () async {
      final queue = OperationQueue();
      final gate = Completer<void>();
      final first = queue.schedule(() => gate.future);
      final failing = queue.schedule<int>(() => throw StateError('sync boom'));
      final later = queue.schedule(() async => 'ok');
      gate.complete();
      await first;
      await expectLater(failing, throwsStateError);
      expect(await later, 'ok');
    });

    test('reentrant schedule waits for the running operation', () async {
      final queue = OperationQueue();
      final log = <String>[];
      final gate = Completer<void>();
      final first = queue.schedule(() async {
        log.add('outer-start');
        queue.schedule(() async {
          log.add('inner');
        }).ignore();
        await gate.future;
        log.add('outer-end');
      });
      expect(log, ['outer-start']);
      gate.complete();
      await first;
      await Future<void>.delayed(Duration.zero);
      expect(log, ['outer-start', 'outer-end', 'inner']);
    });

    test('reentrant schedule queues behind the outer operation', () async {
      final queue = OperationQueue();
      final order = <String>[];
      final gate = Completer<void>();
      final outer = queue.schedule(() async {
        order.add('outer');
        queue.schedule(() async => order.add('inner')).ignore();
        await gate.future;
        order.add('outer-end');
      });
      gate.complete();
      await outer;
      await queue.schedule(() async => order.add('after'));
      expect(order, ['outer', 'outer-end', 'inner', 'after']);
    });

    test('reentrant schedule survives a synchronous throw', () async {
      final queue = OperationQueue();
      final order = <String>[];
      final failing = queue.schedule(() {
        queue.schedule(() async => order.add('inner')).ignore();
        throw StateError('sync boom');
      });
      await expectLater(failing, throwsStateError);
      await queue.schedule(() async => order.add('after'));
      expect(order, ['inner', 'after']);
    });

    test('overlapping operations keep their schedule order', () async {
      final queue = OperationQueue();
      final order = <int>[];
      final futures = [
        for (var i = 0; i < 50; i++)
          queue.schedule(() async {
            await Future<void>.delayed(Duration.zero);
            order.add(i);
          }),
      ];
      await Future.wait(futures);
      expect(order, List<int>.generate(50, (i) => i));
    });
  });
}
