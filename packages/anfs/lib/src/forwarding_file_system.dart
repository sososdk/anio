part of '../anfs.dart';

/// Adds [FileSystemListOrNullExtension.listOrNull] to any [FileSystem].
///
/// Does not add a member to the [FileSystem] interface itself, so existing
/// `implements FileSystem` classes do not need to implement it.
extension FileSystemListOrNullExtension on FileSystem {
  /// Lists the direct children of [directory] as a sorted list, or returns
  /// `null` when the directory cannot be listed.
  ///
  /// Paths are sorted by their string representation. An empty directory
  /// yields an empty list. A [FileSystemException] (for example when
  /// [directory] does not exist, is not a directory, or cannot be accessed)
  /// results in `null`, whether raised synchronously by `list` or delivered
  /// as a stream error. Other errors, such as a [StateError] from an already
  /// closed [FileSystem], are propagated unchanged via the returned future.
  Future<List<Path>?> listOrNull(
    Path directory, {
    bool followLinks = true,
  }) async {
    try {
      return await _collectListOrNull(
        list(directory, followLinks: followLinks),
      );
    } on fs.FileSystemException {
      return null;
    }
  }
}

Future<List<Path>?> _collectListOrNull(Stream<Path> paths) async {
  try {
    final result = await paths.toList();
    result.sort((a, b) => a.toString().compareTo(b.toString()));
    return result;
  } on fs.FileSystemException {
    return null;
  }
}

/// A [FileSystem] decorator that forwards all calls to [delegate].
///
/// Subclasses can override [onPathParameter] and [onPathResult] to map paths
/// (for example sandboxing a subtree), log accesses, or inject failures.
/// Alternatively, override individual methods to add behavior.
///
/// Errors thrown synchronously by hooks (or by [delegate]) are delivered
/// through the returned `Future` or `Stream`, never thrown synchronously from
/// `Future`/`Stream` methods.
///
/// Unlike Okio's `ForwardingFileSystem` (where only abstract methods are
/// forwarded), every interface method of [FileSystem] is forwarded directly
/// to [delegate] here.
class ForwardingFileSystem implements FileSystem, AsyncCloseable {
  /// Creates a forwarding file system that delegates to [delegate].
  ForwardingFileSystem(this.delegate);

  /// The underlying file system to which calls are delegated.
  final FileSystem delegate;

  /// Maps [path] passed as a parameter named [parameterName] to [functionName]
  /// before forwarding it to [delegate].
  ///
  /// The default implementation returns [path] unchanged. [atomicMove],
  /// [copy], and [createSymlink] invoke this hook once for `'source'` and once
  /// for `'target'`.
  Path onPathParameter(Path path, String functionName, String parameterName) =>
      path;

  /// Maps [path] returned by [delegate] for [functionName] before returning it
  /// to the caller.
  ///
  /// Also applied to `symlinkTarget` in metadata results and to `list` and
  /// `listRecursively` elements. The default implementation returns [path]
  /// unchanged.
  Path onPathResult(Path path, String functionName) => path;

  FileMetadata _mapMetadata(FileMetadata metadata, String functionName) {
    final target = metadata.symlinkTarget;
    if (target == null) return metadata;
    return FileMetadata(
      type: metadata.type,
      size: metadata.size,
      createdAtMillis: metadata.createdAtMillis,
      lastModifiedAtMillis: metadata.lastModifiedAtMillis,
      lastAccessedMillis: metadata.lastAccessedMillis,
      symlinkTarget: onPathResult(target, functionName),
    );
  }

  @override
  p.Context get path => delegate.path;

  @override
  bool get supportsLink => delegate.supportsLink;

  @override
  bool get supportsFileLink => delegate.supportsFileLink;

  @override
  bool get supportsRandomAccess => delegate.supportsRandomAccess;

  @override
  Path get currentDirectory =>
      onPathResult(delegate.currentDirectory, 'currentDirectory');

  @override
  Future<bool> exists(Path path, {bool followLinks = true}) async =>
      delegate.exists(
        onPathParameter(path, 'exists', 'path'),
        followLinks: followLinks,
      );

  @override
  Future<FileMetadata> metadata(Path path, {bool followLinks = true}) async =>
      _mapMetadata(
        await delegate.metadata(
          onPathParameter(path, 'metadata', 'path'),
          followLinks: followLinks,
        ),
        'metadata',
      );

  @override
  Future<FileMetadata?> metadataOrNull(
    Path path, {
    bool followLinks = true,
  }) async {
    final metadata = await delegate.metadataOrNull(
      onPathParameter(path, 'metadataOrNull', 'path'),
      followLinks: followLinks,
    );
    return metadata == null ? null : _mapMetadata(metadata, 'metadataOrNull');
  }

  @override
  Stream<Path> list(Path directory, {bool followLinks = true}) async* {
    final mapped = onPathParameter(directory, 'list', 'directory');
    await for (final path in delegate.list(mapped, followLinks: followLinks)) {
      yield onPathResult(path, 'list');
    }
  }

  /// Lists children via this forwarding file system's [list] (with mapped
  /// paths) or returns `null` on a [FileSystemException].
  ///
  /// Instance method so calls on a [ForwardingFileSystem] reference use the
  /// mapped [list] and subclass overrides without calling hooks twice.
  Future<List<Path>?> listOrNull(
    Path directory, {
    bool followLinks = true,
  }) async {
    try {
      return await _collectListOrNull(
        list(directory, followLinks: followLinks),
      );
    } on fs.FileSystemException {
      return null;
    }
  }

  @override
  Stream<Path> listRecursively(
    Path directory, {
    bool followLinks = true,
  }) async* {
    final mapped = onPathParameter(directory, 'listRecursively', 'directory');
    await for (final path in delegate.listRecursively(
      mapped,
      followLinks: followLinks,
    )) {
      yield onPathResult(path, 'listRecursively');
    }
  }

  @override
  Future<AsyncSource> source(Path file) async =>
      delegate.source(onPathParameter(file, 'source', 'file'));

  @override
  Future<AsyncSink> sink(Path file, {bool mustCreate = false}) async => delegate
      .sink(onPathParameter(file, 'sink', 'file'), mustCreate: mustCreate);

  @override
  Future<AsyncSink> appendingSink(Path file, {bool mustExist = false}) async =>
      delegate.appendingSink(
        onPathParameter(file, 'appendingSink', 'file'),
        mustExist: mustExist,
      );

  @override
  Future<void> createDirectory(
    Path directory, {
    bool mustCreate = false,
  }) async => delegate.createDirectory(
    onPathParameter(directory, 'createDirectory', 'directory'),
    mustCreate: mustCreate,
  );

  @override
  Future<void> createDirectories(
    Path directory, {
    bool mustCreate = false,
  }) async => delegate.createDirectories(
    onPathParameter(directory, 'createDirectories', 'directory'),
    mustCreate: mustCreate,
  );

  @override
  Future<void> atomicMove(Path source, Path target) async =>
      delegate.atomicMove(
        onPathParameter(source, 'atomicMove', 'source'),
        onPathParameter(target, 'atomicMove', 'target'),
      );

  @override
  Future<void> copy(Path source, Path target) async => delegate.copy(
    onPathParameter(source, 'copy', 'source'),
    onPathParameter(target, 'copy', 'target'),
  );

  @override
  Future<void> delete(Path path, {bool mustExist = false}) async => delegate
      .delete(onPathParameter(path, 'delete', 'path'), mustExist: mustExist);

  @override
  Future<void> deleteRecursively(Path path, {bool mustExist = false}) async =>
      delegate.deleteRecursively(
        onPathParameter(path, 'deleteRecursively', 'path'),
        mustExist: mustExist,
      );

  @override
  Future<Path> canonicalize(Path path) async => onPathResult(
    await delegate.canonicalize(onPathParameter(path, 'canonicalize', 'path')),
    'canonicalize',
  );

  @override
  Future<Path> createSymlink(Path source, Path target) async => onPathResult(
    await delegate.createSymlink(
      onPathParameter(source, 'createSymlink', 'source'),
      onPathParameter(target, 'createSymlink', 'target'),
    ),
    'createSymlink',
  );

  @override
  Future<FileHandle> openReadOnly(Path file) async =>
      delegate.openReadOnly(onPathParameter(file, 'openReadOnly', 'file'));

  @override
  Future<FileHandle> openReadWrite(
    Path file, {
    bool mustCreate = false,
    bool mustExist = false,
  }) async => delegate.openReadWrite(
    onPathParameter(file, 'openReadWrite', 'file'),
    mustCreate: mustCreate,
    mustExist: mustExist,
  );

  /// Closes [delegate] when it implements [AsyncCloseable], otherwise does
  /// nothing.
  ///
  /// Because the base [FileSystem] interface has no `close` method, plain
  /// delegates such as `FsShimFileSystem` have no resource to release here.
  /// Closing this forwarding wrapper does not add its own closed state check;
  /// subsequent calls still delegate.
  @override
  Future<void> close() async {
    final target = delegate;
    if (target is AsyncCloseable) {
      await (target as AsyncCloseable).close();
    }
  }

  @override
  String toString() => 'ForwardingFileSystem($delegate)';
}
