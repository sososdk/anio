part of '../../anfs.dart';

const int _fileSourceChunkSize = 8192;

/// An [AsyncSource] that reads a file through a random access handle.
///
/// Reads are pull-based: nothing is read until [read] is called, and [close]
/// closes the underlying handle immediately.
final class _FileAsyncSource with CloseGuard implements AsyncSource {
  _FileAsyncSource(this._file);

  final fs.RandomAccessFile _file;
  final OperationQueue _queue = OperationQueue();
  bool _eof = false;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    checkOpen();
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;
    return _queue.schedule(() async {
      if (_eof) return -1;
      final toRead = _min(byteCount, _fileSourceChunkSize);
      final chunk = Uint8List(toRead);
      final readCount = await _file.readInto(chunk, 0, toRead);
      if (readCount <= 0) {
        _eof = true;
        return -1;
      }
      if (readCount == toRead) {
        sink.writeBytes(chunk);
      } else {
        sink.writeBytes(Uint8List.sublistView(chunk, 0, readCount));
      }
      return readCount;
    });
  }

  @override
  Future<void> close() => closeOnce(() => _queue.schedule(() => _file.close()));
}
