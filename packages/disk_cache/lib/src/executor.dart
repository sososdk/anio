part of '../disk_cache.dart';

/// Runs asynchronous actions one at a time in FIFO order.
///
/// A failing action does not prevent later actions from running; its error is
/// delivered only through the future returned to that action's caller.
final class _SerialExecutor {
  Future<void> _tail = Future<void>.value();

  Future<T> schedule<T>(FutureOr<T> Function() action) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        final result = await action();
        completer.complete(result);
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }
}
