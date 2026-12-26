part of '../../anio.dart';

int _checkedLimitByteCount(int byteCount) {
  RangeError.checkNotNegative(byteCount, 'byteCount');
  return byteCount;
}

/// Limits a source to a fixed number of bytes.
///
/// Created with [SourceLimitExtension.limit] or
/// [AsyncSourceLimitExtension.limit].
///
/// Once [byteCount] bytes have been read, the wrapper reports end of input by
/// returning `-1` from `read` without touching the underlying source, unless
/// [throwIfSourceIsLonger] is true. With [throwIfSourceIsLonger] set, reaching
/// the end of the wrapper probes one extra byte from the underlying source
/// into an internal buffer rather than the caller's sink: an underlying end of
/// input returns `-1`, while an extra byte marks this wrapper as failed,
/// throws an [IOException], and causes subsequent `read` calls to throw a
/// [StateError].
///
/// Reading fewer than [byteCount] bytes before the underlying source reaches
/// end of input throws an [EOFException].
///
/// Closing the returned source closes the underlying source. After closing
/// this source, `read` throws a [StateError]. Callers must not run concurrent
/// `read` calls on the same wrapper.
extension SourceLimitExtension on Source {
  /// Returns a source that reads at most [byteCount] bytes from this source.
  ///
  /// [byteCount] must not be negative, or a [RangeError] is thrown
  /// synchronously when creating the wrapper. See [SourceLimitExtension] for
  /// end-of-input and failure behavior.
  Source limit(int byteCount, {bool throwIfSourceIsLonger = false}) =>
      _LimitedSource(
        this,
        _checkedLimitByteCount(byteCount),
        throwIfSourceIsLonger,
      );
}

/// Asynchronous counterpart to [SourceLimitExtension].
extension AsyncSourceLimitExtension on AsyncSource {
  /// Returns a source that reads at most [byteCount] bytes from this source.
  ///
  /// [byteCount] must not be negative, or a [RangeError] is thrown
  /// synchronously when creating the wrapper. See [SourceLimitExtension] for
  /// end-of-input and failure behavior.
  AsyncSource limit(int byteCount, {bool throwIfSourceIsLonger = false}) =>
      _AsyncLimitedSource(
        this,
        _checkedLimitByteCount(byteCount),
        throwIfSourceIsLonger,
      );
}

final class _LimitedSource with CloseGuard implements Source {
  _LimitedSource(this._source, this._limit, this._throwIfSourceIsLonger);

  final Source _source;
  final int _limit;
  final bool _throwIfSourceIsLonger;
  int _received = 0;
  bool _failed = false;

  @override
  int read(Buffer sink, int byteCount) {
    checkOpen();
    if (_failed) throw StateError('limit source failed');
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;

    final remaining = _limit - _received;
    if (remaining == 0) {
      if (!_throwIfSourceIsLonger) return -1;
      final probe = Buffer();
      final n = _source.read(probe, 1);
      if (n == -1) return -1;
      if (n == 0) throw StateError('Source returned 0 bytes');
      _failed = true;
      throw IOException('expected $_limit bytes, but source had more data');
    }

    final toRead = _min(byteCount, remaining);
    final n = _source.read(sink, toRead);
    if (n == -1) {
      throw EOFException('expected $_limit bytes but got $_received');
    }
    _received += n;
    return n;
  }

  @override
  void close() {
    if (!beginClose()) return;
    _source.close();
  }
}

final class _AsyncLimitedSource with CloseGuard implements AsyncSource {
  _AsyncLimitedSource(this._source, this._limit, this._throwIfSourceIsLonger);

  final AsyncSource _source;
  final int _limit;
  final bool _throwIfSourceIsLonger;
  int _received = 0;
  bool _failed = false;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    checkOpen();
    if (_failed) throw StateError('limit source failed');
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;

    final remaining = _limit - _received;
    if (remaining == 0) {
      if (!_throwIfSourceIsLonger) return -1;
      final probe = Buffer();
      final n = await _source.read(probe, 1);
      if (n == -1) return -1;
      if (n == 0) throw StateError('Source returned 0 bytes');
      _failed = true;
      throw IOException('expected $_limit bytes, but source had more data');
    }

    final toRead = _min(byteCount, remaining);
    final n = await _source.read(sink, toRead);
    if (n == -1) {
      throw EOFException('expected $_limit bytes but got $_received');
    }
    _received += n;
    return n;
  }

  @override
  Future<void> close() => closeOnce(() => _source.close());
}
