part of '../disk_cache.dart';

/// Returns a stable identity object for [fileSystem].
///
/// `FileSystem.system()` returns a new wrapper each time, but all wrappers
/// share the same `fs_shim` delegate. Unwrapping forwarding file systems and
/// `FsShimFileSystem` makes single-instance checks work across wrappers of the
/// same underlying file system while keeping separate in-memory file systems
/// isolated.
Object _fsIdentity(FileSystem fileSystem) {
  var current = fileSystem;
  while (current is ForwardingFileSystem) {
    current = current.delegate;
  }
  if (current is FsShimFileSystem) return current.delegate;
  return current;
}

/// Process-local registry of open cache directories.
final class _OpenDirectoryRegistry {
  final HashMap<Object, Set<Path>> _open =
      HashMap<Object, Set<Path>>.identity();

  void claim(Object identity, Path directory) {
    final directories = _open.putIfAbsent(identity, () => <Path>{});
    if (directories.contains(directory)) {
      throw StateError('disk cache directory is already open: $directory');
    }
    directories.add(directory);
  }

  void release(Object identity, Path directory) {
    final directories = _open[identity];
    if (directories == null) return;
    directories.remove(directory);
    if (directories.isEmpty) _open.remove(identity);
  }
}

final _OpenDirectoryRegistry _openDirectoryRegistry = _OpenDirectoryRegistry();
