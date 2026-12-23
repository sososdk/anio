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

final class _MultiPartZipRandomAccess
    with CloseGuard
    implements ZipRandomAccess {
  _MultiPartZipRandomAccess._(
    this.parts,
    this.partLengths,
    this.partStarts,
    this._length,
  );

  static Future<_MultiPartZipRandomAccess> create(
    List<ZipRandomAccess> parts,
  ) async {
    final ownedParts = List<ZipRandomAccess>.of(parts);
    try {
      final lengths = <int>[];
      final starts = <int>[];
      var total = 0;
      for (final part in ownedParts) {
        final partLength = await part.length();
        if (partLength <= 0) {
          throw ZipException('ZIP part is empty');
        }
        if (total > _maxSafeInteger - partLength) {
          throw ZipException('ZIP part lengths exceed the supported range');
        }
        starts.add(total);
        lengths.add(partLength);
        total += partLength;
      }
      return _MultiPartZipRandomAccess._(
        List<ZipRandomAccess>.unmodifiable(ownedParts),
        List<int>.unmodifiable(lengths),
        List<int>.unmodifiable(starts),
        total,
      );
    } catch (_) {
      await _closePartsIgnoringErrors(ownedParts);
      rethrow;
    }
  }

  final List<ZipRandomAccess> parts;
  final List<int> partLengths;
  final List<int> partStarts;
  final int _length;

  @override
  Future<int> length() async {
    checkOpen('ZipRandomAccess is closed');
    return _length;
  }

  @override
  Future<Uint8List> read(int offset, int length) async {
    checkOpen('ZipRandomAccess is closed');
    RangeError.checkNotNegative(offset, 'offset');
    RangeError.checkNotNegative(length, 'length');
    if (offset + length > _length) {
      throw RangeError.range(offset + length, 0, _length, 'offset + length');
    }
    if (length == 0) return Uint8List(0);

    var partIndex = 0;
    for (var i = 0; i < partStarts.length; i++) {
      if (partStarts[i] <= offset) partIndex = i;
    }
    final result = Uint8List(length);
    var position = offset;
    var written = 0;
    var remaining = length;
    while (remaining > 0) {
      if (partIndex >= parts.length) {
        throw ZipException('Unexpected end of ZIP file', offset: position);
      }
      final partStart = partStarts[partIndex];
      final partLength = partLengths[partIndex];
      final partOffset = position - partStart;
      final available = partLength - partOffset;
      if (available <= 0) {
        partIndex++;
        continue;
      }
      final count = remaining < available ? remaining : available;
      final bytes = await parts[partIndex].read(partOffset, count);
      if (bytes.length != count) {
        throw ZipException('Unexpected end of ZIP file', offset: position);
      }
      result.setRange(written, written + count, bytes);
      written += count;
      position += count;
      remaining -= count;
      partIndex++;
    }
    return result;
  }

  @override
  Future<void> close() => closeOnce(() => _closeParts(parts));

  static Future<void> _closePartsIgnoringErrors(
    List<ZipRandomAccess> parts,
  ) async {
    for (final part in parts) {
      try {
        await part.close();
      } catch (_) {
        // Preserve the original error while attempting to close every part.
      }
    }
  }

  static Future<void> _closeParts(List<ZipRandomAccess> parts) async {
    Object? firstError;
    StackTrace? firstStackTrace;
    for (final part in parts) {
      try {
        await part.close();
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(
        firstError,
        firstStackTrace ?? StackTrace.current,
      );
    }
  }
}
