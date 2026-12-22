part of '../../anfs.dart';

/// An [AsyncSink] that writes to an fs_shim file stream sink.
final class _FileAsyncSink with CloseGuard implements AsyncSink {
  _FileAsyncSink(this._sink);

  final fs.FileStreamSink _sink;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    checkOpen();
    if (byteCount < 0 || byteCount > source.length) {
      throw RangeError.range(byteCount, 0, source.length, 'byteCount');
    }
    if (byteCount == 0) return;
    // Copy the bytes first so a rejected write leaves [source] intact.
    final bytes = source.snapshot(byteCount: byteCount).toByteArray();
    _sink.add(bytes);
    source.skip(byteCount);
  }

  @override
  Future<void> flush() async {
    checkOpen();
    await _sink.flush();
  }

  @override
  Future<void> close() => closeOnce(() => _sink.close());
}
