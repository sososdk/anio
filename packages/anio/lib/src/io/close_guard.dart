part of '../../anio.dart';

/// Tracks the open or closed state of a source, sink, or adapter.
///
/// Mix this into custom [Source], [Sink], [AsyncSource], or [AsyncSink]
/// implementations to share the close bookkeeping used by the library:
///
/// ```dart
/// final class MemorySink with CloseGuard implements Sink {
///   final Buffer _buffer = Buffer();
///
///   @override
///   void write(Buffer source, int byteCount) {
///     checkOpen();
///     _buffer.write(source, byteCount);
///   }
///
///   @override
///   void flush() {
///     checkOpen();
///   }
///
///   @override
///   void close() {
///     if (!beginClose()) return;
///     // Release resources.
///   }
/// }
/// ```
///
/// Asynchronous implementations can use [closeOnce] so repeated calls share a
/// single close future:
///
/// ```dart
/// final class MemoryAsyncSink with CloseGuard implements AsyncSink {
///   @override
///   Future<void> write(Buffer source, int byteCount) async {
///     checkOpen();
///     // ...
///   }
///
///   @override
///   Future<void> flush() async {
///     checkOpen();
///   }
///
///   @override
///   Future<void> close() => closeOnce(() async {
///     // Release resources.
///   });
/// }
/// ```
///
/// [checkOpen], [beginClose], [markClosed], and [closeOnce] change or enforce
/// the close state. They are implementation helpers intended to be called from
/// inside the class that mixes in this mixin, not on library-provided
/// instances. They are annotated with [protected], so calling them on an
/// instance from outside the mixing class produces an analyzer warning.
mixin CloseGuard {
  bool _closed = false;
  Future<void>? _closeFuture;

  /// Whether this object has been closed.
  bool get isClosed => _closed;

  /// Throws a [StateError] if this object is already closed.
  ///
  /// The error message defaults to `closed` and can be customized with
  /// [message].
  @protected
  void checkOpen([String message = 'closed']) {
    if (_closed) throw StateError(message);
  }

  /// Marks this object as closed and returns whether it was open before.
  ///
  /// Returns `false` when the object was already closed. Synchronous
  /// implementations typically use this at the start of `close()` so that
  /// close side effects run at most once:
  ///
  /// ```dart
  /// @override
  /// void close() {
  ///   if (!beginClose()) return;
  ///   // Release resources.
  /// }
  /// ```
  @protected
  bool beginClose() {
    if (_closed) return false;
    _closed = true;
    return true;
  }

  /// Marks this object as closed without running close side effects.
  ///
  /// Use this when closing the object only changes its own state and needs no
  /// cleanup, such as a view whose close must not close the underlying source
  /// or sink.
  @protected
  void markClosed() {
    _closed = true;
  }

  /// Runs [action] at most once and returns the same close future on retries.
  ///
  /// The first call marks the object as closed and runs [action]. Later calls
  /// return the same future without running [action] again, including when
  /// [action] completes with an error. If the object was already closed with
  /// [beginClose] or [markClosed], returns a completed future without running
  /// [action].
  @protected
  Future<void> closeOnce(Future<void> Function() action) {
    final existing = _closeFuture;
    if (existing != null) return existing;
    if (!beginClose()) return Future<void>.value();
    final completer = Completer<void>();
    _closeFuture = completer.future;
    Future<void>.sync(action).then(
      (_) => completer.complete(),
      onError: (Object error, StackTrace stackTrace) {
        completer.completeError(error, stackTrace);
      },
    );
    return completer.future;
  }
}
