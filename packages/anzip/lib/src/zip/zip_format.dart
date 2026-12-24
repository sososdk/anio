part of '../../anzip.dart';

const int _signatureLocalHeader = 0x04034B50;
const int _signatureDataDescriptor = 0x08074B50;
const int _signatureCentralHeader = zipSignatureCentralHeader;
const int _signatureEndOfCentralDirectory = zipSignatureEndOfCentralDirectory;
const int _signatureZip64EndOfCentralDirectory =
    zipSignatureZip64EndOfCentralDirectory;
const int _signatureZip64Locator = zipSignatureZip64Locator;

const int _flagEncrypted = 0x0001;
const int _flagDataDescriptor = 0x0008;
const int _flagStrongEncryption = 0x0040;
const int _flagUtf8 = 0x0800;

const int _zip64ExtraId = zipZip64ExtraId;
const int _zipAesExtraId = 0x9901;
const int _maxUint16 = zipMaxUint16;
const int _maxUint32 = zipMaxUint32;
const int _maxSafeInteger = zipMaxSafeInteger; // 2^53 - 1

const int _versionDefault = 20;
const int _versionZip64 = zipVersionZip64;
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

void _writeUint16(BytesBuilder out, int value) => writeZipUint16(out, value);

void _writeUint32(BytesBuilder out, int value) => writeZipUint32(out, value);

void _writeUint64(BytesBuilder out, int value) => writeZipUint64(out, value);

Uint8List _buildZip64Extra({
  int? uncompressedSize,
  int? compressedSize,
  int? localHeaderOffset,
  int? diskNumber,
}) => buildZip64Extra(
  uncompressedSize: uncompressedSize,
  compressedSize: compressedSize,
  localHeaderOffset: localHeaderOffset,
  diskNumber: diskNumber,
);

Uint8List _concatBytes(List<Uint8List> parts) => concatZipBytes(parts);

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

Uint8List _encodeCentralHeader(_WrittenEntry entry) => encodeCentralHeader(
  nameBytes: entry.nameBytes,
  commentBytes: entry.commentBytes,
  userExtra: entry.userExtra,
  flags: entry.flags,
  method: entry.method,
  dosDateTime: entry.dosDateTime,
  crc32: entry.crc32,
  compressedSize: entry.compressedSize,
  uncompressedSize: entry.uncompressedSize,
  localHeaderOffset: entry.localHeaderOffset,
  versionMadeBy: entry.versionMadeBy,
  versionNeeded: entry.versionNeeded,
  externalAttributes: entry.externalAttributes,
  internalAttributes: entry.internalAttributes,
  zip64Sizes: entry.zip64Sizes,
  diskNumber: entry.diskNumber,
);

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
}) => encodeEndRecords(
  entryCount: entryCount,
  centralDirectoryOffset: centralDirectoryOffset,
  centralDirectorySize: centralDirectorySize,
  zip64: zip64,
  commentBytes: commentBytes,
  diskNumber: diskNumber,
  centralDirectoryDisk: centralDirectoryDisk,
  entriesOnDisk: entriesOnDisk,
  diskWithZip64: diskWithZip64,
  zip64OffsetInDisk: zip64OffsetInDisk,
  totalDisks: totalDisks,
);
