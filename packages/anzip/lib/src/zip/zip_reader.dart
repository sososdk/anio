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

/// Reads a single-disk or multi-disk ZIP archive from random-access inputs.
///
/// [open] and [decodeBytes] parse single-disk archives. For multi-disk archives
/// use [openParts], passing one [ZipRandomAccess] per disk in disk-number order.
/// The reader owns its input or parts and closes them when [close] is called or
/// when parsing fails.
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

  /// Opens and parses a single-disk ZIP archive stored in [input].
  ///
  /// Multi-disk archives are rejected; use [openParts] for them. On success the
  /// returned reader owns [input]. On failure, [input] is closed before the
  /// error is rethrown.
  static Future<ZipReader> open(ZipRandomAccess input) =>
      _openRandomAccess(input);

  /// Opens and parses a multi-disk ZIP archive from ordered [parts].
  ///
  /// [parts] must be ordered by disk number, starting with disk 0; the last
  /// part is normally the `.zip` file containing the end of central directory.
  /// The list must not be empty and every part must be non-empty. Once this
  /// method is called with a non-empty list, all parts are owned by the reader:
  /// [close] closes every part, and parsing failures close every part before
  /// rethrowing the original error.
  ///
  /// This reader is read-only. Split-archive writing and in-place multi-disk
  /// updates are not supported. For multi-disk readers, [ZipEntry.localHeaderOffset] is an offset in the concatenated
  /// logical byte stream of all parts.
  static Future<ZipReader> openParts(List<ZipRandomAccess> parts) async {
    if (parts.isEmpty) {
      throw ArgumentError.value(parts, 'parts', 'must not be empty');
    }
    final composite = await _MultiPartZipRandomAccess.create(parts);
    return _openRandomAccess(
      composite,
      partStarts: composite.partStarts,
      partLengths: composite.partLengths,
    );
  }

  static Future<ZipReader> _openRandomAccess(
    ZipRandomAccess input, {
    List<int>? partStarts,
    List<int>? partLengths,
  }) async {
    final ownerToken = Object();
    final isMultiPart = partStarts != null;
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
      var centralDirectoryDisk = eocd.centralDirectoryDisk;
      var centralDirectoryOffsetInDisk = eocd.centralDirectoryOffset;
      var centralDirectorySize = eocd.centralDirectorySize;
      var centralDirectoryLimit = eocdAbsolute;

      if (isMultiPart) {
        final starts = partStarts;
        final lengths = partLengths!;
        if (starts.isEmpty || lengths.isEmpty) {
          throw StateError('Missing multi-part layout');
        }
        final lastDisk = starts.length - 1;
        if (eocdAbsolute < starts[lastDisk]) {
          throw ZipException(
            'End of central directory is not on the last disk',
            offset: eocdAbsolute,
          );
        }

        if (eocd.needsZip64) {
          isZip64 = true;
          final locatorOffsetGlobal = eocdAbsolute - 20;
          if (locatorOffsetGlobal < starts[lastDisk]) {
            throw ZipException(
              'Missing ZIP64 end of central directory locator',
            );
          }
          final locator = await _readExact(input, locatorOffsetGlobal, 20);
          final locatorInfo = _parseZip64Locator(
            locator,
            0,
            allowMultiDisk: true,
          );
          if (locatorInfo.totalDisks != starts.length) {
            throw ZipException('ZIP64 disk count does not match ZIP parts');
          }
          if (locatorInfo.diskWithZip64 >= starts.length) {
            throw ZipException('ZIP64 locator disk number is out of range');
          }
          final zip64Disk = locatorInfo.diskWithZip64;
          final zip64OffsetGlobal = starts[zip64Disk] + locatorInfo.zip64Offset;
          if (locatorInfo.zip64Offset < 0 ||
              locatorInfo.zip64Offset + 56 > lengths[zip64Disk] ||
              zip64OffsetGlobal + 56 > locatorOffsetGlobal) {
            throw ZipException('Invalid ZIP64 end of central directory offset');
          }
          final zip64Data = await _readExact(input, zip64OffsetGlobal, 56);
          final zip64 = _parseZip64Eocd(zip64Data, allowMultiDisk: true);
          final recordSize = _readUint64(zip64Data, 4);
          if (locatorInfo.zip64Offset + 12 + recordSize > lengths[zip64Disk] ||
              zip64OffsetGlobal + 12 + recordSize > locatorOffsetGlobal) {
            throw ZipException(
              'ZIP64 end of central directory record overlaps its locator',
            );
          }
          if (zip64.diskNumber != locatorInfo.diskWithZip64 ||
              zip64.diskNumber < 0 ||
              zip64.centralDirectoryDisk < 0 ||
              zip64.centralDirectoryDisk >= starts.length) {
            throw ZipException('Invalid ZIP64 disk number');
          }
          if (eocd.diskNumber != _maxUint16 && eocd.diskNumber != lastDisk) {
            throw ZipException('End of central directory disk mismatch');
          }
          if (eocd.centralDirectoryDisk != _maxUint16 &&
              eocd.centralDirectoryDisk != zip64.centralDirectoryDisk) {
            throw ZipException('Central directory disk mismatch');
          }
          if (eocd.entriesOnDisk != _maxUint16 &&
              zip64.diskNumber == lastDisk &&
              eocd.entriesOnDisk != zip64.entriesOnDisk) {
            throw ZipException('Central directory entry count mismatch');
          }
          if (eocd.totalEntries != _maxUint16 &&
              eocd.totalEntries != zip64.totalEntries) {
            throw ZipException('Central directory total entry count mismatch');
          }
          if (eocd.centralDirectorySize != _maxUint32 &&
              eocd.centralDirectorySize != zip64.centralDirectorySize) {
            throw ZipException('Central directory size mismatch');
          }
          if (eocd.centralDirectoryOffset != _maxUint32 &&
              eocd.centralDirectoryOffset != zip64.centralDirectoryOffset) {
            throw ZipException('Central directory offset mismatch');
          }
          entryCount = zip64.totalEntries;
          centralDirectoryDisk = zip64.centralDirectoryDisk;
          centralDirectoryOffsetInDisk = zip64.centralDirectoryOffset;
          centralDirectorySize = zip64.centralDirectorySize;
          centralDirectoryLimit = zip64OffsetGlobal;
        } else {
          if (eocd.diskNumber != lastDisk ||
              eocd.centralDirectoryDisk >= starts.length ||
              eocd.entriesOnDisk > eocd.totalEntries) {
            throw ZipException('Invalid multi-disk end of central directory');
          }
          centralDirectoryDisk = eocd.centralDirectoryDisk;
          centralDirectoryOffsetInDisk = eocd.centralDirectoryOffset;
          centralDirectoryLimit = eocdAbsolute;
        }
      } else {
        if (eocd.needsZip64) {
          isZip64 = true;
          final locatorOffset = eocdAbsolute - 20;
          if (locatorOffset < 0) {
            throw ZipException(
              'Missing ZIP64 end of central directory locator',
            );
          }
          final locator = await _readExact(input, locatorOffset, 20);
          final locatorInfo = _parseZip64Locator(locator, 0);
          final zip64Offset = locatorInfo.zip64Offset;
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
          centralDirectoryDisk = zip64.centralDirectoryDisk;
          centralDirectoryOffsetInDisk = zip64.centralDirectoryOffset;
          centralDirectorySize = zip64.centralDirectorySize;
          centralDirectoryLimit = zip64Offset;
        } else {
          if (eocd.diskNumber != 0 ||
              eocd.centralDirectoryDisk != 0 ||
              eocd.entriesOnDisk != eocd.totalEntries) {
            throw ZipException('Multi-disk ZIP archives are not supported');
          }
        }
      }

      if (centralDirectoryDisk < 0 ||
          (isMultiPart && centralDirectoryDisk >= partStarts.length) ||
          centralDirectoryOffsetInDisk < 0 ||
          centralDirectorySize < 0) {
        throw ZipException('Central directory is outside the archive');
      }
      final diskCount = isMultiPart ? partStarts.length : 1;
      if (centralDirectoryDisk >= diskCount) {
        throw ZipException('Central directory is outside the archive');
      }
      final partStart = isMultiPart ? partStarts[centralDirectoryDisk] : 0;
      if (isMultiPart &&
          (centralDirectoryOffsetInDisk > partLengths![centralDirectoryDisk] ||
              (centralDirectorySize > 0 &&
                  centralDirectoryOffsetInDisk ==
                      partLengths[centralDirectoryDisk]))) {
        throw ZipException('Central directory offset is outside its disk');
      }
      final centralDirectoryOffset = partStart + centralDirectoryOffsetInDisk;
      if (centralDirectoryOffset < 0 ||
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
        partStarts: isMultiPart ? partStarts : null,
        partLengths: isMultiPart ? partLengths : null,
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

  /// Parses a single-disk ZIP archive from an in-memory [bytes] buffer
  /// synchronously. Multi-disk archives are rejected; use [openParts].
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
      final locatorInfo = _parseZip64Locator(bytes, locatorOffset);
      final zip64Offset = locatorInfo.zip64Offset;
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

  /// Validates and returns each entry mapped to its safe, normalized path.
  ///
  /// Each path is normalized with [normalizeZipEntryPath]. In addition, paths
  /// are checked for cross-entry conflicts:
  ///
  /// - duplicate non-directory paths are rejected;
  /// - a file/symlink and directory sharing the same base path are rejected;
  /// - a file or symlink that is an ancestor directory of another entry's path
  ///   is rejected (for example a file `a` with another entry `a/b.txt`).
  ///
  /// Entries with `isDirectory == true` and `isSymlink == false` are treated as
  /// directories (multiple directory entries for the same directory are
  /// allowed and each entry key remains in the returned map). Symbolic links
  /// are treated as non-directory entries. Path comparisons are case-sensitive
  /// and are not Unicode-normalized; Windows reserved device names and symlink
  /// target strings are not checked. This method only reads parsed metadata and
  /// does not modify `name`, `entries`, or reading behavior.
  ///
  /// Throws [ZipException] on unsafe names or conflicts.
  Map<ZipEntry, String> safeEntryPaths() {
    final result = <ZipEntry, String>{};
    final dirByBase = <String, ZipEntry>{};
    final nonDirByBase = <String, ZipEntry>{};
    final descendantByAncestor = <String, ZipEntry>{};

    List<String> ancestorBases(String base) {
      final segments = base.split('/');
      final out = <String>[];
      for (var i = 1; i < segments.length; i++) {
        out.add(segments.sublist(0, i).join('/'));
      }
      return out;
    }

    ZipException conflict(ZipEntry offending, ZipEntry other, String reason) =>
        ZipException(
          'ZIP entry path conflict: "${offending.name}" conflicts with '
          '"${other.name}" ($reason)',
          entryName: offending.name,
        );

    for (final entry in _entries) {
      final normalized = normalizeZipEntryPath(entry.name);
      final isDir = entry.isDirectory && !entry.isSymlink;
      final base = normalized.endsWith('/')
          ? normalized.substring(0, normalized.length - 1)
          : normalized;
      final ancestors = ancestorBases(base);
      final existingDir = dirByBase[base];
      final existingNonDir = nonDirByBase[base];

      if (isDir) {
        if (existingNonDir != null) {
          throw conflict(entry, existingNonDir, 'file/directory collision');
        }
        for (final ancestor in ancestors) {
          final badAncestor = nonDirByBase[ancestor];
          if (badAncestor != null) {
            throw conflict(entry, badAncestor, 'non-directory ancestor');
          }
        }
        dirByBase.putIfAbsent(base, () => entry);
      } else {
        if (existingNonDir != null) {
          throw conflict(entry, existingNonDir, 'duplicate non-directory path');
        }
        if (existingDir != null) {
          throw conflict(entry, existingDir, 'file/directory collision');
        }
        final descendant = descendantByAncestor[base];
        if (descendant != null) {
          throw conflict(entry, descendant, 'non-directory ancestor');
        }
        for (final ancestor in ancestors) {
          final badAncestor = nonDirByBase[ancestor];
          if (badAncestor != null) {
            throw conflict(entry, badAncestor, 'non-directory ancestor');
          }
        }
        nonDirByBase[base] = entry;
      }

      for (final ancestor in ancestors) {
        descendantByAncestor.putIfAbsent(ancestor, () => entry);
      }
      result[entry] = normalized;
    }
    return Map<ZipEntry, String>.unmodifiable(result);
  }

  /// Opens a streaming decompression source for [entry].
  ///
  /// For ZipCrypto or WinZip AES entries, pass the password in [password]
  /// (encoded as UTF-8). The password is checked against the encryption header
  /// or password verifier before returning; AES HMAC authentication is
  /// verified when the source reaches its end. Passing a non-null [password]
  /// for an unencrypted entry ignores it. Passing an empty string is allowed.
  ///
  /// Throws [ZipException] for missing or invalid passwords, unsupported
  /// encryption/compression methods, directories, or invalid headers.
  Future<ZipEntrySource> openRead(ZipEntry entry, {String? password}) async {
    checkOpen();
    _checkEntryOwner(entry);
    if (entry.isDirectory) {
      throw ZipException(
        'Cannot read a directory entry',
        entryName: entry.name,
        offset: entry.localHeaderOffset,
      );
    }

    final encryptionInfo = entry._encryptionInfo;
    if (entry.isEncrypted) {
      if (encryptionInfo == null ||
          encryptionInfo.kind == _ZipEncryptionKind.unsupported) {
        throw ZipException(
          encryptionInfo?.error ?? 'Encrypted entries are not supported',
          entryName: entry.name,
          offset: entry.localHeaderOffset,
        );
      }
      if (password == null) {
        throw ZipException(
          'Password required for encrypted entry',
          entryName: entry.name,
          offset: entry.localHeaderOffset,
        );
      }
    }

    final compression = entry.compression;
    if (compression == null) {
      throw ZipException(
        'Unsupported compression method ${encryptionInfo?.aesCompressionMethod ?? entry.compressionMethod}',
        entryName: entry.name,
        offset: entry.localHeaderOffset,
      );
    }

    var headerOverhead = 0;
    var trailerOverhead = 0;
    var aesSaltLength = 0;
    var aesKeyLength = 0;
    if (entry.isEncrypted) {
      if (encryptionInfo!.kind == _ZipEncryptionKind.zipCrypto) {
        headerOverhead = 12;
      } else {
        aesKeyLength = switch (encryptionInfo.aesStrength) {
          1 => 16,
          2 => 24,
          _ => 32,
        };
        aesSaltLength = aesKeyLength ~/ 2;
        headerOverhead = aesSaltLength + 2;
        trailerOverhead = 10;
      }
    }
    final ciphertextSize =
        entry.compressedSize - headerOverhead - trailerOverhead;
    if (ciphertextSize < 0) {
      throw ZipException(
        'Encrypted entry is truncated',
        entryName: entry.name,
        offset: entry.localHeaderOffset,
      );
    }
    if (compression == ZipCompression.store &&
        ciphertextSize != entry.uncompressedSize) {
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
    final localModTime = _readUint16(localHeader, 10);
    final nameLength = _readUint16(localHeader, 26);
    final extraLength = _readUint16(localHeader, 28);
    if (localMethod != entry.compressionMethod) {
      throw ZipException(
        'Local header compression method does not match central directory',
        entryName: entry.name,
        offset: localOffset,
      );
    }
    const encryptionMask = _flagEncrypted | _flagStrongEncryption;
    if ((localFlags & encryptionMask) != (entry.flags & encryptionMask)) {
      throw ZipException(
        'Local header flags do not match central directory',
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
    if (entry.isEncrypted && entry.compressionMethod == 99) {
      final localExtra = extraLength == 0
          ? Uint8List(0)
          : await _readExact(
              _input,
              localOffset + 30 + nameLength,
              extraLength,
            );
      final localInfo = _parseCentralEncryptionInfo(
        method: localMethod,
        flags: localFlags,
        extra: localExtra,
      );
      if (localInfo == null ||
          localInfo.kind != _ZipEncryptionKind.winZipAes ||
          localInfo.aesVersion != encryptionInfo!.aesVersion ||
          localInfo.aesStrength != encryptionInfo.aesStrength ||
          localInfo.aesCompressionMethod !=
              encryptionInfo.aesCompressionMethod) {
        throw ZipException(
          'Local AES extra field does not match central directory',
          entryName: entry.name,
          offset: localOffset,
        );
      }
    }

    if (!entry.isEncrypted) {
      return ZipEntrySource._(
        reader: this,
        input: _input,
        entry: entry,
        dataOffset: dataOffset,
        compression: compression,
        ciphertextOffset: dataOffset,
        ciphertextSize: ciphertextSize,
        decryptor: null,
      );
    }

    final passwordBytes = utf8.encode(password!);
    _ZipDecryptor? decryptor;
    try {
      var ciphertextOffset = dataOffset;
      if (encryptionInfo!.kind == _ZipEncryptionKind.zipCrypto) {
        final encryptedHeader = await _readExact(_input, dataOffset, 12);
        final zipCrypto = _ZipCryptoDecryptor(passwordBytes);
        decryptor = zipCrypto;
        final plainHeader = zipCrypto.decryptHeader(encryptedHeader);
        final hasDescriptor = (entry.flags & _flagDataDescriptor) != 0;
        final expectedCheck =
            (hasDescriptor ? (localModTime >>> 8) : (entry.crc32 >>> 24)) &
            0xFF;
        if (!_constantTimeEquals(
          Uint8List.fromList(<int>[plainHeader[11]]),
          <int>[expectedCheck],
        )) {
          throw ZipException(
            'Invalid password',
            entryName: entry.name,
            offset: dataOffset,
          );
        }
        ciphertextOffset = dataOffset + 12;
      } else {
        final saltAndVerifier = await _readExact(
          _input,
          dataOffset,
          aesSaltLength + 2,
        );
        final salt = Uint8List.sublistView(saltAndVerifier, 0, aesSaltLength);
        final passwordVerifier = Uint8List.sublistView(
          saltAndVerifier,
          aesSaltLength,
        );
        final derived = _deriveAesMaterial(passwordBytes, salt, aesKeyLength);
        try {
          final derivedVerifier = Uint8List.sublistView(
            derived,
            2 * aesKeyLength,
          );
          if (!_constantTimeEquals(derivedVerifier, passwordVerifier)) {
            throw ZipException(
              'Invalid password',
              entryName: entry.name,
              offset: dataOffset,
            );
          }
          decryptor = _WinZipAesDecryptor.fromDerived(
            derived,
            aesKeyLength,
            verifyCrc: encryptionInfo.aesVersion == 1,
          );
        } finally {
          derived.fillRange(0, derived.length, 0);
        }
        ciphertextOffset = dataOffset + aesSaltLength + 2;
      }

      final activeDecryptor = decryptor;
      decryptor = null; // Ownership transferred to ZipEntrySource.
      return ZipEntrySource._(
        reader: this,
        input: _input,
        entry: entry,
        dataOffset: dataOffset,
        compression: compression,
        ciphertextOffset: ciphertextOffset,
        ciphertextSize: ciphertextSize,
        decryptor: activeDecryptor,
      );
    } finally {
      decryptor?.dispose();
      passwordBytes.fillRange(0, passwordBytes.length, 0);
    }
  }

  /// Reads and verifies all bytes of [entry].
  ///
  /// Pass [password] for encrypted entries. This allocates the full
  /// uncompressed entry in memory. Prefer [openRead] for large entries.
  Future<Uint8List> readBytes(ZipEntry entry, {String? password}) async {
    final source = await openRead(entry, password: password);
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
