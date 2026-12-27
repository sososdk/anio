part of '../disk_cache.dart';

enum _EditorState { active, committing, aborting, committed, aborted, detached }

/// A write session for one cache entry.
///
/// Obtain an editor with [DiskCache.edit]. Every [DiskCache.edit] call must be
/// matched by [commit], [abort], or [close] (which aborts an active editor). An editor
/// is single-use and not safe for concurrent calls from multiple operations;
/// wait for each returned future before starting the next operation.
///
/// For a newly created entry every value index must be written before
/// [commit]. When editing an existing entry, only the indices passed to
/// [openSink]/[writeBytes]/[writeStream] are replaced; untouched indices keep
/// their previous values. Each value is written to a temporary file and
/// becomes visible only after [commit] replaces the committed files.
final class DiskCacheEditor with CloseGuard implements AsyncCloseable {
  DiskCacheEditor._(this._cache, this._entry, this._isNew)
    : _key = _entry.key,
      _written = List<int?>.filled(_entry.valueCount, null);

  final DiskCache _cache;
  final _Entry _entry;
  final String _key;
  final bool _isNew;
  final List<int?> _written;
  final Map<int, _EditorSink> _openSinks = <int, _EditorSink>{};
  final Set<_LegacySource> _oldSources = <_LegacySource>{};
  _EditorState _state = _EditorState.active;
  Completer<void>? _activeOperation;

  /// The cache key being edited.
  String get key => _key;

  /// Number of values in the edited entry.
  int get valueCount => _entry.valueCount;

  /// Opens the temporary file sink for the value at [index].
  ///
  /// The returned [AsyncSink] writes to `<key>.<index>.tmp` and is owned by
  /// the caller, who must close it before [commit]. Each index can have at
  /// most one open sink at a time; opening [index] again after its sink was
  /// closed truncates the temporary file and resets that index's write
  /// record. When this editor terminates ([commit], [abort], [close], or
  /// cancellation by the cache), any sink that is still open is forcibly
  /// closed; later writes or flushes on such a sink throw [StateError].
  ///
  /// Throws [StateError] when the editor or cache is not active,
  /// [RangeError] when [index] is out of range, and [FileSystemException] for
  /// I/O failures.
  Future<AsyncSink> openSink(int index) => _openSink(index);

  Future<_EditorSink> _openSink(int index) async {
    _cache._checkUsable();
    _checkIndex(index, valueCount);
    return _cache._executor.schedule(() => _openSinkInTask(index));
  }

  Future<_EditorSink> _openSinkInTask(int index) async {
    _cache._checkUsableInTask();
    if (_state != _EditorState.active) {
      throw StateError('editor is not active');
    }
    if (_openSinks.containsKey(index)) {
      throw StateError('a sink for index $index is already open');
    }
    final inner = await _cache._fs.sink(_entry.dirtyFiles[index]);
    final sink = _EditorSink(this, index, inner);
    _openSinks[index] = sink;
    _written[index] = null;
    return sink;
  }

  /// Writes [bytes] to the value at [index] in one step.
  ///
  /// Equivalent to opening the index sink, writing [bytes], and closing the
  /// sink. If writing fails, the sink is still closed before the error is
  /// rethrown and the index is treated as not written.
  ///
  /// Throws [RangeError] when [index] is out of range or [bytes] contains a
  /// value outside `0..255`, [StateError] when the editor or cache is not
  /// active, and [FileSystemException] for I/O failures.
  Future<void> writeBytes(int index, List<int> bytes) async {
    _cache._checkUsable();
    _checkIndex(index, valueCount);
    final data = _copyBytes(bytes, 'bytes');
    final sink = await _openSink(index);
    try {
      if (data.isNotEmpty) {
        await sink.write(Buffer()..writeBytes(data), data.length);
      }
      await sink.close();
    } catch (error, stackTrace) {
      sink._markFailed();
      try {
        await sink.close();
      } catch (_) {
        // Preserve the original error.
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  /// Writes all byte chunks from [stream] to the value at [index].
  ///
  /// The stream is consumed until it completes, then the index sink is closed
  /// and this future completes. If the stream or the sink fails, the sink is
  /// still closed, the stream subscription is cancelled, and the original
  /// error is rethrown with the index treated as not written.
  ///
  /// Throws [RangeError] when [index] is out of range or a chunk contains a
  /// value outside `0..255`, [StateError] when the editor or cache is not
  /// active, and [FileSystemException] for I/O failures.
  Future<void> writeStream(int index, Stream<List<int>> stream) async {
    _cache._checkUsable();
    _checkIndex(index, valueCount);
    final sink = await _openSink(index);
    try {
      await for (final chunk in stream) {
        if (chunk.isEmpty) continue;
        final data = _copyBytes(chunk, 'chunk');
        await sink.write(Buffer()..writeBytes(data), data.length);
      }
      await sink.close();
    } catch (error, stackTrace) {
      sink._markFailed();
      try {
        await sink.close();
      } catch (_) {
        // Preserve the original error.
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  /// Opens a read-only source for the value committed before this edit.
  ///
  /// Returns `null` when this editor creates a new entry (there is no previous
  /// value). The returned source is owned by the caller and should be closed
  /// when no longer needed; any source still open when the editor terminates
  /// is forcibly closed before files are replaced or removed.
  ///
  /// Throws [RangeError] when [index] is out of range, [StateError] when the
  /// editor or cache is not active, and [FileSystemException] when the old
  /// value file cannot be opened.
  Future<AsyncSource?> openSource(int index) async {
    _cache._checkUsable();
    _checkIndex(index, valueCount);
    return _cache._executor.schedule(() => _openSourceInTask(index));
  }

  Future<AsyncSource?> _openSourceInTask(int index) async {
    _cache._checkUsableInTask();
    if (_state != _EditorState.active) {
      throw StateError('editor is not active');
    }
    if (_isNew) return null;
    final inner = await _cache._fs.source(_entry.cleanFiles[index]);
    final source = _LegacySource(this, inner);
    _oldSources.add(source);
    return source;
  }

  /// Commits this edit.
  ///
  /// Before replacing files, every value written for this edit must have its
  /// sink closed. For a new entry all indices must have been written;
  /// otherwise this method aborts the editor and throws [StateError]. Existing
  /// entries may write only a subset of indices; unwritten indices keep their
  /// previous values and lengths.
  ///
  /// On success, committed files are replaced, a `CLEAN` journal record is
  /// flushed, and the cache is trimmed to its limits. If replacing files
  /// fails, the entry is removed (its files are deleted and a `REMOVE` record
  /// is written when possible) and the original error is rethrown.
  ///
  /// Throws [StateError] when the editor is not active or the cache is closed
  /// or failed, and [FileSystemException] for I/O failures.
  Future<void> commit() async {
    _cache._checkUsable();
    return _cache._executor.schedule(_commitInTask);
  }

  Future<void> _commitInTask() async {
    _cache._checkUsableInTask();
    if (_state != _EditorState.active) {
      throw StateError('editor is not active');
    }
    StateError? validationError;
    if (_openSinks.isNotEmpty) {
      validationError = StateError('cannot commit while a sink is still open');
    } else if (_isNew) {
      for (var i = 0; i < valueCount; i++) {
        if (_written[i] == null) {
          validationError = StateError(
            'newly created entry did not write a value for index $i',
          );
          break;
        }
      }
    }
    if (validationError != null) {
      try {
        await _abortInTask();
      } catch (_) {
        // Abort failures are reflected in the cache's failed state.
      }
      throw validationError;
    }

    _state = _EditorState.committing;
    final operation = Completer<void>();
    _activeOperation = operation;
    try {
      await _commitBody();
    } finally {
      _activeOperation = null;
      if (!operation.isCompleted) operation.complete();
    }
  }

  Future<void> _commitBody() async {
    Object? oldSourceError;
    StackTrace? oldSourceStack;
    await _closeTransientResources(
      onError: (error, stackTrace) {
        oldSourceError ??= error;
        oldSourceStack ??= stackTrace;
      },
    );
    if (oldSourceError != null) {
      await _failCommit(oldSourceError!, oldSourceStack!);
    }

    final wasReadable = _entry.readable;
    final oldSize = wasReadable ? _entry.size : 0;
    final newLengths = List<int>.from(_entry.lengths);
    final replaced = <int>[];
    for (var i = 0; i < valueCount; i++) {
      final written = _written[i];
      if (written != null) {
        replaced.add(i);
        newLengths[i] = written;
      }
    }
    if (!wasReadable) {
      _entry.lengths = List<int>.filled(valueCount, 0);
    }
    try {
      for (final index in replaced) {
        await _cache._fs.atomicMove(
          _entry.dirtyFiles[index],
          _entry.cleanFiles[index],
        );
      }
    } catch (error, stackTrace) {
      await _failCommit(error, stackTrace);
    }

    _entry.lengths = newLengths;
    _entry.readable = true;
    _cache._size += _entry.size - oldSize;
    if (!wasReadable) _cache._entryCount++;
    _entry.editor = null;
    _state = _EditorState.committed;
    _cache._entries.remove(_key);
    _cache._entries[_key] = _entry;
    for (var i = 0; i < valueCount; i++) {
      if (_written[i] == null) {
        try {
          await _cache._deleteFile(_entry.dirtyFiles[i]);
        } catch (_) {
          // Best-effort cleanup of an unwritten temporary file.
        }
      }
    }
    try {
      await _cache._appendLine(_cleanLine(_key, _entry.lengths));
      await _cache._flushWriter();
      _cache._redundantOpCount++;
    } catch (error, stackTrace) {
      _cache._markFailed();
      Error.throwWithStackTrace(error, stackTrace);
    }
    await _cache._trimToSize();
    await _cache._maybeRebuildJournal();
  }

  Future<Never> _failCommit(Object error, StackTrace stackTrace) async {
    _state = _EditorState.detached;
    _entry.editor = null;
    await _closeTransientResources();
    await _cache._removeEntryForCommitFailure(_entry);
    Error.throwWithStackTrace(error, stackTrace);
  }

  /// Aborts this edit.
  ///
  /// Open sinks and old-value sources are closed, temporary files are deleted,
  /// and the journal is updated: aborting a new entry writes `REMOVE` and
  /// removes it; aborting an edit of an existing entry writes `CLEAN` with the
  /// previous lengths and keeps the previous committed value readable.
  ///
  /// Throws [StateError] when the editor is not active or the cache is closed
  /// or failed, and [FileSystemException] for I/O failures.
  Future<void> abort() async {
    _cache._checkUsable();
    return _cache._executor.schedule(_abortInTask);
  }

  Future<void> _abortInTask() async {
    _cache._checkUsableInTask();
    if (_state != _EditorState.active) {
      throw StateError('editor is not active');
    }
    _state = _EditorState.aborting;
    final operation = Completer<void>();
    _activeOperation = operation;
    Object? firstError;
    StackTrace? firstStack;
    try {
      await _closeTransientResources(
        onError: (error, stackTrace) {
          firstError ??= error;
          firstStack ??= stackTrace;
        },
      );
      try {
        if (_isNew) {
          await _cache._appendLine(_removeLine(_key));
          await _cache._flushWriter();
          _cache._redundantOpCount++;
        } else {
          await _cache._appendLine(_cleanLine(_key, _entry.lengths));
          await _cache._flushWriter();
          _cache._redundantOpCount++;
        }
      } catch (error, stackTrace) {
        _cache._markFailed();
        firstError ??= error;
        firstStack ??= stackTrace;
      }
      if (_isNew && identical(_cache._entries[_key], _entry)) {
        _cache._entries.remove(_key);
      }
      _entry.editor = null;
      if (!_isNew && identical(_cache._entries[_key], _entry)) {
        _cache._entries.remove(_key);
        _cache._entries[_key] = _entry;
      }
      for (var i = 0; i < valueCount; i++) {
        try {
          await _cache._deleteFile(_entry.dirtyFiles[i]);
        } catch (error, stackTrace) {
          firstError ??= error;
          firstStack ??= stackTrace;
        }
      }
      _state = _EditorState.aborted;
      _written.fillRange(0, _written.length, null);
    } finally {
      _activeOperation = null;
      if (!operation.isCompleted) operation.complete();
    }
    if (!_cache._failed) {
      try {
        await _cache._maybeRebuildJournal();
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStack ??= stackTrace;
      }
    }
    if (firstError != null) {
      final error = firstError;
      final stack = firstStack;
      Error.throwWithStackTrace(error!, stack!);
    }
  }

  /// Closes this editor.
  ///
  /// An active editor is aborted. If a commit or abort is in progress, this
  /// future completes when that operation finishes (without rethrowing its
  /// error). A committed, aborted, or detached editor is a no-op. Closing is
  /// idempotent.
  ///
  /// Throws [FileSystemException] when aborting an active editor fails.
  @override
  Future<void> close() => closeOnce(() async {
    final operation = _activeOperation;
    if (operation != null) {
      await operation.future;
      return;
    }
    if (_state == _EditorState.active) {
      await _cache._abortEditor(this);
    }
  });

  void _onSinkClosed(_EditorSink sink, int index) {
    if (!identical(_openSinks[index], sink)) return;
    _openSinks.remove(index);
    if ((_state == _EditorState.active || _state == _EditorState.committing) &&
        !sink.failed) {
      _written[index] = sink.bytesWritten;
    }
  }

  void _onLegacySourceClosed(_LegacySource source) {
    _oldSources.remove(source);
  }

  Future<void> _closeTransientResources({
    void Function(Object error, StackTrace stackTrace)? onError,
  }) async {
    final sinks = _openSinks.values.toList();
    for (final sink in sinks) {
      try {
        await sink.close();
      } catch (error, stackTrace) {
        onError?.call(error, stackTrace);
      }
    }
    _openSinks.clear();
    final sources = _oldSources.toList();
    for (final source in sources) {
      try {
        await source.close();
      } catch (error, stackTrace) {
        onError?.call(error, stackTrace);
      }
    }
    _oldSources.clear();
  }

  Future<void> _detachInTask({bool deleteTmp = true}) async {
    if (_state != _EditorState.active) return;
    _state = _EditorState.detached;
    _entry.editor = null;
    await _closeTransientResources();
    if (deleteTmp) {
      for (var i = 0; i < valueCount; i++) {
        try {
          await _cache._deleteFile(_entry.dirtyFiles[i]);
        } catch (_) {
          // Best-effort cleanup while detaching.
        }
      }
    }
    _written.fillRange(0, _written.length, null);
  }

  void _markDetachedForFailedEdit() {
    _state = _EditorState.detached;
  }
}

/// The sink returned by [DiskCacheEditor.openSink].
final class _EditorSink with CloseGuard implements AsyncSink {
  _EditorSink(this._editor, this._index, this._inner);

  final DiskCacheEditor _editor;
  final int _index;
  final AsyncSink _inner;
  int _bytesWritten = 0;
  bool _failed = false;

  int get bytesWritten => _bytesWritten;
  bool get failed => _failed;

  void _markFailed() {
    _failed = true;
  }

  @override
  Future<void> write(Buffer source, int byteCount) async {
    checkOpen();
    if (_failed) throw StateError('editor sink failed');
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount > source.length) {
      throw RangeError.range(byteCount, 0, source.length, 'byteCount');
    }
    try {
      await _inner.write(source, byteCount);
      _bytesWritten += byteCount;
    } catch (_) {
      _failed = true;
      rethrow;
    }
  }

  @override
  Future<void> flush() async {
    checkOpen();
    if (_failed) throw StateError('editor sink failed');
    try {
      await _inner.flush();
    } catch (_) {
      _failed = true;
      rethrow;
    }
  }

  @override
  Future<void> close() => closeOnce(() async {
    Object? firstError;
    StackTrace? firstStack;
    try {
      await _inner.close();
    } catch (error, stackTrace) {
      _failed = true;
      firstError = error;
      firstStack = stackTrace;
    }
    _editor._onSinkClosed(this, _index);
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  });
}

/// A read-only source for the previously committed value during an edit.
final class _LegacySource with CloseGuard implements AsyncSource {
  _LegacySource(this._editor, this._inner);

  final DiskCacheEditor _editor;
  final AsyncSource _inner;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    checkOpen();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    return _inner.read(sink, byteCount);
  }

  @override
  Future<void> close() => closeOnce(() async {
    try {
      await _inner.close();
    } finally {
      _editor._onLegacySourceClosed(this);
    }
  });
}
