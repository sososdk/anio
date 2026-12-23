part of '../../anzip.dart';

Future<Uint8List> _readExact(
  ZipRandomAccess input,
  int offset,
  int length,
) async {
  if (length == 0) return Uint8List(0);
  final data = await input.read(offset, length);
  if (data.length != length) {
    throw ZipException(
      'Random access input returned ${data.length} bytes, expected $length',
      offset: offset,
    );
  }
  return data;
}

/// Reads a ZIP archive from a random-access byte input or an in-memory buffer.
///
/// The reader owns the [ZipRandomAccess] passed to [open] and closes it when
/// [close] is called or when parsing fails.
final class ZipReader with CloseGuard {
  ZipReader._({
    required this._input,
    required this._ownerToken,
    required this._entries,
    required this._comment,
    required this._isZip64,
    required this._archiveLength,
  }) {
    for (final entry in _entries) {
      _entryByName.putIfAbsent(entry.name, () => entry);
    }
  }

  final ZipRandomAccess _input;
  final Object _ownerToken;
  final List<ZipEntry> _entries;
  final Map<String, ZipEntry> _entryByName = <String, ZipEntry>{};
  final String? _comment;
  final bool _isZip64;
  final int _archiveLength;

  /// Opens and parses the ZIP archive stored in [input].
  ///
  /// On success the returned reader owns [input]. On failure, [input] is
  /// closed before the error is rethrown.
  static Future<ZipReader> open(ZipRandomAccess input) async {
    final ownerToken = Object();
    try {
      final archiveLength = await input.length();
      if (archiveLength < 22) {
        throw ZipException('End of central directory not found');
      }
      final tailLength = archiveLength < 22 + _maxUint16
          ? archiveLength
          : 22 + _maxUint16;
      final tailStart = archiveLength - tailLength;
      final tail = await _readExact(input, tailStart, tailLength);
      final eocdIndex = _findEndOfCentralDirectory(tail);
      if (eocdIndex < 0) {
        throw ZipException('End of central directory not found');
      }
      final eocdAbsolute = tailStart + eocdIndex;
      final eocd = _parseEocd(tail, eocdIndex);
      var isZip64 = false;
      var entryCount = eocd.totalEntries;
      var centralDirectoryOffset = eocd.centralDirectoryOffset;
      var centralDirectorySize = eocd.centralDirectorySize;
      var centralDirectoryLimit = eocdAbsolute;
      if (eocd.needsZip64) {
        isZip64 = true;
        final locatorOffset = eocdAbsolute - 20;
        if (locatorOffset < 0) {
          throw ZipException('Missing ZIP64 end of central directory locator');
        }
        final locator = await _readExact(input, locatorOffset, 20);
        final zip64Offset = _parseZip64Locator(locator, 0);
        if (zip64Offset < 0 || zip64Offset + 56 > locatorOffset) {
          throw ZipException('Invalid ZIP64 end of central directory offset');
        }
        final zip64Data = await _readExact(input, zip64Offset, 56);
        final zip64 = _parseZip64Eocd(zip64Data);
        final recordSize = _readUint64(zip64Data, 4);
        if (zip64Offset + 12 + recordSize > locatorOffset) {
          throw ZipException(
            'ZIP64 end of central directory record overlaps its locator',
          );
        }
        entryCount = zip64.totalEntries;
        centralDirectoryOffset = zip64.centralDirectoryOffset;
        centralDirectorySize = zip64.centralDirectorySize;
        centralDirectoryLimit = zip64Offset;
      } else {
        if (eocd.diskNumber != 0 ||
            eocd.centralDirectoryDisk != 0 ||
            eocd.entriesOnDisk != eocd.totalEntries) {
          throw ZipException('Multi-disk ZIP archives are not supported');
        }
      }
      if (centralDirectoryOffset < 0 ||
          centralDirectorySize < 0 ||
          centralDirectoryOffset + centralDirectorySize >
              centralDirectoryLimit) {
        throw ZipException('Central directory is outside the archive');
      }
      final centralData = centralDirectorySize == 0
          ? Uint8List(0)
          : await _readExact(
              input,
              centralDirectoryOffset,
              centralDirectorySize,
            );
      final entries = _parseCentralDirectoryEntries(
        data: centralData,
        entryCount: entryCount,
        owner: ownerToken,
      );
      return ZipReader._(
        input: input,
        ownerToken: ownerToken,
        entries: entries,
        comment: _decodeArchiveComment(eocd.comment),
        isZip64: isZip64,
        archiveLength: archiveLength,
      );
    } catch (error, stackTrace) {
      try {
        await input.close();
      } catch (_) {
        // Preserve the original parse error.
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  /// Parses a ZIP archive from an in-memory [bytes] buffer synchronously.
  ///
  /// The reader retains [bytes] without copying; callers must not modify the
  /// buffer while the reader is in use.
  static ZipReader decodeBytes(Uint8List bytes) {
    final ownerToken = Object();
    final archiveLength = bytes.length;
    if (archiveLength < 22) {
      throw ZipException('End of central directory not found');
    }
    final eocdIndex = _findEndOfCentralDirectory(bytes);
    if (eocdIndex < 0) {
      throw ZipException('End of central directory not found');
    }
    final eocd = _parseEocd(bytes, eocdIndex);
    var isZip64 = false;
    var entryCount = eocd.totalEntries;
    var centralDirectoryOffset = eocd.centralDirectoryOffset;
    var centralDirectorySize = eocd.centralDirectorySize;
    var centralDirectoryLimit = eocdIndex;
    if (eocd.needsZip64) {
      isZip64 = true;
      final locatorOffset = eocdIndex - 20;
      if (locatorOffset < 0) {
        throw ZipException('Missing ZIP64 end of central directory locator');
      }
      final zip64Offset = _parseZip64Locator(bytes, locatorOffset);
      if (zip64Offset < 0 || zip64Offset + 56 > locatorOffset) {
        throw ZipException('Invalid ZIP64 end of central directory offset');
      }
      final zip64Data = Uint8List.sublistView(
        bytes,
        zip64Offset,
        zip64Offset + 56,
      );
      final zip64 = _parseZip64Eocd(zip64Data);
      final recordSize = _readUint64(zip64Data, 4);
      if (zip64Offset + 12 + recordSize > locatorOffset) {
        throw ZipException(
          'ZIP64 end of central directory record overlaps its locator',
        );
      }
      entryCount = zip64.totalEntries;
      centralDirectoryOffset = zip64.centralDirectoryOffset;
      centralDirectorySize = zip64.centralDirectorySize;
      centralDirectoryLimit = zip64Offset;
    } else {
      if (eocd.diskNumber != 0 ||
          eocd.centralDirectoryDisk != 0 ||
          eocd.entriesOnDisk != eocd.totalEntries) {
        throw ZipException('Multi-disk ZIP archives are not supported');
      }
    }
    if (centralDirectoryOffset < 0 ||
        centralDirectorySize < 0 ||
        centralDirectoryOffset + centralDirectorySize > centralDirectoryLimit) {
      throw ZipException('Central directory is outside the archive');
    }
    final centralData = centralDirectorySize == 0
        ? Uint8List(0)
        : Uint8List.sublistView(
            bytes,
            centralDirectoryOffset,
            centralDirectoryOffset + centralDirectorySize,
          );
    final entries = _parseCentralDirectoryEntries(
      data: centralData,
      entryCount: entryCount,
      owner: ownerToken,
    );
    return ZipReader._(
      input: ZipRandomAccess.fromBytes(bytes),
      ownerToken: ownerToken,
      entries: entries,
      comment: _decodeArchiveComment(eocd.comment),
      isZip64: isZip64,
      archiveLength: archiveLength,
    );
  }

  /// The entries in central-directory order.
  ///
  /// Duplicate names are preserved; use [entry] to find the first entry with a
  /// given name.
  List<ZipEntry> get entries => _entries;

  /// The archive comment, or `null` when the archive has no comment.
  ///
  /// The comment is decoded as UTF-8 when the bytes are valid UTF-8, and as
  /// CP437 otherwise.
  String? get comment => _comment;

  /// Whether the archive uses the ZIP64 end-of-central-directory records.
  bool get isZip64 => _isZip64;

  void _checkEntryOwner(ZipEntry entry) {
    if (!identical(entry._owner, _ownerToken)) {
      throw ArgumentError.value(
        entry,
        'entry',
        'does not belong to this reader',
      );
    }
  }

  /// Returns the first entry named [name], or `null` when absent.
  ZipEntry? entry(String name) => _entryByName[name];

  /// Opens a streaming decompression source for [entry].
  ///
  /// Throws [ZipException] when the entry is encrypted, is a directory, uses
  /// an unsupported compression method, or has an invalid local header.
  Future<ZipEntrySource> openRead(ZipEntry entry) async {
    checkOpen();
    _checkEntryOwner(entry);
    if (entry.isEncrypted) {
      throw ZipException(
        'Encrypted entries are not supported',
        entryName: entry.name,
        offset: entry.localHeaderOffset,
      );
    }
    if (entry.isDirectory) {
      throw ZipException(
        'Cannot read a directory entry',
        entryName: entry.name,
        offset: entry.localHeaderOffset,
      );
    }
    final compression = entry.compression;
    if (compression == null) {
      throw ZipException(
        'Unsupported compression method ${entry.compressionMethod}',
        entryName: entry.name,
        offset: entry.localHeaderOffset,
      );
    }
    if (compression == ZipCompression.store &&
        entry.compressedSize != entry.uncompressedSize) {
      throw ZipException(
        'Stored entry has mismatched compressed and uncompressed sizes',
        entryName: entry.name,
        offset: entry.localHeaderOffset,
      );
    }
    final localOffset = entry.localHeaderOffset;
    if (localOffset < 0 || localOffset + 30 > _archiveLength) {
      throw ZipException(
        'Local file header is outside the archive',
        entryName: entry.name,
        offset: localOffset,
      );
    }
    final localHeader = await _readExact(_input, localOffset, 30);
    if (_readUint32(localHeader, 0) != _signatureLocalHeader) {
      throw ZipException(
        'Invalid local file header signature',
        entryName: entry.name,
        offset: localOffset,
      );
    }
    final localFlags = _readUint16(localHeader, 6);
    final localMethod = _readUint16(localHeader, 8);
    final nameLength = _readUint16(localHeader, 26);
    final extraLength = _readUint16(localHeader, 28);
    if (localMethod != entry.compressionMethod) {
      throw ZipException(
        'Local header compression method does not match central directory',
        entryName: entry.name,
        offset: localOffset,
      );
    }
    if ((localFlags & _flagEncrypted) != 0 ||
        (localFlags & _flagStrongEncryption) != 0) {
      throw ZipException(
        'Encrypted entries are not supported',
        entryName: entry.name,
        offset: localOffset,
      );
    }
    if ((localFlags & _flagDataDescriptor) !=
        (entry.flags & _flagDataDescriptor)) {
      throw ZipException(
        'Local header flags do not match central directory',
        entryName: entry.name,
        offset: localOffset,
      );
    }
    final dataOffset = localOffset + 30 + nameLength + extraLength;
    if (dataOffset < 0 || dataOffset + entry.compressedSize > _archiveLength) {
      throw ZipException(
        'Entry data is outside the archive',
        entryName: entry.name,
        offset: dataOffset,
      );
    }
    if (nameLength > 0) {
      final localName = await _readExact(_input, localOffset + 30, nameLength);
      if (!_bytesEqual(localName, entry._rawNameBytes)) {
        throw ZipException(
          'Local file header name does not match central directory',
          entryName: entry.name,
          offset: localOffset,
        );
      }
    } else if (entry._rawNameBytes.isNotEmpty) {
      throw ZipException(
        'Local file header name is empty',
        entryName: entry.name,
        offset: localOffset,
      );
    }
    return ZipEntrySource._(
      reader: this,
      input: _input,
      entry: entry,
      dataOffset: dataOffset,
      compression: compression,
    );
  }

  /// Reads and verifies all bytes of [entry].
  ///
  /// This allocates the full uncompressed entry in memory. Prefer [openRead]
  /// for large entries.
  Future<Uint8List> readBytes(ZipEntry entry) async {
    final source = await openRead(entry);
    try {
      final buffer = Buffer();
      while (true) {
        final count = await source.read(buffer, 65536);
        if (count == -1) break;
        if (count == 0) throw StateError('Source returned 0 bytes');
      }
      return buffer.readByteArray();
    } finally {
      await source.close();
    }
  }

  /// Closes this reader and its underlying random-access input.
  Future<void> close() => closeOnce(_input.close);
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
