import 'dart:typed_data';

import 'zip_exception.dart';

/// Signature of a central directory file header (`0x02014B50`).
const int zipSignatureCentralHeader = 0x02014B50;

/// Signature of an end of central directory record (`0x06054B50`).
const int zipSignatureEndOfCentralDirectory = 0x06054B50;

/// Signature of a ZIP64 end of central directory record (`0x06064B50`).
const int zipSignatureZip64EndOfCentralDirectory = 0x06064B50;

/// Signature of a ZIP64 end of central directory locator (`0x07064B50`).
const int zipSignatureZip64Locator = 0x07064B50;

/// Extra field header ID for ZIP64 extended information (`0x0001`).
const int zipZip64ExtraId = 0x0001;

/// Maximum value of an unsigned 16-bit field (`0xFFFF`).
const int zipMaxUint16 = 0xFFFF;

/// Maximum value of an unsigned 32-bit field (`0xFFFFFFFF`).
const int zipMaxUint32 = 0xFFFFFFFF;

/// Maximum integer supported by ZIP64 values (`2^53 - 1`).
const int zipMaxSafeInteger = 0x1FFFFFFFFFFFFF;

/// ZIP version needed to extract for ZIP64 features (`45`).
const int zipVersionZip64 = 45;

/// Writes an unsigned 16-bit little-endian integer to [out].
///
/// Throws [RangeError] when [value] is outside `0..0xFFFF`.
void writeZipUint16(BytesBuilder out, int value) {
  if (value < 0 || value > zipMaxUint16) {
    throw RangeError.range(value, 0, zipMaxUint16);
  }
  out.addByte(value & 0xFF);
  out.addByte((value >>> 8) & 0xFF);
}

/// Writes an unsigned 32-bit little-endian integer to [out].
///
/// Throws [RangeError] when [value] is outside `0..0xFFFFFFFF`.
void writeZipUint32(BytesBuilder out, int value) {
  if (value < 0 || value > zipMaxUint32) {
    throw RangeError.range(value, 0, zipMaxUint32);
  }
  out.addByte(value & 0xFF);
  out.addByte((value >>> 8) & 0xFF);
  out.addByte((value >>> 16) & 0xFF);
  out.addByte((value >>> 24) & 0xFF);
}

/// Writes an unsigned 64-bit little-endian integer to [out].
///
/// Throws [ZipException] when [value] is outside `0..2^53 - 1`.
void writeZipUint64(BytesBuilder out, int value) {
  if (value < 0 || value > zipMaxSafeInteger) {
    throw ZipException('ZIP64 value exceeds the supported integer range');
  }
  final low = value % 0x100000000;
  final high = value ~/ 0x100000000;
  writeZipUint32(out, low);
  writeZipUint32(out, high);
}

/// Concatenates [parts] into a single newly allocated buffer.
Uint8List concatZipBytes(List<Uint8List> parts) {
  var total = 0;
  for (final part in parts) {
    total += part.length;
  }
  final result = Uint8List(total);
  var offset = 0;
  for (final part in parts) {
    result.setAll(offset, part);
    offset += part.length;
  }
  return result;
}

/// Builds a ZIP64 extended information extra field from non-null fields.
///
/// Writes fields in ZIP order: uncompressed size, compressed size, local
/// header offset (8 bytes each), then disk number (4 bytes). Returns an empty
/// buffer when all fields are null.
Uint8List buildZip64Extra({
  int? uncompressedSize,
  int? compressedSize,
  int? localHeaderOffset,
  int? diskNumber,
}) {
  if (uncompressedSize == null &&
      compressedSize == null &&
      localHeaderOffset == null &&
      diskNumber == null) {
    return Uint8List(0);
  }
  final data = BytesBuilder(copy: false);
  if (uncompressedSize != null) writeZipUint64(data, uncompressedSize);
  if (compressedSize != null) writeZipUint64(data, compressedSize);
  if (localHeaderOffset != null) writeZipUint64(data, localHeaderOffset);
  if (diskNumber != null) writeZipUint32(data, diskNumber);
  final payload = data.takeBytes();
  final result = BytesBuilder(copy: false);
  writeZipUint16(result, zipZip64ExtraId);
  writeZipUint16(result, payload.length);
  result.add(payload);
  return result.takeBytes();
}

/// Encodes a central directory file header for one ZIP entry.
///
/// When [zip64Sizes] is true, sizes are stored in the ZIP64 extra field and
/// the 32-bit size fields are set to `0xFFFFFFFF`. A [localHeaderOffset]
/// >= `0xFFFFFFFF` and a [diskNumber] >= `0xFFFF` add their ZIP64 extra fields
/// and sentinel values. The ZIP64 extra field precedes [userExtra].
Uint8List encodeCentralHeader({
  required Uint8List nameBytes,
  required Uint8List commentBytes,
  required Uint8List userExtra,
  required int flags,
  required int method,
  required int dosDateTime,
  required int crc32,
  required int compressedSize,
  required int uncompressedSize,
  required int localHeaderOffset,
  required int versionMadeBy,
  required int versionNeeded,
  required int externalAttributes,
  required int internalAttributes,
  required bool zip64Sizes,
  int diskNumber = 0,
}) {
  final zip64Offset = localHeaderOffset >= zipMaxUint32;
  final diskSentinel = diskNumber >= zipMaxUint16;
  final zip64Extra = buildZip64Extra(
    uncompressedSize: zip64Sizes ? uncompressedSize : null,
    compressedSize: zip64Sizes ? compressedSize : null,
    localHeaderOffset: zip64Offset ? localHeaderOffset : null,
    diskNumber: diskSentinel ? diskNumber : null,
  );
  final extra = concatZipBytes(<Uint8List>[zip64Extra, userExtra]);
  if (extra.length > zipMaxUint16) {
    throw ZipException('Central extra field exceeds 65535 bytes');
  }
  final compressed = zip64Sizes ? zipMaxUint32 : compressedSize;
  final uncompressed = zip64Sizes ? zipMaxUint32 : uncompressedSize;
  final localOffset = zip64Offset ? zipMaxUint32 : localHeaderOffset;
  if (!zip64Sizes &&
      (compressedSize > zipMaxUint32 || uncompressedSize > zipMaxUint32)) {
    throw ZipException('Entry size exceeds the 32-bit ZIP limit');
  }
  if (nameBytes.length > zipMaxUint16 || commentBytes.length > zipMaxUint16) {
    throw ZipException('Entry name or comment exceeds 65535 bytes');
  }
  final out = BytesBuilder(copy: false);
  writeZipUint32(out, zipSignatureCentralHeader);
  writeZipUint16(out, versionMadeBy);
  final centralVersionNeeded =
      (zip64Offset || zip64Sizes || diskSentinel) &&
          versionNeeded < zipVersionZip64
      ? zipVersionZip64
      : versionNeeded;
  writeZipUint16(out, centralVersionNeeded);
  writeZipUint16(out, flags);
  writeZipUint16(out, method);
  writeZipUint16(out, dosDateTime & 0xFFFF);
  writeZipUint16(out, (dosDateTime >>> 16) & 0xFFFF);
  writeZipUint32(out, crc32);
  writeZipUint32(out, compressed);
  writeZipUint32(out, uncompressed);
  writeZipUint16(out, nameBytes.length);
  writeZipUint16(out, extra.length);
  writeZipUint16(out, commentBytes.length);
  writeZipUint16(out, diskSentinel ? zipMaxUint16 : diskNumber);
  writeZipUint16(out, internalAttributes);
  writeZipUint32(out, externalAttributes);
  writeZipUint32(out, localOffset);
  out.add(nameBytes);
  out.add(extra);
  out.add(commentBytes);
  return out.takeBytes();
}

/// Encodes the end-of-central-directory records for an archive.
///
/// When [zip64] is true, writes the ZIP64 EOCD record and locator followed by
/// an EOCD whose entry-count, central-directory size, and offset fields are
/// saturated and whose 16-bit disk fields are clamped to `0xFFFF`. Otherwise
/// writes a classic EOCD and throws [ZipException] when a field requires ZIP64.
Uint8List encodeEndRecords({
  required int entryCount,
  required int centralDirectoryOffset,
  required int centralDirectorySize,
  required bool zip64,
  required Uint8List commentBytes,
  int diskNumber = 0,
  int centralDirectoryDisk = 0,
  int? entriesOnDisk,
  int? diskWithZip64,
  int? zip64OffsetInDisk,
  int? totalDisks,
}) {
  if (commentBytes.length > zipMaxUint16) {
    throw ZipException('Archive comment exceeds 65535 bytes');
  }
  final out = BytesBuilder(copy: false);
  final eocdDisk = diskNumber > zipMaxUint16 ? zipMaxUint16 : diskNumber;
  final eocdCdDisk = centralDirectoryDisk > zipMaxUint16
      ? zipMaxUint16
      : centralDirectoryDisk;
  final entriesOnCurrentDisk = entriesOnDisk ?? entryCount;
  if (zip64) {
    writeZipUint32(out, zipSignatureZip64EndOfCentralDirectory);
    writeZipUint64(out, 44);
    writeZipUint16(out, zipVersionZip64);
    writeZipUint16(out, zipVersionZip64);
    writeZipUint32(out, diskNumber);
    writeZipUint32(out, centralDirectoryDisk);
    writeZipUint64(out, entriesOnCurrentDisk);
    writeZipUint64(out, entryCount);
    writeZipUint64(out, centralDirectorySize);
    writeZipUint64(out, centralDirectoryOffset);

    writeZipUint32(out, zipSignatureZip64Locator);
    writeZipUint32(out, diskWithZip64 ?? diskNumber);
    writeZipUint64(
      out,
      zip64OffsetInDisk ?? (centralDirectoryOffset + centralDirectorySize),
    );
    writeZipUint32(out, totalDisks ?? 1);

    writeZipUint32(out, zipSignatureEndOfCentralDirectory);
    writeZipUint16(out, eocdDisk);
    writeZipUint16(out, eocdCdDisk);
    writeZipUint16(out, zipMaxUint16);
    writeZipUint16(out, zipMaxUint16);
    writeZipUint32(out, zipMaxUint32);
    writeZipUint32(out, zipMaxUint32);
    writeZipUint16(out, commentBytes.length);
    out.add(commentBytes);
    return out.takeBytes();
  }
  if (entryCount >= zipMaxUint16) {
    throw ZipException('Entry count requires ZIP64');
  }
  if (centralDirectoryOffset >= zipMaxUint32 ||
      centralDirectorySize >= zipMaxUint32) {
    throw ZipException('Central directory requires ZIP64');
  }
  if (diskNumber >= zipMaxUint16 ||
      centralDirectoryDisk >= zipMaxUint16 ||
      entriesOnCurrentDisk >= zipMaxUint16) {
    throw ZipException('Multi-disk directory fields require ZIP64');
  }
  writeZipUint32(out, zipSignatureEndOfCentralDirectory);
  writeZipUint16(out, diskNumber);
  writeZipUint16(out, centralDirectoryDisk);
  writeZipUint16(out, entriesOnCurrentDisk);
  writeZipUint16(out, entryCount);
  writeZipUint32(out, centralDirectorySize);
  writeZipUint32(out, centralDirectoryOffset);
  writeZipUint16(out, commentBytes.length);
  out.add(commentBytes);
  return out.takeBytes();
}

/// Validates that a central directory extra field fits in 16 bits.
///
/// Counts [userExtra] plus the ZIP64 extra header and payload implied by
/// [zip64Sizes] (16 bytes), [localHeaderOffset] >= `0xFFFFFFFF` (8 bytes), and
/// [diskNumber] >= `0xFFFF` (4 bytes). Throws [ZipException] when the total
/// exceeds `65535` bytes.
void checkCentralExtraLength(
  Uint8List userExtra, {
  required bool zip64Sizes,
  required int localHeaderOffset,
  int diskNumber = 0,
}) {
  var extraLength = userExtra.length;
  var zip64PayloadLength = 0;
  if (zip64Sizes) zip64PayloadLength += 16;
  if (localHeaderOffset >= zipMaxUint32) zip64PayloadLength += 8;
  if (diskNumber >= zipMaxUint16) zip64PayloadLength += 4;
  if (zip64PayloadLength > 0) {
    extraLength += 4 + zip64PayloadLength;
  }
  if (extraLength > zipMaxUint16) {
    throw ZipException('Extra field exceeds 65535 bytes');
  }
}
