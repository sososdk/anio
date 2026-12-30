part of '../../anio.dart';

final class _AnioUtf8Encoding extends convert.Encoding {
  const _AnioUtf8Encoding();

  @override
  String get name => 'utf-8';

  @override
  convert.Converter<String, List<int>> get encoder => convert.utf8.encoder;

  @override
  convert.Converter<List<int>, String> get decoder => convert.utf8.decoder;
}

const _anioUtf8Encoding = _AnioUtf8Encoding();

const String _hexDigits = '0123456789abcdef';

Uint8List _encodeUtf8(String string) {
  final bytes = <int>[];
  for (var i = 0; i < string.length; i++) {
    final codeUnit = string.codeUnitAt(i);
    if (codeUnit < 0x80) {
      bytes.add(codeUnit);
    } else if (codeUnit < 0x800) {
      bytes.add(0xC0 | (codeUnit >> 6));
      bytes.add(0x80 | (codeUnit & 0x3F));
    } else if (codeUnit >= 0xD800 && codeUnit <= 0xDBFF) {
      if (i + 1 < string.length) {
        final low = string.codeUnitAt(i + 1);
        if (low >= 0xDC00 && low <= 0xDFFF) {
          final codePoint =
              0x10000 + ((codeUnit - 0xD800) << 10) + (low - 0xDC00);
          bytes.add(0xF0 | (codePoint >> 18));
          bytes.add(0x80 | ((codePoint >> 12) & 0x3F));
          bytes.add(0x80 | ((codePoint >> 6) & 0x3F));
          bytes.add(0x80 | (codePoint & 0x3F));
          i++;
          continue;
        }
      }
      bytes.add(0x3F);
    } else if (codeUnit >= 0xDC00 && codeUnit <= 0xDFFF) {
      bytes.add(0x3F);
    } else {
      bytes.add(0xE0 | (codeUnit >> 12));
      bytes.add(0x80 | ((codeUnit >> 6) & 0x3F));
      bytes.add(0x80 | (codeUnit & 0x3F));
    }
  }
  return Uint8List.fromList(bytes);
}

bool _isIsoControl(int codePoint) =>
    codePoint <= 0x1F || (codePoint >= 0x7F && codePoint <= 0x9F);

(int, int) _decodeCodePointAt(ByteString bytes, int index) {
  final b0 = bytes._byteAt(index);
  if (b0 & 0x80 == 0) return (b0, index + 1);
  final int byteCount;
  final int initial;
  final int minimum;
  if (b0 & 0xE0 == 0xC0) {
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
    return (0xFFFD, index + 1);
  }
  if (index + byteCount > bytes.length) return (0xFFFD, index + 1);
  var codePoint = initial;
  for (var i = 1; i < byteCount; i++) {
    final byte = bytes._byteAt(index + i);
    if (byte & 0xC0 != 0x80) return (0xFFFD, index + 1);
    codePoint = (codePoint << 6) | (byte & 0x3F);
  }
  if (codePoint < minimum ||
      codePoint > 0x10FFFF ||
      (codePoint >= 0xD800 && codePoint <= 0xDFFF)) {
    return (0xFFFD, index + byteCount);
  }
  return (codePoint, index + byteCount);
}

/// Returns the UTF-16 length and byte length of the first [codePointCount]
/// code points of [bytes], or `null` when [bytes] does not start with
/// printable text.
(int charIndex, int byteIndex)? _textPrefix(
  ByteString bytes,
  int codePointCount,
) {
  var index = 0;
  var seen = 0;
  var charCount = 0;
  while (index < bytes.length) {
    if (seen == codePointCount) return (charCount, index);
    final (codePoint, nextIndex) = _decodeCodePointAt(bytes, index);
    seen++;
    if ((codePoint != 0x0A && codePoint != 0x0D && _isIsoControl(codePoint)) ||
        codePoint == 0xFFFD) {
      return null;
    }
    charCount += codePoint < 0x10000 ? 1 : 2;
    index = nextIndex;
  }
  return (charCount, index);
}

String _debugString(ByteString bytes, int totalLength) {
  if (totalLength == 0) return '[size=0]';
  final prefix = _textPrefix(bytes, 64);
  if (prefix == null) {
    if (totalLength <= 64) {
      return '[hex=${bytes.hex()}]';
    }
    return '[size=$totalLength hex=${bytes.substring(0, 64).hex()}…]';
  }
  // Decode only the text that is shown instead of the whole string.
  final (charIndex, byteIndex) = prefix;
  final text = bytes.substring(0, byteIndex).utf8();
  final end = _min(charIndex, text.length);
  final safeText = text
      .substring(0, end)
      .replaceAll('\\', '\\\\')
      .replaceAll('\n', '\\n')
      .replaceAll('\r', '\\r');
  if (byteIndex < bytes.length) {
    return '[size=$totalLength text=$safeText…]';
  }
  return '[text=$safeText]';
}

/// An immutable sequence of bytes.
///
/// [ByteString] is the byte-oriented counterpart of [String]: it supports
/// value equality, hex/Base64/UTF-8 codecs, searching, slicing, and hashing.
/// Instances are immutable; all input bytes are copied defensively.
class ByteString with Iterable<int> implements Comparable<ByteString> {
  ByteString._(this._bytes);

  /// An empty byte string.
  static final ByteString empty = ByteString._(Uint8List(0));

  final Uint8List _bytes;
  int? _hashCode;

  /// Creates a byte string containing a copy of [bytes].
  ///
  /// Copies `length` bytes starting at [offset]. When [length] is omitted,
  /// all bytes from [offset] to the end are copied.
  factory ByteString.of([
    List<int> bytes = const <int>[],
    int offset = 0,
    int? length,
  ]) {
    final count = length ?? bytes.length - offset;
    RangeError.checkValidRange(offset, offset + count, bytes.length);
    final data = Uint8List(count);
    if (bytes is Uint8List) {
      data.setRange(0, count, bytes, offset);
    } else {
      for (var i = 0; i < count; i++) {
        data[i] = bytes[offset + i] % 256;
      }
    }
    return ByteString._(data);
  }

  /// Encodes [string] as UTF-8.
  ///
  /// Unpaired UTF-16 surrogates are encoded as `?`.
  factory ByteString.encodeUtf8(String string) =>
      ByteString._(_encodeUtf8(string));

  /// Encodes [string] using [encoding].
  factory ByteString.encodeString(String string, convert.Encoding encoding) =>
      ByteString.of(encoding.encode(string));

  /// Decodes [hex], which contains two case-insensitive hex characters per
  /// byte.
  ///
  /// When [ignoreWhitespace] is `true`, ASCII spaces, tabs, carriage returns,
  /// and line feeds are skipped.
  factory ByteString.decodeHex(
    String hex, {
    bool ignoreWhitespace = false,
  }) {
    if (!ignoreWhitespace) {
      if (hex.length.isOdd) {
        throw FormatException('Invalid hex string length: ${hex.length}');
      }
      final result = Uint8List(hex.length ~/ 2);
      for (var i = 0; i < result.length; i++) {
        final high = _hexDigit(hex.codeUnitAt(i * 2));
        final low = _hexDigit(hex.codeUnitAt(i * 2 + 1));
        result[i] = (high << 4) | low;
      }
      return ByteString._(result);
    }
    final digits = <int>[];
    for (final codeUnit in hex.codeUnits) {
      if (codeUnit == 0x20 ||
          codeUnit == 0x09 ||
          codeUnit == 0x0A ||
          codeUnit == 0x0D) {
        continue;
      }
      digits.add(_hexDigit(codeUnit));
    }
    if (digits.length.isOdd) {
      throw FormatException(
        'Invalid hex string length: ${digits.length}',
      );
    }
    final result = Uint8List(digits.length ~/ 2);
    for (var i = 0; i < result.length; i++) {
      result[i] = (digits[i * 2] << 4) | digits[i * 2 + 1];
    }
    return ByteString._(result);
  }

  /// Decodes Base64 text, ignoring ASCII whitespace and trailing padding.
  ///
  /// Both the standard and URL-safe alphabets are accepted. Returns `null`
  /// when [base64] is not valid Base64.
  static ByteString? decodeBase64(String base64) {
    final decoded = _decodeBase64(base64);
    return decoded == null ? null : ByteString.of(decoded);
  }

  static int _hexDigit(int codeUnit) {
    if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
    if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x41 + 10;
    if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
    throw FormatException(
      'Invalid hex character: ${String.fromCharCode(codeUnit)}',
    );
  }

  static Uint8List? _decodeBase64(String input) {
    var limit = input.length;
    while (limit > 0) {
      final c = input.codeUnitAt(limit - 1);
      if (c != 0x3D && c != 0x0A && c != 0x0D && c != 0x20 && c != 0x09) {
        break;
      }
      limit--;
    }
    final out = Uint8List(limit * 6 ~/ 8);
    var outCount = 0;
    var inCount = 0;
    var word = 0;
    for (var pos = 0; pos < limit; pos++) {
      final c = input.codeUnitAt(pos);
      final int bits;
      if (c >= 0x41 && c <= 0x5A) {
        bits = c - 65;
      } else if (c >= 0x61 && c <= 0x7A) {
        bits = c - 71;
      } else if (c >= 0x30 && c <= 0x39) {
        bits = c + 4;
      } else if (c == 0x2B || c == 0x2D) {
        bits = 62;
      } else if (c == 0x2F || c == 0x5F) {
        bits = 63;
      } else if (c == 0x0A || c == 0x0D || c == 0x20 || c == 0x09) {
        continue;
      } else {
        return null;
      }
      word = (word << 6) | bits;
      inCount++;
      if (inCount % 4 == 0) {
        out[outCount++] = (word >> 16) & 0xFF;
        out[outCount++] = (word >> 8) & 0xFF;
        out[outCount++] = word & 0xFF;
      }
    }
    final lastWordChars = inCount % 4;
    if (lastWordChars == 1) return null;
    if (lastWordChars == 2) {
      word <<= 12;
      out[outCount++] = (word >> 16) & 0xFF;
    } else if (lastWordChars == 3) {
      word <<= 6;
      out[outCount++] = (word >> 16) & 0xFF;
      out[outCount++] = (word >> 8) & 0xFF;
    }
    if (outCount == out.length) return out;
    return Uint8List.sublistView(out, 0, outCount);
  }

  /// Number of bytes in this string.
  @override
  int get length => _bytes.length;

  /// Whether this string contains no bytes.
  @override
  bool get isEmpty => length == 0;

  /// Whether this string contains at least one byte.
  @override
  bool get isNotEmpty => length != 0;

  /// Returns the byte at [index] as an unsigned value from 0 to 255.
  ///
  /// This matches the values produced when iterating this string.
  int operator [](int index) {
    if (index < 0 || index >= length) {
      throw RangeError.index(index, this, 'index', null, length);
    }
    return _byteAt(index);
  }

  /// Returns an iterator over the bytes of this string in order.
  @override
  Iterator<int> get iterator => _ByteStringIterator(this);

  int _byteAt(int index) => _bytes[index];

  void _forEachChunk(void Function(Uint8List data, int start, int end) action) {
    action(_bytes, 0, _bytes.length);
  }

  void _copyRange(
    Uint8List destination,
    int destinationOffset,
    int start,
    int end,
  ) {
    destination.setRange(
      destinationOffset,
      destinationOffset + (end - start),
      _bytes,
      start,
    );
  }

  /// Returns a copy of the bytes as a [Uint8List].
  Uint8List toByteArray() {
    if (length == 0) return Uint8List(0);
    final result = Uint8List(length);
    _copyRange(result, 0, 0, length);
    return result;
  }

  /// Returns a copy of the bytes as a [Uint8List].
  Uint8List toBytes() => toByteArray();

  /// Returns the bytes in `[beginIndex, endIndex)` as a new [ByteString].
  ///
  /// When [endIndex] is omitted, all bytes from [beginIndex] to the end are
  /// included.
  ByteString substring([int beginIndex = 0, int? endIndex]) {
    final end = endIndex ?? length;
    RangeError.checkValidRange(beginIndex, end, length);
    if (beginIndex == 0 && end == length) return this;
    final result = Uint8List(end - beginIndex);
    _copyRange(result, 0, beginIndex, end);
    return ByteString._(result);
  }

  static ByteString _coerceBytes(Object value, String name) {
    if (value is ByteString) return value;
    if (value is List<int>) return ByteString.of(value);
    throw ArgumentError.value(value, name, 'must be a ByteString or List<int>');
  }

  /// Whether this string starts with [prefix].
  bool startsWith(Object prefix) {
    final bytes = _coerceBytes(prefix, 'prefix');
    return length >= bytes.length && rangeEquals(0, bytes, 0, bytes.length);
  }

  /// Whether this string ends with [suffix].
  bool endsWith(Object suffix) {
    final bytes = _coerceBytes(suffix, 'suffix');
    return length >= bytes.length &&
        rangeEquals(length - bytes.length, bytes, 0, bytes.length);
  }

  /// Returns the index of the first occurrence of [target] at or after
  /// [fromIndex], or `-1`.
  ///
  /// [target] may be a single byte, a [ByteString], or a list of bytes. A
  /// negative [fromIndex] is treated as `0`.
  int indexOf(Object target, [int fromIndex = 0]) {
    if (fromIndex < 0) fromIndex = 0;
    if (target is int) {
      final byte = target % 256;
      if (fromIndex >= length) return -1;
      var offset = 0;
      var found = -1;
      _forEachChunk((data, start, end) {
        if (found != -1) return;
        final chunkStart = offset;
        final chunkEnd = offset + (end - start);
        if (chunkEnd > fromIndex) {
          final from = start + _max(0, fromIndex - chunkStart);
          for (var i = from; i < end; i++) {
            if (data[i] == byte) {
              found = chunkStart + (i - start);
              return;
            }
          }
        }
        offset = chunkEnd;
      });
      return found;
    }
    final other = _coerceBytes(target, 'target');
    final targetLength = other.length;
    if (targetLength == 0) return fromIndex <= length ? fromIndex : -1;
    if (fromIndex > length - targetLength) return -1;
    final first = other._byteAt(0);
    for (var i = fromIndex; i <= length - targetLength; i++) {
      if (_byteAt(i) != first) continue;
      var j = 1;
      while (j < targetLength && _byteAt(i + j) == other._byteAt(j)) {
        j++;
      }
      if (j == targetLength) return i;
    }
    return -1;
  }

  /// Returns the index of the last occurrence of [target] at or before
  /// [fromIndex], or `-1`.
  ///
  /// [target] may be a single byte, a [ByteString], or a list of bytes.
  int lastIndexOf(Object target, [int? fromIndex]) {
    if (target is int) {
      final byte = target % 256;
      var start = fromIndex ?? length - 1;
      if (start >= length) start = length - 1;
      for (var i = start; i >= 0; i--) {
        if (_byteAt(i) == byte) return i;
      }
      return -1;
    }
    final other = _coerceBytes(target, 'target');
    final targetLength = other.length;
    if (targetLength == 0) {
      final start = fromIndex ?? length;
      if (start < 0) return -1;
      return start > length ? length : start;
    }
    var start = fromIndex ?? length - targetLength;
    if (start > length - targetLength) start = length - targetLength;
    for (var i = start; i >= 0; i--) {
      var j = 0;
      while (j < targetLength && _byteAt(i + j) == other._byteAt(j)) {
        j++;
      }
      if (j == targetLength) return i;
    }
    return -1;
  }

  /// Whether [byteCount] bytes starting at [offset] equal [other] starting at
  /// [otherOffset].
  ///
  /// [other] may be a [ByteString] or a list of bytes. When [byteCount] is
  /// omitted, the bytes from [otherOffset] to the end of [other] are compared.
  /// Returns `false` for out-of-range arguments.
  bool rangeEquals(
    int offset,
    Object other, [
    int otherOffset = 0,
    int? byteCount,
  ]) {
    final bytes = _coerceBytes(other, 'other');
    final count = byteCount ?? bytes.length - otherOffset;
    if (offset < 0 || otherOffset < 0 || count < 0) return false;
    if (offset > length - count || otherOffset > bytes.length - count) {
      return false;
    }
    for (var i = 0; i < count; i++) {
      if (_byteAt(offset + i) != bytes._byteAt(otherOffset + i)) return false;
    }
    return true;
  }

  /// Copies bytes from this string into [target].
  ///
  /// Copies [byteCount] bytes starting at [offset] into [target] starting at
  /// [targetOffset]. When [byteCount] is omitted, all bytes from [offset] to
  /// the end are copied.
  void copyInto(
    Uint8List target, {
    int offset = 0,
    int targetOffset = 0,
    int? byteCount,
  }) {
    final count = byteCount ?? length - offset;
    RangeError.checkValidRange(offset, offset + count, length);
    RangeError.checkValidRange(
        targetOffset, targetOffset + count, target.length);
    _copyRange(target, targetOffset, offset, offset + count);
  }

  /// Returns whether this string equals [other].
  ///
  /// When [constantTime] is `true`, all bytes are compared in constant time
  /// with respect to their contents (the lengths are still compared first).
  bool equals(ByteString other, {bool constantTime = false}) {
    if (!constantTime) return this == other;
    if (length != other.length) return false;
    var difference = 0;
    for (var i = 0; i < length; i++) {
      difference |= _byteAt(i) ^ other._byteAt(i);
    }
    return difference == 0;
  }

  /// Returns a copy with ASCII letters converted to lowercase.
  ByteString toAsciiLowercase() {
    Uint8List? result;
    var offset = 0;
    _forEachChunk((data, start, end) {
      for (var i = start; i < end; i++) {
        final byte = data[i];
        if (byte >= 0x41 && byte <= 0x5A) {
          result ??= toBytes();
          result![offset + (i - start)] = byte + 0x20;
        }
      }
      offset += end - start;
    });
    return result == null ? this : ByteString._(result!);
  }

  /// Returns a copy with ASCII letters converted to uppercase.
  ByteString toAsciiUppercase() {
    Uint8List? result;
    var offset = 0;
    _forEachChunk((data, start, end) {
      for (var i = start; i < end; i++) {
        final byte = data[i];
        if (byte >= 0x61 && byte <= 0x7A) {
          result ??= toBytes();
          result![offset + (i - start)] = byte - 0x20;
        }
      }
      offset += end - start;
    });
    return result == null ? this : ByteString._(result!);
  }

  /// Returns this data as lowercase hexadecimal.
  String hex() {
    final result = Uint8List(length * 2);
    var out = 0;
    _forEachChunk((data, start, end) {
      for (var i = start; i < end; i++) {
        final byte = data[i];
        result[out++] = _hexDigits.codeUnitAt(byte >> 4);
        result[out++] = _hexDigits.codeUnitAt(byte & 0x0F);
      }
    });
    return String.fromCharCodes(result);
  }

  /// Returns standard Base64 text.
  ///
  /// Padding is included unless [includePadding] is `false`.
  String base64({bool includePadding = true}) {
    final encoded = convert.base64.encode(toBytes());
    return includePadding ? encoded : encoded.replaceAll('=', '');
  }

  /// Returns URL-safe Base64 text.
  ///
  /// Padding is included unless [includePadding] is `false`.
  String base64Url({bool includePadding = true}) {
    final encoded = convert.base64Url.encode(toBytes());
    return includePadding ? encoded : encoded.replaceAll('=', '');
  }

  /// Returns URL-safe Base64 text without padding.
  String base64UrlNoPadding() => base64Url(includePadding: false);

  /// Decodes these bytes as UTF-8, replacing each malformed sequence with
  /// U+FFFD.
  String utf8() {
    if (isEmpty) return '';
    final buffer = StringBuffer();
    var index = 0;
    while (index < length) {
      final b0 = _byteAt(index);
      if (b0 & 0x80 == 0) {
        buffer.writeCharCode(b0);
        index++;
        continue;
      }
      final int initial;
      final int byteCount;
      final int minimum;
      if (b0 & 0xE0 == 0xC0) {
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
        buffer.writeCharCode(0xFFFD);
        index++;
        continue;
      }
      var codePoint = initial;
      var invalid = false;
      for (var i = 1; i < byteCount; i++) {
        if (index + i >= length) {
          buffer.writeCharCode(0xFFFD);
          index = length;
          invalid = true;
          break;
        }
        final byte = _byteAt(index + i);
        if (byte & 0xC0 != 0x80) {
          buffer.writeCharCode(0xFFFD);
          index += i;
          invalid = true;
          break;
        }
        codePoint = (codePoint << 6) | (byte & 0x3F);
      }
      if (invalid) continue;
      index += byteCount;
      if (codePoint < minimum ||
          codePoint > 0x10FFFF ||
          (codePoint >= 0xD800 && codePoint <= 0xDFFF)) {
        buffer.writeCharCode(0xFFFD);
      } else {
        buffer.writeCharCode(codePoint);
      }
    }
    return buffer.toString();
  }

  /// Decodes these bytes using [encoding].
  String string(convert.Encoding encoding) => encoding.decode(toBytes());

  /// Returns the MD5 hash of these bytes.
  ///
  /// MD5 is cryptographically broken and should only be used for compatibility.
  ByteString md5() => _hashWith(HashFunction.md5);

  /// Returns the SHA-1 hash of these bytes.
  ///
  /// SHA-1 is cryptographically broken and should only be used for
  /// compatibility.
  ByteString sha1() => _hashWith(HashFunction.sha1);

  /// Returns the SHA-256 hash of these bytes.
  ByteString sha256() => _hashWith(HashFunction.sha256);

  /// Returns the SHA-512 hash of these bytes.
  ByteString sha512() => _hashWith(HashFunction.sha512);

  /// Returns the HMAC-SHA-1 of these bytes using [key].
  ByteString hmacSha1(ByteString key) => _hashWith(HashFunction.hmacSha1(key));

  /// Returns the HMAC-SHA-256 of these bytes using [key].
  ByteString hmacSha256(ByteString key) =>
      _hashWith(HashFunction.hmacSha256(key));

  /// Returns the HMAC-SHA-512 of these bytes using [key].
  ByteString hmacSha512(ByteString key) =>
      _hashWith(HashFunction.hmacSha512(key));

  ByteString _hashWith(HashFunction function) {
    final accumulator = function._start();
    _forEachChunk((data, start, end) => accumulator.addSlice(data, start, end));
    return accumulator.close();
  }

  void _writeToBuffer(Buffer sink, int offset, int byteCount) {
    RangeError.checkValidRange(offset, offset + byteCount, length);
    if (byteCount == 0) return;
    var logical = 0;
    _forEachChunk((data, start, end) {
      final chunkLength = end - start;
      final chunkEnd = logical + chunkLength;
      if (chunkEnd > offset && logical < offset + byteCount) {
        final from = _max(offset, logical);
        final to = _min(offset + byteCount, chunkEnd);
        final dataStart = start + (from - logical);
        final dataEnd = start + (to - logical);
        sink._writeBytes(data, dataStart, dataEnd);
      }
      logical = chunkEnd;
    });
  }

  @override
  int compareTo(ByteString other) {
    final commonLength = _min(length, other.length);
    for (var i = 0; i < commonLength; i++) {
      final a = _byteAt(i);
      final b = other._byteAt(i);
      if (a != b) return a - b;
    }
    return length - other.length;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ByteString) return false;
    if (length != other.length) return false;
    for (var i = 0; i < length; i++) {
      if (_byteAt(i) != other._byteAt(i)) return false;
    }
    return true;
  }

  @override
  int get hashCode => _hashCode ??= _computeHashCode();

  int _computeHashCode() {
    var hash = 1;
    _forEachChunk((data, start, end) {
      for (var i = start; i < end; i++) {
        hash = (31 * hash + data[i]) & 0x3FFFFFFF;
      }
    });
    return hash;
  }

  @override
  String toString() => _debugString(this, length);
}

final class _ByteStringIterator implements Iterator<int> {
  _ByteStringIterator(this._bytes);

  final ByteString _bytes;
  int _index = -1;
  int _current = 0;
  bool _hasCurrent = false;

  @override
  bool moveNext() {
    final next = _index + 1;
    if (next >= _bytes.length) {
      _index = _bytes.length;
      _hasCurrent = false;
      return false;
    }
    _index = next;
    _current = _bytes._byteAt(next);
    _hasCurrent = true;
    return true;
  }

  @override
  int get current {
    if (!_hasCurrent) throw StateError('No element');
    return _current;
  }
}
