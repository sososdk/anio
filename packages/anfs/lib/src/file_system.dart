part of '../../anfs.dart';

/// The default file system, wrapping the default `fs_shim` file system.
///
/// This is the native file system on the Dart VM and Flutter and the browser
/// (IndexedDB) file system on the web. In environments without IndexedDB
/// (such as Node.js) or to use another backend, wrap it explicitly with
/// [FileSystem.of].
FileSystem get system => FileSystem.system();

/// A file system with asynchronous operations and an Okio-style API.
///
/// All operations are asynchronous. [FsShimFileSystem] delegates to an
/// `fs_shim` file system so the same code runs on the Dart VM, Flutter, the
/// browser, and in-memory test file systems.
abstract interface class FileSystem {
  /// Wraps the default `fs_shim` file system.
  factory FileSystem.system() => FsShimFileSystem(fs.fileSystemDefault);

  /// Wraps [delegate], an `fs_shim` file system.
  factory FileSystem.of(fs.FileSystem delegate) => FsShimFileSystem(delegate);

  /// The path context of this file system (separator, roots, and case rules).
  p.Context get path;

  /// Whether this file system supports symbolic links.
  bool get supportsLink;

  /// Whether this file system supports symbolic links to regular files.
  bool get supportsFileLink;

  /// Whether this file system supports random access file handles.
  bool get supportsRandomAccess;

  /// The current working directory of this file system.
  Path get currentDirectory;

  /// Whether [path] exists.
  ///
  /// When [followLinks] is false, a symbolic link itself is checked.
  Future<bool> exists(Path path, {bool followLinks = true});

  /// Returns metadata for [path].
  ///
  /// Throws a [FileSystemException] when [path] does not exist. When
  /// [followLinks] is false and [path] is a symbolic link, the returned
  /// metadata describes the link itself: [FileMetadata.isSymlink] is true,
  /// [FileMetadata.symlinkTarget] is set, [FileMetadata.size] is 0 and the
  /// time fields are `null`.
  Future<FileMetadata> metadata(Path path, {bool followLinks = true});

  /// Returns metadata for [path], or `null` when it does not exist.
  ///
  /// See [metadata] for how symbolic links are described.
  Future<FileMetadata?> metadataOrNull(Path path, {bool followLinks = true});

  /// Lists the direct children of [directory].
  ///
  /// Errors are delivered through the returned stream.
  Stream<Path> list(Path directory, {bool followLinks = true});

  /// Lists all descendants of [directory].
  ///
  /// Errors are delivered through the returned stream.
  Stream<Path> listRecursively(Path directory, {bool followLinks = true});

  /// Opens [file] for reading.
  ///
  /// Throws a [FileSystemException] if [file] does not exist or is not a
  /// regular file. The returned source must be closed by the caller.
  ///
  /// Reads are pull-based through a random access handle when the backend
  /// supports random access; otherwise the backend read stream is used.
  Future<AsyncSource> source(Path file);

  /// Opens [file] for writing, creating or truncating it.
  ///
  /// When [mustCreate] is true, fails with a [FileSystemException] if
  /// something already exists at [file]. Parent directories are not created.
  Future<AsyncSink> sink(Path file, {bool mustCreate = false});

  /// Opens [file] for appending, creating it when missing.
  ///
  /// When [mustExist] is true, fails with a [FileSystemException] if [file]
  /// does not exist. Parent directories are not created.
  Future<AsyncSink> appendingSink(Path file, {bool mustExist = false});

  /// Creates [directory]. Parent directories must exist.
  ///
  /// When [mustCreate] is true, fails if something already exists at
  /// [directory].
  Future<void> createDirectory(Path directory, {bool mustCreate = false});

  /// Creates [directory] and any missing parent directories.
  ///
  /// When [mustCreate] is true, fails if something already exists at
  /// [directory].
  Future<void> createDirectories(Path directory, {bool mustCreate = false});

  /// Moves [source] to [target], deleting an existing target first.
  ///
  /// A no-op when [source] and [target] refer to the same existing path.
  /// Throws a [FileSystemException] when [target] is an ancestor of [source]
  /// or lies inside [source]. Parent-directory symbolic links are resolved
  /// for these checks, and operations use the resolved parent paths.
  Future<void> atomicMove(Path source, Path target);

  /// Copies the bytes of the regular file [source] to [target].
  ///
  /// Metadata is not copied and a failure may leave [target] incomplete. A
  /// no-op when [source] and [target] refer to the same file (including via
  /// source symlinks or symlink-directory aliases) or when [target] is a
  /// symbolic link pointing to [source]. Hard links and aliases on
  /// case-insensitive file systems are not detected.
  Future<void> copy(Path source, Path target);

  /// Deletes [path]: a file, an empty directory, or a symbolic link.
  ///
  /// When [mustExist] is true, fails if [path] does not exist.
  Future<void> delete(Path path, {bool mustExist = false});

  /// Deletes [path] and, for a directory, its contents without following
  /// symbolic links.
  ///
  /// When [mustExist] is true, fails if [path] does not exist.
  Future<void> deleteRecursively(Path path, {bool mustExist = false});

  /// Returns the absolute, normalized path for [path].
  ///
  /// Symbolic links are not resolved and the path does not need to exist.
  Future<Path> canonicalize(Path path);

  /// Creates a symbolic link at [source] pointing to [target] and returns
  /// [source].
  ///
  /// Throws an [UnsupportedError] when the file system does not support
  /// symbolic links, or when file links are not supported and [target] is a
  /// regular file.
  Future<Path> createSymlink(Path source, Path target);

  /// Opens [file] for random access reading.
  ///
  /// Throws an [UnsupportedError] when the file system does not support random
  /// access.
  Future<FileHandle> openReadOnly(Path file);

  /// Opens [file] for random access reading and writing without truncating.
  ///
  /// When [mustCreate] is true, fails if something already exists at [file].
  /// When [mustExist] is true, fails if [file] does not exist. The two flags
  /// cannot both be true.
  ///
  /// Throws an [UnsupportedError] when the file system does not support random
  /// access.
  Future<FileHandle> openReadWrite(
    Path file, {
    bool mustCreate = false,
    bool mustExist = false,
  });
}

/// A [FileSystem] backed by an `fs_shim` [fs.FileSystem].
final class FsShimFileSystem implements FileSystem {
  /// Creates a file system backed by [delegate].
  FsShimFileSystem(this.delegate);

  /// The underlying `fs_shim` file system.
  final fs.FileSystem delegate;

  @override
  p.Context get path => delegate.path;

  @override
  bool get supportsLink => delegate.supportsLink;

  @override
  bool get supportsFileLink => delegate.supportsFileLink;

  @override
  bool get supportsRandomAccess => delegate.supportsRandomAccess;

  @override
  Path get currentDirectory => _fromFs(delegate.currentDirectory.path);

  String _toFs(Path path) => path.toString();

  Path _fromFs(String path) => Path.parse(path, context: delegate.path);

  @override
  Future<bool> exists(Path path, {bool followLinks = true}) async =>
      await delegate.type(_toFs(path), followLinks: followLinks) !=
      fs.FileSystemEntityType.notFound;

  @override
  Future<FileMetadata> metadata(Path path, {bool followLinks = true}) async {
    final result = await metadataOrNull(path, followLinks: followLinks);
    if (result == null) throw _notFound(path);
    return result;
  }

  @override
  Future<FileMetadata?> metadataOrNull(
    Path path, {
    bool followLinks = true,
  }) async {
    final str = _toFs(path);
    final type = await delegate.type(str, followLinks: followLinks);
    if (type == fs.FileSystemEntityType.notFound) return null;
    if (type == fs.FileSystemEntityType.link) {
      Path? symlinkTarget;
      try {
        symlinkTarget = _fromFs(await delegate.link(str).target());
      } on fs.FileSystemException {
        symlinkTarget = null;
      }
      // fs_shim stats the link target, so the link's own size and times are
      // not available.
      return FileMetadata(type: type, size: 0, symlinkTarget: symlinkTarget);
    }
    final fs.FileSystemEntity entity = type == fs.FileSystemEntityType.file
        ? delegate.file(str)
        : delegate.directory(str);
    final stat = await entity.stat();
    if (stat.type == fs.FileSystemEntityType.notFound) return null;
    return FileMetadata(
      type: type,
      size: stat.size,
      lastModifiedAtMillis: stat.modified.millisecondsSinceEpoch,
    );
  }

  @override
  Stream<Path> list(Path directory, {bool followLinks = true}) =>
      _list(directory, recursive: false, followLinks: followLinks);

  @override
  Stream<Path> listRecursively(Path directory, {bool followLinks = true}) =>
      _list(directory, recursive: true, followLinks: followLinks);

  Stream<Path> _list(
    Path directory, {
    required bool recursive,
    required bool followLinks,
  }) async* {
    final str = _toFs(directory);
    final type = await delegate.type(str);
    if (type == fs.FileSystemEntityType.notFound) throw _notFound(directory);
    if (type != fs.FileSystemEntityType.directory) {
      throw _notADirectory(directory);
    }
    await for (final entity
        in delegate
            .directory(str)
            .list(recursive: recursive, followLinks: followLinks)) {
      yield _fromFs(entity.path);
    }
  }

  @override
  Future<AsyncSource> source(Path file) async {
    final str = _toFs(file);
    final type = await delegate.type(str);
    if (type == fs.FileSystemEntityType.notFound) throw _notFound(file);
    if (type != fs.FileSystemEntityType.file) {
      throw type == fs.FileSystemEntityType.directory
          ? _isADirectory(file)
          : _notAFile(file);
    }
    if (delegate.supportsRandomAccess) {
      final raf = await delegate.file(str).open(mode: fs.FileMode.read);
      return _FileAsyncSource(raf);
    }
    return delegate.file(str).openRead().asSource();
  }

  @override
  Future<AsyncSink> sink(Path file, {bool mustCreate = false}) async {
    final str = _toFs(file);
    if (mustCreate &&
        await delegate.type(str, followLinks: false) !=
            fs.FileSystemEntityType.notFound) {
      throw _alreadyExists(file);
    }
    final type = await delegate.type(str);
    if (type == fs.FileSystemEntityType.directory) throw _isADirectory(file);
    await _ensureParentDirectory(file);
    return _FileAsyncSink(
      delegate.file(str).openWrite(mode: fs.FileMode.write),
    );
  }

  @override
  Future<AsyncSink> appendingSink(Path file, {bool mustExist = false}) async {
    final str = _toFs(file);
    final type = await delegate.type(str);
    if (mustExist && type == fs.FileSystemEntityType.notFound) {
      throw _notFound(file);
    }
    if (type == fs.FileSystemEntityType.directory) throw _isADirectory(file);
    await _ensureParentDirectory(file);
    return _FileAsyncSink(
      delegate.file(str).openWrite(mode: fs.FileMode.append),
    );
  }

  Future<void> _ensureParentDirectory(Path file) async {
    final context = delegate.path;
    final raw = _toFs(file);
    final absolute = context.isAbsolute(raw)
        ? raw
        : context.join(currentDirectory.toString(), raw);
    final normalized = context.normalize(absolute);
    final parentStr = context.dirname(normalized);
    if (parentStr == normalized) return;
    if (context.rootPrefix(parentStr) == parentStr) return;
    final parentType = await delegate.type(parentStr);
    if (parentType == fs.FileSystemEntityType.notFound) {
      throw _notFound(Path.parse(parentStr, context: context));
    }
    if (parentType != fs.FileSystemEntityType.directory) {
      throw _notADirectory(Path.parse(parentStr, context: context));
    }
  }

  @override
  Future<void> createDirectory(Path directory, {bool mustCreate = false}) =>
      _createDirectory(directory, recursive: false, mustCreate: mustCreate);

  @override
  Future<void> createDirectories(Path directory, {bool mustCreate = false}) =>
      _createDirectory(directory, recursive: true, mustCreate: mustCreate);

  Future<void> _createDirectory(
    Path directory, {
    required bool recursive,
    required bool mustCreate,
  }) async {
    final str = _toFs(directory);
    final existing = await delegate.type(str, followLinks: false);
    if (existing != fs.FileSystemEntityType.notFound) {
      if (!mustCreate) {
        final followed = await delegate.type(str);
        if (followed == fs.FileSystemEntityType.directory) return;
      }
      throw _alreadyExists(directory);
    }
    await delegate.directory(str).create(recursive: recursive);
  }

  @override
  Future<void> delete(Path path, {bool mustExist = false}) =>
      _delete(path, recursive: false, mustExist: mustExist);

  @override
  Future<void> deleteRecursively(Path path, {bool mustExist = false}) =>
      _delete(path, recursive: true, mustExist: mustExist);

  Future<void> _delete(
    Path path, {
    required bool recursive,
    required bool mustExist,
  }) async {
    final str = _toFs(path);
    final type = await delegate.type(str, followLinks: false);
    if (type == fs.FileSystemEntityType.notFound) {
      if (mustExist) throw _notFound(path);
      return;
    }
    if (type == fs.FileSystemEntityType.link) {
      await delegate.link(str).delete();
    } else if (type == fs.FileSystemEntityType.directory) {
      await delegate.directory(str).delete(recursive: recursive);
    } else {
      await delegate.file(str).delete();
    }
  }

  @override
  Future<void> atomicMove(Path source, Path target) async {
    final sourceStr = _toFs(source);
    final targetStr = _toFs(target);
    final type = await delegate.type(sourceStr, followLinks: false);
    if (type == fs.FileSystemEntityType.notFound) throw _notFound(source);
    if (delegate.path.equals(sourceStr, targetStr)) return;
    final resolvedSource = await _resolvePathString(
      sourceStr,
      followFinalLink: false,
    );
    final resolvedTarget = await _resolvePathString(
      targetStr,
      followFinalLink: false,
    );
    final context = delegate.path;
    if (context.equals(resolvedSource, resolvedTarget)) return;
    if (context.isWithin(resolvedTarget, resolvedSource)) {
      throw _invalidArgument(target, 'Cannot move a path into its ancestor');
    }
    if (context.isWithin(resolvedSource, resolvedTarget)) {
      throw _invalidArgument(target, 'Cannot move a path into itself');
    }
    if (await delegate.type(resolvedTarget, followLinks: false) !=
        fs.FileSystemEntityType.notFound) {
      await _delete(
        Path.parse(resolvedTarget, context: context),
        recursive: true,
        mustExist: false,
      );
    }
    if (type == fs.FileSystemEntityType.link) {
      await delegate.link(resolvedSource).rename(resolvedTarget);
    } else if (type == fs.FileSystemEntityType.directory) {
      await delegate.directory(resolvedSource).rename(resolvedTarget);
    } else {
      await delegate.file(resolvedSource).rename(resolvedTarget);
    }
  }

  @override
  Future<void> copy(Path source, Path target) async {
    final sourceStr = _toFs(source);
    final targetStr = _toFs(target);
    final type = await delegate.type(sourceStr);
    if (type == fs.FileSystemEntityType.notFound) throw _notFound(source);
    if (type == fs.FileSystemEntityType.directory) throw _isADirectory(source);
    if (type != fs.FileSystemEntityType.file) throw _notAFile(source);
    if (delegate.path.equals(sourceStr, targetStr)) return;
    final resolvedSource = await _resolvePathString(
      sourceStr,
      followFinalLink: true,
    );
    final resolvedTarget = await _resolvePathString(
      targetStr,
      followFinalLink: true,
    );
    if (delegate.path.equals(resolvedSource, resolvedTarget)) return;
    if (await delegate.type(targetStr) == fs.FileSystemEntityType.directory) {
      throw _isADirectory(target);
    }
    final input = (await this.source(source)).buffer();
    AsyncSink? output;
    Object? error;
    StackTrace? stackTrace;
    try {
      output = await sink(target);
      await input.readAll(output);
    } catch (e, st) {
      error = e;
      stackTrace = st;
    }
    if (output != null) {
      try {
        await output.close();
      } catch (e, st) {
        if (error == null) {
          error = e;
          stackTrace = st;
        }
      }
    }
    try {
      await input.close();
    } catch (e, st) {
      if (error == null) {
        error = e;
        stackTrace = st;
      }
    }
    if (error != null) {
      Error.throwWithStackTrace(error, stackTrace!);
    }
  }

  Future<String> _resolvePathString(
    String path, {
    required bool followFinalLink,
  }) async {
    final context = delegate.path;
    final absolute = context.isAbsolute(path)
        ? context.normalize(path)
        : context.normalize(context.join(currentDirectory.toString(), path));
    final root = context.rootPrefix(absolute);
    var current = root;
    var pending = context
        .split(absolute.substring(root.length))
        .where((segment) => segment.isNotEmpty)
        .toList();
    var index = 0;
    bool isFinalSegment() {
      for (var i = index; i < pending.length; i++) {
        final rest = pending[i];
        if (rest.isNotEmpty && rest != '.') return false;
      }
      return true;
    }

    var hops = 0;
    var currentIsDirectory = true;
    while (index < pending.length) {
      final segment = pending[index++];
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (!currentIsDirectory) {
          throw _notADirectory(Path.parse(current, context: context));
        }
        if (!context.equals(current, root)) {
          current = context.dirname(current);
        }
        continue;
      }
      if (!currentIsDirectory) {
        throw _notADirectory(Path.parse(current, context: context));
      }
      final candidate = context.join(current, segment);
      final type = await delegate.type(candidate, followLinks: false);
      final isFinal = isFinalSegment();
      if (type == fs.FileSystemEntityType.notFound) {
        if (isFinal) return context.normalize(candidate);
        throw _notFound(Path.parse(candidate, context: context));
      }
      if (type == fs.FileSystemEntityType.link &&
          (followFinalLink || !isFinal)) {
        if (++hops > 40) {
          throw _invalidArgument(
            Path.parse(absolute, context: context),
            'Too many symbolic link levels',
          );
        }
        final linkTarget = await delegate.link(candidate).target();
        final List<String> targetSegments;
        if (context.isAbsolute(linkTarget)) {
          final targetRoot = context.rootPrefix(linkTarget);
          current = targetRoot;
          currentIsDirectory = true;
          targetSegments = context.split(
            linkTarget.substring(targetRoot.length),
          );
        } else {
          targetSegments = context.split(linkTarget);
        }
        pending = <String>[...targetSegments, ...pending.sublist(index)];
        index = 0;
        continue;
      }
      if (isFinal) return context.normalize(candidate);
      if (type != fs.FileSystemEntityType.directory) {
        throw _notADirectory(Path.parse(candidate, context: context));
      }
      current = candidate;
      currentIsDirectory = true;
    }
    return context.normalize(current);
  }

  @override
  Future<Path> canonicalize(Path path) async {
    final context = delegate.path;
    final raw = _toFs(path);
    final absolute = context.isAbsolute(raw)
        ? raw
        : context.join(currentDirectory.toString(), raw);
    return Path.parse(context.normalize(absolute), context: context);
  }

  @override
  Future<Path> createSymlink(Path source, Path target) async {
    if (!delegate.supportsLink) {
      throw UnsupportedError('Symbolic links are not supported');
    }
    if (!delegate.supportsFileLink &&
        await delegate.type(_toFs(target)) == fs.FileSystemEntityType.file) {
      throw UnsupportedError('File symbolic links are not supported');
    }
    await delegate.link(_toFs(source)).create(_toFs(target));
    return Path.parse(_toFs(source), context: delegate.path);
  }

  @override
  Future<FileHandle> openReadOnly(Path file) async {
    if (!delegate.supportsRandomAccess) {
      throw UnsupportedError('Random access is not supported');
    }
    final str = _toFs(file);
    final type = await delegate.type(str);
    if (type == fs.FileSystemEntityType.notFound) throw _notFound(file);
    if (type != fs.FileSystemEntityType.file) {
      throw type == fs.FileSystemEntityType.directory
          ? _isADirectory(file)
          : _notAFile(file);
    }
    final raf = await delegate.file(str).open(mode: fs.FileMode.read);
    return FileHandle._(raf, false);
  }

  @override
  Future<FileHandle> openReadWrite(
    Path file, {
    bool mustCreate = false,
    bool mustExist = false,
  }) async {
    if (mustCreate && mustExist) {
      throw ArgumentError('mustCreate and mustExist cannot both be true');
    }
    if (!delegate.supportsRandomAccess) {
      throw UnsupportedError('Random access is not supported');
    }
    final str = _toFs(file);
    if (mustCreate &&
        await delegate.type(str, followLinks: false) !=
            fs.FileSystemEntityType.notFound) {
      throw _alreadyExists(file);
    }
    final type = await delegate.type(str);
    if (type == fs.FileSystemEntityType.notFound) {
      if (mustExist) throw _notFound(file);
    } else {
      if (type == fs.FileSystemEntityType.directory) {
        throw _isADirectory(file);
      }
      if (type != fs.FileSystemEntityType.file) throw _notAFile(file);
    }
    final raf = await delegate.file(str).open(mode: fs.FileMode.append);
    return FileHandle._(raf, true);
  }
}
