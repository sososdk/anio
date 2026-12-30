import 'dart:async';

/// Wraps a single-subscription byte stream so [close] can cancel it even when
/// it has never been listened to.
///
/// This is an internal helper shared by the manager and `HttpFetcher`; it is
/// not exported from the public library.
final class CloseableStream {
  /// Wraps [inner].
  CloseableStream(this._inner) {
    _controller = StreamController<List<int>>(
      onListen: _start,
      onPause: () => _subscription?.pause(),
      onResume: () => _subscription?.resume(),
      onCancel: close,
    );
    stream = _controller.stream;
  }

  final Stream<List<int>> _inner;
  late final StreamController<List<int>> _controller;

  /// The wrapped single-subscription stream.
  late final Stream<List<int>> stream;

  StreamSubscription<List<int>>? _subscription;
  bool _started = false;
  Future<void>? _closeFuture;

  void _start() {
    if (_started) return;
    _started = true;
    _subscription = _inner.listen(
      (chunk) {
        if (!_controller.isClosed) _controller.add(chunk);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_controller.isClosed) _controller.addError(error, stackTrace);
      },
      onDone: () {
        if (!_controller.isClosed) _controller.close();
      },
    );
  }

  /// Cancels the underlying stream subscription and closes [stream].
  Future<void> close() => _closeFuture ??= _closeImpl();

  Future<void> _closeImpl() async {
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) {
      try {
        await subscription.cancel();
      } catch (_) {}
    } else if (!_started) {
      _started = true;
      try {
        final cancelSubscription = _inner.listen(null, cancelOnError: true);
        await cancelSubscription.cancel();
      } catch (_) {}
    }
    if (!_controller.isClosed) {
      try {
        _controller.close();
      } catch (_) {}
    }
  }
}
