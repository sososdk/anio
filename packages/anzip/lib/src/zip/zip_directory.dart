part of '../../anzip.dart';

final class _Eocd {
  const _Eocd({
    required this.diskNumber,
    required this.centralDirectoryDisk,
    required this.entriesOnDisk,
    required this.totalEntries,
    required this.centralDirectorySize,
    required this.centralDirectoryOffset,
    required this.comment,
  });

  final int diskNumber;
  final int centralDirectoryDisk;
  final int entriesOnDisk;
  final int totalEntries;
  final int centralDirectorySize;
  final int centralDirectoryOffset;
  final Uint8List comment;

  bool get needsZip64 =>
      diskNumber == _maxUint16 ||
      centralDirectoryDisk == _maxUint16 ||
      entriesOnDisk == _maxUint16 ||
      totalEntries == _maxUint16 ||
      centralDirectorySize == _maxUint32 ||
      centralDirectoryOffset == _maxUint32;
}

final class _Zip64Eocd {
  const _Zip64Eocd({
    required this.diskNumber,
    required this.centralDirectoryDisk,
    required this.entriesOnDisk,
    required this.totalEntries,
    required this.centralDirectorySize,
    required this.centralDirectoryOffset,
  });

  final int diskNumber;
  final int centralDirectoryDisk;
  final int entriesOnDisk;
  final int totalEntries;
  final int centralDirectorySize;
  final int centralDirectoryOffset;
}

final class _Zip64Locator {
  const _Zip64Locator({
    required this.diskWithZip64,
    required this.zip64Offset,
    required this.totalDisks,
  });

  final int diskWithZip64;
  final int zip64Offset;
  final int totalDisks;
}

int _findEndOfCentralDirectory(Uint8List tail) {
  if (tail.length < 22) return -1;
  final minimum = tail.length - 22 - _maxUint16;
  final start = minimum < 0 ? 0 : minimum;
  for (var index = tail.length - 22; index >= start; index--) {
    if (_readUint32(tail, index) != _signatureEndOfCentralDirectory) continue;
    final commentLength = _readUint16(tail, index + 20);
    if (index + 22 + commentLength == tail.length) return index;
  }
  return -1;
}

_Eocd _parseEocd(Uint8List data, int offset) {
  if (offset < 0 || offset + 22 > data.length) {
    throw ZipException('Truncated end of central directory record');
  }
  if (_readUint32(data, offset) != _signatureEndOfCentralDirectory) {
    throw ZipException('Invalid end of central directory signature');
  }
  final commentLength = _readUint16(data, offset + 20);
  if (offset + 22 + commentLength > data.length) {
    throw ZipException('Truncated archive comment');
  }
  return _Eocd(
    diskNumber: _readUint16(data, offset + 4),
    centralDirectoryDisk: _readUint16(data, offset + 6),
    entriesOnDisk: _readUint16(data, offset + 8),
    totalEntries: _readUint16(data, offset + 10),
    centralDirectorySize: _readUint32(data, offset + 12),
    centralDirectoryOffset: _readUint32(data, offset + 16),
    comment: Uint8List.fromList(
      Uint8List.sublistView(data, offset + 22, offset + 22 + commentLength),
    ),
  );
}

_Zip64Eocd _parseZip64Eocd(Uint8List data, {bool allowMultiDisk = false}) {
  if (data.length < 56) {
    throw ZipException('Truncated ZIP64 end of central directory record');
  }
  if (_readUint32(data, 0) != _signatureZip64EndOfCentralDirectory) {
    throw ZipException('Invalid ZIP64 end of central directory signature');
  }
  final recordSize = _readUint64(data, 4);
  if (recordSize < 44) {
    throw ZipException('Invalid ZIP64 end of central directory size');
  }
  final diskNumber = _readUint32(data, 16);
  final centralDirectoryDisk = _readUint32(data, 20);
  final entriesOnDisk = _readUint64(data, 24);
  final totalEntries = _readUint64(data, 32);
  if (!allowMultiDisk) {
    if (diskNumber != 0 || centralDirectoryDisk != 0) {
      throw ZipException('Multi-disk ZIP archives are not supported');
    }
    if (entriesOnDisk != totalEntries) {
      throw ZipException('Mismatched ZIP64 entry counts');
    }
  } else if (entriesOnDisk > totalEntries) {
    throw ZipException('ZIP64 entries on disk exceed total entries');
  }
  return _Zip64Eocd(
    diskNumber: diskNumber,
    centralDirectoryDisk: centralDirectoryDisk,
    entriesOnDisk: entriesOnDisk,
    totalEntries: totalEntries,
    centralDirectorySize: _readUint64(data, 40),
    centralDirectoryOffset: _readUint64(data, 48),
  );
}

_Zip64Locator _parseZip64Locator(
  Uint8List data,
  int offset, {
  bool allowMultiDisk = false,
}) {
  if (offset < 0 || offset + 20 > data.length) {
    throw ZipException('Truncated ZIP64 end of central directory locator');
  }
  if (_readUint32(data, offset) != _signatureZip64Locator) {
    throw ZipException('Missing ZIP64 end of central directory locator');
  }
  final diskWithZip64 = _readUint32(data, offset + 4);
  final totalDisks = _readUint32(data, offset + 16);
  if (!allowMultiDisk && (diskWithZip64 != 0 || totalDisks != 1)) {
    throw ZipException('Multi-disk ZIP archives are not supported');
  }
  return _Zip64Locator(
    diskWithZip64: diskWithZip64,
    zip64Offset: _readUint64(data, offset + 8),
    totalDisks: totalDisks,
  );
}

List<ZipEntry> _parseCentralDirectoryEntries({
  required Uint8List data,
  required int entryCount,
  required Object owner,
  List<int>? partStarts,
  List<int>? partLengths,
}) {
  if (entryCount < 0) {
    throw ZipException('Invalid entry count');
  }
  if (entryCount > data.length ~/ 46) {
    throw ZipException('Central directory entry count exceeds its size');
  }
  final entries = <ZipEntry>[];
  var offset = 0;
  for (var index = 0; index < entryCount; index++) {
    if (offset + 46 > data.length) {
      throw ZipException('Truncated central directory entry');
    }
    if (_readUint32(data, offset) != _signatureCentralHeader) {
      throw ZipException('Invalid central directory entry signature');
    }
    final versionMadeBy = _readUint16(data, offset + 4);
    final versionNeeded = _readUint16(data, offset + 6);
    final flags = _readUint16(data, offset + 8);
    final method = _readUint16(data, offset + 10);
    final modTime = _readUint16(data, offset + 12);
    final modDate = _readUint16(data, offset + 14);
    final crc32 = _readUint32(data, offset + 16);
    final compressed32 = _readUint32(data, offset + 20);
    final uncompressed32 = _readUint32(data, offset + 24);
    final nameLength = _readUint16(data, offset + 28);
    final extraLength = _readUint16(data, offset + 30);
    final commentLength = _readUint16(data, offset + 32);
    final diskStart16 = _readUint16(data, offset + 34);
    final internalAttributes = _readUint16(data, offset + 36);
    final externalAttributes = _readUint32(data, offset + 38);
    final localOffset32 = _readUint32(data, offset + 42);
    final recordEnd = offset + 46 + nameLength + extraLength + commentLength;
    if (recordEnd > data.length) {
      throw ZipException('Truncated central directory entry fields');
    }
    final nameStart = offset + 46;
    final extraStart = nameStart + nameLength;
    final commentStart = extraStart + extraLength;
    final nameBytes = Uint8List.fromList(
      Uint8List.sublistView(data, nameStart, extraStart),
    );
    final extraBytes = Uint8List.fromList(
      Uint8List.sublistView(data, extraStart, commentStart),
    );
    final commentBytes = Uint8List.fromList(
      Uint8List.sublistView(data, commentStart, recordEnd),
    );
    offset = recordEnd;

    final uncompressedSentinel = uncompressed32 == _maxUint32;
    final compressedSentinel = compressed32 == _maxUint32;
    final offsetSentinel = localOffset32 == _maxUint32;
    final diskSentinel = diskStart16 == _maxUint16;
    int? zip64Uncompressed;
    int? zip64Compressed;
    int? zip64Offset;
    int? zip64Disk;
    var zip64ExtraSeen = false;
    var extraOffset = 0;
    while (extraOffset < extraBytes.length) {
      if (extraOffset + 4 > extraBytes.length) {
        throw ZipException('Truncated extra field in central directory');
      }
      final extraId = _readUint16(extraBytes, extraOffset);
      final extraSize = _readUint16(extraBytes, extraOffset + 2);
      final payloadStart = extraOffset + 4;
      final payloadEnd = payloadStart + extraSize;
      if (payloadEnd > extraBytes.length) {
        throw ZipException('Extra field exceeds central directory entry');
      }
      if (extraId == _zip64ExtraId) {
        zip64ExtraSeen = true;
        var payloadOffset = payloadStart;
        int readNextUint64() {
          if (payloadOffset + 8 > payloadEnd) {
            throw ZipException('Truncated ZIP64 extra field');
          }
          final value = _readUint64(extraBytes, payloadOffset);
          payloadOffset += 8;
          return value;
        }

        if (uncompressedSentinel) zip64Uncompressed = readNextUint64();
        if (compressedSentinel) zip64Compressed = readNextUint64();
        if (offsetSentinel) zip64Offset = readNextUint64();
        if (diskSentinel) {
          if (payloadOffset + 4 > payloadEnd) {
            throw ZipException('Truncated ZIP64 disk number field');
          }
          zip64Disk = _readUint32(extraBytes, payloadOffset);
          payloadOffset += 4;
        }
      }
      extraOffset = payloadEnd;
    }
    if (uncompressedSentinel && zip64Uncompressed == null) {
      throw ZipException('Missing ZIP64 uncompressed size');
    }
    if (compressedSentinel && zip64Compressed == null) {
      throw ZipException('Missing ZIP64 compressed size');
    }
    if (offsetSentinel && zip64Offset == null) {
      throw ZipException('Missing ZIP64 local header offset');
    }
    if (diskSentinel && zip64Disk == null) {
      throw ZipException('Missing ZIP64 disk number');
    }
    final diskStart = zip64Disk ?? diskStart16;
    final rawLocalHeaderOffset = zip64Offset ?? localOffset32;
    var localHeaderOffset = rawLocalHeaderOffset;
    if (partStarts != null) {
      final starts = partStarts;
      if (diskStart < 0 || diskStart >= starts.length) {
        throw ZipException('Entry disk number is outside the archive');
      }
      if (partLengths != null && partLengths[diskStart] >= 0) {
        if (rawLocalHeaderOffset < 0 ||
            rawLocalHeaderOffset >= partLengths[diskStart]) {
          throw ZipException('Local header offset is outside its disk');
        }
      }
      localHeaderOffset = starts[diskStart] + rawLocalHeaderOffset;
    } else if (diskStart != 0) {
      throw ZipException('Multi-disk ZIP archives are not supported');
    }
    final uncompressedSize = zip64Uncompressed ?? uncompressed32;
    final compressedSize = zip64Compressed ?? compressed32;
    final encrypted =
        (flags & (_flagEncrypted | _flagStrongEncryption)) != 0 || method == 99;
    final encryptionInfo = _parseCentralEncryptionInfo(
      method: method,
      flags: flags,
      extra: extraBytes,
    );
    final ZipCompression? compression;
    if (method == 99 &&
        encryptionInfo != null &&
        encryptionInfo.kind == _ZipEncryptionKind.winZipAes) {
      compression = ZipCompression.fromMethod(
        encryptionInfo.aesCompressionMethod!,
      );
    } else {
      compression = ZipCompression.fromMethod(method);
    }
    final name = _decodeEntryText(nameBytes, flags, 'entry name');
    final comment = commentBytes.isEmpty
        ? null
        : _decodeEntryText(commentBytes, flags, 'entry comment');
    final hostSystem = (versionMadeBy >>> 8) & 0xFF;
    final isUnixHost = hostSystem == 3;
    final unixMode = isUnixHost ? (externalAttributes >>> 16) & 0xFFFF : 0;
    final isSymlink = isUnixHost && (unixMode & 0xF000) == 0xA000;
    final isDirectory =
        name.endsWith('/') ||
        (externalAttributes & 0x10) != 0 ||
        (isUnixHost && (unixMode & 0xF000) == 0x4000);
    entries.add(
      ZipEntry._(
        name: name,
        isDirectory: isDirectory,
        isSymlink: isSymlink,
        isEncrypted: encrypted,
        compressionMethod: method,
        compression: compression,
        crc32: crc32,
        compressedSize: compressedSize,
        uncompressedSize: uncompressedSize,
        localHeaderOffset: localHeaderOffset,
        flags: flags,
        versionMadeBy: versionMadeBy,
        versionNeeded: versionNeeded,
        externalAttributes: externalAttributes,
        internalAttributes: internalAttributes,
        lastModified: _decodeDosDateTime((modDate << 16) | modTime),
        comment: comment,
        extra: extraBytes,
        isZip64:
            uncompressedSentinel ||
            compressedSentinel ||
            offsetSentinel ||
            diskSentinel ||
            zip64ExtraSeen,
        rawNameBytes: nameBytes,
        owner: owner,
        encryptionInfo: encryptionInfo,
      ),
    );
  }
  if (offset != data.length) {
    throw ZipException('Unexpected trailing data in central directory');
  }
  return List<ZipEntry>.unmodifiable(entries);
}
