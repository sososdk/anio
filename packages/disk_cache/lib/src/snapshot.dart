part of '../disk_cache.dart';

/// A read-only snapshot of a committed cache entry.
///
/// A snapshot opens all value sources when it is created so that reads observe
/// a single committed version. Each value's source is available through
/// [source] and can be closed individually (releasing its hold on the entry)
/// or together through [close]. Closing this snapshot closes all sources that
/// are still open and makes later [source] calls throw [StateError]; metadata
/// getters remain readable.
final class DiskCacheSnapshot with CloseGuard implements AsyncCloseable {
  DiskCacheSnapshot._(this._entry, this._sources);

  final DiskCacheEntry _entry;
  final List<_SnapshotSource> _sources;

  /// The cache key of this snapshot.
  String get key => _entry.key;

  /// Immutable metadata captured when this snapshot was opened.
  DiskCacheEntry get entry => _entry;

  /// Per-value byte lengths in index order.
  List<int> get lengths => _entry.lengths;

  /// Number of values in this snapshot.
  int get valueCount => _entry.valueCount;

  /// Returns the byte length of the value at [index].
  ///
  /// Throws [RangeError] when [index] is out of range.
  int length(int index) {
    RangeError.checkValueInInterval(index, 0, valueCount - 1, 'index');
    return _entry.lengths[index];
  }

  /// Returns the [AsyncSource] for the value at [index].
  ///
  /// Repeated calls with the same [index] return the same source instance.
  /// The source can be closed individually to release its hold on the entry,
  /// or closed together with the snapshot by calling [close]. Throws
  /// [StateError] after this snapshot has been closed and [RangeError] when
  /// [index] is out of range.
  AsyncSource source(int index) {
    checkOpen();
    RangeError.checkValueInInterval(index, 0, valueCount - 1, 'index');
    return _sources[index];
  }

  /// Reads all bytes of the value at [index] and closes that value's source.
  ///
  /// Throws [StateError] if the snapshot or that value's source is already
  /// closed, [RangeError] when [index] is out of range, and
  /// [FileSystemException] for I/O failures.
  Future<Uint8List> readBytes(int index) async {
    final source = this.source(index);
    return source.buffer().use((buffered) => buffered.readByteArray());
  }

  /// Closes all value sources that are still open.
  ///
  /// Closing is idempotent. If closing one or more sources fails, every source
  /// is still closed and the first error is rethrown (usually a
  /// [FileSystemException]).
  @override
  Future<void> close() => closeOnce(() async {
    Object? firstError;
    StackTrace? firstStack;
    for (final source in _sources) {
      try {
        await source.close();
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStack ??= stackTrace;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  });
}

/// An [AsyncSource] owned by a [DiskCacheSnapshot].
final class _SnapshotSource with CloseGuard implements AsyncSource {
  _SnapshotSource(this._cache, this._entry, this._inner);

  final DiskCache _cache;
  final _Entry _entry;
  final AsyncSource _inner;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    checkOpen();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    return _inner.read(sink, byteCount);
  }

  @override
  Future<void> close() => closeOnce(() async {
    Object? firstError;
    StackTrace? firstStack;
    try {
      await _inner.close();
    } catch (error, stackTrace) {
      firstError = error;
      firstStack = stackTrace;
    }
    try {
      await _cache._releaseSnapshotSource(_entry);
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStack ??= stackTrace;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  });
}
