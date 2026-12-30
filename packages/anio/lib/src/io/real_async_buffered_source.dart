part of '../../anio.dart';

/// An asynchronous [AsyncBufferedSource] that buffers reads from a delegate
/// [AsyncSource].
///
/// Reads are serialized: overlapping calls run one at a time in the order they
/// were made, and each read sees the buffer state left by the reads before it.
/// [close] does not wait for reads that are still running: they finish with the
/// bytes read so far, while reads that have not started when the source closes
/// fail with a [StateError]. The buffer is cleared once in-flight reads finish.
final class RealAsyncBufferedSource
    with CloseGuard
    implements AsyncBufferedSource {
  /// Creates a buffered source that reads from the given [AsyncSource].
  RealAsyncBufferedSource(this._source);

  final AsyncSource _source;
  final Buffer _buffer = Buffer();
  final OperationQueue _queue = OperationQueue();

  @override
  Buffer get buffer => _buffer;

  /// The underlying source this buffer reads from.
  ///
  /// This exposes the delegate for adapters such as `anfs` file-handle
  /// streams. Do not read from or close the returned source directly while
  /// this buffered source is in use; doing so bypasses buffering and close
  /// bookkeeping.
  AsyncSource get source => _source;

  /// Queues [action] after earlier reads and runs it while this source is
  /// still open.
  Future<T> _queueRead<T>(Future<T> Function() action) =>
      _queue.schedule<T>(() {
        checkOpen();
        return action();
      });

  Future<int> _readFromSource() async {
    final readCount = await _source.read(_buffer, Segment.size);
    if (readCount == 0) throw StateError('Source returned 0 bytes');
    return readCount;
  }

  Future<void> _drainNow() async {
    while (await _readFromSource() != -1) {}
  }

  Future<bool> _requestNow(int byteCount) async {
    while (_buffer.length < byteCount) {
      if (await _readFromSource() == -1) return false;
    }
    return true;
  }

  Future<void> _requireNow(int byteCount) async {
    if (!await _requestNow(byteCount)) throw const EOFException();
  }

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    checkOpen();
    return _queueRead(() async {
      if (_buffer.isEmpty) {
        if (byteCount == 0) return 0;
        final readCount = await _readFromSource();
        if (readCount == -1) return -1;
      }
      final toRead = _min(byteCount, _buffer.length);
      if (toRead == 0) return 0;
      return _buffer.read(sink, toRead);
    });
  }

  @override
  Future<bool> exhausted() async {
    checkOpen();
    return _queueRead(() async {
      if (_buffer.isNotEmpty) return false;
      return await _readFromSource() == -1;
    });
  }

  @override
  Future<bool> request(int byteCount) async {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    checkOpen();
    return _queueRead(() => _requestNow(byteCount));
  }

  @override
  Future<void> require(int byteCount) async {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    checkOpen();
    return _queueRead(() => _requireNow(byteCount));
  }

  @override
  Future<int> readByte() async {
    checkOpen();
    return _queueRead(() async {
      await _requireNow(1);
      return _buffer.readByte();
    });
  }

  @override
  Future<Uint8List> readByteArray({int? byteCount}) async {
    checkOpen();
    if (byteCount != null) RangeError.checkNotNegative(byteCount, 'byteCount');
    return _queueRead(() async {
      if (byteCount == null) {
        await _drainNow();
        return _buffer.readByteArray();
      }
      await _requireNow(byteCount);
      return _buffer.readByteArray(byteCount: byteCount);
    });
  }

  @override
  Future<int> readInto(
    Uint8List sink, {
    int offset = 0,
    int? byteCount,
  }) async {
    final count = byteCount ?? sink.length - offset;
    RangeError.checkValidRange(offset, offset + count, sink.length);
    checkOpen();
    return _queueRead(() async {
      if (_buffer.isEmpty) {
        if (count == 0) return 0;
        final readCount = await _readFromSource();
        if (readCount == -1) return -1;
      }
      final toRead = _min(count, _buffer.length);
      if (toRead == 0) return 0;
      return _buffer.readInto(sink, offset: offset, byteCount: toRead);
    });
  }

  @override
  Future<ByteString> readByteString({int? byteCount}) async {
    checkOpen();
    if (byteCount != null) RangeError.checkNotNegative(byteCount, 'byteCount');
    return _queueRead(() async {
      if (byteCount == null) {
        await _drainNow();
        return _buffer.readByteString();
      }
      await _requireNow(byteCount);
      return _buffer.readByteString(byteCount: byteCount);
    });
  }

  @override
  Future<int> readAll(AsyncSink sink) async {
    checkOpen();
    return _queueRead(() async {
      var total = 0;
      while (true) {
        final readCount = await _readFromSource();
        if (readCount == -1) break;
        final emitByteCount = _buffer.completeSegmentByteCount();
        if (emitByteCount > 0) {
          total += emitByteCount;
          await sink.write(_buffer, emitByteCount);
        }
      }
      final remaining = _buffer.length;
      if (remaining > 0) {
        total += remaining;
        await sink.write(_buffer, remaining);
      }
      return total;
    });
  }

  @override
  Future<void> readFully(Buffer sink, int byteCount) async {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    checkOpen();
    return _queueRead(() async {
      try {
        await _requireNow(byteCount);
        sink.write(_buffer, byteCount);
      } on EOFException {
        if (_buffer.isNotEmpty) sink.write(_buffer, _buffer.length);
        rethrow;
      }
    });
  }

  @override
  Future<void> readFullyInto(Uint8List sink) async {
    checkOpen();
    return _queueRead(() async {
      try {
        await _requireNow(sink.length);
        _drainInto(sink, sink.length);
      } on EOFException {
        _drainInto(sink, _min(_buffer.length, sink.length));
        rethrow;
      }
    });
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
  Future<int> readShort({Endian endian = Endian.big}) async {
    checkOpen();
    return _queueRead(() async {
      await _requireNow(2);
      return _buffer.readShort(endian: endian);
    });
  }

  @override
  Future<int> readInt({Endian endian = Endian.big}) async {
    checkOpen();
    return _queueRead(() async {
      await _requireNow(4);
      return _buffer.readInt(endian: endian);
    });
  }

  @override
  Future<int> readLong({Endian endian = Endian.big}) async {
    checkOpen();
    return _queueRead(() async {
      await _requireNow(8);
      return _buffer.readLong(endian: endian);
    });
  }

  @override
  Future<int> readDecimalLong() async {
    checkOpen();
    return _queueRead(() async {
      await _requireNow(1);
      var position = 0;
      while (true) {
        if (!await _requestNow(position + 1)) break;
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
    });
  }

  @override
  Future<int> readHexadecimalUnsignedLong() async {
    checkOpen();
    return _queueRead(() async {
      await _requireNow(1);
      var position = 0;
      while (true) {
        if (!await _requestNow(position + 1)) break;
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
    });
  }

  String _decodeString(convert.Encoding? encoding, [int? byteCount]) {
    final count = byteCount ?? _buffer.length;
    if (count == 0) return '';
    final bytes = _buffer.readByteArray(byteCount: count);
    return encoding == null || identical(encoding, _anioUtf8Encoding)
        ? ByteString.of(bytes).utf8()
        : encoding.decode(bytes);
  }

  @override
  Future<String> readString({
    convert.Encoding encoding = _anioUtf8Encoding,
    int? byteCount,
  }) async {
    checkOpen();
    if (byteCount != null) RangeError.checkNotNegative(byteCount, 'byteCount');
    return _queueRead(() async {
      if (byteCount == null) {
        await _drainNow();
        return _decodeString(encoding);
      }
      await _requireNow(byteCount);
      return _decodeString(encoding, byteCount);
    });
  }

  @override
  Future<String?> readUtf8Line() async {
    checkOpen();
    return _queueRead<String?>(() async {
      var searchFrom = 0;
      while (true) {
        final newline = _buffer.indexOf(0x0A, fromIndex: searchFrom);
        if (newline != -1) return _consumeLine(newline);
        final before = _buffer.length;
        final result = await _readFromSource();
        if (result == -1) {
          if (_buffer.isNotEmpty) return _decodeString(null);
          return null;
        }
        searchFrom = before;
      }
    });
  }

  @override
  Future<String> readUtf8LineStrict({int? limit}) async {
    if (limit != null) RangeError.checkNotNegative(limit, 'limit');
    checkOpen();
    return _queueRead(() async {
      var searchFrom = 0;
      while (true) {
        final searchEnd = limit == null
            ? _buffer.length
            : (_buffer.length <= limit ? _buffer.length : limit + 1);
        final newline = _buffer.indexOf(
          0x0A,
          fromIndex: searchFrom,
          toIndex: searchEnd,
        );
        if (newline != -1) return _consumeLine(newline);
        if (limit == null) {
          final before = _buffer.length;
          if (!await _requestNow(before + 1)) _throwLineNotFound(null);
          searchFrom = before;
          continue;
        }
        if (_buffer.length > limit) {
          if (_buffer._byteAt(limit) == 0x0D) {
            final lfIndex = limit + 1;
            final nextCount = lfIndex + 1;
            if (nextCount > lfIndex &&
                await _requestNow(nextCount) &&
                _buffer._byteAt(lfIndex) == 0x0A) {
              return _consumeLine(lfIndex);
            }
          }
          _throwLineNotFound(limit);
        }
        final before = _buffer.length;
        final nextCount = before + 1;
        if (nextCount <= before || !(await _requestNow(nextCount))) {
          _throwLineNotFound(limit);
        }
        searchFrom = before;
      }
    });
  }

  String _consumeLine(int newline) {
    if (newline > 0 && _buffer._byteAt(newline - 1) == 0x0D) {
      final result = _decodeString(null, newline - 1);
      _buffer.skip(2);
      return result;
    }
    final result = _decodeString(null, newline);
    _buffer.skip(1);
    return result;
  }

  Never _throwLineNotFound(int? limit) {
    final shownLimit =
        limit == null ? _buffer.length : _min(_buffer.length, limit);
    throw EOFException(
      '\\n not found: limit=$shownLimit '
      'content=${_buffer._previewHex(32, includeEllipsis: false)}…',
    );
  }

  @override
  Future<int> readUtf8CodePoint() async {
    checkOpen();
    return _queueRead(() async {
      await _requireNow(1);
      final b0 = _buffer._byteAt(0);
      var needed = 1;
      if (b0 & 0xE0 == 0xC0) {
        needed = 2;
      } else if (b0 & 0xF0 == 0xE0) {
        needed = 3;
      } else if (b0 & 0xF8 == 0xF0) {
        needed = 4;
      }
      for (var i = 1; i < needed; i++) {
        if (!await _requestNow(i + 1)) break;
        if (_buffer._byteAt(i) & 0xC0 != 0x80) break;
      }
      return _buffer.readUtf8CodePoint();
    });
  }

  @override
  Future<void> skip(int byteCount) async {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    checkOpen();
    return _queueRead(() async {
      var remaining = byteCount;
      while (remaining > 0) {
        if (_buffer.isEmpty) {
          final result = await _readFromSource();
          if (result == -1) throw const EOFException();
        }
        final toSkip = _min(remaining, _buffer.length);
        _buffer.skip(toSkip);
        remaining -= toSkip;
      }
    });
  }

  @override
  Future<int> indexOf(int byte, {int fromIndex = 0, int? toIndex}) async {
    RangeError.checkNotNegative(fromIndex, 'fromIndex');
    if (toIndex != null) {
      RangeError.checkNotNegative(toIndex, 'toIndex');
      if (fromIndex > toIndex) {
        throw RangeError.range(fromIndex, 0, toIndex, 'fromIndex');
      }
    }
    checkOpen();
    return _queueRead(() async {
      while (toIndex == null || fromIndex < toIndex) {
        final result =
            _buffer.indexOf(byte, fromIndex: fromIndex, toIndex: toIndex);
        if (result != -1) return result;
        final lastBufferSize = _buffer.length;
        if (toIndex != null && lastBufferSize >= toIndex) return -1;
        final read = await _readFromSource();
        if (read == -1) return -1;
        fromIndex = _max(fromIndex, lastBufferSize);
      }
      return -1;
    });
  }

  @override
  Future<int> indexOfBytes(
    ByteString bytes, {
    int fromIndex = 0,
    int? toIndex,
  }) async {
    RangeError.checkNotNegative(fromIndex, 'fromIndex');
    if (toIndex != null) {
      RangeError.checkNotNegative(toIndex, 'toIndex');
      if (fromIndex > toIndex) {
        throw RangeError.range(fromIndex, 0, toIndex, 'fromIndex');
      }
    }
    checkOpen();
    if (bytes.isEmpty) throw ArgumentError('byteCount == 0');
    return _queueRead(() => _indexOfBytesNow(bytes, fromIndex, toIndex));
  }

  Future<int> _indexOfBytesNow(
    ByteString bytes,
    int fromIndex,
    int? toIndex,
  ) async {
    if (toIndex != null && fromIndex >= toIndex) return -1;
    var from = fromIndex;
    while (true) {
      final result =
          _buffer.indexOfBytes(bytes, fromIndex: from, toIndex: toIndex);
      if (result != -1) return result;
      final lastBufferSize = _buffer.length;
      final nextFromIndex = lastBufferSize - bytes.length + 1;
      if (toIndex != null && nextFromIndex >= toIndex) return -1;
      if (!_isMatchPossibleByExpandingBuffer(bytes, from, toIndex)) {
        return -1;
      }
      final read = await _readFromSource();
      if (read == -1) return -1;
      from = _max(from, nextFromIndex);
    }
  }

  bool _isMatchPossibleByExpandingBuffer(
    ByteString bytes,
    int fromIndex,
    int? toIndex,
  ) {
    if (toIndex == null || _buffer.length < toIndex) return true;
    final size = _buffer.length;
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
  Future<int> indexOfElement(
    ByteString targetBytes, {
    int fromIndex = 0,
  }) async {
    RangeError.checkNotNegative(fromIndex, 'fromIndex');
    checkOpen();
    return _queueRead(() async {
      if (targetBytes.isEmpty) return -1;
      while (true) {
        final result =
            _buffer.indexOfElement(targetBytes, fromIndex: fromIndex);
        if (result != -1) return result;
        final lastSize = _buffer.length;
        final read = await _readFromSource();
        if (read == -1) return -1;
        fromIndex = _max(fromIndex, lastSize);
      }
    });
  }

  @override
  Future<bool> rangeEquals(
    int offset,
    ByteString bytes, {
    int bytesOffset = 0,
    int? byteCount,
  }) async {
    checkOpen();
    return _queueRead(() async {
      final count = byteCount ?? bytes.length - bytesOffset;
      if (count < 0 || offset < 0 || bytesOffset < 0) return false;
      if (bytesOffset > bytes.length || count > bytes.length - bytesOffset) {
        return false;
      }
      if (count == 0) return await _requestNow(offset);
      final targetCount = offset + count;
      if (targetCount < offset || !await _requestNow(targetCount)) {
        return false;
      }
      return _buffer.rangeEquals(
        offset,
        bytes,
        bytesOffset: bytesOffset,
        byteCount: count,
      );
    });
  }

  /// Selects and consumes a matching option as a single atomic queued
  /// operation.
  ///
  /// Overlapping operations on this buffered source run either entirely
  /// before or entirely after this selection. Among matching prefixes, the
  /// option with the smallest caller-supplied index in [options] wins.
  /// Returns `-1` without consuming bytes from the logical source when
  /// nothing matches. Throws a [StateError] if this source is closed.
  Future<int> select(Options options) async {
    checkOpen();
    return await _queueRead(() async {
      final index = await _walkOptionsAsync(
        options._root,
        _requestNow,
        (pos) => _buffer[pos],
      );
      if (index != -1) _buffer.skip(options[index].length);
      return index;
    });
  }

  /// Like [select], returning the typed value from [options] at the selected
  /// index, or `null` when nothing matches.
  Future<T?> selectTyped<T>(TypedOptions<T> options) async {
    final index = await select(options.options);
    return index == -1 ? null : options[index];
  }

  @override
  AsyncBufferedSource peek() {
    checkOpen();
    return RealAsyncBufferedSource(_AsyncPeekSource(this));
  }

  @override
  Future<void> close() => closeOnce(_closeSource);

  Future<void> _closeSource() async {
    try {
      await _source.close();
    } finally {
      // Clear the buffer after in-flight reads finish so they keep the bytes
      // they are still using.
      _queue.schedule(() async {
        _buffer.clear();
      }).ignore();
    }
  }

  @override
  String toString() => 'buffered($_source)';
}

final class _AsyncPeekSource with CloseGuard implements AsyncSource {
  _AsyncPeekSource(this._upstream)
      : _startVersion = _upstream._buffer._consumeVersion;

  final RealAsyncBufferedSource _upstream;
  final int _startVersion;
  int _pos = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    checkOpen();
    final buffer = _upstream._buffer;
    if (buffer._consumeVersion != _startVersion) {
      throw StateError(
        'Peek source is invalid because upstream source was used',
      );
    }
    if (byteCount == 0) return 0;
    if (!await _upstream.request(_pos + 1)) return -1;
    if (buffer._consumeVersion != _startVersion) {
      throw StateError(
        'Peek source is invalid because upstream source was used',
      );
    }
    final toCopy = _min(byteCount, buffer.length - _pos);
    buffer.copyTo(sink, offset: _pos, byteCount: toCopy);
    _pos += toCopy;
    return toCopy;
  }

  @override
  Future<void> close() async {
    markClosed();
  }
}
