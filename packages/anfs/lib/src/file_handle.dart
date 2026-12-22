part of '../../anfs.dart';

const int _fileHandleChunkSize = 64 * 1024;

/// Random access to the contents of a file.
///
/// Obtain a handle with [FileSystem.openReadOnly] or
/// [FileSystem.openReadWrite]. Operations on one handle are serialized in call
/// order. A handle opened with [FileSystem.openReadOnly] rejects [write] and
/// [resize] with a [StateError].
final class FileHandle with CloseGuard {
  FileHandle._(this._file, this._writable);

  final fs.RandomAccessFile _file;
  final bool _writable;
  final OperationQueue _queue = OperationQueue();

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
    return _queue.schedule(() async {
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
        if (readCount < toRead) break;
      }
      return total == 0 ? -1 : total;
    });
  }

  /// Writes the first [byteCount] bytes of [source] at [position].
  ///
  /// Consumes those bytes from [source] only after the write succeeds. Throws
  /// a [StateError] when this handle is read-only.
  Future<void> write(int position, Buffer source, int byteCount) async {
    checkOpen();
    _checkWritable();
    RangeError.checkNotNegative(position, 'position');
    if (byteCount < 0 || byteCount > source.length) {
      throw RangeError.range(byteCount, 0, source.length, 'byteCount');
    }
    if (byteCount == 0) return;
    final bytes = source.snapshot(byteCount: byteCount).toByteArray();
    await _queue.schedule(() async {
      await _file.setPosition(position);
      await _file.writeFrom(bytes);
    });
    source.skip(byteCount);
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
    await _queue.schedule(() async {
      await _file.flush();
    });
  }

  /// Returns the current length of the file in bytes.
  Future<int> length() async {
    checkOpen();
    return _queue.schedule(() => _file.length());
  }

  /// Closes this handle.
  ///
  /// Already scheduled operations finish first; further operations fail with a
  /// [StateError]. Repeated calls return the same future.
  Future<void> close() => closeOnce(() => _queue.schedule(() => _file.close()));
}
