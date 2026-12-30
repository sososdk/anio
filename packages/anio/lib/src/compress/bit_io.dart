import 'dart:typed_data';

/// A FIFO queue of byte chunks used by streaming decompressors.
final class ByteQueue {
  final List<Uint8List> _chunks = <Uint8List>[];
  int _index = 0;
  int _offset = 0;
  int _length = 0;

  /// The number of bytes currently available in the queue.
  int get length => _length;

  /// Whether the queue contains no bytes.
  bool get isEmpty => _length == 0;

  /// Appends a copy of the bytes in `[start, end)` of [data].
  void add(Uint8List data, int start, int end) {
    RangeError.checkValidRange(start, end, data.length);
    if (start == end) return;
    final chunk = Uint8List.fromList(data.sublist(start, end));
    _chunks.add(chunk);
    _length += chunk.length;
  }

  /// Returns the next byte, or `null` when the queue is empty.
  int? readByte() {
    while (_index < _chunks.length) {
      final chunk = _chunks[_index];
      if (_offset < chunk.length) {
        final byte = chunk[_offset++];
        _length--;
        if (_offset == chunk.length) {
          _index++;
          _offset = 0;
        }
        return byte;
      }
      _index++;
      _offset = 0;
    }
    return null;
  }

  /// Drops fully consumed chunks. Must not be called while a mark is live.
  void compact() {
    if (_index > 0) {
      if (_index >= _chunks.length) {
        _chunks.clear();
      } else {
        _chunks.removeRange(0, _index);
      }
      _index = 0;
    }
  }

  /// Saves the current read position for a later [restore].
  ByteQueueMark mark() => ByteQueueMark(_index, _offset, _length);

  /// Restores a position previously returned by [mark].
  void restore(ByteQueueMark mark) {
    if (mark.chunkIndex >= _chunks.length) {
      _index = _chunks.length;
      _offset = 0;
      _length = 0;
      return;
    }
    _index = mark.chunkIndex;
    _offset = mark.offset;
    var length = 0;
    for (var i = mark.chunkIndex; i < _chunks.length; i++) {
      final start = i == mark.chunkIndex ? mark.offset : 0;
      if (start < _chunks[i].length) {
        length += _chunks[i].length - start;
      }
    }
    _length = length;
  }

  /// Discards all queued bytes.
  void clear() {
    _chunks.clear();
    _index = 0;
    _offset = 0;
    _length = 0;
  }
}

/// Saved read position of a [ByteQueue].
final class ByteQueueMark {
  /// Creates a mark with the given queue coordinates.
  const ByteQueueMark(this.chunkIndex, this.offset, this.length);

  /// Index of the current chunk.
  final int chunkIndex;

  /// Offset inside the current chunk.
  final int offset;

  /// Number of bytes remaining at the mark.
  final int length;
}

/// Saved state of a [BitReader].
final class BitReaderMark {
  /// Creates a bit-reader mark.
  const BitReaderMark(this.queueMark, this.bitBuffer, this.bitCount);

  /// Saved queue position.
  final ByteQueueMark queueMark;

  /// Saved pending bits.
  final int bitBuffer;

  /// Number of pending bits.
  final int bitCount;
}

/// Reads bits from a [ByteQueue] least-significant-bit first.
///
/// Deflate data elements are packed least-significant-bit first; Huffman codes
/// are written most-significant-bit first by callers of [readBits] or decoded
/// bit-by-bit by [HuffmanDecoder].
final class BitReader {
  final ByteQueue _queue = ByteQueue();
  int _bitBuffer = 0;
  int _bitCount = 0;

  /// Adds compressed bytes from `[start, end)` of [data].
  void addInput(Uint8List data, int start, int end) {
    _queue.add(data, start, end);
  }

  /// Number of buffered bits that have not been consumed.
  int get bufferedBitCount => _bitCount;

  /// Whether at least one unread byte remains in the queue or bit buffer.
  bool get hasRemainingData => _bitCount > 0 || !_queue.isEmpty;

  /// Ensures at least [count] bits are buffered.
  ///
  /// Returns `false` without changing the state when not enough bytes are
  /// available. [count] must be between 0 and 16.
  bool ensureBits(int count) {
    assert(count >= 0 && count <= 16);
    if (_bitCount + _queue.length * 8 < count) return false;
    while (_bitCount < count) {
      final byte = _queue.readByte();
      if (byte == null) return false;
      _bitBuffer |= byte << _bitCount;
      _bitCount += 8;
    }
    return true;
  }

  /// Reads [count] bits (0 to 16) that must already be buffered.
  int readBits(int count) {
    assert(count >= 0 && count <= 16);
    assert(_bitCount >= count);
    if (count == 0) return 0;
    final mask = (1 << count) - 1;
    final value = _bitBuffer & mask;
    _bitBuffer >>>= count;
    _bitCount -= count;
    return value;
  }

  /// Returns the low [count] buffered bits without consuming them.
  ///
  /// Requires at least [count] bits to be buffered (call [ensureBits] first).
  int peekBits(int count) {
    assert(count >= 0 && count <= 16);
    assert(_bitCount >= count);
    if (count == 0) return 0;
    return _bitBuffer & ((1 << count) - 1);
  }

  /// Discards the bits remaining in the current byte.
  void alignToByte() {
    final drop = _bitCount & 7;
    if (drop == 0) return;
    _bitBuffer >>>= drop;
    _bitCount -= drop;
  }

  /// Reads one byte after byte alignment, or returns `null` when unavailable.
  int? readAlignedByte() {
    assert(_bitCount & 7 == 0);
    if (_bitCount >= 8) return readBits(8);
    return _queue.readByte();
  }

  /// Returns every unread complete byte and clears the reader.
  ///
  /// Remaining bits in the current byte are discarded first; whole bytes
  /// already buffered by [ensureBits] are included. The reader must not have a
  /// live [mark].
  Uint8List takeRemainingBytes() {
    alignToByte();
    final output = BytesBuilder(copy: false);
    while (_bitCount >= 8) {
      output.addByte(_bitBuffer & 0xFF);
      _bitBuffer >>>= 8;
      _bitCount -= 8;
    }
    while (true) {
      final byte = _queue.readByte();
      if (byte == null) break;
      output.addByte(byte);
    }
    clear();
    return output.takeBytes();
  }

  /// Saves the current reader state.
  BitReaderMark mark() => BitReaderMark(_queue.mark(), _bitBuffer, _bitCount);

  /// Restores a state previously returned by [mark].
  void restore(BitReaderMark mark) {
    _queue.restore(mark.queueMark);
    _bitBuffer = mark.bitBuffer;
    _bitCount = mark.bitCount;
  }

  /// Drops consumed input chunks. Must not be called while a mark is live.
  void compact() => _queue.compact();

  /// Discards all buffered input.
  void clear() {
    _queue.clear();
    _bitBuffer = 0;
    _bitCount = 0;
  }
}

/// Writes bits least-significant-bit first into a byte buffer.
final class BitWriter {
  final BytesBuilder _output = BytesBuilder(copy: false);
  int _bitBuffer = 0;
  int _bitCount = 0;

  /// Number of pending bits not yet written to a full byte.
  int get pendingBitCount => _bitCount;

  /// Writes the low [count] bits of [value], least-significant-bit first.
  void writeBits(int value, int count) {
    assert(count >= 0 && count <= 16);
    if (count == 0) return;
    final mask = (1 << count) - 1;
    _bitBuffer |= (value & mask) << _bitCount;
    _bitCount += count;
    while (_bitCount >= 8) {
      _output.addByte(_bitBuffer & 0xFF);
      _bitBuffer >>>= 8;
      _bitCount -= 8;
    }
  }

  /// Writes a Huffman [code] of [length] bits, most-significant-bit first.
  void writeCode(int code, int length) {
    for (var i = length - 1; i >= 0; i--) {
      writeBits((code >>> i) & 1, 1);
    }
  }

  /// Pads with zero bits to the next byte boundary.
  void alignToByte() {
    if (_bitCount > 0) {
      _output.addByte(_bitBuffer & 0xFF);
      _bitBuffer = 0;
      _bitCount = 0;
    }
  }

  /// Appends raw bytes; the writer must be byte-aligned.
  void writeBytes(Uint8List data, [int start = 0, int? end]) {
    assert(_bitCount == 0);
    final stop = end ?? data.length;
    RangeError.checkValidRange(start, stop, data.length);
    if (start == stop) return;
    _output.add(Uint8List.fromList(data.sublist(start, stop)));
  }

  /// Returns the complete bytes written so far.
  ///
  /// When [align] is true, pending bits are padded with zeros and flushed.
  /// Otherwise pending bits stay buffered for the next write.
  Uint8List takeBytes({bool align = false}) {
    if (align) alignToByte();
    return _output.takeBytes();
  }

  /// Discards all buffered bytes and pending bits.
  void clear() {
    _output.clear();
    _bitBuffer = 0;
    _bitCount = 0;
  }
}
