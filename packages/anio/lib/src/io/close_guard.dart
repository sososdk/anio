part of '../../anio.dart';

/// Shared close state for sources, sinks, and adapters.
mixin _CloseGuard {
  bool _closed = false;
  Future<void>? _closeFuture;

  /// Whether this object has been closed.
  bool get _isClosed => _closed;

  /// Throws a [StateError] if this object is already closed.
  void _checkOpen([String message = 'closed']) {
    if (_closed) throw StateError(message);
  }

  /// Marks this object as closed and returns whether it was open before.
  bool _beginClose() {
    if (_closed) return false;
    _closed = true;
    return true;
  }

  /// Marks this object as closed without running close side effects.
  void _markClosed() {
    _closed = true;
  }

  /// Runs [action] at most once and returns the same close future on retries.
  Future<void> _closeOnce(Future<void> Function() action) {
    final existing = _closeFuture;
    if (existing != null) return existing;
    if (!_beginClose()) return Future<void>.value();
    final future = Future<void>.sync(action);
    _closeFuture = future;
    return future;
  }
}
