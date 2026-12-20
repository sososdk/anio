part of '../../anio.dart';

/// A synchronous [BufferedSource] that buffers reads from a delegate [Source].
final class RealBufferedSource implements BufferedSource {
  /// Creates a buffered source that reads from [source].
  RealBufferedSource(this._source);

  final Source _source;
  final Buffer _buffer = Buffer();
  bool _closed = false;

  @override
  Buffer get buffer => _buffer;

  void _checkOpen() {
    if (_closed) throw StateError('closed');
  }

  int _readFromSource() {
    final readCount = _source.read(_buffer, Segment.size);
    if (readCount == 0) throw StateError('Source returned 0 bytes');
    return readCount;
  }

  void _drain() {
    while (_readFromSource() != -1) {}
  }

  @override
  int read(Buffer sink, int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    _checkOpen();
    if (_buffer.isEmpty) {
      if (byteCount == 0) return 0;
      final readCount = _readFromSource();
      if (readCount == -1) return -1;
    }
    final toRead = _min(byteCount, _buffer.size);
    if (toRead == 0) return 0;
    return _buffer.read(sink, toRead);
  }

  @override
  bool exhausted() {
    _checkOpen();
    if (_buffer.isNotEmpty) return false;
    return _readFromSource() == -1;
  }

  @override
  bool request(int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    _checkOpen();
    while (_buffer.size < byteCount) {
      if (_readFromSource() == -1) return false;
    }
    return true;
  }

  @override
  void require(int byteCount) {
    if (!request(byteCount)) throw const EOFException();
  }

  @override
  int readByte() {
    require(1);
    return _buffer.readByte();
  }

  @override
  Uint8List readByteArray({int? byteCount}) {
    _checkOpen();
    if (byteCount == null) {
      _drain();
      return _buffer.readByteArray();
    }
    RangeError.checkNotNegative(byteCount, 'byteCount');
    require(byteCount);
    return _buffer.readByteArray(byteCount: byteCount);
  }

  @override
  int readInto(
    Uint8List sink, {
    int offset = 0,
    int? byteCount,
  }) {
    final count = byteCount ?? sink.length - offset;
    RangeError.checkValidRange(offset, offset + count, sink.length);
    _checkOpen();
    if (_buffer.isEmpty) {
      if (count == 0) return 0;
      final readCount = _readFromSource();
      if (readCount == -1) return -1;
    }
    final toRead = _min(count, _buffer.size);
    if (toRead == 0) return 0;
    return _buffer.readInto(sink, offset: offset, byteCount: toRead);
  }

  @override
  ByteString readByteString({int? byteCount}) {
    _checkOpen();
    if (byteCount == null) {
      _drain();
      return _buffer.readByteString();
    }
    RangeError.checkNotNegative(byteCount, 'byteCount');
    require(byteCount);
    return _buffer.readByteString(byteCount: byteCount);
  }

  @override
  int readAll(Sink sink) {
    _checkOpen();
    var total = 0;
    while (true) {
      final readCount = _readFromSource();
      if (readCount == -1) break;
      final emitByteCount = _buffer.completeSegmentByteCount();
      if (emitByteCount > 0) {
        total += emitByteCount;
        sink.write(_buffer, emitByteCount);
      }
    }
    final remaining = _buffer.size;
    if (remaining > 0) {
      total += remaining;
      sink.write(_buffer, remaining);
    }
    return total;
  }

  @override
  void readFully(Buffer sink, int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    _checkOpen();
    try {
      require(byteCount);
      sink.write(_buffer, byteCount);
    } on EOFException {
      if (_buffer.isNotEmpty) sink.write(_buffer, _buffer.size);
      rethrow;
    }
  }

  @override
  void readFullyInto(Uint8List sink) {
    _checkOpen();
    try {
      require(sink.length);
      _drainInto(sink, sink.length);
    } on EOFException {
      _drainInto(sink, _min(_buffer.size, sink.length));
      rethrow;
    }
  }

  void _drainInto(Uint8List sink, int byteCount) {
    var offset = 0;
    while (offset < byteCount) {
      final read = _buffer.readInto(
        sink,
        offset: offset,
        byteCount: byteCount - offset,
      );
      if (read == -1) break;
      offset += read;
    }
  }

  @override
  int readShort({Endian endian = Endian.big}) {
    require(2);
    return _buffer.readShort(endian: endian);
  }

  @override
  int readInt({Endian endian = Endian.big}) {
    require(4);
    return _buffer.readInt(endian: endian);
  }

  @override
  int readLong({Endian endian = Endian.big}) {
    require(8);
    return _buffer.readLong(endian: endian);
  }

  @override
  int readDecimalLong() {
    require(1);
    var position = 0;
    while (true) {
      if (!request(position + 1)) break;
      final byte = _buffer._byteAt(position);
      final isDigit = byte >= 0x30 && byte <= 0x39;
      if (!isDigit && (position != 0 || byte != 0x2D)) {
        if (position == 0) {
          throw FormatException(
            "Expected a digit or '-' but was 0x${byte.toRadixString(16)}",
          );
        }
        break;
      }
      position++;
    }
    return _buffer.readDecimalLong();
  }

  @override
  int readHexadecimalUnsignedLong() {
    require(1);
    var position = 0;
    while (true) {
      if (!request(position + 1)) break;
      final byte = _buffer._byteAt(position);
      if (_hexValue(byte) == -1) {
        if (position == 0) {
          throw FormatException(
            'Expected leading [0-9a-fA-F] character but was '
            '0x${byte.toRadixString(16)}',
          );
        }
        break;
      }
      position++;
    }
    return _buffer.readHexadecimalUnsignedLong();
  }

  String _decodeString(convert.Encoding encoding, [int? byteCount]) {
    final count = byteCount ?? _buffer.size;
    if (count == 0) return '';
    final bytes = _buffer.readByteArray(byteCount: count);
    return encoding is convert.Utf8Codec
        ? ByteString.of(bytes).utf8()
        : encoding.decode(bytes);
  }

  @override
  String readString({
    convert.Encoding encoding = convert.utf8,
    int? byteCount,
  }) {
    _checkOpen();
    if (byteCount == null) {
      _drain();
      return _decodeString(encoding);
    }
    RangeError.checkNotNegative(byteCount, 'byteCount');
    require(byteCount);
    return _decodeString(encoding, byteCount);
  }

  @override
  String? readLine({convert.Encoding encoding = convert.utf8}) {
    _checkOpen();
    while (true) {
      final newline = _buffer.indexOf(0x0A);
      if (newline != -1) return _consumeLine(newline, encoding);
      final result = _readFromSource();
      if (result == -1) {
        if (_buffer.isNotEmpty) return _decodeString(encoding);
        return null;
      }
    }
  }

  @override
  String readLineStrict({
    convert.Encoding encoding = convert.utf8,
    int? limit,
  }) {
    _checkOpen();
    if (limit != null) RangeError.checkNotNegative(limit, 'limit');
    final scanLength = limit == null ? null : limit + 1;
    while (true) {
      final searchEnd =
          scanLength == null ? _buffer.size : _min(_buffer.size, scanLength);
      final newline = _buffer.indexOf(0x0A, fromIndex: 0, toIndex: searchEnd);
      if (newline != -1) return _consumeLine(newline, encoding);
      if (scanLength != null) {
        if (_buffer.size >= scanLength) {
          if (request(scanLength + 1) &&
              _buffer._byteAt(limit!) == 0x0D &&
              _buffer._byteAt(scanLength) == 0x0A) {
            return _consumeLine(scanLength, encoding);
          }
          _throwLineNotFound(limit);
        }
        if (!request(scanLength)) _throwLineNotFound(limit);
      } else {
        final before = _buffer.size;
        if (!request(before + 1)) _throwLineNotFound(null);
      }
    }
  }

  String _consumeLine(int newline, convert.Encoding encoding) {
    if (newline > 0 && _buffer._byteAt(newline - 1) == 0x0D) {
      final result = _decodeString(encoding, newline - 1);
      _buffer.skip(2);
      return result;
    }
    final result = _decodeString(encoding, newline);
    _buffer.skip(1);
    return result;
  }

  Never _throwLineNotFound(int? limit) {
    final shownLimit = limit == null ? _buffer.size : _min(_buffer.size, limit);
    throw EOFException(
      '\\n not found: limit=$shownLimit '
      'content=${_buffer._previewHex(32, includeEllipsis: false)}…',
    );
  }

  @override
  int readUtf8CodePoint() {
    require(1);
    final b0 = _buffer._byteAt(0);
    var needed = 1;
    if (b0 & 0xE0 == 0xC0) {
      needed = 2;
    } else if (b0 & 0xF0 == 0xE0) {
      needed = 3;
    } else if (b0 & 0xF8 == 0xF0) {
      needed = 4;
    }
    require(needed);
    return _buffer.readUtf8CodePoint();
  }

  @override
  void skip(int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    _checkOpen();
    var remaining = byteCount;
    while (remaining > 0) {
      if (_buffer.isEmpty) {
        final result = _readFromSource();
        if (result == -1) throw const EOFException();
      }
      final toSkip = _min(remaining, _buffer.size);
      _buffer.skip(toSkip);
      remaining -= toSkip;
    }
  }

  @override
  int indexOf(int byte, {int fromIndex = 0, int? toIndex}) {
    RangeError.checkNotNegative(fromIndex, 'fromIndex');
    if (toIndex != null) {
      RangeError.checkNotNegative(toIndex, 'toIndex');
      if (fromIndex > toIndex) {
        throw RangeError.range(fromIndex, 0, toIndex, 'fromIndex');
      }
    }
    _checkOpen();
    while (toIndex == null || fromIndex < toIndex) {
      final result =
          _buffer.indexOf(byte, fromIndex: fromIndex, toIndex: toIndex);
      if (result != -1) return result;
      final lastBufferSize = _buffer.size;
      if (toIndex != null && lastBufferSize >= toIndex) return -1;
      final read = _readFromSource();
      if (read == -1) return -1;
      fromIndex = _max(fromIndex, lastBufferSize);
    }
    return -1;
  }

  @override
  int indexOfBytes(
    ByteString bytes, {
    int fromIndex = 0,
    int? toIndex,
  }) {
    RangeError.checkNotNegative(fromIndex, 'fromIndex');
    if (toIndex != null) {
      RangeError.checkNotNegative(toIndex, 'toIndex');
      if (fromIndex > toIndex) {
        throw RangeError.range(fromIndex, 0, toIndex, 'fromIndex');
      }
    }
    _checkOpen();
    if (bytes.isEmpty) throw ArgumentError('byteCount == 0');
    var from = fromIndex;
    while (true) {
      final result =
          _buffer.indexOfBytes(bytes, fromIndex: from, toIndex: toIndex);
      if (result != -1) return result;
      final lastBufferSize = _buffer.size;
      final nextFromIndex = lastBufferSize - bytes.length + 1;
      if (toIndex != null && nextFromIndex >= toIndex) return -1;
      if (!_isMatchPossibleByExpandingBuffer(bytes, from, toIndex)) {
        return -1;
      }
      final read = _readFromSource();
      if (read == -1) return -1;
      from = _max(from, nextFromIndex);
    }
  }

  bool _isMatchPossibleByExpandingBuffer(
    ByteString bytes,
    int fromIndex,
    int? toIndex,
  ) {
    if (toIndex == null || _buffer.size < toIndex) return true;
    final size = _buffer.size;
    final begin = _max(1, size - toIndex + 1);
    final limit = _min(bytes.length, size - fromIndex + 1);
    for (var i = limit - 1; i >= begin; i--) {
      if (_buffer.rangeEquals(size - i, bytes, bytesOffset: 0, byteCount: i)) {
        return true;
      }
    }
    return false;
  }

  @override
  int indexOfElement(
    ByteString targetBytes, {
    int fromIndex = 0,
  }) {
    RangeError.checkNotNegative(fromIndex, 'fromIndex');
    _checkOpen();
    if (targetBytes.isEmpty) return -1;
    while (true) {
      final result = _buffer.indexOfElement(targetBytes, fromIndex: fromIndex);
      if (result != -1) return result;
      final lastSize = _buffer.size;
      final read = _readFromSource();
      if (read == -1) return -1;
      fromIndex = _max(fromIndex, lastSize);
    }
  }

  @override
  bool rangeEquals(
    int offset,
    ByteString bytes, {
    int bytesOffset = 0,
    int? byteCount,
  }) {
    _checkOpen();
    final count = byteCount ?? bytes.length - bytesOffset;
    if (count < 0 || offset < 0 || bytesOffset < 0) return false;
    if (bytesOffset + count > bytes.length) return false;
    if (count == 0) return true;
    return indexOfBytes(
          bytes.substring(bytesOffset, bytesOffset + count),
          fromIndex: offset,
          toIndex: offset + 1,
        ) !=
        -1;
  }

  @override
  BufferedSource peek() {
    _checkOpen();
    return RealBufferedSource(_PeekSource(this));
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    try {
      _source.close();
    } finally {
      _buffer.clear();
    }
  }

  @override
  String toString() => 'buffered($_source)';
}

final class _PeekSource implements Source {
  _PeekSource(this._upstream)
      : _startVersion = _upstream._buffer._consumeVersion;

  final RealBufferedSource _upstream;
  final int _startVersion;
  int _pos = 0;
  bool _closed = false;

  @override
  int read(Buffer sink, int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (_closed) throw StateError('closed');
    final buffer = _upstream._buffer;
    if (buffer._consumeVersion != _startVersion) {
      throw StateError(
        'Peek source is invalid because upstream source was used',
      );
    }
    if (byteCount == 0) return 0;
    if (!_upstream.request(_pos + 1)) return -1;
    if (buffer._consumeVersion != _startVersion) {
      throw StateError(
        'Peek source is invalid because upstream source was used',
      );
    }
    final toCopy = _min(byteCount, buffer.size - _pos);
    buffer.copyTo(sink, offset: _pos, byteCount: toCopy);
    _pos += toCopy;
    return toCopy;
  }

  @override
  void close() {
    _closed = true;
  }
}
