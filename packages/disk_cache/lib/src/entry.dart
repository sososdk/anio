part of '../disk_cache.dart';

/// Immutable metadata describing a committed cache entry.
final class DiskCacheEntry {
  /// Creates entry metadata for [key] with the given per-value [lengths].
  ///
  /// Throws [ArgumentError] when [key] is invalid and [RangeError] when any
  /// length is negative.
  DiskCacheEntry({required this.key, required List<int> lengths})
    : lengths = List<int>.unmodifiable(lengths) {
    _checkKey(key);
    for (var i = 0; i < lengths.length; i++) {
      RangeError.checkNotNegative(lengths[i], 'lengths[$i]');
    }
  }

  /// The validated cache key.
  final String key;

  /// Per-value byte lengths in index order.
  final List<int> lengths;

  /// Number of values in this entry.
  int get valueCount => lengths.length;

  /// Sum of all value lengths.
  int get size {
    var total = 0;
    for (final length in lengths) {
      total += length;
    }
    return total;
  }
}

/// Mutable in-memory state for one cache key.
final class _Entry {
  _Entry(this.key, this.valueCount, _CachePaths paths)
    : lengths = List<int>.filled(valueCount, -1),
      cleanFiles = List<Path>.generate(
        valueCount,
        (index) => paths.clean(key, index),
        growable: false,
      ),
      dirtyFiles = List<Path>.generate(
        valueCount,
        (index) => paths.dirty(key, index),
        growable: false,
      );

  final String key;
  final int valueCount;
  final List<Path> cleanFiles;
  final List<Path> dirtyFiles;

  /// Committed lengths; `-1` entries are unset while not readable.
  List<int> lengths;

  /// Whether this entry has a complete committed value.
  bool readable = false;

  /// The active editor, if any.
  DiskCacheEditor? editor;

  /// Number of open snapshot value sources referencing this entry.
  int lockingSourceCount = 0;

  /// Whether the entry was logically removed while readers are still open.
  bool zombie = false;

  bool get isEvictable => readable && !zombie && editor == null;

  int get size {
    var total = 0;
    for (final length in lengths) {
      if (length > 0) total += length;
    }
    return total;
  }
}
