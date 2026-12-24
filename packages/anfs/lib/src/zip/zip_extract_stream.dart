part of '../../zip.dart';

Future<void> _extractZipStream(
  FileSystem fileSystem,
  AsyncSource source,
  Path destinationDirectory, {
  bool overwrite = false,
  bool closeInput = true,
  String? password,
  int? maxEntries,
  int? maxTotalUncompressedBytes,
}) async {
  _validateExtractArguments(maxEntries, maxTotalUncompressedBytes);
  final reader = ZipStreamReader(
    source,
    closeInput: closeInput,
    password: password,
  );
  Object? error;
  StackTrace? stackTrace;
  try {
    final target = await _prepareExtractDestination(
      fileSystem,
      destinationDirectory,
      maxEntries: maxEntries,
      maxTotalUncompressedBytes: maxTotalUncompressedBytes,
    );
    await _extractWithStreamReader(
      fileSystem,
      reader,
      target.base,
      target.baseMeta,
      overwrite: overwrite,
      maxEntries: maxEntries,
      maxTotalUncompressedBytes: maxTotalUncompressedBytes,
    );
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

Future<void> _extractWithStreamReader(
  FileSystem fileSystem,
  ZipStreamReader reader,
  Path base,
  FileMetadata? baseMeta, {
  required bool overwrite,
  required int? maxEntries,
  required int? maxTotalUncompressedBytes,
}) async {
  final exactPaths = _StreamPathTracker(caseInsensitive: false);
  final foldedPaths = fileSystem.path.style == p.Style.windows
      ? _StreamPathTracker(caseInsensitive: true)
      : null;
  final budget = _StreamUncompressedBudget(maxTotalUncompressedBytes);
  var seenEntries = 0;
  var baseReady = baseMeta != null;

  while (true) {
    final entry = await reader.nextEntry();
    if (entry == null) break;

    final normalized = normalizeZipEntryPath(entry.name);
    final isDir = entry.isDirectory;
    final rel = _entryBaseRel(normalized);
    exactPaths.add(rel, entry.name, isDirectory: isDir);
    seenEntries++;
    if (maxEntries != null && seenEntries > maxEntries) {
      throw ZipException(
        'ZIP archive has too many entries',
        entryName: entry.name,
      );
    }
    if (fileSystem.path.style == p.Style.windows) {
      _validateWindowsRel(rel, entry.name);
      foldedPaths!.add(rel, entry.name, isDirectory: isDir);
    }

    final declaredSize = entry.uncompressedSize;
    if (declaredSize != null) {
      budget.check(entry.name, declaredSize);
    }

    if (!baseReady) {
      await _ensureExtractBase(fileSystem, base);
      baseReady = true;
    }
    await _preflightExistingTarget(
      fileSystem,
      base,
      rel,
      entryName: entry.name,
      isDirectory: isDir,
      overwrite: overwrite,
    );
    if (isDir) {
      await _extractStreamDirectory(entry, budget);
      await _ensureSafeDirectories(fileSystem, base, rel, entry.name);
    } else {
      await _extractStreamFile(
        fileSystem,
        entry,
        rel,
        base,
        overwrite: overwrite,
        budget: budget,
      );
    }
  }

  if (!baseReady) {
    await _ensureExtractBase(fileSystem, base);
  }
}

final class _StreamPathTracker {
  _StreamPathTracker({required this.caseInsensitive});

  final bool caseInsensitive;
  final Map<String, String> _dirByBase = <String, String>{};
  final Map<String, String> _nonDirByBase = <String, String>{};
  final Map<String, String> _descendantByAncestor = <String, String>{};

  void add(String base, String entryName, {required bool isDirectory}) {
    final key = caseInsensitive ? base.toLowerCase() : base;
    final segments = key.split('/');
    final ancestors = <String>[
      for (var i = 1; i < segments.length; i++)
        segments.sublist(0, i).join('/'),
    ];
    ZipException conflict(String other, String reason) {
      if (caseInsensitive) {
        return ZipException(
          'Conflicting entry paths (case-insensitive)',
          entryName: entryName,
        );
      }
      return ZipException(
        'ZIP entry path conflict: "$entryName" conflicts with "$other" '
        '($reason)',
        entryName: entryName,
      );
    }

    final existingDir = _dirByBase[key];
    final existingNonDir = _nonDirByBase[key];
    if (isDirectory) {
      if (existingNonDir != null) {
        throw conflict(existingNonDir, 'file/directory collision');
      }
      for (final ancestor in ancestors) {
        final badAncestor = _nonDirByBase[ancestor];
        if (badAncestor != null) {
          throw conflict(badAncestor, 'non-directory ancestor');
        }
      }
      _dirByBase.putIfAbsent(key, () => entryName);
    } else {
      if (existingNonDir != null) {
        throw conflict(existingNonDir, 'duplicate non-directory path');
      }
      if (existingDir != null) {
        throw conflict(existingDir, 'file/directory collision');
      }
      final descendant = _descendantByAncestor[key];
      if (descendant != null) {
        throw conflict(descendant, 'non-directory ancestor');
      }
      for (final ancestor in ancestors) {
        final badAncestor = _nonDirByBase[ancestor];
        if (badAncestor != null) {
          throw conflict(badAncestor, 'non-directory ancestor');
        }
      }
      _nonDirByBase[key] = entryName;
    }
    for (final ancestor in ancestors) {
      _descendantByAncestor.putIfAbsent(ancestor, () => entryName);
    }
  }
}

final class _StreamUncompressedBudget {
  _StreamUncompressedBudget(this._remaining);

  int? _remaining;

  void check(String entryName, int count) {
    final remaining = _remaining;
    if (remaining != null && count > remaining) {
      throw ZipException(
        'ZIP archive exceeds the uncompressed size limit',
        entryName: entryName,
      );
    }
  }

  void consume(String entryName, int count) {
    check(entryName, count);
    final remaining = _remaining;
    if (remaining != null) _remaining = remaining - count;
  }
}

Future<void> _extractStreamDirectory(
  ZipStreamEntry entry,
  _StreamUncompressedBudget budget,
) async {
  if (!entry.hasDataDescriptor &&
      entry.uncompressedSize == 0 &&
      entry.compressedSize == 0) {
    return;
  }
  while (true) {
    final chunk = Buffer();
    final count = await entry.read(chunk, 16384);
    if (count == -1) break;
    if (count == 0) throw StateError('Source returned 0 bytes');
    budget.consume(entry.name, count);
  }
}

Future<void> _extractStreamFile(
  FileSystem fileSystem,
  ZipStreamEntry entry,
  String rel,
  Path base, {
  required bool overwrite,
  required _StreamUncompressedBudget budget,
}) async {
  final target = base.resolve(rel);
  await _ensureSafeDirectories(fileSystem, base, _parentRel(rel), entry.name);

  final before = await fileSystem.metadataOrNull(target, followLinks: false);
  if (before != null) {
    if (before.isDirectory) {
      throw _extractErrorFor(
        'Cannot replace a directory with a file',
        entry.name,
      );
    }
    if (!overwrite) {
      throw _extractErrorFor('Target already exists', entry.name);
    }
  }

  Path? tempPath;
  AsyncSink? sink;
  Object? error;
  StackTrace? stackTrace;
  try {
    final created = await _createExtractTempSink(fileSystem, target.parent!);
    tempPath = created.$1;
    final createdSink = created.$2;
    sink = createdSink;
    const chunkSize = 16384;
    while (true) {
      final chunk = Buffer();
      final count = await entry.read(chunk, chunkSize);
      if (count == -1) break;
      if (count == 0) throw StateError('Source returned 0 bytes');
      budget.consume(entry.name, count);
      await createdSink.write(chunk, count);
    }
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
  if (error != null) {
    await _deleteBestEffort(fileSystem, tempPath);
    Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
  }

  try {
    final meta = await fileSystem.metadataOrNull(target, followLinks: false);
    if (meta != null) {
      if (meta.isDirectory) {
        throw _extractErrorFor(
          'Cannot replace a directory with a file',
          entry.name,
        );
      }
      if (!overwrite) {
        throw _extractErrorFor('Target appeared during extraction', entry.name);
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
