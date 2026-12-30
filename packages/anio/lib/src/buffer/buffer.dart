part of '../../anio.dart';

int _min(int a, int b) => a < b ? a : b;
int _max(int a, int b) => a > b ? a : b;

/// Copies the first [byteCount] bytes of [source] without consuming them.
Uint8List _copyBufferPrefix(Buffer source, int byteCount) {
  final bytes = Uint8List(byteCount);
  var out = 0;
  source._forEachRange(0, byteCount, (data, start, end) {
    final length = end - start;
    bytes.setRange(out, out + length, data, start);
    out += length;
  });
  return bytes;
}

const int _segmentingThreshold = 4096;

final BigInt _maxLong = (BigInt.one << 63) - BigInt.one;
final BigInt _two63 = BigInt.one << 63;
final BigInt _two64 = BigInt.one << 64;
final BigInt _maxUint64 = _two64 - BigInt.one;

int _hexValue(int byte) {
  if (byte >= 0x30 && byte <= 0x39) return byte - 0x30;
  if (byte >= 0x41 && byte <= 0x46) return byte - 0x41 + 10;
  if (byte >= 0x61 && byte <= 0x66) return byte - 0x61 + 10;
  return -1;
}

/// A mutable queue of bytes stored in a circular list of pooled segments.
///
/// [Buffer] reads from its head and writes to its tail. It implements both
/// [BufferedSource] and [BufferedSink] using synchronous in-memory operations.
final class Buffer implements BufferedSource, BufferedSink {
  /// Creates an empty buffer.
  Buffer();

  Segment? _head;
  int _size = 0;
  int _consumeVersion = 0;

  /// Number of readable bytes in this buffer.
  int get length => _size;

  /// Whether this buffer contains no bytes.
  bool get isEmpty => _size == 0;

  /// Whether this buffer contains at least one byte.
  bool get isNotEmpty => _size != 0;

  /// Returns the byte at [index] as an unsigned value from 0 to 255 without
  /// removing it.
  ///
  /// Unlike [readByte], the value is not sign-extended.
  int operator [](int index) {
    if (index < 0 || index >= _size) {
      throw RangeError.index(index, this, 'index', null, _size);
    }
    return _byteAt(index);
  }

  int _byteAt(int index) {
    var offset = 0;
    var segment = _head;
    while (segment != null) {
      final segmentLength = segment.limit - segment.pos;
      if (index < offset + segmentLength) {
        return segment.data[segment.pos + (index - offset)];
      }
      offset += segmentLength;
      segment = segment.next == _head ? null : segment.next;
    }
    throw RangeError.index(index, this, 'index', null, _size);
  }

  void _forEachRange(
    int start,
    int end,
    void Function(Uint8List data, int start, int end) action,
  ) {
    RangeError.checkValidRange(start, end, _size);
    if (start == end) return;
    var offset = 0;
    var segment = _head;
    while (segment != null && offset < end) {
      final segmentLength = segment.limit - segment.pos;
      final segmentStart = offset;
      final segmentEnd = offset + segmentLength;
      if (segmentEnd > start) {
        final from = segment.pos + _max(0, start - segmentStart);
        final to = segment.pos + _min(segmentLength, end - segmentStart);
        if (from < to) action(segment.data, from, to);
      }
      offset = segmentEnd;
      segment = segment.next == _head ? null : segment.next;
    }
  }

  Segment _writableSegment(int minimumCapacity) {
    if (minimumCapacity < 1 || minimumCapacity > Segment.size) {
      throw ArgumentError.value(minimumCapacity, 'minimumCapacity');
    }
    if (_head == null) {
      final segment = SegmentPool.take();
      _head = segment;
      segment.prev = segment;
      segment.next = segment;
      return segment;
    }
    final tail = _head!.prev!;
    if (tail.owner && !tail.shared) {
      if (tail.limit + minimumCapacity > Segment.size && tail.pos > 0) {
        final remaining = tail.limit - tail.pos;
        for (var i = 0; i < remaining; i++) {
          tail.data[i] = tail.data[tail.pos + i];
        }
        tail.pos = 0;
        tail.limit = remaining;
      }
      if (tail.limit + minimumCapacity <= Segment.size) return tail;
    }
    final segment = SegmentPool.take();
    tail.push(segment);
    return segment;
  }

  void _writeByteDirect(int byte) {
    final tail = _writableSegment(1);
    tail.data[tail.limit++] = byte % 256;
    _size++;
  }

  void _writeBytes(Uint8List data, int start, int end) {
    var offset = start;
    while (offset < end) {
      final tail = _writableSegment(1);
      final capacity = Segment.size - tail.limit;
      final toCopy = _min(end - offset, capacity);
      tail.data.setRange(tail.limit, tail.limit + toCopy, data, offset);
      tail.limit += toCopy;
      offset += toCopy;
      _size += toCopy;
    }
  }

  void _removeHead() {
    final head = _head!;
    final next = head.next!;
    if (identical(next, head)) {
      _head = null;
    } else {
      head.prev!.next = next;
      next.prev = head.prev;
      _head = next;
    }
    head.next = null;
    head.prev = null;
    SegmentPool.recycle(head);
  }

  void _requireBytes(int byteCount) {
    if (byteCount < 0) {
      throw RangeError.range(byteCount, 0, null, 'byteCount');
    }
    if (_size < byteCount) throw const EOFException();
  }

  int _readByteUnchecked() {
    final head = _head!;
    final value = head.data[head.pos++];
    _size--;
    _consumeVersion++;
    if (head.pos == head.limit) _removeHead();
    return value;
  }

  void _readInto(Uint8List sink, int offset, int byteCount) {
    var out = offset;
    var remaining = byteCount;
    while (remaining > 0) {
      final head = _head!;
      final available = head.limit - head.pos;
      final toCopy = _min(remaining, available);
      sink.setRange(out, out + toCopy, head.data, head.pos);
      head.pos += toCopy;
      out += toCopy;
      remaining -= toCopy;
      _size -= toCopy;
      _consumeVersion += toCopy;
      if (head.pos == head.limit) _removeHead();
    }
  }

  int _readUint32Be() {
    final b0 = _readByteUnchecked();
    final b1 = _readByteUnchecked();
    final b2 = _readByteUnchecked();
    final b3 = _readByteUnchecked();
    return b0 * 0x1000000 + b1 * 0x10000 + b2 * 0x100 + b3;
  }

  int _readUint32Le() {
    final b0 = _readByteUnchecked();
    final b1 = _readByteUnchecked();
    final b2 = _readByteUnchecked();
    final b3 = _readByteUnchecked();
    return b0 + b1 * 0x100 + b2 * 0x10000 + b3 * 0x1000000;
  }

  void _writeUint32Be(int value) {
    final raw = value % 0x100000000;
    final normalized = raw < 0 ? raw + 0x100000000 : raw;
    final tail = _writableSegment(4);
    final data = tail.data;
    var limit = tail.limit;
    data[limit++] = (normalized ~/ 0x1000000) % 0x100;
    data[limit++] = (normalized ~/ 0x10000) % 0x100;
    data[limit++] = (normalized ~/ 0x100) % 0x100;
    data[limit++] = normalized % 0x100;
    tail.limit = limit;
    _size += 4;
  }

  void _writeUint32Le(int value) {
    final raw = value % 0x100000000;
    final normalized = raw < 0 ? raw + 0x100000000 : raw;
    final tail = _writableSegment(4);
    final data = tail.data;
    var limit = tail.limit;
    data[limit++] = normalized % 0x100;
    data[limit++] = (normalized ~/ 0x100) % 0x100;
    data[limit++] = (normalized ~/ 0x10000) % 0x100;
    data[limit++] = (normalized ~/ 0x1000000) % 0x100;
    tail.limit = limit;
    _size += 4;
  }

  /// Returns the number of bytes in segments that cannot be written to.
  int completeSegmentByteCount() {
    var result = _size;
    if (result == 0) return 0;
    final tail = _head!.prev!;
    if (tail.limit < Segment.size && tail.owner && !tail.shared) {
      result -= tail.limit - tail.pos;
    }
    return result;
  }

  /// Discards all bytes and returns their segments to the pool.
  void clear() {
    _consumeVersion += _size;
    while (_head != null) {
      _head!.pos = _head!.limit;
      _removeHead();
    }
    _size = 0;
  }

  /// Discards [byteCount] bytes from the head of this buffer.
  ///
  /// Throws an [EOFException] if fewer than [byteCount] bytes are available;
  /// available bytes are still consumed.
  @override
  void skip(int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    var remaining = byteCount;
    while (remaining > 0) {
      final head = _head;
      if (head == null) throw const EOFException();
      final available = head.limit - head.pos;
      if (remaining >= available) {
        remaining -= available;
        _size -= available;
        _consumeVersion += available;
        head.pos = head.limit;
        _removeHead();
      } else {
        head.pos += remaining;
        _size -= remaining;
        _consumeVersion += remaining;
        remaining = 0;
      }
    }
  }

  /// Returns `true` when this buffer is empty.
  @override
  bool exhausted() => _size == 0;

  /// Returns whether at least [byteCount] bytes are buffered.
  @override
  bool request(int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    return _size >= byteCount;
  }

  /// Throws an [EOFException] unless at least [byteCount] bytes are buffered.
  @override
  void require(int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (_size < byteCount) throw const EOFException();
  }

  /// Reads up to [byteCount] bytes from this buffer into [sink].
  ///
  /// Returns `-1` when this buffer is empty.
  @override
  int read(Buffer sink, int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;
    if (_size == 0) return -1;
    var count = byteCount;
    if (count > _size) count = _size;
    sink.write(this, count);
    return count;
  }

  /// Writes [byteCount] bytes from [source] to the tail of this buffer.
  ///
  /// Whole segments are moved without copying when possible.
  @override
  void write(Buffer source, int byteCount) {
    if (identical(source, this)) {
      throw ArgumentError('source must not be this buffer');
    }
    RangeError.checkValidRange(0, byteCount, source._size);
    var remaining = byteCount;
    while (remaining > 0) {
      final sourceHead = source._head!;
      final headAvailable = sourceHead.limit - sourceHead.pos;
      if (remaining < headAvailable) {
        final tail = _head?.prev;
        if (tail != null &&
            tail.owner &&
            !tail.shared &&
            (tail.limit - tail.pos) + remaining <= Segment.size) {
          sourceHead.writeTo(tail, remaining);
          source._size -= remaining;
          source._consumeVersion += remaining;
          _size += remaining;
          return;
        }
        source._head = sourceHead.split(remaining);
      }
      final segment = source._head!;
      final moved = segment.limit - segment.pos;
      source._head = segment.pop();
      if (_head == null) {
        _head = segment;
        segment.prev = segment;
        segment.next = segment;
      } else {
        _head!.prev!.push(segment);
        segment.compact();
      }
      source._size -= moved;
      source._consumeVersion += moved;
      _size += moved;
      remaining -= moved;
    }
  }

  /// Writes up to [byteCount] bytes from [source] into this buffer.
  ///
  /// Throws an [EOFException] if [source] is exhausted first.
  @override
  void writeFrom(Source source, int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    var remaining = byteCount;
    while (remaining > 0) {
      final readCount = source.read(this, remaining);
      if (readCount == -1) throw const EOFException();
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      remaining -= readCount;
    }
  }

  /// Reads all bytes from [source] into this buffer and returns the count.
  @override
  int writeAll(Source source) {
    var total = 0;
    while (true) {
      final readCount = source.read(this, Segment.size);
      if (readCount == -1) return total;
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      total += readCount;
    }
  }

  /// Writes all buffered bytes to [sink] and returns the count.
  @override
  int readAll(Sink sink) {
    final count = _size;
    if (count == 0) return 0;
    sink.write(this, count);
    return count;
  }

  /// Writes [byteCount] bytes from [source] into this buffer.
  @override
  void writeBytes(Uint8List source, {int offset = 0, int? byteCount}) {
    final count = byteCount ?? source.length - offset;
    RangeError.checkValidRange(offset, offset + count, source.length);
    if (count == 0) return;
    _writeBytes(source, offset, offset + count);
  }

  /// Writes [byteCount] bytes from [byteString] into this buffer.
  @override
  void writeByteString(
    ByteString byteString, {
    int offset = 0,
    int? byteCount,
  }) {
    final count = byteCount ?? byteString.length - offset;
    byteString._writeToBuffer(this, offset, count);
  }

  /// Writes [value] using [encoding].
  @override
  void writeString(
    String value, {
    convert.Encoding encoding = _anioUtf8Encoding,
    int start = 0,
    int? end,
  }) {
    final endIndex = end ?? value.length;
    RangeError.checkValidRange(start, endIndex, value.length);
    final substring = start == 0 && endIndex == value.length
        ? value
        : value.substring(start, endIndex);
    if (identical(encoding, _anioUtf8Encoding)) {
      writeBytes(_encodeUtf8(substring));
    } else {
      writeBytes(Uint8List.fromList(encoding.encode(substring)));
    }
  }

  /// Writes a single Unicode code point encoded as UTF-8.
  ///
  /// Surrogate code points are written as `?`. Code points outside
  /// `0..0x10FFFF` throw an [ArgumentError].
  @override
  void writeUtf8CodePoint(int codePoint) {
    if (codePoint < 0 || codePoint > 0x10FFFF) {
      throw ArgumentError(
        'Unexpected code point: 0x${codePoint.toRadixString(16)}',
      );
    }
    if (codePoint < 0x80) {
      _writeByteDirect(codePoint);
    } else if (codePoint < 0x800) {
      _writeByteDirect(0xC0 | (codePoint >> 6));
      _writeByteDirect(0x80 | (codePoint & 0x3F));
    } else if (codePoint >= 0xD800 && codePoint <= 0xDFFF) {
      _writeByteDirect(0x3F);
    } else if (codePoint < 0x10000) {
      _writeByteDirect(0xE0 | (codePoint >> 12));
      _writeByteDirect(0x80 | ((codePoint >> 6) & 0x3F));
      _writeByteDirect(0x80 | (codePoint & 0x3F));
    } else {
      _writeByteDirect(0xF0 | (codePoint >> 18));
      _writeByteDirect(0x80 | ((codePoint >> 12) & 0x3F));
      _writeByteDirect(0x80 | ((codePoint >> 6) & 0x3F));
      _writeByteDirect(0x80 | (codePoint & 0x3F));
    }
  }

  /// Writes the decimal representation of [value].
  @override
  void writeDecimalLong(int value) {
    writeString(value.toString());
  }

  /// Writes [value] as unsigned lowercase hexadecimal without leading zeros.
  @override
  void writeHexadecimalUnsignedLong(int value) {
    final normalized = BigInt.from(value) & _maxUint64;
    writeString(normalized.toRadixString(16));
  }

  /// Writes [value] as a 16-bit integer, truncating to 16 bits.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  @override
  void writeShort(int value, {Endian endian = Endian.big}) {
    final normalized = value % 0x10000;
    final high = (normalized ~/ 0x100) % 0x100;
    final low = normalized % 0x100;
    final tail = _writableSegment(2);
    if (endian == Endian.big) {
      tail.data[tail.limit++] = high;
      tail.data[tail.limit++] = low;
    } else {
      tail.data[tail.limit++] = low;
      tail.data[tail.limit++] = high;
    }
    _size += 2;
  }

  /// Writes [value] as a 32-bit integer, truncating to 32 bits.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  @override
  void writeInt(int value, {Endian endian = Endian.big}) {
    if (endian == Endian.big) {
      _writeUint32Be(value);
    } else {
      _writeUint32Le(value);
    }
  }

  /// Writes [value] as a 64-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted. On the web, values outside
  /// the safe integer range (±2^53 - 1) lose precision before they reach this
  /// method.
  @override
  void writeLong(int value, {Endian endian = Endian.big}) {
    final low = value % 0x100000000;
    final high = (value - low) ~/ 0x100000000;
    if (endian == Endian.big) {
      _writeUint32Be(high);
      _writeUint32Be(low);
    } else {
      _writeUint32Le(low);
      _writeUint32Le(high);
    }
  }

  /// Writes a single byte, truncating [byte] to 8 bits.
  @override
  void writeByte(int byte) {
    _writeByteDirect(byte);
  }

  /// Reads a single signed byte (`-128..127`).
  @override
  int readByte() {
    _requireBytes(1);
    final byte = _readByteUnchecked();
    return byte >= 128 ? byte - 256 : byte;
  }

  /// Reads [byteCount] bytes, or all remaining bytes when omitted.
  @override
  Uint8List readByteArray({int? byteCount}) {
    final count = byteCount ?? _size;
    RangeError.checkNotNegative(count, 'byteCount');
    if (count > _size) throw const EOFException();
    final result = Uint8List(count);
    if (count > 0) _readInto(result, 0, count);
    return result;
  }

  /// Reads up to `byteCount` bytes into [sink] starting at [offset].
  ///
  /// Returns the number of bytes read, `0` when `byteCount` is zero, or `-1`
  /// when this buffer is empty.
  @override
  int readInto(Uint8List sink, {int offset = 0, int? byteCount}) {
    final count = byteCount ?? sink.length - offset;
    RangeError.checkValidRange(offset, offset + count, sink.length);
    if (count == 0) return 0;
    if (_size == 0) return -1;
    final head = _head!;
    final toRead = _min(count, head.limit - head.pos);
    _readInto(sink, offset, toRead);
    return toRead;
  }

  /// Reads [byteCount] bytes as an immutable [ByteString].
  ///
  /// When [byteCount] is omitted, all remaining bytes are read. Reads of at
  /// least 4 KiB share segments with this buffer instead of copying.
  @override
  ByteString readByteString({int? byteCount}) {
    final count = byteCount ?? _size;
    RangeError.checkNotNegative(count, 'byteCount');
    if (count > _size) throw const EOFException();
    if (count == 0) return ByteString.empty;
    if (count >= _segmentingThreshold) {
      final result = snapshot(byteCount: count);
      skip(count);
      return result;
    }
    return ByteString.of(readByteArray(byteCount: count));
  }

  /// Reads a signed 16-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  @override
  int readShort({Endian endian = Endian.big}) {
    _requireBytes(2);
    final int value;
    if (endian == Endian.big) {
      value = _readByteUnchecked() * 0x100 + _readByteUnchecked();
    } else {
      value = _readByteUnchecked() + _readByteUnchecked() * 0x100;
    }
    return value >= 0x8000 ? value - 0x10000 : value;
  }

  /// Reads a signed 32-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted.
  @override
  int readInt({Endian endian = Endian.big}) {
    _requireBytes(4);
    final value = endian == Endian.big ? _readUint32Be() : _readUint32Le();
    return value >= 0x80000000 ? value - 0x100000000 : value;
  }

  /// Reads a signed 64-bit integer.
  ///
  /// Uses [Endian.big] when [endian] is omitted. On the web, values outside
  /// the safe integer range (±2^53 - 1) lose precision.
  @override
  int readLong({Endian endian = Endian.big}) {
    _requireBytes(8);
    final int high;
    final int low;
    if (endian == Endian.big) {
      high = _readUint32Be();
      low = _readUint32Be();
    } else {
      low = _readUint32Le();
      high = _readUint32Le();
    }
    if (high < 0x80000000) return high * 0x100000000 + low;
    return (high - 0x100000000) * 0x100000000 + low;
  }

  /// Reads a signed decimal long, stopping before the first non-digit byte.
  ///
  /// Throws an [EOFException] when no bytes are available, and a
  /// [FormatException] for invalid digits or values outside the signed 64-bit
  /// range.
  @override
  int readDecimalLong() {
    if (_size == 0) throw const EOFException();
    final first = _byteAt(0);
    if (first != 0x2D && (first < 0x30 || first > 0x39)) {
      throw FormatException(
        "Expected a digit or '-' but was 0x${first.toRadixString(16)}",
      );
    }
    final negative = first == 0x2D;
    var index = negative ? 1 : 0;
    final digitStart = index;
    while (index < _size) {
      final byte = _byteAt(index);
      if (byte < 0x30 || byte > 0x39) break;
      index++;
    }
    if (index == digitStart) {
      skip(1);
      if (_size == 0) throw const EOFException();
      throw FormatException(
        'Expected a digit but was 0x${_byteAt(0).toRadixString(16)}',
      );
    }
    var value = BigInt.zero;
    var overflow = false;
    final limit = negative ? _two63 : _maxLong;
    final ten = BigInt.from(10);
    for (var i = digitStart; i < index; i++) {
      value = value * ten + BigInt.from(_byteAt(i) - 0x30);
      if (value > limit) {
        overflow = true;
        break;
      }
    }
    if (overflow) {
      final digits = _sliceAscii(digitStart, index);
      skip(index);
      throw FormatException('Number too large: ${negative ? '-' : ''}$digits');
    }
    final signed = negative ? -value : value;
    skip(index);
    return signed.toInt();
  }

  /// Reads an unsigned hexadecimal long, stopping before the first non-hex
  /// byte.
  ///
  /// Throws an [EOFException] when no bytes are available, and a
  /// [FormatException] for invalid digits or values outside the unsigned
  /// 64-bit range.
  @override
  int readHexadecimalUnsignedLong() {
    if (_size == 0) throw const EOFException();
    var index = 0;
    var value = BigInt.zero;
    var overflow = false;
    while (index < _size) {
      final digit = _hexValue(_byteAt(index));
      if (digit == -1) break;
      if (!overflow) {
        value = (value << 4) | BigInt.from(digit);
        if (value > _maxUint64) overflow = true;
      }
      index++;
    }
    if (index == 0) {
      throw FormatException(
        'Expected leading [0-9a-fA-F] character but was '
        '0x${_byteAt(0).toRadixString(16)}',
      );
    }
    if (overflow) {
      final digits = _sliceAscii(0, index);
      skip(index);
      throw FormatException('Number too large: $digits');
    }
    skip(index);
    if (value >= _two63) return (value - _two64).toInt();
    return value.toInt();
  }

  String _sliceAscii(int start, int end) {
    final buffer = StringBuffer();
    for (var i = start; i < end; i++) {
      buffer.writeCharCode(_byteAt(i));
    }
    return buffer.toString();
  }

  /// Reads [byteCount] bytes, or all remaining bytes when omitted, and
  /// decodes them with [encoding].
  @override
  String readString({
    convert.Encoding encoding = _anioUtf8Encoding,
    int? byteCount,
  }) {
    final count = byteCount ?? _size;
    RangeError.checkNotNegative(count, 'byteCount');
    if (count > _size) throw const EOFException();
    if (count == 0) return '';
    final bytes = readByteArray(byteCount: count);
    return identical(encoding, _anioUtf8Encoding)
        ? ByteString.of(bytes).utf8()
        : encoding.decode(bytes);
  }

  /// Reads one UTF-8 encoded line, or returns `null` at end of input.
  ///
  /// A line ends with `\n`, `\r\n`, or the end of the buffer. The line
  /// terminator is consumed and not included in the result.
  @override
  String? readUtf8Line() {
    final newline = indexOf(0x0A);
    if (newline != -1) return _readUtf8LineAt(newline);
    if (_size == 0) return null;
    return readByteString().utf8();
  }

  /// Reads one UTF-8 encoded line terminated by `\n`, throwing an
  /// [EOFException] if no newline is found.
  ///
  /// When [limit] is provided, the line content may contain at most [limit]
  /// bytes before the terminator.
  @override
  String readUtf8LineStrict({int? limit}) {
    if (limit != null) RangeError.checkNotNegative(limit, 'limit');
    final searchEnd =
        limit == null ? _size : (_size <= limit ? _size : limit + 1);
    final newline = indexOf(0x0A, fromIndex: 0, toIndex: searchEnd);
    if (newline != -1) return _readUtf8LineAt(newline);
    if (limit != null && _size > limit) {
      if (_byteAt(limit) == 0x0D) {
        final lfIndex = limit + 1;
        if (lfIndex < _size && _byteAt(lfIndex) == 0x0A) {
          return _readUtf8LineAt(lfIndex);
        }
      }
    }
    final shownLimit = limit == null ? _size : _min(_size, limit);
    throw EOFException(
      '\\n not found: limit=$shownLimit '
      'content=${_previewHex(32, includeEllipsis: false)}…',
    );
  }

  /// Reads exactly [byteCount] bytes into [sink].
  ///
  /// When fewer bytes are available, the remaining bytes are still moved to
  /// [sink] and an [EOFException] is thrown.
  @override
  void readFully(Buffer sink, int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (_size < byteCount) {
      final available = _size;
      if (available > 0) sink.write(this, available);
      throw const EOFException();
    }
    sink.write(this, byteCount);
  }

  /// Reads exactly `sink.length` bytes into [sink].
  ///
  /// When fewer bytes are available, the remaining bytes are still copied to
  /// [sink] and an [EOFException] is thrown.
  @override
  void readFullyInto(Uint8List sink) {
    if (_size < sink.length) {
      final available = _size;
      if (available > 0) _readInto(sink, 0, available);
      throw const EOFException();
    }
    _readInto(sink, 0, sink.length);
  }

  String _readUtf8LineAt(int newline) {
    if (newline > 0 && _byteAt(newline - 1) == 0x0D) {
      final bytes = readByteArray(byteCount: newline - 1);
      skip(2);
      return ByteString.of(bytes).utf8();
    }
    final bytes = readByteArray(byteCount: newline);
    skip(1);
    return ByteString.of(bytes).utf8();
  }

  /// Reads one UTF-8 code point.
  ///
  /// Returns U+FFFD for malformed or overlong sequences. Throws an
  /// [EOFException] when the buffer is empty or a multi-byte sequence is
  /// truncated.
  @override
  int readUtf8CodePoint() {
    if (_size == 0) throw const EOFException();
    final b0 = _byteAt(0);
    final int initial;
    final int byteCount;
    final int minimum;
    if (b0 & 0x80 == 0) {
      initial = b0 & 0x7F;
      byteCount = 1;
      minimum = 0x0;
    } else if (b0 & 0xE0 == 0xC0) {
      initial = b0 & 0x1F;
      byteCount = 2;
      minimum = 0x80;
    } else if (b0 & 0xF0 == 0xE0) {
      initial = b0 & 0x0F;
      byteCount = 3;
      minimum = 0x800;
    } else if (b0 & 0xF8 == 0xF0) {
      initial = b0 & 0x07;
      byteCount = 4;
      minimum = 0x10000;
    } else {
      skip(1);
      return 0xFFFD;
    }
    var codePoint = initial;
    for (var i = 1; i < byteCount; i++) {
      if (_size <= i) {
        throw EOFException(
          'size < $byteCount: $_size '
          '(to read code point prefixed 0x${b0.toRadixString(16)})',
        );
      }
      final byte = _byteAt(i);
      if (byte & 0xC0 == 0x80) {
        codePoint = (codePoint << 6) | (byte & 0x3F);
      } else {
        skip(i);
        return 0xFFFD;
      }
    }
    skip(byteCount);
    if (codePoint > 0x10FFFF ||
        (codePoint >= 0xD800 && codePoint <= 0xDFFF) ||
        codePoint < minimum) {
      return 0xFFFD;
    }
    return codePoint;
  }

  /// Returns the index of the first [byte] in `[fromIndex, toIndex)`, or `-1`.
  ///
  /// [toIndex] defaults to the buffer length and is clamped to it.
  @override
  int indexOf(int byte, {int fromIndex = 0, int? toIndex}) {
    RangeError.checkNotNegative(fromIndex, 'fromIndex');
    if (toIndex != null) {
      RangeError.checkNotNegative(toIndex, 'toIndex');
      if (fromIndex > toIndex) {
        throw RangeError.range(fromIndex, 0, toIndex, 'fromIndex');
      }
    }
    final target = byte % 256;
    final end = _min(toIndex ?? _size, _size);
    if (fromIndex >= end) return -1;
    var offset = 0;
    var segment = _head;
    while (segment != null && offset < end) {
      final segmentLength = segment.limit - segment.pos;
      final segmentStart = offset;
      final segmentEnd = offset + segmentLength;
      if (segmentEnd > fromIndex) {
        final from = segment.pos + _max(0, fromIndex - segmentStart);
        final to = segment.pos + _min(segmentLength, end - segmentStart);
        for (var i = from; i < to; i++) {
          if (segment.data[i] == target) {
            return segmentStart + (i - segment.pos);
          }
        }
      }
      offset = segmentEnd;
      segment = segment.next == _head ? null : segment.next;
    }
    return -1;
  }

  /// Returns the index of the first occurrence of [bytes] in
  /// `[fromIndex, toIndex)`, or `-1`.
  @override
  int indexOfBytes(ByteString bytes, {int fromIndex = 0, int? toIndex}) {
    RangeError.checkNotNegative(fromIndex, 'fromIndex');
    if (toIndex != null) {
      RangeError.checkNotNegative(toIndex, 'toIndex');
      if (fromIndex > toIndex) {
        throw RangeError.range(fromIndex, 0, toIndex, 'fromIndex');
      }
    }
    if (bytes.isEmpty) throw ArgumentError('byteCount == 0');
    final targetLength = bytes.length;
    final maxStart = _min((toIndex ?? _size) - 1, _size - targetLength);
    if (fromIndex > maxStart) return -1;
    final target = bytes.toBytes();
    final first = target[0];
    var offset = 0;
    var segment = _head;
    while (segment != null) {
      final segmentLength = segment.limit - segment.pos;
      final segmentStart = offset;
      final segmentEnd = offset + segmentLength;
      if (segmentEnd > fromIndex && segmentStart <= maxStart) {
        final scanStart = segment.pos + _max(0, fromIndex - segmentStart);
        final scanEnd =
            segment.pos + _min(segmentLength, maxStart - segmentStart + 1);
        final data = segment.data;
        for (var pos = scanStart; pos < scanEnd; pos++) {
          if (data[pos] == first && _matchesAt(segment, pos, target)) {
            return segmentStart + (pos - segment.pos);
          }
        }
      }
      offset = segmentEnd;
      if (segment.next == _head) break;
      segment = segment.next;
    }
    return -1;
  }

  bool _matchesAt(Segment startSegment, int startPos, Uint8List target) {
    var segment = startSegment;
    var pos = startPos;
    var targetIndex = 0;
    final targetLength = target.length;
    while (targetIndex < targetLength) {
      final available = segment.limit - pos;
      final take = _min(targetLength - targetIndex, available);
      final data = segment.data;
      for (var i = 0; i < take; i++) {
        if (data[pos + i] != target[targetIndex + i]) return false;
      }
      targetIndex += take;
      if (targetIndex < targetLength) {
        segment = segment.next!;
        pos = segment.pos;
      }
    }
    return true;
  }

  /// Returns the index of the first byte that appears in [targetBytes] at or
  /// after [fromIndex], or `-1`.
  @override
  int indexOfElement(ByteString targetBytes, {int fromIndex = 0}) {
    RangeError.checkNotNegative(fromIndex, 'fromIndex');
    if (targetBytes.isEmpty || fromIndex >= _size) return -1;
    final table = List<bool>.filled(256, false);
    targetBytes._forEachChunk((data, start, end) {
      for (var i = start; i < end; i++) {
        table[data[i]] = true;
      }
    });
    var offset = 0;
    var segment = _head;
    while (segment != null) {
      final segmentLength = segment.limit - segment.pos;
      final segmentStart = offset;
      final segmentEnd = offset + segmentLength;
      if (segmentEnd > fromIndex) {
        final from = segment.pos + _max(0, fromIndex - segmentStart);
        for (var i = from; i < segment.limit; i++) {
          if (table[segment.data[i]]) {
            return segmentStart + (i - segment.pos);
          }
        }
      }
      offset = segmentEnd;
      segment = segment.next == _head ? null : segment.next;
    }
    return -1;
  }

  /// Whether [byteCount] bytes at [offset] equal [bytes] starting at
  /// [bytesOffset].
  ///
  /// Returns `false` when either range is out of bounds, including an empty
  /// range that starts past the end.
  @override
  bool rangeEquals(
    int offset,
    ByteString bytes, {
    int bytesOffset = 0,
    int? byteCount,
  }) {
    final count = byteCount ?? bytes.length - bytesOffset;
    if (offset < 0 || bytesOffset < 0 || count < 0) return false;
    if (bytesOffset > bytes.length - count) return false;
    if (offset > _size - count) return false;
    if (count == 0) return true;
    var skip = offset;
    var segment = _head!;
    while (skip >= segment.limit - segment.pos) {
      skip -= segment.limit - segment.pos;
      segment = segment.next!;
    }
    var pos = segment.pos + skip;
    var bytesIndex = bytesOffset;
    var remaining = count;
    while (remaining > 0) {
      final available = segment.limit - pos;
      final take = _min(remaining, available);
      final data = segment.data;
      for (var i = 0; i < take; i++) {
        if (data[pos + i] != bytes._byteAt(bytesIndex + i)) return false;
      }
      bytesIndex += take;
      remaining -= take;
      if (remaining > 0) {
        segment = segment.next!;
        pos = segment.pos;
      }
    }
    return true;
  }

  /// Returns the number of leading bytes shared with [other].
  int commonPrefixLength(Buffer other) {
    final max = _min(_size, other._size);
    if (identical(this, other) || max == 0) return max;
    var remaining = max;
    var left = _head;
    var right = other._head;
    var leftPos = left?.pos ?? 0;
    var rightPos = right?.pos ?? 0;
    while (remaining > 0 && left != null && right != null) {
      final leftLength = left.limit - leftPos;
      if (leftLength <= 0) {
        left = left.next == _head ? null : left.next;
        if (left != null) leftPos = left.pos;
        continue;
      }
      final rightLength = right.limit - rightPos;
      if (rightLength <= 0) {
        right = right.next == other._head ? null : right.next;
        if (right != null) rightPos = right.pos;
        continue;
      }
      final count = _min(remaining, _min(leftLength, rightLength));
      final leftData = left.data;
      final rightData = right.data;
      for (var i = 0; i < count; i++) {
        if (leftData[leftPos + i] != rightData[rightPos + i]) {
          return max - remaining + i;
        }
      }
      leftPos += count;
      rightPos += count;
      remaining -= count;
      if (leftPos == left.limit) {
        left = left.next == _head ? null : left.next;
        if (left != null) leftPos = left.pos;
      }
      if (rightPos == right.limit) {
        right = right.next == other._head ? null : right.next;
        if (right != null) rightPos = right.pos;
      }
    }
    return max - remaining;
  }

  /// Returns an immutable [ByteString] sharing this buffer's segments.
  ///
  /// When [byteCount] is given, only the first [byteCount] bytes are included.
  /// The returned value is not affected by later modifications to this buffer.
  ByteString snapshot({int? byteCount}) {
    final count = byteCount ?? _size;
    RangeError.checkValidRange(0, count, _size);
    if (count == 0) return ByteString.empty;
    var offset = 0;
    var segmentCount = 0;
    var segment = _head!;
    while (offset < count) {
      offset += segment.limit - segment.pos;
      segmentCount++;
      segment = segment.next!;
    }
    final segments = List<Uint8List>.filled(segmentCount, Uint8List(0));
    final directory = List<int>.filled(segmentCount * 2, 0);
    offset = 0;
    var index = 0;
    segment = _head!;
    while (offset < count) {
      segments[index] = segment.data;
      offset += segment.limit - segment.pos;
      directory[index] = _min(offset, count);
      directory[segmentCount + index] = segment.pos;
      segment.shared = true;
      index++;
      segment = segment.next!;
    }
    return _SegmentedByteString(segments, directory);
  }

  /// Returns a copy of this buffer that initially shares segments with it.
  ///
  /// Modifying either buffer never affects the other.
  Buffer copy() {
    final result = Buffer();
    if (_size == 0) return result;
    final head = _head!;
    final headCopy = head.sharedCopy();
    result._head = headCopy;
    headCopy.prev = headCopy;
    headCopy.next = headCopy;
    var segment = head.next!;
    while (!identical(segment, head)) {
      headCopy.prev!.push(segment.sharedCopy());
      segment = segment.next!;
    }
    result._size = _size;
    return result;
  }

  /// Copies [byteCount] bytes starting at [offset] into [out] without
  /// consuming them.
  ///
  /// When [byteCount] is omitted, all bytes from [offset] to the end are
  /// copied. Returns this buffer.
  Buffer copyTo(Buffer out, {int offset = 0, int? byteCount}) {
    final count = byteCount ?? _size - offset;
    RangeError.checkValidRange(offset, offset + count, _size);
    if (count == 0) return this;
    out._size += count;
    var remaining = count;
    var segment = _head!;
    var skipped = offset;
    while (skipped >= segment.limit - segment.pos) {
      skipped -= segment.limit - segment.pos;
      segment = segment.next!;
    }
    while (remaining > 0) {
      final copy = segment.sharedCopy();
      copy.pos += skipped;
      copy.limit = _min(copy.pos + remaining, copy.limit);
      if (out._head == null) {
        out._head = copy;
        copy.prev = copy;
        copy.next = copy;
      } else {
        out._head!.prev!.push(copy);
      }
      remaining -= copy.limit - copy.pos;
      skipped = 0;
      segment = segment.next!;
    }
    return this;
  }

  /// Returns this buffer as a buffered source and sink.
  @override
  Buffer get buffer => this;

  /// Returns a buffered source that peeks into this buffer without consuming
  /// it.
  @override
  BufferedSource peek() {
    return RealBufferedSource(_BufferPeekSource(this));
  }

  /// Selects and consumes a matching prefix in this buffer.
  ///
  /// Among options that are prefixes of the current buffer contents, the one
  /// with the smallest caller-supplied index in [options] is selected and its
  /// bytes are consumed. Returns `-1` without consuming anything when no
  /// option matches.
  int select(Options options) {
    final index = _walkOptionsSync(
      options._root,
      (byteCount) => byteCount <= _size,
      _byteAt,
    );
    if (index != -1) skip(options[index].length);
    return index;
  }

  /// Like [select], returning the typed value from [options] at the selected
  /// index, or `null` when nothing matches.
  T? selectTyped<T>(TypedOptions<T> options) {
    final index = select(options.options);
    return index == -1 ? null : options[index];
  }

  /// Flushes buffered data. This is a no-op for an in-memory buffer.
  @override
  void flush() {}

  /// Emits buffered data. This is a no-op for an in-memory buffer.
  @override
  void emit() {}

  /// Emits complete segments. This is a no-op for an in-memory buffer.
  @override
  void emitCompleteSegments() {}

  /// Closes this buffer. This is a no-op; the buffer remains readable.
  @override
  void close() {}

  /// Reads from [source] into this buffer and returns the number of bytes
  /// read, or `-1` at end of input.
  int readFrom(Source source, int byteCount) => source.read(this, byteCount);

  /// Writes bytes from this buffer to [sink].
  ///
  /// Writes all remaining bytes when [byteCount] is omitted.
  void writeTo(Sink sink, {int? byteCount}) =>
      sink.write(this, byteCount ?? _size);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! Buffer) return false;
    if (_size != other._size) return false;
    return commonPrefixLength(other) == _size;
  }

  @override
  int get hashCode {
    var hash = 1;
    _forEachRange(0, _size, (data, start, end) {
      for (var i = start; i < end; i++) {
        hash = (31 * hash + data[i]) & 0x3FFFFFFF;
      }
    });
    return hash;
  }

  /// Returns the MD5 hash of this buffer's bytes without consuming them.
  ///
  /// MD5 is cryptographically broken and should only be used for compatibility.
  ByteString md5() => _hashWith(HashFunction.md5);

  /// Returns the SHA-1 hash of this buffer's bytes without consuming them.
  ///
  /// SHA-1 is cryptographically broken and should only be used for
  /// compatibility.
  ByteString sha1() => _hashWith(HashFunction.sha1);

  /// Returns the SHA-256 hash of this buffer's bytes without consuming them.
  ByteString sha256() => _hashWith(HashFunction.sha256);

  /// Returns the SHA-512 hash of this buffer's bytes without consuming them.
  ByteString sha512() => _hashWith(HashFunction.sha512);

  /// Returns the HMAC-SHA-1 of this buffer's bytes using [key] without
  /// consuming them.
  ByteString hmacSha1(ByteString key) => _hashWith(HashFunction.hmacSha1(key));

  /// Returns the HMAC-SHA-256 of this buffer's bytes using [key] without
  /// consuming them.
  ByteString hmacSha256(ByteString key) =>
      _hashWith(HashFunction.hmacSha256(key));

  /// Returns the HMAC-SHA-512 of this buffer's bytes using [key] without
  /// consuming them.
  ByteString hmacSha512(ByteString key) =>
      _hashWith(HashFunction.hmacSha512(key));

  ByteString _hashWith(HashFunction function) {
    final accumulator = function._start();
    _forEachRange(
      0,
      _size,
      (data, start, end) => accumulator.addSlice(data, start, end),
    );
    return accumulator.close();
  }

  @override
  String toString() {
    if (_size == 0) return '[size=0]';
    final prefixLength = _min(_size, 260);
    final prefix = Uint8List(prefixLength);
    var out = 0;
    _forEachRange(0, prefixLength, (data, start, end) {
      final length = end - start;
      prefix.setRange(out, out + length, data, start);
      out += length;
    });
    return _debugString(ByteString._(prefix), _size);
  }

  String _previewHex(int maxBytes, {bool includeEllipsis = true}) {
    final count = _min(_size, maxBytes);
    final buffer = StringBuffer();
    for (var i = 0; i < count; i++) {
      final byte = _byteAt(i);
      buffer.write(_hexDigits[byte >> 4]);
      buffer.write(_hexDigits[byte & 0x0F]);
    }
    if (includeEllipsis && count < _size) buffer.write('…');
    return buffer.toString();
  }
}

final class _BufferPeekSource with CloseGuard implements Source {
  _BufferPeekSource(this._buffer) : _startVersion = _buffer._consumeVersion;

  final Buffer _buffer;
  final int _startVersion;
  int _pos = 0;

  @override
  int read(Buffer sink, int byteCount) {
    RangeError.checkNotNegative(byteCount, 'byteCount');
    checkOpen();
    if (_buffer._consumeVersion != _startVersion) {
      throw StateError(
        'Peek source is invalid because upstream source was used',
      );
    }
    if (byteCount == 0) return 0;
    if (_pos >= _buffer.length) return -1;
    final toCopy = _min(byteCount, _buffer.length - _pos);
    _buffer.copyTo(sink, offset: _pos, byteCount: toCopy);
    _pos += toCopy;
    return toCopy;
  }

  @override
  void close() {
    markClosed();
  }
}
