part of '../../anzip.dart';

/// Random-access byte input for reading a ZIP archive.
///
/// Implementations must allow independent reads at arbitrary offsets and must
/// not depend on a shared cursor. The reader takes ownership of the input and
/// closes it when the reader is closed.
abstract interface class ZipRandomAccess {
  /// Creates an in-memory random-access input backed by [bytes].
  ///
  /// The bytes are not copied; callers must not modify them while the input is
  /// in use.
  factory ZipRandomAccess.fromBytes(Uint8List bytes) =>
      _MemoryZipRandomAccess(bytes);

  /// Returns the total number of bytes in the archive.
  Future<int> length();

  /// Returns exactly [length] bytes starting at [offset].
  ///
  /// Returns an empty array when [length] is zero. Throws [RangeError] when
  /// the requested range is outside the input.
  Future<Uint8List> read(int offset, int length);

  /// Releases underlying resources. Repeated calls have no effect.
  Future<void> close();
}

final class _MemoryZipRandomAccess implements ZipRandomAccess {
  _MemoryZipRandomAccess(this._bytes);

  final Uint8List _bytes;
  bool _closed = false;

  @override
  Future<int> length() async {
    if (_closed) throw StateError('ZipRandomAccess is closed');
    return _bytes.length;
  }

  @override
  Future<Uint8List> read(int offset, int length) async {
    if (_closed) throw StateError('ZipRandomAccess is closed');
    RangeError.checkNotNegative(offset, 'offset');
    RangeError.checkNotNegative(length, 'length');
    if (offset + length > _bytes.length) {
      throw RangeError.range(
        offset + length,
        0,
        _bytes.length,
        'offset + length',
      );
    }
    if (length == 0) return Uint8List(0);
    return Uint8List.fromList(
      Uint8List.sublistView(_bytes, offset, offset + length),
    );
  }

  @override
  Future<void> close() async {
    _closed = true;
  }
}
