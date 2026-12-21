part of '../../anio.dart';

/// Runs asynchronous operations one at a time in the order they are scheduled.
///
/// The first operation starts immediately. Each later operation starts after
/// the previous one has finished, whether it succeeded or failed. A failing
/// operation completes its own future with the error and does not stop later
/// operations from running.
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
  /// is queued.
  Future<T> schedule<T>(Future<T> Function() action) {
    final pending = _pending;
    final Future<T> result;
    if (pending == null) {
      try {
        result = action();
      } catch (error, stackTrace) {
        return Future<T>.error(error, stackTrace);
      }
    } else {
      result = pending.then((_) => action());
    }
    // Track completion separately so that a failed operation does not stop
    // the operations scheduled after it.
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
}
