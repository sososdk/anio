part of '../../anio.dart';

/// Runs asynchronous operations one at a time in the order they are scheduled.
///
/// The first operation starts immediately. Each later operation starts after
/// the previous one has finished, whether it succeeded or failed. A failing
/// operation completes its own future with the error and does not stop later
/// operations from running. Operations scheduled from inside a running
/// operation wait for that operation to finish like any other operation.
///
/// ```dart
/// final queue = OperationQueue();
///
/// Future<void> append(String entry) => queue.schedule(() async {
///       // At most one append runs at a time.
///     });
///
/// Future<int> count() => queue.schedule(() async => 42);
/// ```
///
/// The library uses this queue to serialize the overlapping calls of
/// [RealAsyncBufferedSource] and [RealAsyncBufferedSink].
final class OperationQueue {
  /// Creates an empty operation queue.
  OperationQueue();

  Future<void>? _pending;

  /// Schedules [action] after the operations already in the queue and completes
  /// with the result of [action].
  ///
  /// When the queue is idle, [action] starts immediately. Otherwise it starts
  /// once the earlier operations have finished. If [action] throws
  /// synchronously, the returned future completes with that error and nothing
  /// stays queued. Scheduling from inside [action] queues the new operation
  /// behind [action], so a running operation must not await an operation it
  /// schedules.
  Future<T> schedule<T>(Future<T> Function() action) {
    final pending = _pending;
    if (pending != null) {
      final result = pending.then((_) => action());
      late final Future<void> tail;
      tail = result.then<void>(
        (_) {
          if (identical(_pending, tail)) _pending = null;
        },
        onError: (Object error, StackTrace stackTrace) {
          if (identical(_pending, tail)) _pending = null;
        },
      );
      _pending = tail;
      return result;
    }
    // Reserve the queue before starting [action] so that operations scheduled
    // from inside [action] wait for it to finish.
    final done = Completer<void>();
    _pending = done.future;
    final Future<T> result;
    try {
      result = action();
    } catch (error, stackTrace) {
      _finish(done);
      return Future<T>.error(error, stackTrace);
    }
    result.then<void>(
      (_) => _finish(done),
      onError: (Object error, StackTrace stackTrace) => _finish(done),
    );
    return result;
  }

  void _finish(Completer<void> done) {
    if (identical(_pending, done.future)) _pending = null;
    if (!done.isCompleted) done.complete();
  }
}
