part of '../../anzip.dart';

const int _signatureLocalHeader = 0x04034B50;
const int _signatureDataDescriptor = 0x08074B50;
const int _signatureCentralHeader = 0x02014B50;
const int _signatureEndOfCentralDirectory = 0x06054B50;
const int _signatureZip64EndOfCentralDirectory = 0x06064B50;
const int _signatureZip64Locator = 0x07064B50;

const int _flagEncrypted = 0x0001;
const int _flagDataDescriptor = 0x0008;
const int _flagStrongEncryption = 0x0040;
const int _flagUtf8 = 0x0800;

const int _zip64ExtraId = 0x0001;
const int _zipAesExtraId = 0x9901;
const int _maxUint16 = 0xFFFF;
const int _maxUint32 = 0xFFFFFFFF;
const int _maxSafeInteger = 0x1FFFFFFFFFFFFF; // 2^53 - 1

const int _versionDefault = 20;
const int _versionZip64 = 45;
const int _versionAes = 51;
const int _versionMadeByUnix = 0x031E;

const int _externalAttributesFile = 0x81A40000; // 0100644 << 16
const int _externalAttributesDirectory = 0x41ED0010; // 040755 << 16 | dir
const int _externalAttributesSymlink = 0xA1FF0000; // 0120777 << 16

int _readUint16(Uint8List data, int offset) {
  if (offset < 0 || offset + 2 > data.length) {
    throw RangeError.range(offset, 0, data.length, 'offset');
  }
  return data[offset] + data[offset + 1] * 0x100;
}

int _readUint32(Uint8List data, int offset) {
  if (offset < 0 || offset + 4 > data.length) {
    throw RangeError.range(offset, 0, data.length, 'offset');
  }
  return data[offset] +
      data[offset + 1] * 0x100 +
      data[offset + 2] * 0x10000 +
      data[offset + 3] * 0x1000000;
}

int _readUint64(Uint8List data, int offset) {
  final low = _readUint32(data, offset);
  final high = _readUint32(data, offset + 4);
  if (high > 0x1FFFFF) {
    throw ZipException('ZIP64 value exceeds the supported integer range');
  }
  return low + high * 0x100000000;
}

void _writeUint16(BytesBuilder out, int value) {
  if (value < 0 || value > _maxUint16) {
    throw RangeError.range(value, 0, _maxUint16);
  }
  out.addByte(value & 0xFF);
  out.addByte((value >>> 8) & 0xFF);
}

void _writeUint32(BytesBuilder out, int value) {
  if (value < 0 || value > _maxUint32) {
    throw RangeError.range(value, 0, _maxUint32);
  }
  out.addByte(value & 0xFF);
  out.addByte((value >>> 8) & 0xFF);
  out.addByte((value >>> 16) & 0xFF);
  out.addByte((value >>> 24) & 0xFF);
}

void _writeUint64(BytesBuilder out, int value) {
  if (value < 0 || value > _maxSafeInteger) {
    throw ZipException('ZIP64 value exceeds the supported integer range');
  }
  final low = value % 0x100000000;
  final high = value ~/ 0x100000000;
  _writeUint32(out, low);
  _writeUint32(out, high);
}

Uint8List _buildZip64Extra({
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
  if (uncompressedSize != null) _writeUint64(data, uncompressedSize);
  if (compressedSize != null) _writeUint64(data, compressedSize);
  if (localHeaderOffset != null) _writeUint64(data, localHeaderOffset);
  if (diskNumber != null) _writeUint32(data, diskNumber);
  final payload = data.takeBytes();
  final result = BytesBuilder(copy: false);
  _writeUint16(result, _zip64ExtraId);
  _writeUint16(result, payload.length);
  result.add(payload);
  return result.takeBytes();
}

Uint8List _concatBytes(List<Uint8List> parts) {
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

final class _WrittenEntry {
  _WrittenEntry({
    required this.nameBytes,
    required this.commentBytes,
    required this.userExtra,
    required this.flags,
    required this.method,
    required this.dosDateTime,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
    required this.versionMadeBy,
    required this.versionNeeded,
    required this.externalAttributes,
    required this.internalAttributes,
    required this.zip64Sizes,
    this.diskNumber = 0,
  });

  final Uint8List nameBytes;
  final Uint8List commentBytes;
  final Uint8List userExtra;
  final int flags;
  final int method;
  final int dosDateTime;
  final int crc32;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
  final int versionMadeBy;
  final int versionNeeded;
  final int externalAttributes;
  final int internalAttributes;
  final bool zip64Sizes;
  final int diskNumber;
}

Uint8List _encodeLocalHeader({
  required int versionNeeded,
  required int flags,
  required int method,
  required int dosDateTime,
  required int crc32,
  required int compressedSize,
  required int uncompressedSize,
  required Uint8List nameBytes,
  required Uint8List extra,
}) {
  if (nameBytes.length > _maxUint16) {
    throw ZipException('Entry name exceeds 65535 bytes');
  }
  if (extra.length > _maxUint16) {
    throw ZipException('Local extra field exceeds 65535 bytes');
  }
  final out = BytesBuilder(copy: false);
  _writeUint32(out, _signatureLocalHeader);
  _writeUint16(out, versionNeeded);
  _writeUint16(out, flags);
  _writeUint16(out, method);
  _writeUint16(out, dosDateTime & 0xFFFF);
  _writeUint16(out, (dosDateTime >>> 16) & 0xFFFF);
  _writeUint32(out, crc32);
  _writeUint32(out, compressedSize);
  _writeUint32(out, uncompressedSize);
  _writeUint16(out, nameBytes.length);
  _writeUint16(out, extra.length);
  out.add(nameBytes);
  out.add(extra);
  return out.takeBytes();
}

Uint8List _encodeCentralHeader(_WrittenEntry entry) {
  final zip64Offset = entry.localHeaderOffset >= _maxUint32;
  final diskSentinel = entry.diskNumber >= _maxUint16;
  final zip64Extra = _buildZip64Extra(
    uncompressedSize: entry.zip64Sizes ? entry.uncompressedSize : null,
    compressedSize: entry.zip64Sizes ? entry.compressedSize : null,
    localHeaderOffset: zip64Offset ? entry.localHeaderOffset : null,
    diskNumber: diskSentinel ? entry.diskNumber : null,
  );
  final extra = _concatBytes(<Uint8List>[zip64Extra, entry.userExtra]);
  if (extra.length > _maxUint16) {
    throw ZipException('Central extra field exceeds 65535 bytes');
  }
  final compressed = entry.zip64Sizes ? _maxUint32 : entry.compressedSize;
  final uncompressed = entry.zip64Sizes ? _maxUint32 : entry.uncompressedSize;
  final localOffset = zip64Offset ? _maxUint32 : entry.localHeaderOffset;
  if (!entry.zip64Sizes &&
      (entry.compressedSize > _maxUint32 ||
          entry.uncompressedSize > _maxUint32)) {
    throw ZipException('Entry size exceeds the 32-bit ZIP limit');
  }
  if (entry.nameBytes.length > _maxUint16 ||
      entry.commentBytes.length > _maxUint16) {
    throw ZipException('Entry name or comment exceeds 65535 bytes');
  }
  final out = BytesBuilder(copy: false);
  _writeUint32(out, _signatureCentralHeader);
  _writeUint16(out, entry.versionMadeBy);
  final centralVersionNeeded =
      (zip64Offset || entry.zip64Sizes || diskSentinel) &&
          entry.versionNeeded < _versionZip64
      ? _versionZip64
      : entry.versionNeeded;
  _writeUint16(out, centralVersionNeeded);
  _writeUint16(out, entry.flags);
  _writeUint16(out, entry.method);
  _writeUint16(out, entry.dosDateTime & 0xFFFF);
  _writeUint16(out, (entry.dosDateTime >>> 16) & 0xFFFF);
  _writeUint32(out, entry.crc32);
  _writeUint32(out, compressed);
  _writeUint32(out, uncompressed);
  _writeUint16(out, entry.nameBytes.length);
  _writeUint16(out, extra.length);
  _writeUint16(out, entry.commentBytes.length);
  _writeUint16(out, diskSentinel ? _maxUint16 : entry.diskNumber);
  _writeUint16(out, entry.internalAttributes);
  _writeUint32(out, entry.externalAttributes);
  _writeUint32(out, localOffset);
  out.add(entry.nameBytes);
  out.add(extra);
  out.add(entry.commentBytes);
  return out.takeBytes();
}

Uint8List _encodeDataDescriptor({
  required int crc32,
  required int compressedSize,
  required int uncompressedSize,
  required bool zip64,
}) {
  final out = BytesBuilder(copy: false);
  _writeUint32(out, _signatureDataDescriptor);
  _writeUint32(out, crc32);
  if (zip64) {
    _writeUint64(out, compressedSize);
    _writeUint64(out, uncompressedSize);
  } else {
    _writeUint32(out, compressedSize);
    _writeUint32(out, uncompressedSize);
  }
  return out.takeBytes();
}

Uint8List _encodeEndRecords({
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
  if (commentBytes.length > _maxUint16) {
    throw ZipException('Archive comment exceeds 65535 bytes');
  }
  final out = BytesBuilder(copy: false);
  final eocdDisk = diskNumber > _maxUint16 ? _maxUint16 : diskNumber;
  final eocdCdDisk = centralDirectoryDisk > _maxUint16
      ? _maxUint16
      : centralDirectoryDisk;
  final entriesOnCurrentDisk = entriesOnDisk ?? entryCount;
  if (zip64) {
    _writeUint32(out, _signatureZip64EndOfCentralDirectory);
    _writeUint64(out, 44);
    _writeUint16(out, _versionZip64);
    _writeUint16(out, _versionZip64);
    _writeUint32(out, diskNumber);
    _writeUint32(out, centralDirectoryDisk);
    _writeUint64(out, entriesOnCurrentDisk);
    _writeUint64(out, entryCount);
    _writeUint64(out, centralDirectorySize);
    _writeUint64(out, centralDirectoryOffset);

    _writeUint32(out, _signatureZip64Locator);
    _writeUint32(out, diskWithZip64 ?? diskNumber);
    _writeUint64(
      out,
      zip64OffsetInDisk ?? (centralDirectoryOffset + centralDirectorySize),
    );
    _writeUint32(out, totalDisks ?? 1);

    _writeUint32(out, _signatureEndOfCentralDirectory);
    _writeUint16(out, eocdDisk);
    _writeUint16(out, eocdCdDisk);
    _writeUint16(out, _maxUint16);
    _writeUint16(out, _maxUint16);
    _writeUint32(out, _maxUint32);
    _writeUint32(out, _maxUint32);
    _writeUint16(out, commentBytes.length);
    out.add(commentBytes);
    return out.takeBytes();
  }
  if (entryCount >= _maxUint16) {
    throw ZipException('Entry count requires ZIP64');
  }
  if (centralDirectoryOffset >= _maxUint32 ||
      centralDirectorySize >= _maxUint32) {
    throw ZipException('Central directory requires ZIP64');
  }
  if (diskNumber >= _maxUint16 ||
      centralDirectoryDisk >= _maxUint16 ||
      entriesOnCurrentDisk >= _maxUint16) {
    throw ZipException('Multi-disk directory fields require ZIP64');
  }
  _writeUint32(out, _signatureEndOfCentralDirectory);
  _writeUint16(out, diskNumber);
  _writeUint16(out, centralDirectoryDisk);
  _writeUint16(out, entriesOnCurrentDisk);
  _writeUint16(out, entryCount);
  _writeUint32(out, centralDirectorySize);
  _writeUint32(out, centralDirectoryOffset);
  _writeUint16(out, commentBytes.length);
  out.add(commentBytes);
  return out.takeBytes();
}
