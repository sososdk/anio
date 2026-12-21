part of '../../anio.dart';

/// Runs asynchronous operations one at a time in the order they are scheduled.
///
/// The first operation starts immediately. Each later operation starts after
/// the previous one has finished, whether it succeeded or failed. A failing
/// operation completes its own future with the error and does not stop later
/// operations from running.
final class _OperationQueue {
  Future<void>? _pending;

  /// Schedules [action] after the operations already in the queue.
  Future<void> schedule(Future<void> Function() action) {
    final pending = _pending;
    if (pending == null) {
      final Future<void> result;
      try {
        result = action();
      } catch (error, stackTrace) {
        return Future<void>.error(error, stackTrace);
      }
      final completer = Completer<void>();
      late final Future<void> tail;
      tail = result.then(
        (_) {
          if (identical(_pending, tail)) _pending = null;
          completer.complete();
        },
        onError: (Object error, StackTrace stackTrace) {
          if (identical(_pending, tail)) _pending = null;
          completer.completeError(error, stackTrace);
        },
      );
      _pending = tail;
      return completer.future;
    }
    final completer = Completer<void>();
    late final Future<void> tail;
    tail = pending.then((_) async {
      try {
        await action();
        completer.complete();
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        if (identical(_pending, tail)) _pending = null;
      }
    });
    _pending = tail;
    return completer.future;
  }

  /// Schedules [action] like [schedule] and completes with its result.
  Future<T> scheduleResult<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    schedule(() async {
      completer.complete(await action());
    }).catchError((Object error, StackTrace stackTrace) {
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    });
    return completer.future;
  }
}
