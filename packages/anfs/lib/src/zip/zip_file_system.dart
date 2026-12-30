part of '../../zip.dart';

final class _ZipFileSystemException implements fs.FileSystemException {
  _ZipFileSystemException(this.message, {this.status, this.path});

  @override
  final String message;

  @override
  final int? status;

  @override
  final String? path;

  @override
  fs.OSError? get osError => null;

  @override
  String toString() {
    final prefix = status == null ? '' : '[$status] ';
    return "${prefix}FileSystemException: $message, path = '$path'";
  }
}

fs.FileSystemException _zipNotFound(Path path) => _ZipFileSystemException(
  'File not found',
  status: fs.FileSystemException.statusNotFound,
  path: path.toString(),
);

fs.FileSystemException _zipNotADirectory(Path path) => _ZipFileSystemException(
  'Not a directory',
  status: fs.FileSystemException.statusNotADirectory,
  path: path.toString(),
);

fs.FileSystemException _zipIsADirectory(Path path) => _ZipFileSystemException(
  'Is a directory',
  status: fs.FileSystemException.statusIsADirectory,
  path: path.toString(),
);

fs.FileSystemException _zipReadOnly(Path path) => _ZipFileSystemException(
  'Zip file systems are read-only',
  status: fs.FileSystemException.statusInvalidArgument,
  path: path.toString(),
);

fs.FileSystemException _zipInvalidArgument(Path path, String message) =>
    _ZipFileSystemException(
      message,
      status: fs.FileSystemException.statusInvalidArgument,
      path: path.toString(),
    );

final class _ZipNode {
  _ZipNode.directory(this.path, this.name)
    : isDirectory = true,
      entry = null,
      children = <String, _ZipNode>{},
      lastModifiedMillis = null,
      explicitDirectory = false;

  _ZipNode.file(this.path, this.name, this.entry)
    : isDirectory = false,
      children = null,
      lastModifiedMillis = null,
      explicitDirectory = false;

  final String path;
  final String name;
  final bool isDirectory;
  final ZipEntry? entry;
  final Map<String, _ZipNode>? children;
  int? lastModifiedMillis;
  bool explicitDirectory;
}

String? _normalizeEntryName(String name) {
  if (name.contains('\x00')) {
    throw ZipException('Entry name contains a NUL byte: $name');
  }
  var raw = name;
  while (raw.startsWith('/')) {
    raw = raw.substring(1);
  }
  if (raw.isEmpty) return null;
  final normalized = p.posix.normalize(raw);
  if (normalized == '.' || normalized.isEmpty) return null;
  if (normalized == '..' ||
      normalized.startsWith('../') ||
      normalized.startsWith('/')) {
    throw ZipException('Entry name escapes the archive root: $name');
  }
  return normalized;
}

Future<_ZipNode> _buildZipTree(ZipReader reader) async {
  final root = _ZipNode.directory('/', '');
  for (final entry in await reader.readEntries()) {
    final normalized = _normalizeEntryName(entry.name);
    if (normalized == null) {
      if (entry.isDirectory) continue;
      throw ZipException(
        'File entry conflicts with the archive root: ${entry.name}',
      );
    }
    final segments = p.posix
        .split(normalized)
        .where((segment) => segment.isNotEmpty && segment != '.')
        .toList();
    if (segments.isEmpty) {
      if (entry.isDirectory) continue;
      throw ZipException(
        'File entry conflicts with the archive root: ${entry.name}',
      );
    }
    if (entry.isDirectory) {
      _insertZipDirectory(root, segments, entry);
    } else {
      _insertZipFile(root, segments, entry);
    }
  }
  return root;
}

String _childZipPath(_ZipNode parent, String segment) =>
    parent.path == '/' ? '/$segment' : '${parent.path}/$segment';

void _insertZipDirectory(_ZipNode root, List<String> segments, ZipEntry entry) {
  var node = root;
  for (final segment in segments) {
    final existing = node.children![segment];
    if (existing != null) {
      if (!existing.isDirectory) {
        throw ZipException('ZIP entry conflicts with file: ${existing.path}');
      }
      node = existing;
    } else {
      final path = _childZipPath(node, segment);
      final created = _ZipNode.directory(path, segment);
      node.children![segment] = created;
      node = created;
    }
  }
  if (!node.explicitDirectory) {
    node.explicitDirectory = true;
    node.lastModifiedMillis = entry.lastModified?.millisecondsSinceEpoch;
  }
}

void _insertZipFile(_ZipNode root, List<String> segments, ZipEntry entry) {
  var node = root;
  for (var index = 0; index < segments.length - 1; index++) {
    final segment = segments[index];
    final existing = node.children![segment];
    if (existing != null) {
      if (!existing.isDirectory) {
        throw ZipException('ZIP entry conflicts with file: ${existing.path}');
      }
      node = existing;
    } else {
      final path = _childZipPath(node, segment);
      final created = _ZipNode.directory(path, segment);
      node.children![segment] = created;
      node = created;
    }
  }
  final name = segments.last;
  final existing = node.children![name];
  final path = _childZipPath(node, name);
  if (existing != null) {
    if (existing.isDirectory) {
      throw ZipException('ZIP entry conflicts with directory: $path');
    }
    // Duplicate file entries keep the first entry, matching ZipReader.findEntry.
    return;
  }
  node.children![name] = _ZipNode.file(path, name, entry);
}

_ZipNode? _lookupZipNode(_ZipNode root, String normalizedPath) {
  if (normalizedPath == '/') return root;
  var node = root;
  final raw = normalizedPath.startsWith('/')
      ? normalizedPath.substring(1)
      : normalizedPath;
  for (final segment in raw.split('/')) {
    if (segment.isEmpty) continue;
    final children = node.children;
    if (children == null) return null;
    final next = children[segment];
    if (next == null) return null;
    node = next;
  }
  return node;
}

/// A read-only [FileSystem] view of the entries in a ZIP archive.
///
/// Paths use a POSIX context rooted at `/`, independent of the host file
/// system. Directory entries are synthesized from nested entry paths; explicit
/// ZIP directory entries keep their modification time. Symbolic link entries
/// are exposed as regular files. Write operations throw a
/// [FileSystemException]; [close] releases the underlying ZIP reader.
final class ZipFileSystem
    with CloseGuard
    implements FileSystem, AsyncCloseable {
  ZipFileSystem._(this._reader, this._root, {this._password});

  final ZipReader _reader;
  final _ZipNode _root;
  final String? _password;
  final p.Context _pathContext = p.Context(style: p.Style.posix, current: '/');
  late final Path _rootPath = Path.parse('/', context: _pathContext);

  @override
  p.Context get path => _pathContext;

  @override
  Path get currentDirectory => _rootPath;

  @override
  bool get supportsLink => false;

  @override
  bool get supportsFileLink => false;

  @override
  bool get supportsRandomAccess => false;

  Path _resolve(Path input) {
    if (input.context.style != p.Style.posix) {
      throw _zipInvalidArgument(
        input,
        'Path must use the POSIX zip file system context',
      );
    }
    final raw = input.toString();
    final absolute = _pathContext.isAbsolute(raw)
        ? raw
        : _pathContext.join('/', raw);
    final normalized = _pathContext.normalize(absolute);
    return Path.parse(normalized, context: _pathContext);
  }

  _ZipNode? _lookup(Path resolved) =>
      _lookupZipNode(_root, resolved.toString());

  FileMetadata _metadataFor(_ZipNode node) {
    final lastModified = node.isDirectory
        ? node.lastModifiedMillis
        : node.entry!.lastModified?.millisecondsSinceEpoch;
    return FileMetadata(
      type: node.isDirectory
          ? fs.FileSystemEntityType.directory
          : fs.FileSystemEntityType.file,
      size: node.isDirectory ? 0 : node.entry!.uncompressedSize,
      lastModifiedAtMillis: lastModified,
    );
  }

  List<Path> _directChildPaths(_ZipNode node) {
    final children = node.children!;
    final names = children.keys.toList()..sort();
    return <Path>[
      for (final name in names)
        Path.parse(children[name]!.path, context: _pathContext),
    ];
  }

  void _collectRecursivePaths(_ZipNode root, List<Path> out) {
    final stack = <_ZipNode>[];
    void pushChildren(_ZipNode node) {
      final children = node.children!;
      final names = children.keys.toList()..sort();
      for (var index = names.length - 1; index >= 0; index--) {
        stack.add(children[names[index]]!);
      }
    }

    pushChildren(root);
    while (stack.isNotEmpty) {
      final node = stack.removeLast();
      out.add(Path.parse(node.path, context: _pathContext));
      if (node.isDirectory) pushChildren(node);
    }
  }

  @override
  Future<bool> exists(Path path, {bool followLinks = true}) async {
    checkOpen();
    final resolved = _resolve(path);
    return _lookup(resolved) != null;
  }

  @override
  Future<FileMetadata> metadata(Path path, {bool followLinks = true}) async {
    checkOpen();
    final resolved = _resolve(path);
    final node = _lookup(resolved);
    if (node == null) throw _zipNotFound(resolved);
    return _metadataFor(node);
  }

  @override
  Future<FileMetadata?> metadataOrNull(
    Path path, {
    bool followLinks = true,
  }) async {
    checkOpen();
    final resolved = _resolve(path);
    final node = _lookup(resolved);
    return node == null ? null : _metadataFor(node);
  }

  @override
  Stream<Path> list(Path directory, {bool followLinks = true}) async* {
    checkOpen();
    final resolved = _resolve(directory);
    final node = _lookup(resolved);
    if (node == null) throw _zipNotFound(resolved);
    if (!node.isDirectory) throw _zipNotADirectory(resolved);
    for (final child in _directChildPaths(node)) {
      yield child;
    }
  }

  @override
  Stream<Path> listRecursively(
    Path directory, {
    bool followLinks = true,
  }) async* {
    checkOpen();
    final resolved = _resolve(directory);
    final node = _lookup(resolved);
    if (node == null) throw _zipNotFound(resolved);
    if (!node.isDirectory) throw _zipNotADirectory(resolved);
    final listPaths = <Path>[];
    _collectRecursivePaths(node, listPaths);
    for (final child in listPaths) {
      yield child;
    }
  }

  @override
  Future<ZipEntrySource> source(Path file) async {
    checkOpen();
    final resolved = _resolve(file);
    final node = _lookup(resolved);
    if (node == null) throw _zipNotFound(resolved);
    if (node.isDirectory) throw _zipIsADirectory(resolved);
    return _reader.openRead(node.entry!, password: _password);
  }

  @override
  Future<AsyncSink> sink(Path file, {bool mustCreate = false}) async {
    checkOpen();
    throw _zipReadOnly(_resolve(file));
  }

  @override
  Future<AsyncSink> appendingSink(Path file, {bool mustExist = false}) async {
    checkOpen();
    throw _zipReadOnly(_resolve(file));
  }

  @override
  Future<void> createDirectory(
    Path directory, {
    bool mustCreate = false,
  }) async {
    checkOpen();
    throw _zipReadOnly(_resolve(directory));
  }

  @override
  Future<void> createDirectories(
    Path directory, {
    bool mustCreate = false,
  }) async {
    checkOpen();
    throw _zipReadOnly(_resolve(directory));
  }

  @override
  Future<void> atomicMove(Path source, Path target) async {
    checkOpen();
    final resolvedSource = _resolve(source);
    _resolve(target);
    throw _zipReadOnly(resolvedSource);
  }

  @override
  Future<void> copy(Path source, Path target) async {
    checkOpen();
    final resolvedSource = _resolve(source);
    _resolve(target);
    throw _zipReadOnly(resolvedSource);
  }

  @override
  Future<void> delete(Path path, {bool mustExist = false}) async {
    checkOpen();
    throw _zipReadOnly(_resolve(path));
  }

  @override
  Future<void> deleteRecursively(Path path, {bool mustExist = false}) async {
    checkOpen();
    throw _zipReadOnly(_resolve(path));
  }

  @override
  Future<Path> canonicalize(Path path) async {
    checkOpen();
    return _resolve(path);
  }

  @override
  Future<Path> createSymlink(Path source, Path target) async {
    checkOpen();
    final resolvedSource = _resolve(source);
    _resolve(target);
    throw _zipReadOnly(resolvedSource);
  }

  @override
  Future<FileHandle> openReadOnly(Path file) async {
    checkOpen();
    _resolve(file);
    throw UnsupportedError('Random access is not supported');
  }

  @override
  Future<FileHandle> openReadWrite(
    Path file, {
    bool mustCreate = false,
    bool mustExist = false,
  }) async {
    checkOpen();
    throw _zipReadOnly(_resolve(file));
  }

  /// Closes this file system and its underlying ZIP reader.
  ///
  /// Repeated calls are idempotent. Close this file system after closing all
  /// entry sources obtained from [source].
  @override
  Future<void> close() => closeOnce(_reader.close);
}
