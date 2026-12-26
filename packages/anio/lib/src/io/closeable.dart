part of '../../anio.dart';

/// A resource with a synchronous `close` method that can be managed with `use`.
///
/// [Source], [Sink], and [Buffer] all implement this interface. Custom classes
/// can implement [Closeable] to use [CloseableUseExtension.use].
abstract interface class Closeable {
  /// Closes this resource and releases any associated resources.
  void close();
}

/// A resource with an asynchronous `close` method managed with `use`.
///
/// [AsyncSource] and [AsyncSink] implement this interface. Custom classes with
/// a `Future<void> close()` method can implement [AsyncCloseable].
abstract interface class AsyncCloseable {
  /// Closes this resource and releases any associated resources.
  Future<void> close();
}

/// Runs a callback with a closeable resource and closes it afterwards.
extension CloseableUseExtension<T extends Closeable> on T {
  /// Calls [action] with this resource, then closes the resource.
  ///
  /// The resource is closed whether [action] returns normally or throws. If
  /// [action] throws and closing also throws, the closing error is ignored and
  /// the original [action] error is rethrown with its original stack trace. If
  /// [action] succeeds and closing throws, the closing error is propagated.
  ///
  /// Closing is idempotent for built-in resources, so closing the resource
  /// manually inside [action] is safe but unnecessary. Do not use the resource
  /// after this method returns.
  R use<R>(R Function(T resource) action) {
    Object? error;
    StackTrace? stackTrace;
    R? result;
    try {
      result = action(this);
    } catch (e, st) {
      error = e;
      stackTrace = st;
    }

    try {
      close();
    } catch (closeError, closeStackTrace) {
      if (error == null) {
        Error.throwWithStackTrace(closeError, closeStackTrace);
      }
    }

    final failure = error;
    if (failure != null) {
      Error.throwWithStackTrace(failure, stackTrace!);
    }
    return result as R;
  }
}

/// Runs a callback with an asynchronously closeable resource and closes it.
extension AsyncCloseableUseExtension<T extends AsyncCloseable> on T {
  /// Calls [action] with this resource, awaits it, then closes the resource.
  ///
  /// [action] may return a plain value or a `Future`. Closing always runs and
  /// is awaited. If [action] fails and closing also fails, the closing error is
  /// ignored and the original [action] error is rethrown with its original
  /// stack trace. If [action] succeeds and closing fails, the closing error is
  /// propagated.
  ///
  /// Closing is idempotent for built-in resources, so closing the resource
  /// manually inside [action] is safe but unnecessary. Do not use the resource
  /// after this method completes.
  Future<R> use<R>(FutureOr<R> Function(T resource) action) async {
    Object? error;
    StackTrace? stackTrace;
    R? result;
    try {
      result = await action(this);
    } catch (e, st) {
      error = e;
      stackTrace = st;
    }

    try {
      await close();
    } catch (closeError, closeStackTrace) {
      if (error == null) {
        Error.throwWithStackTrace(closeError, closeStackTrace);
      }
    }

    final failure = error;
    if (failure != null) {
      Error.throwWithStackTrace(failure, stackTrace!);
    }
    return result as R;
  }
}
