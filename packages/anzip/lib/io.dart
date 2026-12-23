/// VM-only file adapters for reading ZIP archives from native files.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:anio/anio.dart';

import 'anzip.dart';

/// Opens the file at [path] as a random-access ZIP input.
///
/// The returned input owns the native file handle and closes it when
/// [ZipRandomAccess.close] is called. The archive length is captured when the
/// file is opened; modifications to the file afterwards are not supported.
Future<ZipRandomAccess> openZipRandomAccess(String path) async {
  final file = await File(path).open(mode: FileMode.read);
  try {
    final length = await file.length();
    return _RandomAccessFileZipRandomAccess(file, length);
  } catch (_) {
    try {
      await file.close();
    } catch (_) {
      // Preserve the original error.
    }
    rethrow;
  }
}

/// Opens and parses the ZIP file at [path].
///
/// The returned reader owns the underlying file handle; call
/// [ZipReader.close] when finished. Parsing failures close the handle before
/// rethrowing.
Future<ZipReader> openZipReader(String path) async {
  final input = await openZipRandomAccess(path);
  return ZipReader.open(input);
}

final class _RandomAccessFileZipRandomAccess
    with CloseGuard
    implements ZipRandomAccess {
  _RandomAccessFileZipRandomAccess(this._file, this._length);

  final RandomAccessFile _file;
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
    if (offset + byteCount > _length) {
      throw RangeError.range(offset + byteCount, 0, _length, 'offset + length');
    }
    if (byteCount == 0) return Uint8List(0);
    return _queue.schedule(() async {
      await _file.setPosition(offset);
      final result = Uint8List(byteCount);
      var total = 0;
      while (total < byteCount) {
        final readCount = await _file.readInto(result, total, byteCount);
        if (readCount <= 0) {
          throw ZipException(
            'Unexpected end of ZIP file',
            offset: offset + total,
          );
        }
        total += readCount;
      }
      return result;
    });
  }

  @override
  Future<void> close() => closeOnce(() => _queue.schedule(() => _file.close()));
}
