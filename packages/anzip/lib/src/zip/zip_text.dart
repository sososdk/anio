part of '../../anzip.dart';

const List<int> _cp437High = <int>[
  0x00C7,
  0x00FC,
  0x00E9,
  0x00E2,
  0x00E4,
  0x00E0,
  0x00E5,
  0x00E7,
  0x00EA,
  0x00EB,
  0x00E8,
  0x00EF,
  0x00EE,
  0x00EC,
  0x00C4,
  0x00C5,
  0x00C9,
  0x00E6,
  0x00C6,
  0x00F4,
  0x00F6,
  0x00F2,
  0x00FB,
  0x00F9,
  0x00FF,
  0x00D6,
  0x00DC,
  0x00A2,
  0x00A3,
  0x00A5,
  0x20A7,
  0x0192,
  0x00E1,
  0x00ED,
  0x00F3,
  0x00FA,
  0x00F1,
  0x00D1,
  0x00AA,
  0x00BA,
  0x00BF,
  0x2310,
  0x00AC,
  0x00BD,
  0x00BC,
  0x00A1,
  0x00AB,
  0x00BB,
  0x2591,
  0x2592,
  0x2593,
  0x2502,
  0x2524,
  0x2561,
  0x2562,
  0x2556,
  0x2555,
  0x2563,
  0x2551,
  0x2557,
  0x255D,
  0x255C,
  0x255B,
  0x2510,
  0x2514,
  0x2534,
  0x252C,
  0x251C,
  0x2500,
  0x253C,
  0x255E,
  0x255F,
  0x255A,
  0x2554,
  0x2569,
  0x2566,
  0x2560,
  0x2550,
  0x256C,
  0x2567,
  0x2568,
  0x2564,
  0x2565,
  0x2559,
  0x2558,
  0x2552,
  0x2553,
  0x256B,
  0x256A,
  0x2518,
  0x250C,
  0x2588,
  0x2584,
  0x258C,
  0x2590,
  0x2580,
  0x03B1,
  0x00DF,
  0x0393,
  0x03C0,
  0x03A3,
  0x03C3,
  0x00B5,
  0x03C4,
  0x03A6,
  0x0398,
  0x03A9,
  0x03B4,
  0x221E,
  0x03C6,
  0x03B5,
  0x2229,
  0x2261,
  0x00B1,
  0x2265,
  0x2264,
  0x2320,
  0x2321,
  0x00F7,
  0x2248,
  0x00B0,
  0x2219,
  0x00B7,
  0x221A,
  0x207F,
  0x00B2,
  0x25A0,
  0x00A0,
];

final class _EncodedName {
  const _EncodedName(this.nameBytes, this.commentBytes, this.flags);

  final Uint8List nameBytes;
  final Uint8List commentBytes;
  final int flags;
}

String _decodeCp437(Uint8List bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    if (byte < 0x80) {
      buffer.writeCharCode(byte);
    } else {
      buffer.writeCharCode(_cp437High[byte - 0x80]);
    }
  }
  return buffer.toString();
}

String _decodeEntryText(Uint8List bytes, int flags, String field) {
  if ((flags & _flagUtf8) != 0) {
    try {
      return utf8.decode(bytes);
    } on FormatException catch (error) {
      throw ZipException('Invalid UTF-8 in $field', cause: error);
    }
  }
  return _decodeCp437(bytes);
}

String? _decodeArchiveComment(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return _decodeCp437(bytes);
  }
}

_EncodedName _encodeEntryNameAndComment(String name, String? comment) {
  if (name.isEmpty) {
    throw ArgumentError.value(name, 'name', 'must not be empty');
  }
  final nameBytes = utf8.encode(name);
  final commentBytes = comment == null ? Uint8List(0) : utf8.encode(comment);
  if (nameBytes.isEmpty || nameBytes.length > 0xFFFF) {
    throw ArgumentError.value(
      name,
      'name',
      'encoded name must be between 1 and 65535 bytes',
    );
  }
  if (commentBytes.length > 0xFFFF) {
    throw ArgumentError.value(
      comment,
      'comment',
      'encoded comment must not exceed 65535 bytes',
    );
  }
  var needsUtf8 = false;
  for (final byte in nameBytes) {
    if (byte > 0x7F) {
      needsUtf8 = true;
      break;
    }
  }
  if (!needsUtf8) {
    for (final byte in commentBytes) {
      if (byte > 0x7F) {
        needsUtf8 = true;
        break;
      }
    }
  }
  return _EncodedName(
    Uint8List.fromList(nameBytes),
    Uint8List.fromList(commentBytes),
    needsUtf8 ? _flagUtf8 : 0,
  );
}

Uint8List _encodeArchiveComment(String? comment) {
  if (comment == null || comment.isEmpty) return Uint8List(0);
  final bytes = Uint8List.fromList(utf8.encode(comment));
  if (bytes.length > 0xFFFF) {
    throw ArgumentError.value(
      comment,
      'comment',
      'encoded archive comment must not exceed 65535 bytes',
    );
  }
  return bytes;
}

/// Validates and normalizes an entry name into a safe relative ZIP path.
///
/// Both `/` and `\` are treated as separators and normalized to `/`. Empty
/// segments and `.` segments are collapsed, and a trailing separator on a
/// directory-style name is preserved as `/`.
///
/// Throws [ZipException] (with `entryName` set to [name]) if [name] is empty or
/// contains NUL, starts with `/` or `\` (absolute/UNC), has a Windows drive
/// prefix (an ASCII letter followed by `:`) at the start or after `./`
/// normalization, contains any `..` segment (even if normalization would stay
/// inside the root), or is empty after normalization (such as `.` or `./`).
/// This function validates paths only; it does not check Windows reserved
/// device names or symlink target strings.
String normalizeZipEntryPath(String name) {
  if (name.isEmpty) {
    throw ZipException('ZIP entry path is empty', entryName: name);
  }
  if (name.contains('\x00')) {
    throw ZipException('ZIP entry path contains a NUL byte', entryName: name);
  }
  final first = name.codeUnitAt(0);
  if (first == 0x2F || first == 0x5C) {
    throw ZipException('ZIP entry path must be relative', entryName: name);
  }
  if (name.length >= 2 &&
      _isAsciiLetter(name.codeUnitAt(0)) &&
      name.codeUnitAt(1) == 0x3A) {
    throw ZipException(
      'ZIP entry path must not start with a drive prefix',
      entryName: name,
    );
  }

  final hasTrailingSeparator = name.endsWith('/') || name.endsWith('\\');
  final segments = <String>[];
  var start = 0;
  for (var i = 0; i <= name.length; i++) {
    final isEnd = i == name.length;
    final isSeparator =
        !isEnd && (name.codeUnitAt(i) == 0x2F || name.codeUnitAt(i) == 0x5C);
    if (!isEnd && !isSeparator) continue;
    final segment = name.substring(start, i);
    if (segment == '..') {
      throw ZipException(
        'ZIP entry path must not contain ".." segments',
        entryName: name,
      );
    }
    if (segment.isNotEmpty && segment != '.') {
      segments.add(segment);
    }
    start = i + 1;
  }
  if (segments.isEmpty) {
    throw ZipException(
      'ZIP entry path is empty after normalization',
      entryName: name,
    );
  }
  final firstSegment = segments.first;
  if (firstSegment.length >= 2 &&
      _isAsciiLetter(firstSegment.codeUnitAt(0)) &&
      firstSegment.codeUnitAt(1) == 0x3A) {
    throw ZipException(
      'ZIP entry path must not start with a drive prefix',
      entryName: name,
    );
  }
  return '${segments.join('/')}${hasTrailingSeparator ? '/' : ''}';
}

bool _isAsciiLetter(int codeUnit) =>
    (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
    (codeUnit >= 0x61 && codeUnit <= 0x7A);

int _encodeDosDateTime(DateTime time) {
  final year = time.year;
  if (year < 1980 || year > 2107) {
    throw ArgumentError.value(
      time,
      'lastModified',
      'year must be between 1980 and 2107',
    );
  }
  final dosTime = (time.hour << 11) | (time.minute << 5) | (time.second ~/ 2);
  final dosDate = ((year - 1980) << 9) | (time.month << 5) | time.day;
  return ((dosDate & 0xFFFF) << 16) | (dosTime & 0xFFFF);
}

DateTime? _decodeDosDateTime(int value) {
  final dosDate = (value >>> 16) & 0xFFFF;
  final dosTime = value & 0xFFFF;
  if (dosDate == 0) return null;
  final year = 1980 + ((dosDate >>> 9) & 0x7F);
  final month = (dosDate >>> 5) & 0x0F;
  final day = dosDate & 0x1F;
  final hour = (dosTime >>> 11) & 0x1F;
  final minute = (dosTime >>> 5) & 0x3F;
  final second = (dosTime & 0x1F) * 2;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  final daysInMonth = switch (month) {
    2 => (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28,
    4 || 6 || 9 || 11 => 30,
    _ => 31,
  };
  if (day > daysInMonth) return null;
  if (hour > 23 || minute > 59 || second > 59) return null;
  return DateTime(year, month, day, hour, minute, second);
}

void _validateExtra(Uint8List extra) {
  var offset = 0;
  while (offset < extra.length) {
    if (offset + 4 > extra.length) {
      throw ArgumentError('extra must contain complete extra-field records');
    }
    final id = _readUint16(extra, offset);
    final size = _readUint16(extra, offset + 2);
    if (offset + 4 + size > extra.length) {
      throw ArgumentError('extra field exceeds the extra buffer');
    }
    if (id == 0x0001) {
      throw ArgumentError('extra must not contain a ZIP64 (0x0001) record');
    }
    offset += 4 + size;
  }
}
