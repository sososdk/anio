part of '../../zip.dart';

Future<ZipRandomAccess> _openZipRandomAccess(
  FileSystem fileSystem,
  Path zipPath,
) async {
  if (fileSystem.supportsRandomAccess) {
    final handle = await fileSystem.openReadOnly(zipPath);
    try {
      final length = await handle.length();
      return _FileHandleZipRandomAccess(handle, length);
    } catch (_) {
      try {
        await handle.close();
      } catch (_) {
        // Preserve the original error.
      }
      rethrow;
    }
  }
  final bytes = await fileSystem.read(
    zipPath,
    (source) => source.readByteArray(),
  );
  return ZipRandomAccess.fromBytes(bytes);
}

final class _FileHandleZipRandomAccess
    with CloseGuard
    implements ZipRandomAccess {
  _FileHandleZipRandomAccess(this._handle, this._length);

  final FileHandle _handle;
  final int _length;
  final OperationQueue _queue = OperationQueue();

  @override
  Future<int> length() async {
    checkOpen();
    return _length;
  }

  @override
  Future<Uint8List> read(int offset, int byteCount) async {
    checkOpen();
    RangeError.checkNotNegative(offset, 'offset');
    RangeError.checkNotNegative(byteCount, 'length');
    if (offset > _length || byteCount > _length - offset) {
      throw RangeError('offset + length exceeds archive length');
    }
    if (byteCount == 0) return Uint8List(0);
    return _queue.schedule(() async {
      final result = Uint8List(byteCount);
      final buffer = Buffer();
      var total = 0;
      while (total < byteCount) {
        final count = await _handle.read(
          offset + total,
          buffer,
          byteCount - total,
        );
        if (count <= 0) {
          throw ZipException(
            'Unexpected end of ZIP file',
            offset: offset + total,
          );
        }
        final bytes = buffer.readByteArray(byteCount: count);
        result.setRange(total, total + count, bytes);
        total += count;
      }
      return result;
    });
  }

  @override
  Future<void> close() =>
      closeOnce(() => _queue.schedule(() => _handle.close()));
}
