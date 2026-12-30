part of '../../zip.dart';

const int _maxSymlinkTargetBytes = 32768;

Future<({Path base, FileMetadata? baseMeta})> _prepareExtractDestination(
  FileSystem fileSystem,
  Path destinationDirectory, {
  required int? maxEntries,
  required int? maxTotalUncompressedBytes,
}) async {
  _validateExtractArguments(maxEntries, maxTotalUncompressedBytes);

  final base = await fileSystem.canonicalize(destinationDirectory);
  final baseMeta = await fileSystem.metadataOrNull(base, followLinks: false);
  if (baseMeta != null && (baseMeta.isSymlink || !baseMeta.isDirectory)) {
    throw ZipException('Destination directory is not a real directory');
  }
  return (base: base, baseMeta: baseMeta);
}

Future<void> _withOwnedZipReader(
  Future<ZipReader> Function() open,
  Future<void> Function(ZipReader reader) body,
) async {
  final reader = await open();
  Object? error;
  StackTrace? stackTrace;
  try {
    await body(reader);
  } catch (e, s) {
    error = e;
    stackTrace = s;
  }
  try {
    await reader.close();
  } catch (e, s) {
    if (error == null) {
      error = e;
      stackTrace = s;
    }
  }
  if (error != null) {
    Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
  }
}

Future<void> _extractZip(
  FileSystem fileSystem,
  Path zipPath,
  Path destinationDirectory, {
  bool overwrite = false,
  bool allowSymlinks = false,
  String? password,
  int? maxEntries,
  int? maxTotalUncompressedBytes,
}) async {
  final target = await _prepareExtractDestination(
    fileSystem,
    destinationDirectory,
    maxEntries: maxEntries,
    maxTotalUncompressedBytes: maxTotalUncompressedBytes,
  );
  await _withOwnedZipReader(
    () => openZipReader(fileSystem, zipPath),
    (reader) => _extractWithReader(
      fileSystem,
      reader,
      target.base,
      target.baseMeta,
      overwrite: overwrite,
      allowSymlinks: allowSymlinks,
      password: password,
      maxEntries: maxEntries,
      maxTotalUncompressedBytes: maxTotalUncompressedBytes,
    ),
  );
}

Future<void> _extractZipParts(
  FileSystem fileSystem,
  List<Path> zipPaths,
  Path destinationDirectory, {
  bool overwrite = false,
  bool allowSymlinks = false,
  String? password,
  int? maxEntries,
  int? maxTotalUncompressedBytes,
}) async {
  if (zipPaths.isEmpty) {
    throw ArgumentError.value(zipPaths, 'zipPaths', 'must not be empty');
  }
  final target = await _prepareExtractDestination(
    fileSystem,
    destinationDirectory,
    maxEntries: maxEntries,
    maxTotalUncompressedBytes: maxTotalUncompressedBytes,
  );
  final parts = List<Path>.of(zipPaths);
  await _withOwnedZipReader(
    () => _openZipReaderParts(fileSystem, parts),
    (reader) => _extractWithReader(
      fileSystem,
      reader,
      target.base,
      target.baseMeta,
      overwrite: overwrite,
      allowSymlinks: allowSymlinks,
      password: password,
      maxEntries: maxEntries,
      maxTotalUncompressedBytes: maxTotalUncompressedBytes,
    ),
  );
}

Future<void> _extractWithReader(
  FileSystem fileSystem,
  ZipReader reader,
  Path base,
  FileMetadata? baseMeta, {
  required bool overwrite,
  required bool allowSymlinks,
  required String? password,
  required int? maxEntries,
  required int? maxTotalUncompressedBytes,
}) async {
  final entries = await reader.readEntries();
  final paths = await reader.safeEntryPaths();
  _checkExtractLimits(entries, maxEntries, maxTotalUncompressedBytes);

  final items = <({ZipEntry entry, String rel, bool isDir})>[
    for (final entry in entries)
      (
        entry: entry,
        rel: _entryBaseRel(paths[entry]!),
        isDir: entry.isDirectory && !entry.isSymlink,
      ),
  ];

  if (fileSystem.path.style == p.Style.windows) {
    for (final item in items) {
      _validateWindowsRel(item.rel, item.entry.name);
    }
    _checkCaseInsensitiveConflicts(items);
  }

  final symlinkTargetPaths = <ZipEntry, Path>{};
  final symlinkEntries = <ZipEntry>[
    for (final item in items)
      if (item.entry.isSymlink) item.entry,
  ];
  if (symlinkEntries.isNotEmpty) {
    if (!allowSymlinks) {
      throw ZipException(
        'ZIP archive contains symbolic link entries',
        entryName: symlinkEntries.first.name,
      );
    }
    if (!fileSystem.supportsLink) {
      throw UnsupportedError('Symbolic links are not supported');
    }
    for (final entry in symlinkEntries) {
      final normalized = paths[entry]!;
      if (normalized.endsWith('/')) {
        throw _extractError('Symbolic link entry must not end with "/"', entry);
      }
      if (entry.uncompressedSize > _maxSymlinkTargetBytes) {
        throw _extractError('Symbolic link target is too large', entry);
      }
      final bytes = await reader.readBytes(entry, password: password);
      final target = _decodeSymlinkTarget(bytes, entry);
      final linkPath = base.resolve(_entryBaseRel(normalized));
      final targetPath = _validateSymlinkTarget(
        fileSystem.path,
        base,
        linkPath,
        target,
        entry,
      );
      symlinkTargetPaths[entry] = targetPath;
    }
  }

  if (baseMeta != null) {
    for (final item in items) {
      await _preflightExistingTarget(
        fileSystem,
        base,
        item.rel,
        entryName: item.entry.name,
        isDirectory: item.isDir,
        overwrite: overwrite,
      );
    }
  }

  if (baseMeta == null) {
    await _ensureExtractBase(fileSystem, base);
  }

  for (final item in items) {
    final entry = item.entry;
    if (item.isDir) {
      await _ensureSafeDirectories(fileSystem, base, item.rel, entry.name);
    } else if (entry.isSymlink) {
      await _extractSymlink(
        fileSystem,
        base,
        item.rel,
        symlinkTargetPaths[entry]!,
        overwrite: overwrite,
        entry: entry,
      );
    } else {
      await _extractFile(
        fileSystem,
        reader,
        entry,
        item.rel,
        base,
        overwrite: overwrite,
        password: password,
      );
    }
  }
}

void _validateExtractArguments(int? maxEntries, int? maxTotalBytes) {
  if (maxEntries != null && maxEntries < 0) {
    throw ArgumentError.value(maxEntries, 'maxEntries', 'must not be negative');
  }
  if (maxTotalBytes != null && maxTotalBytes < 0) {
    throw ArgumentError.value(
      maxTotalBytes,
      'maxTotalUncompressedBytes',
      'must not be negative',
    );
  }
}

Future<void> _ensureExtractBase(FileSystem fileSystem, Path base) async {
  await fileSystem.createDirectories(base);
  final created = await fileSystem.metadataOrNull(base, followLinks: false);
  if (created == null || created.isSymlink || !created.isDirectory) {
    throw ZipException('Destination directory could not be created safely');
  }
}

void _checkExtractLimits(
  List<ZipEntry> entries,
  int? maxEntries,
  int? maxTotalBytes,
) {
  if (maxEntries != null && entries.length > maxEntries) {
    throw ZipException('ZIP archive has too many entries');
  }
  if (maxTotalBytes != null) {
    var total = 0;
    for (final entry in entries) {
      final size = entry.uncompressedSize;
      if (size > maxTotalBytes - total) {
        throw ZipException(
          'ZIP archive exceeds the uncompressed size limit',
          entryName: entry.name,
        );
      }
      total += size;
    }
  }
}

ZipException _extractError(String message, ZipEntry entry) =>
    _extractErrorFor(message, entry.name);

ZipException _extractErrorFor(String message, String entryName) =>
    ZipException(message, entryName: entryName);

String _entryBaseRel(String normalized) => normalized.endsWith('/')
    ? normalized.substring(0, normalized.length - 1)
    : normalized;

String _parentRel(String rel) {
  final index = rel.lastIndexOf('/');
  return index < 0 ? '' : rel.substring(0, index);
}

bool _isAsciiLetterCode(int code) =>
    (code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A);

void _validateWindowsRel(String baseRel, String entryName) {
  for (final segment in baseRel.split('/')) {
    if (segment.contains(':')) {
      throw _extractErrorFor('Path segment contains a colon (ADS)', entryName);
    }
    if (segment.endsWith('.') || segment.endsWith(' ')) {
      throw _extractErrorFor(
        'Path segment ends with a dot or space',
        entryName,
      );
    }
    final dotIndex = segment.indexOf('.');
    final stem = (dotIndex < 0 ? segment : segment.substring(0, dotIndex))
        .toUpperCase();
    final isReserved =
        stem == 'CON' ||
        stem == 'PRN' ||
        stem == 'AUX' ||
        stem == 'NUL' ||
        stem == 'CONIN\$' ||
        stem == 'CONOUT\$' ||
        (stem.length == 4 &&
            (stem.startsWith('COM') || stem.startsWith('LPT')) &&
            stem.codeUnitAt(3) >= 0x31 &&
            stem.codeUnitAt(3) <= 0x39);
    if (isReserved) {
      throw _extractErrorFor(
        'Path segment is a reserved device name',
        entryName,
      );
    }
  }
}

void _checkCaseInsensitiveConflicts(
  List<({ZipEntry entry, String rel, bool isDir})> items,
) {
  final dirByBase = <String, ZipEntry>{};
  final nonDirByBase = <String, ZipEntry>{};
  final descendantByAncestor = <String, ZipEntry>{};

  for (final item in items) {
    final base = item.rel.toLowerCase();
    final segments = base.split('/');
    final ancestors = <String>[
      for (var i = 1; i < segments.length; i++)
        segments.sublist(0, i).join('/'),
    ];
    final existingDir = dirByBase[base];
    final existingNonDir = nonDirByBase[base];

    if (item.isDir) {
      if (existingNonDir != null) {
        throw _extractError(
          'Conflicting entry paths (case-insensitive)',
          item.entry,
        );
      }
      for (final ancestor in ancestors) {
        if (nonDirByBase[ancestor] != null) {
          throw _extractError(
            'Conflicting entry paths (case-insensitive)',
            item.entry,
          );
        }
      }
      dirByBase.putIfAbsent(base, () => item.entry);
    } else {
      if (existingNonDir != null || existingDir != null) {
        throw _extractError(
          'Conflicting entry paths (case-insensitive)',
          item.entry,
        );
      }
      if (descendantByAncestor[base] != null) {
        throw _extractError(
          'Conflicting entry paths (case-insensitive)',
          item.entry,
        );
      }
      for (final ancestor in ancestors) {
        if (nonDirByBase[ancestor] != null) {
          throw _extractError(
            'Conflicting entry paths (case-insensitive)',
            item.entry,
          );
        }
      }
      nonDirByBase[base] = item.entry;
    }
    for (final ancestor in ancestors) {
      descendantByAncestor.putIfAbsent(ancestor, () => item.entry);
    }
  }
}

String _decodeSymlinkTarget(Uint8List bytes, ZipEntry entry) {
  final String target;
  try {
    target = utf8.decode(bytes, allowMalformed: false);
  } on FormatException catch (error) {
    throw ZipException(
      'ZIP symbolic link target is not valid UTF-8',
      entryName: entry.name,
      cause: error,
    );
  }
  if (target.isEmpty) {
    throw _extractError('Symbolic link target is empty', entry);
  }
  if (target.contains('\x00')) {
    throw _extractError('Symbolic link target contains a NUL byte', entry);
  }
  final first = target.codeUnitAt(0);
  if (first == 0x2F || first == 0x5C) {
    throw _extractError('Symbolic link target must be relative', entry);
  }
  if (target.length >= 2 &&
      _isAsciiLetterCode(target.codeUnitAt(0)) &&
      target.codeUnitAt(1) == 0x3A) {
    throw _extractError(
      'Symbolic link target must not have a drive prefix',
      entry,
    );
  }
  return target;
}

Path _validateSymlinkTarget(
  p.Context ctx,
  Path base,
  Path linkPath,
  String target,
  ZipEntry entry,
) {
  if (ctx.style == p.Style.windows) {
    final normalizedSeparators = target.replaceAll('\\', '/');
    for (final segment in normalizedSeparators.split('/')) {
      if (segment.isEmpty || segment == '.' || segment == '..') continue;
      if (segment.contains(':')) {
        throw _extractError('Symlink target segment contains ":"', entry);
      }
      if (segment.endsWith('.') || segment.endsWith(' ')) {
        throw _extractError(
          'Symlink target segment ends with dot or space',
          entry,
        );
      }
      _validateWindowsRel(segment, entry.name);
    }
  }
  final parent = linkPath.parent;
  if (parent == null) {
    throw _extractError('Invalid symbolic link path', entry);
  }
  final Path resolved;
  final Path targetPath;
  try {
    resolved = parent.resolve(target);
    targetPath = Path.parse(target, context: ctx);
  } on ArgumentError catch (error) {
    throw ZipException(
      'Symbolic link target is not a valid path',
      entryName: entry.name,
      cause: error,
    );
  }
  if (targetPath.isAbsolute) {
    throw _extractError('Symbolic link target must be relative', entry);
  }
  var baseStr = base.toString();
  var resolvedStr = resolved.toString();
  if (ctx.style == p.Style.windows) {
    baseStr = baseStr.toLowerCase();
    resolvedStr = resolvedStr.toLowerCase();
  }
  if (!ctx.equals(baseStr, resolvedStr) &&
      !ctx.isWithin(baseStr, resolvedStr)) {
    throw _extractError(
      'Symbolic link target escapes the destination directory',
      entry,
    );
  }
  return targetPath;
}

Future<void> _preflightExistingTarget(
  FileSystem fileSystem,
  Path base,
  String rel, {
  required String entryName,
  required bool isDirectory,
  required bool overwrite,
}) async {
  final segments = rel.split('/');
  var current = base;
  for (var i = 0; i < segments.length; i++) {
    current = current.resolve(segments[i]);
    final meta = await fileSystem.metadataOrNull(current, followLinks: false);
    if (meta == null) continue;
    if (i < segments.length - 1) {
      if (meta.isSymlink) {
        throw _extractErrorFor(
          'Refusing to traverse symbolic link directory',
          entryName,
        );
      }
      if (!meta.isDirectory) {
        throw _extractErrorFor('Path component is not a directory', entryName);
      }
      continue;
    }
    if (isDirectory) {
      if (meta.isSymlink || !meta.isDirectory) {
        throw _extractErrorFor(
          'Cannot use existing non-directory path as directory',
          entryName,
        );
      }
    } else {
      if (meta.isDirectory) {
        throw _extractErrorFor(
          'Cannot replace a directory with a file or link',
          entryName,
        );
      }
      if (!overwrite) {
        throw _extractErrorFor('Target already exists', entryName);
      }
    }
  }
}

Future<void> _ensureSafeDirectories(
  FileSystem fileSystem,
  Path base,
  String relativeDir,
  String entryName,
) async {
  if (relativeDir.isEmpty) return;
  var current = base;
  for (final segment in relativeDir.split('/')) {
    current = current.resolve(segment);
    final meta = await fileSystem.metadataOrNull(current, followLinks: false);
    if (meta == null) {
      try {
        await fileSystem.createDirectory(current, mustCreate: true);
      } on fs.FileSystemException catch (error) {
        if (error.status != fs.FileSystemException.statusAlreadyExists) rethrow;
        final again = await fileSystem.metadataOrNull(
          current,
          followLinks: false,
        );
        if (again == null || again.isSymlink || !again.isDirectory) {
          throw _extractErrorFor('Cannot create directory safely', entryName);
        }
      }
    } else if (meta.isSymlink) {
      throw _extractErrorFor(
        'Refusing to traverse symbolic link directory',
        entryName,
      );
    } else if (!meta.isDirectory) {
      throw _extractErrorFor('Path component is not a directory', entryName);
    }
  }
}

Future<void> _extractFile(
  FileSystem fileSystem,
  ZipReader reader,
  ZipEntry entry,
  String rel,
  Path base, {
  required bool overwrite,
  required String? password,
}) async {
  final target = base.resolve(rel);
  await _ensureSafeDirectories(fileSystem, base, _parentRel(rel), entry.name);

  final before = await fileSystem.metadataOrNull(target, followLinks: false);
  if (before != null) {
    if (before.isDirectory) {
      throw _extractError('Cannot replace a directory with a file', entry);
    }
    if (!overwrite) {
      throw _extractError('Target already exists', entry);
    }
  }

  final source = await reader.openRead(entry, password: password);
  Path? tempPath;
  AsyncSink? sink;
  Object? error;
  StackTrace? stackTrace;
  try {
    final created = await _createExtractTempSink(fileSystem, target.parent!);
    tempPath = created.$1;
    sink = created.$2;
    await source.readAll(sink);
  } catch (e, s) {
    error = e;
    stackTrace = s;
  }
  if (sink != null) {
    try {
      await sink.close();
    } catch (e, s) {
      if (error == null) {
        error = e;
        stackTrace = s;
      }
    }
  }
  try {
    await source.close();
  } catch (e, s) {
    if (error == null) {
      error = e;
      stackTrace = s;
    }
  }
  if (error != null) {
    await _deleteBestEffort(fileSystem, tempPath);
    Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
  }

  try {
    final meta = await fileSystem.metadataOrNull(target, followLinks: false);
    if (meta != null) {
      if (meta.isDirectory) {
        throw _extractError('Cannot replace a directory with a file', entry);
      }
      if (!overwrite) {
        throw _extractError('Target appeared during extraction', entry);
      }
      if (meta.isSymlink) {
        await fileSystem.delete(target);
      }
    }
    await fileSystem.atomicMove(tempPath!, target);
    tempPath = null;
  } catch (e, s) {
    error = e;
    stackTrace = s;
  }
  await _deleteBestEffort(fileSystem, tempPath);
  if (error != null) {
    Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
  }
}

Future<void> _extractSymlink(
  FileSystem fileSystem,
  Path base,
  String rel,
  Path targetPath, {
  required bool overwrite,
  required ZipEntry entry,
}) async {
  final target = base.resolve(rel);
  await _ensureSafeDirectories(fileSystem, base, _parentRel(rel), entry.name);

  final before = await fileSystem.metadataOrNull(target, followLinks: false);
  if (before != null) {
    if (before.isDirectory) {
      throw _extractError(
        'Cannot replace a directory with a symbolic link',
        entry,
      );
    }
    if (!overwrite) {
      throw _extractError('Target already exists', entry);
    }
  }

  Path? tempLink;
  Object? error;
  StackTrace? stackTrace;
  try {
    tempLink = await _createExtractTempSymlink(
      fileSystem,
      target.parent!,
      targetPath,
    );
    final meta = await fileSystem.metadataOrNull(target, followLinks: false);
    if (meta != null) {
      if (meta.isDirectory) {
        throw _extractError(
          'Cannot replace a directory with a symbolic link',
          entry,
        );
      }
      if (!overwrite) {
        throw _extractError('Target appeared during extraction', entry);
      }
      if (meta.isSymlink) {
        await fileSystem.delete(target);
      }
    }
    await fileSystem.atomicMove(tempLink, target);
    tempLink = null;
  } catch (e, s) {
    error = e;
    stackTrace = s;
  }
  await _deleteBestEffort(fileSystem, tempLink);
  if (error != null) {
    Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
  }
}

Future<(Path, AsyncSink)> _createExtractTempSink(
  FileSystem fileSystem,
  Path parent,
) async {
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final random = Random();
  for (var attempt = 0; attempt < 100; attempt++) {
    final suffix =
        '${random.nextInt(0x7fffffff).toRadixString(36)}'
        '-${random.nextInt(0x7fffffff).toRadixString(36)}';
    final candidate = parent / '.tmp-$stamp-$suffix-$attempt';
    try {
      final sink = await fileSystem.sink(candidate, mustCreate: true);
      return (candidate, sink);
    } on fs.FileSystemException catch (error) {
      if (error.status != fs.FileSystemException.statusAlreadyExists) rethrow;
    }
  }
  throw StateError('Unable to create a temporary extract file');
}

Future<Path> _createExtractTempSymlink(
  FileSystem fileSystem,
  Path parent,
  Path target,
) async {
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final random = Random();
  for (var attempt = 0; attempt < 100; attempt++) {
    final suffix =
        '${random.nextInt(0x7fffffff).toRadixString(36)}'
        '-${random.nextInt(0x7fffffff).toRadixString(36)}';
    final candidate = parent / '.tmp-$stamp-$suffix-$attempt';
    try {
      await fileSystem.createSymlink(candidate, target);
      return candidate;
    } on fs.FileSystemException catch (error) {
      if (error.status != fs.FileSystemException.statusAlreadyExists) rethrow;
    }
  }
  throw StateError('Unable to create a temporary symbolic link');
}

Future<void> _deleteBestEffort(FileSystem fileSystem, Path? path) async {
  if (path == null) return;
  try {
    await fileSystem.delete(path);
  } catch (_) {
    // Preserve the primary outcome.
  }
}
