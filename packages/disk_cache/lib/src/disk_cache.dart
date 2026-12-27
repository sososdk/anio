part of '../disk_cache.dart';

/// A bounded, asynchronous disk cache with an OkHttp-style journal.
///
/// A cache directory contains a `journal` file and one file per value of each
/// committed entry (`<key>.<index>`), plus temporary files
/// (`<key>.<index>.tmp`) while an edit is in progress. The directory must be
/// dedicated to this cache.
///
/// **Concurrency:** operations on one [DiskCache] instance are serialized.
/// Only one cache instance may be open for the same canonical directory on the
/// same underlying [FileSystem] within one process; opening it again throws
/// [StateError]. Sharing a cache directory between multiple processes or
/// isolates is not supported.
///
/// **Values and editing:** call [edit] to create or update an entry, write the
/// required values through the returned [DiskCacheEditor], and call
/// [DiskCacheEditor.commit] to make the new values visible. Editing an
/// existing entry may update only a subset of values; unwritten values keep
/// their previous contents. A newly created entry must write every value
/// before committing. While an entry is being edited, [get] returns `null` for
/// that key. Use [remove] or [clear] to delete entries.
///
/// **Snapshots and removal:** [get] returns a [DiskCacheSnapshot] holding open
/// sources for every value. Removing, evicting, or clearing an entry with open
/// snapshot sources marks it as a zombie; its files are deleted after the last
/// snapshot source is closed.
///
/// **Durability and recovery:** journal records (`DIRTY`, `CLEAN`, `REMOVE`,
/// and optionally `READ`) are appended to a buffered writer. Mutation records
/// are flushed immediately; `READ` records are buffered and flushed by later
/// mutations, [flush], or [close]. On [open], unfinished edits are discarded,
/// invalid entries and orphaned cache files are removed, the cache is trimmed
/// to its limits, and a compact journal is written. A journal with a truncated
/// final line is rebuilt from its complete records; a corrupt header or line,
/// or a changed [appVersion] or [valueCount], clears the cache directory and
/// rebuilds an empty cache.
final class DiskCache with CloseGuard implements AsyncCloseable {
  DiskCache._(
    this._fs,
    this._directory,
    this._paths,
    this._identity,
    this._maxSize,
    this._maxEntries,
    this._appVersion,
    this._valueCount,
    this._persistReads,
    this._entries,
    this._size,
    this._entryCount,
  );

  /// Opens or creates a cache in [directory] on [fileSystem].
  ///
  /// [directory] is resolved relative to [fileSystem]'s current directory when
  /// relative, then canonicalized. Symbolic link aliases are not resolved, so
  /// do not open the same cache through a symbolic link path. [maxSize] is the
  /// maximum total size in bytes of committed values (`0` is allowed; entries
  /// are evicted after being committed). [maxEntries], when non-null, limits
  /// the number of committed entries. [valueCount] is the fixed number of
  /// values per entry. [appVersion] is recorded in the journal; changing it
  /// (or [valueCount]) resets the cache directory.
  ///
  /// When [persistReads] is `true` (the default), successful [get] calls
  /// append buffered `READ` journal records and update the persisted LRU
  /// order; when `false`, reads update only the in-memory LRU order and no new
  /// `READ` records are written (existing `READ` records are still replayed).
  ///
  /// Throws [ArgumentError] for an invalid [directory], [RangeError] for
  /// invalid numeric arguments, [StateError] when the same directory is already
  /// open on the same underlying file system (including while a closed cache
  /// still has open snapshot sources), and [FileSystemException] for file
  /// system failures.
  static Future<DiskCache> open(
    FileSystem fileSystem, {
    required String directory,
    required int maxSize,
    int appVersion = 1,
    int valueCount = 1,
    int? maxEntries,
    bool persistReads = true,
  }) async {
    RangeError.checkNotNegative(maxSize, 'maxSize');
    if (maxEntries != null && maxEntries < 1) {
      throw RangeError.range(maxEntries, 1, null, 'maxEntries');
    }
    if (valueCount < 1) {
      throw RangeError.range(valueCount, 1, null, 'valueCount');
    }
    RangeError.checkNotNegative(appVersion, 'appVersion');
    final rawDirectory = Path.parse(directory, context: fileSystem.path);
    final resolvedDirectory = await fileSystem.canonicalize(rawDirectory);
    if (resolvedDirectory.parent == null) {
      throw ArgumentError.value(
        directory,
        'directory',
        'must not be a file system root',
      );
    }
    final identity = _fsIdentity(fileSystem);
    _openDirectoryRegistry.claim(identity, resolvedDirectory);
    try {
      await fileSystem.createDirectories(resolvedDirectory);
      final paths = _CachePaths(resolvedDirectory);

      final journalMetadata = await fileSystem.metadataOrNull(
        paths.journal,
        followLinks: false,
      );
      if (journalMetadata == null) {
        final backupMetadata = await fileSystem.metadataOrNull(
          paths.journalBkp,
          followLinks: false,
        );
        if (backupMetadata != null) {
          await fileSystem.atomicMove(paths.journalBkp, paths.journal);
        }
      }
      await fileSystem.deleteRecursively(paths.journalTmp);

      _JournalParseResult? parsed;
      final journalAfterRecovery = await fileSystem.metadataOrNull(
        paths.journal,
        followLinks: false,
      );
      if (journalAfterRecovery != null) {
        if (!journalAfterRecovery.isRegularFile) {
          parsed = _JournalParseResult.corruptResult;
        } else {
          final bytes = await _readAllBytes(fileSystem, paths.journal);
          parsed = _parseJournal(
            bytes,
            appVersion: appVersion,
            valueCount: valueCount,
          );
        }
      }

      if (parsed != null && parsed.corrupt) {
        await fileSystem.deleteRecursively(resolvedDirectory);
        await fileSystem.createDirectories(resolvedDirectory);
        parsed = null;
      }

      final entries = <String, _Entry>{};
      if (parsed != null) {
        for (final replay in parsed.entries) {
          final entry = _Entry(replay.key, valueCount, paths);
          entry.readable = replay.readable;
          entry.lengths = List<int>.from(replay.lengths);
          entries[replay.key] = entry;
        }
      }

      for (final entry in entries.values.toList()) {
        if (!entry.readable) {
          for (var i = 0; i < valueCount; i++) {
            await _deleteCacheFile(fileSystem, entry.cleanFiles[i]);
            await _deleteCacheFile(fileSystem, entry.dirtyFiles[i]);
          }
          entries.remove(entry.key);
          continue;
        }
        var valid = true;
        for (var i = 0; i < valueCount; i++) {
          final metadata = await fileSystem.metadataOrNull(
            entry.cleanFiles[i],
            followLinks: false,
          );
          if (metadata == null ||
              !metadata.isRegularFile ||
              metadata.size != entry.lengths[i]) {
            valid = false;
            break;
          }
        }
        if (!valid) {
          for (var i = 0; i < valueCount; i++) {
            await _deleteCacheFile(fileSystem, entry.cleanFiles[i]);
            await _deleteCacheFile(fileSystem, entry.dirtyFiles[i]);
          }
          entries.remove(entry.key);
        }
      }

      await for (final child in fileSystem.list(resolvedDirectory)) {
        final name = child.name;
        if (name == _journalFileName ||
            name == _journalBkpFileName ||
            name == _journalTmpFileName) {
          continue;
        }
        final parsedName = _parseCacheFileName(name, valueCount);
        if (parsedName == null) continue;
        final (key, _, isTemp) = parsedName;
        if (isTemp) {
          await _deleteCacheFile(fileSystem, child);
          continue;
        }
        final entry = entries[key];
        if (entry == null || !entry.readable) {
          await _deleteCacheFile(fileSystem, child);
        }
      }

      var size = 0;
      for (final entry in entries.values) {
        size += entry.size;
      }
      final cache = DiskCache._(
        fileSystem,
        resolvedDirectory,
        paths,
        identity,
        maxSize,
        maxEntries,
        appVersion,
        valueCount,
        persistReads,
        entries,
        size,
        entries.length,
      );
      await cache._trimToSizeAtOpen();
      await cache._rebuildJournal();
      return cache;
    } catch (_) {
      _openDirectoryRegistry.release(identity, resolvedDirectory);
      rethrow;
    }
  }

  final FileSystem _fs;
  final Path _directory;
  final _CachePaths _paths;
  final Object _identity;
  final int _maxSize;
  final int? _maxEntries;
  final int _appVersion;
  final int _valueCount;
  final bool _persistReads;
  final Map<String, _Entry> _entries;
  final _SerialExecutor _executor = _SerialExecutor();
  int _size;
  int _entryCount;
  int _redundantOpCount = 0;
  AsyncBufferedSink? _writer;
  bool _failed = false;
  bool _closedInstance = false;
  bool _registrationReleased = false;

  /// The file system that stores this cache.
  FileSystem get fileSystem => _fs;

  /// The canonical cache directory.
  Path get directory => _directory;

  /// Maximum total size in bytes of committed values.
  int get maxSize => _maxSize;

  /// Maximum number of committed entries, or `null` when unlimited.
  int? get maxEntries => _maxEntries;

  /// Application version recorded in the journal.
  int get appVersion => _appVersion;

  /// Fixed number of values per entry.
  int get valueCount => _valueCount;

  /// Whether successful reads append `READ` journal records.
  bool get persistReads => _persistReads;

  /// Current logical size in bytes of committed, non-zombie entries.
  int get size => _size;

  /// Current number of committed, non-zombie entries.
  int get entryCount => _entryCount;

  /// A snapshot of committed, non-zombie entries in LRU order (oldest first).
  ///
  /// The returned list and its entries are immutable copies; later changes to
  /// the cache do not affect them.
  List<DiskCacheEntry> get entries => List<DiskCacheEntry>.unmodifiable(
    _entries.values
        .where((entry) => entry.readable && !entry.zombie)
        .map((entry) => DiskCacheEntry(key: entry.key, lengths: entry.lengths)),
  );

  void _checkUsable() {
    if (isClosed) throw StateError('disk cache is closed');
    if (_failed) throw StateError('disk cache failed');
  }

  void _checkUsableInTask() {
    if (_failed) throw StateError('disk cache failed');
    if (_closedInstance) throw StateError('disk cache is closed');
  }

  void _markFailed() {
    _failed = true;
  }

  Future<void> _deleteFile(Path path) => _deleteCacheFile(_fs, path);

  Future<void> _appendLine(String line) async {
    final writer = _writer;
    if (writer == null) {
      _markFailed();
      throw StateError('disk cache failed');
    }
    try {
      await writer.writeString(line);
    } catch (error, stackTrace) {
      _markFailed();
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<void> _flushWriter() async {
    final writer = _writer;
    if (writer == null) {
      _markFailed();
      throw StateError('disk cache failed');
    }
    try {
      await writer.flush();
    } catch (error, stackTrace) {
      _markFailed();
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<void> _maybeRebuildJournal() async {
    if (_redundantOpCount >= _journalRebuildThreshold &&
        _redundantOpCount >= _entries.length) {
      await _rebuildJournal();
    }
  }

  Future<void> _rebuildJournal() async {
    final oldWriter = _writer;
    _writer = null;
    if (oldWriter != null) {
      try {
        await oldWriter.close();
      } catch (error, stackTrace) {
        if (oldWriter is RealAsyncBufferedSink) {
          try {
            await oldWriter.sink.close();
          } catch (_) {
            // Ignore cleanup errors while handling the close failure.
          }
        }
        _markFailed();
        Error.throwWithStackTrace(error, stackTrace);
      }
    }

    final content = StringBuffer(_journalHeader(_appVersion, _valueCount));
    for (final entry in _entries.values) {
      if (entry.zombie || entry.editor != null) {
        content.write(_dirtyLine(entry.key));
      } else if (entry.readable) {
        content.write(_cleanLine(entry.key, entry.lengths));
      }
    }
    final bytes = Uint8List.fromList(utf8.encode(content.toString()));
    AsyncSink? temporarySink;
    try {
      temporarySink = await _fs.sink(_paths.journalTmp);
      await temporarySink.write(Buffer()..writeBytes(bytes), bytes.length);
      await temporarySink.flush();
      await temporarySink.close();
      temporarySink = null;
      if (await _fs.metadataOrNull(_paths.journal) != null) {
        await _fs.atomicMove(_paths.journal, _paths.journalBkp);
      }
      await _fs.atomicMove(_paths.journalTmp, _paths.journal);
      await _deleteCacheFile(_fs, _paths.journalBkp);
      _writer = (await _fs.appendingSink(
        _paths.journal,
        mustExist: true,
      )).buffer();
      _redundantOpCount = 0;
    } catch (error, stackTrace) {
      _markFailed();
      if (temporarySink != null) {
        try {
          await temporarySink.close();
        } catch (_) {
          // Ignore cleanup errors while handling the rebuild failure.
        }
      }
      try {
        await _deleteCacheFile(_fs, _paths.journalTmp);
      } catch (_) {
        // Ignore cleanup errors while handling the rebuild failure.
      }
      _writer = null;
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<void> _trimToSizeAtOpen() async {
    while (_size > _maxSize ||
        (_maxEntries != null && _entryCount > _maxEntries)) {
      _Entry? victim;
      for (final entry in _entries.values) {
        if (entry.isEvictable) {
          victim = entry;
          break;
        }
      }
      if (victim == null) break;
      _entries.remove(victim.key);
      _size -= victim.size;
      _entryCount--;
      for (var i = 0; i < _valueCount; i++) {
        await _deleteCacheFile(_fs, victim.cleanFiles[i]);
        await _deleteCacheFile(_fs, victim.dirtyFiles[i]);
      }
    }
  }

  Future<void> _trimToSize() async {
    while (_size > _maxSize ||
        (_maxEntries != null && _entryCount > _maxEntries)) {
      _Entry? victim;
      for (final entry in _entries.values) {
        if (entry.isEvictable) {
          victim = entry;
          break;
        }
      }
      if (victim == null) break;
      await _removeEntry(victim);
    }
  }

  Future<bool> _removeEntry(_Entry entry) async {
    if (entry.zombie) return false;
    final wasCounted = entry.readable && !entry.zombie;
    if (entry.lockingSourceCount > 0) {
      await _appendLine(_dirtyLine(entry.key));
      await _flushWriter();
      entry.zombie = true;
      if (wasCounted) {
        _size -= entry.size;
        _entryCount--;
      }
      return true;
    }
    await _appendLine(_removeLine(entry.key));
    await _flushWriter();
    _redundantOpCount++;
    if (identical(_entries[entry.key], entry)) {
      _entries.remove(entry.key);
    }
    if (wasCounted) {
      _size -= entry.size;
      _entryCount--;
    }
    for (var i = 0; i < entry.valueCount; i++) {
      await _deleteCacheFile(_fs, entry.cleanFiles[i]);
      await _deleteCacheFile(_fs, entry.dirtyFiles[i]);
    }
    return true;
  }

  Future<void> _removeEntryForCommitFailure(_Entry entry) async {
    if (identical(_entries[entry.key], entry)) {
      _entries.remove(entry.key);
      if (entry.readable && !entry.zombie) {
        _size -= entry.size;
        _entryCount--;
      }
    }
    try {
      await _appendLine(_removeLine(entry.key));
      await _flushWriter();
      _redundantOpCount++;
    } catch (_) {
      _markFailed();
    }
    for (var i = 0; i < entry.valueCount; i++) {
      try {
        await _deleteCacheFile(_fs, entry.cleanFiles[i]);
      } catch (_) {
        // Best-effort cleanup while reporting the original failure.
      }
      try {
        await _deleteCacheFile(_fs, entry.dirtyFiles[i]);
      } catch (_) {
        // Best-effort cleanup while reporting the original failure.
      }
    }
  }

  Future<void> _closeSourcesQuietly(List<AsyncSource> sources) async {
    for (final source in sources) {
      try {
        await source.close();
      } catch (_) {
        // Ignore cleanup errors while handling another failure.
      }
    }
  }

  /// Reads the committed value(s) for [key].
  ///
  /// Returns `null` when [key] is not cached, is currently being edited, is a
  /// zombie, or its files are missing or have unexpected lengths (in which
  /// case the invalid entry is removed). On a hit, the entry becomes the most
  /// recently used entry and a [DiskCacheSnapshot] is returned; the caller
  /// must close the snapshot (or each source) when done.
  ///
  /// Throws [ArgumentError] for an invalid key, [StateError] when the cache is
  /// closed or failed, and [FileSystemException] for I/O failures.
  Future<DiskCacheSnapshot?> get(String key) async {
    _checkUsable();
    _checkKey(key);
    return _executor.schedule(() => _getInTask(key));
  }

  Future<DiskCacheSnapshot?> _getInTask(String key) async {
    _checkUsableInTask();
    final entry = _entries[key];
    if (entry == null ||
        !entry.readable ||
        entry.zombie ||
        entry.editor != null) {
      return null;
    }
    for (var i = 0; i < _valueCount; i++) {
      final metadata = await _fs.metadataOrNull(
        entry.cleanFiles[i],
        followLinks: false,
      );
      if (metadata == null ||
          !metadata.isRegularFile ||
          metadata.size != entry.lengths[i]) {
        await _removeEntry(entry);
        return null;
      }
    }
    final entryCopy = DiskCacheEntry(key: key, lengths: entry.lengths);
    final opened = <AsyncSource>[];
    try {
      for (var i = 0; i < _valueCount; i++) {
        opened.add(await _fs.source(entry.cleanFiles[i]));
      }
    } on FileSystemException catch (error, stackTrace) {
      await _closeSourcesQuietly(opened);
      if (error.status == FileSystemException.statusNotFound) {
        await _removeEntry(entry);
        return null;
      }
      Error.throwWithStackTrace(error, stackTrace);
    } catch (error, stackTrace) {
      await _closeSourcesQuietly(opened);
      Error.throwWithStackTrace(error, stackTrace);
    }
    entry.lockingSourceCount += _valueCount;
    final sources = List<_SnapshotSource>.generate(
      _valueCount,
      (i) => _SnapshotSource(this, entry, opened[i]),
      growable: false,
    );
    final snapshot = DiskCacheSnapshot._(entryCopy, sources);
    _entries.remove(key);
    _entries[key] = entry;
    if (_persistReads) {
      try {
        await _appendLine(_readLine(key));
        _redundantOpCount++;
      } catch (error, stackTrace) {
        await _closeSourcesQuietly(opened);
        entry.lockingSourceCount -= _valueCount;
        Error.throwWithStackTrace(error, stackTrace);
      }
    }
    if (!_failed) {
      try {
        await _maybeRebuildJournal();
      } catch (error, stackTrace) {
        await _closeSourcesQuietly(opened);
        entry.lockingSourceCount -= _valueCount;
        Error.throwWithStackTrace(error, stackTrace);
      }
    }
    return snapshot;
  }

  /// Starts creating or replacing the entry for [key].
  ///
  /// Returns `null` when another edit is already active for [key], when the
  /// entry has open snapshot sources, or when the entry is a zombie. A new
  /// entry is recorded with a flushed `DIRTY` journal line before the editor
  /// is returned.
  ///
  /// Throws [ArgumentError] for an invalid key, [StateError] when the cache is
  /// closed or failed, and [FileSystemException] for journal I/O failures.
  Future<DiskCacheEditor?> edit(String key) async {
    _checkUsable();
    _checkKey(key);
    return _executor.schedule(() => _editInTask(key));
  }

  Future<DiskCacheEditor?> _editInTask(String key) async {
    _checkUsableInTask();
    final existing = _entries[key];
    if (existing != null) {
      if (existing.editor != null ||
          existing.zombie ||
          existing.lockingSourceCount > 0 ||
          !existing.readable) {
        return null;
      }
    }
    final entry = existing ?? _Entry(key, _valueCount, _paths);
    if (existing == null) _entries[key] = entry;
    final editor = DiskCacheEditor._(this, entry, existing == null);
    entry.editor = editor;
    try {
      await _appendLine(_dirtyLine(key));
      await _flushWriter();
    } catch (error, stackTrace) {
      entry.editor = null;
      editor._markDetachedForFailedEdit();
      if (existing == null) _entries.remove(key);
      _markFailed();
      Error.throwWithStackTrace(error, stackTrace);
    }
    if (existing != null) {
      _entries.remove(key);
      _entries[key] = entry;
    }
    return editor;
  }

  /// Removes the entry for [key].
  ///
  /// Returns `true` when an entry was removed or marked as a zombie, and
  /// `false` when no entry exists for [key] (or it is already a zombie).
  /// An active editor for [key] is detached and cannot commit or abort
  /// afterwards. When the entry has open snapshot sources it becomes a zombie:
  /// the `size`/`entryCount` limits are updated immediately, a `DIRTY` record
  /// is flushed, and files are deleted once the last snapshot source closes.
  ///
  /// Throws [ArgumentError] for an invalid key, [StateError] when the cache is
  /// closed or failed, and [FileSystemException] for I/O failures.
  Future<bool> remove(String key) async {
    _checkUsable();
    _checkKey(key);
    return _executor.schedule(() => _removeInTask(key));
  }

  Future<bool> _removeInTask(String key) async {
    _checkUsableInTask();
    final entry = _entries[key];
    if (entry == null || entry.zombie) return false;
    final editor = entry.editor;
    if (editor != null) {
      await editor._detachInTask(deleteTmp: true);
    }
    final removed = await _removeEntry(entry);
    if (removed) {
      await _maybeRebuildJournal();
    }
    return removed;
  }

  /// Removes all entries while keeping this cache open and usable.
  ///
  /// Active editors are detached and their temporary files are deleted.
  /// Entries with open snapshot sources become zombies and keep their files
  /// until the last source closes; all other entry files are deleted. Unknown
  /// or untracked files in the directory are preserved. A new compact journal
  /// is written containing only zombie `DIRTY` records.
  ///
  /// Throws [StateError] when the cache is closed or failed, and
  /// [FileSystemException] for I/O failures.
  Future<void> clear() async {
    _checkUsable();
    return _executor.schedule(_clearInTask);
  }

  Future<void> _clearInTask() async {
    _checkUsableInTask();
    final filesToDelete = <Path>[];
    for (final entry in _entries.values.toList()) {
      final editor = entry.editor;
      if (editor != null) {
        await editor._detachInTask(deleteTmp: true);
      }
      if (entry.readable && entry.lockingSourceCount > 0) {
        if (!entry.zombie) {
          entry.zombie = true;
          _size -= entry.size;
          _entryCount--;
        }
        for (var i = 0; i < _valueCount; i++) {
          filesToDelete.add(entry.dirtyFiles[i]);
        }
        continue;
      }
      if (identical(_entries[entry.key], entry)) {
        _entries.remove(entry.key);
      }
      if (entry.readable && !entry.zombie) {
        _size -= entry.size;
        _entryCount--;
      }
      for (var i = 0; i < _valueCount; i++) {
        filesToDelete.add(entry.cleanFiles[i]);
        filesToDelete.add(entry.dirtyFiles[i]);
      }
    }
    await _rebuildJournal();
    Object? firstError;
    StackTrace? firstStack;
    for (final path in filesToDelete) {
      try {
        await _deleteCacheFile(_fs, path);
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStack ??= stackTrace;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }

  /// Trims the cache to its limits and flushes buffered journal records.
  ///
  /// Throws [StateError] when the cache is closed or failed, and
  /// [FileSystemException] for I/O failures.
  Future<void> flush() async {
    _checkUsable();
    return _executor.schedule(() async {
      _checkUsableInTask();
      await _trimToSize();
      await _flushWriter();
      await _maybeRebuildJournal();
    });
  }

  /// Closes this cache.
  ///
  /// Active editors are aborted, the cache is trimmed, and the journal writer
  /// is closed and flushed. Already returned snapshots remain readable until
  /// they and their sources are closed. Closing is idempotent; repeated calls
  /// return the same close future. Even if a failure occurs during close, the
  /// writer is closed. When no snapshot sources remain open, the directory
  /// registration is released immediately; otherwise it stays claimed until
  /// the last snapshot source closes, so reopening the same directory before
  /// then throws [StateError].
  ///
  /// Throws [FileSystemException] for I/O failures (the first error is
  /// rethrown after cleanup). When the cache is already in the failed state,
  /// close still cleans up but may not report secondary writer close errors.
  @override
  Future<void> close() => closeOnce(() => _executor.schedule(_closeInTask));

  Future<void> _closeInTask() async {
    Object? firstError;
    StackTrace? firstStack;
    try {
      final editors = <DiskCacheEditor>[];
      for (final entry in _entries.values) {
        final editor = entry.editor;
        if (editor != null) editors.add(editor);
      }
      for (final editor in editors) {
        if (editor._state != _EditorState.active) continue;
        if (_failed) {
          await editor._detachInTask(deleteTmp: true);
        } else {
          try {
            await editor._abortInTask();
          } catch (error, stackTrace) {
            firstError ??= error;
            firstStack ??= stackTrace;
            if (editor._state == _EditorState.active) {
              await editor._detachInTask(deleteTmp: true);
            }
          }
        }
      }
      if (!_failed) {
        try {
          await _trimToSize();
        } catch (error, stackTrace) {
          firstError ??= error;
          firstStack ??= stackTrace;
        }
        try {
          await _flushWriter();
        } catch (error, stackTrace) {
          firstError ??= error;
          firstStack ??= stackTrace;
        }
      }
      final writer = _writer;
      _writer = null;
      if (writer != null) {
        try {
          await writer.close();
        } catch (error, stackTrace) {
          if (writer is RealAsyncBufferedSink) {
            try {
              await writer.sink.close();
            } catch (_) {
              // Ignore cleanup errors while handling the close failure.
            }
          }
          if (!_failed) {
            _markFailed();
            firstError ??= error;
            firstStack ??= stackTrace;
          }
        }
      }
    } finally {
      _closedInstance = true;
      _writer = null;
      if (!_hasOpenSnapshots()) {
        _releaseRegistration();
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }

  bool _hasOpenSnapshots() {
    for (final entry in _entries.values) {
      if (entry.lockingSourceCount > 0) return true;
    }
    return false;
  }

  void _releaseRegistration() {
    if (_registrationReleased) return;
    _registrationReleased = true;
    _openDirectoryRegistry.release(_identity, _directory);
  }

  Future<void> _abortEditor(DiskCacheEditor editor) {
    return _executor.schedule(() async {
      if (editor._state != _EditorState.active) return;
      if (_failed || _closedInstance) {
        await editor._detachInTask(deleteTmp: true);
        return;
      }
      await editor._abortInTask();
    });
  }

  Future<void> _releaseSnapshotSource(_Entry entry) {
    return _executor.schedule(() async {
      try {
        if (entry.lockingSourceCount > 0) entry.lockingSourceCount--;
        if (entry.lockingSourceCount > 0 || !entry.zombie) return;
        if (identical(_entries[entry.key], entry)) {
          _entries.remove(entry.key);
        }
        if (_closedInstance || _failed) {
          for (var i = 0; i < entry.valueCount; i++) {
            try {
              await _deleteCacheFile(_fs, entry.cleanFiles[i]);
            } catch (_) {
              // Best-effort cleanup after close or failure.
            }
            try {
              await _deleteCacheFile(_fs, entry.dirtyFiles[i]);
            } catch (_) {
              // Best-effort cleanup after close or failure.
            }
          }
          return;
        }
        await _appendLine(_removeLine(entry.key));
        await _flushWriter();
        _redundantOpCount++;
        for (var i = 0; i < entry.valueCount; i++) {
          await _deleteCacheFile(_fs, entry.cleanFiles[i]);
          await _deleteCacheFile(_fs, entry.dirtyFiles[i]);
        }
        await _maybeRebuildJournal();
      } finally {
        if (_closedInstance && !_hasOpenSnapshots()) {
          _releaseRegistration();
        }
      }
    });
  }

  /// Reads the single value for [key] when [valueCount] is `1`.
  ///
  /// Returns `null` on a miss. Throws [StateError] when [valueCount] is not
  /// `1` or the cache is closed or failed, [ArgumentError] for an invalid key,
  /// and [FileSystemException] for I/O failures.
  Future<Uint8List?> getBytes(String key) async {
    _checkUsable();
    if (_valueCount != 1) {
      throw StateError('getBytes requires valueCount == 1');
    }
    final snapshot = await get(key);
    if (snapshot == null) return null;
    return snapshot.use((opened) => opened.readBytes(0));
  }

  /// Writes the single value [bytes] for [key] when [valueCount] is `1`.
  ///
  /// Equivalent to [edit], writing value `0`, and committing. [bytes] is
  /// validated and copied before this method yields, so later mutations of the
  /// list do not affect the stored value.
  ///
  /// Throws [StateError] when [valueCount] is not `1`, the cache is closed or
  /// failed, or the key cannot be edited (another edit or open snapshot exists),
  /// [ArgumentError] for an invalid key, [RangeError] when [bytes] contains a
  /// value outside `0..255`, and [FileSystemException] for I/O failures.
  Future<void> putBytes(String key, List<int> bytes) async {
    _checkUsable();
    if (_valueCount != 1) {
      throw StateError('putBytes requires valueCount == 1');
    }
    _checkKey(key);
    final data = _copyBytes(bytes, 'bytes');
    final editor = await edit(key);
    if (editor == null) {
      throw StateError('cannot edit key "$key": entry is being edited or read');
    }
    try {
      await editor.writeBytes(0, data);
      await editor.commit();
    } catch (error, stackTrace) {
      try {
        await editor.close();
      } catch (_) {
        // Preserve the original error.
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  /// Writes the single value for [key] from [stream] when [valueCount] is `1`.
  ///
  /// Equivalent to [edit], streaming the chunks to value `0`, and committing.
  /// Each chunk is validated and copied when it is received.
  ///
  /// Throws [StateError] when [valueCount] is not `1`, the cache is closed or
  /// failed, or the key cannot be edited, [ArgumentError] for an invalid key,
  /// [RangeError] when a chunk contains a value outside `0..255`, and
  /// [FileSystemException] for I/O failures.
  Future<void> putStream(String key, Stream<List<int>> stream) async {
    _checkUsable();
    if (_valueCount != 1) {
      throw StateError('putStream requires valueCount == 1');
    }
    final editor = await edit(key);
    if (editor == null) {
      throw StateError('cannot edit key "$key": entry is being edited or read');
    }
    try {
      await editor.writeStream(0, stream);
      await editor.commit();
    } catch (error, stackTrace) {
      try {
        await editor.close();
      } catch (_) {
        // Preserve the original error.
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }
}

Future<void> _deleteCacheFile(FileSystem fileSystem, Path path) async {
  final metadata = await fileSystem.metadataOrNull(path, followLinks: false);
  if (metadata == null) return;
  if (metadata.isRegularFile || metadata.isSymlink) {
    await fileSystem.delete(path);
  }
}

Future<Uint8List> _readAllBytes(FileSystem fileSystem, Path path) async {
  final source = await fileSystem.source(path);
  return source.buffer().use((buffered) => buffered.readByteArray());
}
