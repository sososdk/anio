part of '../../anfs.dart';

const int _fileHandleChunkSize = 64 * 1024;

/// Random access to the contents of a file.
///
/// Obtain a handle with [FileSystem.openReadOnly] or
/// [FileSystem.openReadWrite]. Operations on one handle are serialized in call
/// order. A handle opened with [FileSystem.openReadOnly] rejects [write],
/// [resize], [sink], and [appendingSink] with a [StateError].
///
/// Use [read] and [write] for one-off random-access reads and writes, or
/// [source], [sink], and [appendingSink] for streaming reads and writes.
/// Streams created by this handle have independent positions and share the
/// handle's operation queue. Closing a stream does not close the handle.
/// Closing the handle marks it closed immediately (new handle operations and
/// new streams fail with a [StateError]) but defers closing the underlying
/// file until all streams created by the handle have been closed; existing
/// streams may continue to read and write while open.
final class FileHandle with CloseGuard implements AsyncCloseable {
  FileHandle._(this._file, this._writable);

  final fs.RandomAccessFile _file;
  final bool _writable;
  final OperationQueue _queue = OperationQueue();
  int _openStreams = 0;
  Future<void>? _fileCloseFuture;

  void _checkWritable() {
    if (!_writable) throw StateError('FileHandle is read-only');
  }

  /// Reads up to [byteCount] bytes starting at [position] and appends them to
  /// [sink].
  ///
  /// Returns the number of bytes read, `0` when [byteCount] is zero, or `-1`
  /// when [position] is at or past the end of the file.
  Future<int> read(int position, Buffer sink, int byteCount) async {
    checkOpen();
    RangeError.checkNotNegative(position, 'position');
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;
    return _queue.schedule(() => _readFromFile(position, sink, byteCount));
  }

  Future<int> _readFromFile(
    int position,
    Buffer sink,
    int byteCount, {
    void Function(int delivered)? onProgress,
  }) async {
    await _file.setPosition(position);
    var total = 0;
    while (total < byteCount) {
      final toRead = _min(byteCount - total, _fileHandleChunkSize);
      final chunk = Uint8List(toRead);
      final readCount = await _file.readInto(chunk, 0, toRead);
      if (readCount <= 0) break;
      if (readCount == toRead) {
        sink.writeBytes(chunk);
      } else {
        sink.writeBytes(Uint8List.sublistView(chunk, 0, readCount));
      }
      total += readCount;
      onProgress?.call(total);
      if (readCount < toRead) break;
    }
    return total == 0 ? -1 : total;
  }

  /// Writes the first [byteCount] bytes of [source] at [position].
  ///
  /// The write is queued on this handle. When the task executes, it checks
  /// that [source] still contains at least [byteCount] bytes, snapshots and
  /// writes those bytes at the explicit [position], and consumes them from
  /// [source] only after the write succeeds. Multiple queued writes sharing
  /// the same [source] (including writes mixed with [sink] writes on the same
  /// handle) consume it in write call order; random writes do not change any
  /// stream's position. Do not modify or reuse [source] until the write future
  /// completes.
  ///
  /// Throws a [StateError] when this handle is read-only or closed and a
  /// [RangeError] for negative [position] or [byteCount] without consuming
  /// [source]. A zero [byteCount] completes without scheduling or consuming.
  Future<void> write(int position, Buffer source, int byteCount) async {
    checkOpen();
    _checkWritable();
    RangeError.checkNotNegative(position, 'position');
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return;
    await _queue.schedule(() => _writeAndConsume(position, source, byteCount));
  }

  Future<void> _writeAndConsume(
    int position,
    Buffer source,
    int byteCount, {
    void Function()? onWritten,
  }) async {
    if (byteCount > source.length) {
      throw RangeError.range(byteCount, 0, source.length, 'byteCount');
    }
    final bytes = source.snapshot(byteCount: byteCount).toByteArray();
    await _writeBytesToFile(position, bytes);
    onWritten?.call();
    source.skip(byteCount);
  }

  Future<void> _writeBytesToFile(int position, Uint8List bytes) async {
    await _file.setPosition(position);
    await _file.writeFrom(bytes);
  }

  /// Resizes the file to [size] bytes.
  ///
  /// Shrinking truncates the file; growing extends it. The new bytes are
  /// zero-filled where the underlying file system supports it. Throws a
  /// [StateError] when this handle is read-only.
  Future<void> resize(int size) async {
    checkOpen();
    _checkWritable();
    RangeError.checkNotNegative(size, 'size');
    await _queue.schedule(() async {
      await _file.truncate(size);
    });
  }

  /// Flushes pending writes to the underlying file system.
  Future<void> flush() async {
    checkOpen();
    await _queue.schedule(_flushFile);
  }

  Future<void> _flushFile() => _file.flush();

  /// Returns the current length of the file in bytes.
  Future<int> length() async {
    checkOpen();
    return _queue.schedule(() => _file.length());
  }

  /// Creates a source that reads from this handle starting at [fileOffset].
  ///
  /// Each source has its own position, initially [fileOffset], and advances it
  /// as bytes are read until EOF. The source reads through this handle's
  /// serialized operation queue, so its operations are ordered with [read],
  /// [write], and other streams; random-access operations do not change the
  /// source's position. The returned source must be closed when no longer
  /// needed.
  ///
  /// Closing the source does not close this handle. Closing this handle marks
  /// it closed immediately, but an already-created source may continue reading
  /// until it is closed; the underlying file is released once the handle and
  /// all created streams are closed. A [StateError] is thrown if this handle is
  /// already closed; [fileOffset] must not be negative.
  AsyncSource source({int fileOffset = 0}) {
    checkOpen();
    RangeError.checkNotNegative(fileOffset, 'fileOffset');
    _openStreams++;
    return _FileHandleSource(this, fileOffset);
  }

  /// Creates a sink that writes to this handle starting at [fileOffset].
  ///
  /// Each sink has its own position, initially [fileOffset], and advances it as
  /// bytes are written. Writes overwrite existing bytes or extend the file;
  /// they do not truncate it (use [resize] with zero to truncate). The sink
  /// writes through this handle's serialized operation queue, so its operations
  /// are ordered with [read], [write], and other streams. Each write's
  /// [byteCount] is checked against the remaining bytes when the task executes;
  /// failed writes do not consume [Buffer] bytes. When multiple writes (or
  /// random [write] calls) are queued with the same [Buffer], bytes are consumed
  /// in write call order. The returned sink must be closed when no longer needed.
  ///
  /// Closing the sink does not close this handle. Closing this handle marks it
  /// closed immediately, but an already-created sink may continue writing until
  /// it is closed; the underlying file is released once the handle and all
  /// created streams are closed. A [StateError] is thrown if this handle is
  /// already closed or read-only; [fileOffset] must not be negative.
  AsyncSink sink({int fileOffset = 0}) {
    checkOpen();
    _checkWritable();
    RangeError.checkNotNegative(fileOffset, 'fileOffset');
    _openStreams++;
    return _FileHandleSink(this, fileOffset);
  }

  /// Creates a sink that writes to this handle starting at the current end of
  /// the file.
  ///
  /// The starting offset is captured by querying [length] when this method is
  /// called; later writes through other streams or the handle do not move it.
  /// A [StateError] is thrown if this handle is closed or read-only. Closing
  /// the returned sink does not close this handle. If the length query fails
  /// and a concurrent [close] already marked this handle closed, the reservation
  /// is released and the underlying file is closed before rethrowing the length
  /// error; if that cleanup close also fails, both errors are reported in the
  /// thrown [StateError] message.
  Future<AsyncSink> appendingSink() {
    try {
      checkOpen();
      _checkWritable();
    } catch (error, stackTrace) {
      return Future<AsyncSink>.error(error, stackTrace);
    }
    _openStreams++;
    return _createAppendingSink();
  }

  Future<AsyncSink> _createAppendingSink() async {
    try {
      final length = await _queue.schedule(() => _file.length());
      return _FileHandleSink(this, length);
    } catch (error, stackTrace) {
      final last = _releaseStream();
      if (last) {
        try {
          await _closeFileIfReady();
        } catch (closeError, closeStackTrace) {
          final combined = StateError(
            'appendingSink length query failed ($error) and file close also '
            'failed ($closeError)',
          );
          Error.throwWithStackTrace(combined, closeStackTrace);
        }
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  /// Returns the current position of [stream], a source or sink created by
  /// this handle.
  ///
  /// [stream] may be a source or sink returned by [source], [sink], or
  /// [appendingSink], or a [RealAsyncBufferedSource] /
  /// [RealAsyncBufferedSink] returned by calling `.buffer()` directly on one
  /// of them. For a buffered source the position subtracts bytes buffered but
  /// not yet consumed; for a buffered sink it adds bytes buffered but not yet
  /// written. `peek()` wrappers, nested or custom buffered wrappers, and
  /// streams from another handle are rejected with [ArgumentError]. Closed
  /// streams throw [StateError].
  ///
  /// This is a synchronous snapshot of the position recorded by completed
  /// operations. If a read, write, or other operation on the same stream is
  /// still in flight, await it before reading the position. For a buffered
  /// sink, bytes currently being emitted may temporarily not be included.
  int position(Object stream) {
    if (stream is RealAsyncBufferedSource) {
      final inner = stream.source;
      final raw = _requireSource(inner, stream);
      if (stream.isClosed || raw.isClosed) {
        throw StateError('stream is closed');
      }
      return raw._position - stream.buffer.length;
    }
    if (stream is RealAsyncBufferedSink) {
      final inner = stream.sink;
      final raw = _requireSink(inner, stream);
      if (stream.isClosed || raw.isClosed) {
        throw StateError('stream is closed');
      }
      return raw._position + stream.buffer.length;
    }
    if (stream is _FileHandleSource) {
      final raw = _requireSource(stream, stream);
      if (raw.isClosed) throw StateError('stream is closed');
      return raw._position;
    }
    if (stream is _FileHandleSink) {
      final raw = _requireSink(stream, stream);
      if (raw.isClosed) throw StateError('stream is closed');
      return raw._position;
    }
    throw ArgumentError.value(
      stream,
      'stream',
      'was not created by this FileHandle',
    );
  }

  /// Moves the logical position of [stream] to [position].
  ///
  /// [stream] must be a source or sink created by this handle, or a direct
  /// [RealAsyncBufferedSource] / [RealAsyncBufferedSink] wrapper from
  /// `.buffer()`, as described for [position]. The returned future completes
  /// after the position change is ordered with previously accepted operations
  /// on the stream. Moving a source re-reads or skips bytes on subsequent
  /// reads; moving a sink causes subsequent writes to start at [position]
  /// without truncating the file. Raw stream repositioning only changes the
  /// cursor; buffered wrappers follow the rules below.
  ///
  /// For a buffered source, a target inside the currently buffered range is
  /// reached by skipping buffered bytes; otherwise the buffer is cleared and
  /// the underlying stream position is changed. For a buffered sink, pending
  /// buffered bytes are emitted first and the underlying sink position is then
  /// changed. Do not start concurrent operations on the same buffered wrapper
  /// before this future completes. Closed streams throw [StateError], foreign
  /// or unsupported wrappers throw [ArgumentError], and negative positions
  /// on open streams throw [RangeError].
  Future<void> reposition(Object stream, int position) async {
    if (stream is RealAsyncBufferedSource) {
      final inner = stream.source;
      final raw = _requireSource(inner, stream);
      if (stream.isClosed || raw.isClosed) {
        throw StateError('stream is closed');
      }
      RangeError.checkNotNegative(position, 'position');
      await _repositionBufferedSource(stream, raw, position);
      return;
    }
    if (stream is RealAsyncBufferedSink) {
      final inner = stream.sink;
      final raw = _requireSink(inner, stream);
      if (stream.isClosed || raw.isClosed) {
        throw StateError('stream is closed');
      }
      RangeError.checkNotNegative(position, 'position');
      await stream.emit();
      if (raw.isClosed) throw StateError('stream is closed');
      await raw._reposition(position);
      return;
    }
    if (stream is _FileHandleSource) {
      final raw = _requireSource(stream, stream);
      if (raw.isClosed) throw StateError('stream is closed');
      RangeError.checkNotNegative(position, 'position');
      await raw._reposition(position);
      return;
    }
    if (stream is _FileHandleSink) {
      final raw = _requireSink(stream, stream);
      if (raw.isClosed) throw StateError('stream is closed');
      RangeError.checkNotNegative(position, 'position');
      await raw._reposition(position);
      return;
    }
    throw ArgumentError.value(
      stream,
      'stream',
      'was not created by this FileHandle',
    );
  }

  Future<void> _repositionBufferedSource(
    RealAsyncBufferedSource wrapper,
    _FileHandleSource raw,
    int position,
  ) async {
    // Wait for operations already accepted by the buffered wrapper before
    // inspecting its buffer or deciding how to adjust it.
    await wrapper.request(0);
    if (wrapper.isClosed || raw.isClosed) {
      throw StateError('stream is closed');
    }
    final current = raw._position - wrapper.buffer.length;
    final rawPosition = raw._position;
    if (position >= current && position <= rawPosition) {
      final toSkip = position - current;
      if (toSkip > 0) await wrapper.skip(toSkip);
      return;
    }
    wrapper.buffer.clear();
    await raw._reposition(position);
  }

  _FileHandleSource _requireSource(Object inner, Object original) {
    if (inner is _FileHandleSource && identical(inner._handle, this)) {
      return inner;
    }
    throw ArgumentError.value(
      original,
      'stream',
      'was not created by this FileHandle',
    );
  }

  _FileHandleSink _requireSink(Object inner, Object original) {
    if (inner is _FileHandleSink && identical(inner._handle, this)) {
      return inner;
    }
    throw ArgumentError.value(
      original,
      'stream',
      'was not created by this FileHandle',
    );
  }

  bool _releaseStream() {
    assert(_openStreams > 0);
    _openStreams--;
    return isClosed && _openStreams == 0;
  }

  Future<void> _closeFileIfReady() {
    final existing = _fileCloseFuture;
    if (existing != null) return existing;
    if (!isClosed || _openStreams != 0) return Future<void>.value();
    final future = _queue.schedule(() => _file.close());
    _fileCloseFuture = future;
    return future;
  }

  /// Closes this handle.
  ///
  /// The handle is marked closed immediately, so further handle operations and
  /// new streams fail with a [StateError]. If no streams created by this handle
  /// are open, the returned future waits for already scheduled handle
  /// operations and closes the underlying file, propagating any close error. If
  /// streams are still open, the returned future only waits for operations
  /// already queued on the handle; the underlying file is closed when the last
  /// open stream closes (and that stream's `close()` future observes any close
  /// error). Already-created streams may continue to read and write while open.
  /// Repeated calls return the same future.
  @override
  Future<void> close() => closeOnce(() async {
    if (_openStreams == 0) {
      await _closeFileIfReady();
    } else {
      await _queue.schedule(() async {});
    }
  });
}
