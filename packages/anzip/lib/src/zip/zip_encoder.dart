part of '../../anzip.dart';

/// Encodes an in-memory ZIP archive synchronously.
final class ZipEncoder {
  /// Creates an encoder.
  ///
  /// [zip64] forces ZIP64 headers and end records. [comment] is the archive
  /// comment.
  ZipEncoder({bool zip64 = false, String? comment})
    // ignore: prefer_initializing_formals
    : _zip64 = zip64,
      _commentBytes = _encodeArchiveComment(comment);

  final bool _zip64;
  final Uint8List _commentBytes;

  /// Encodes [entries] into a new ZIP archive byte array.
  ///
  /// All entries are known in memory, so no data descriptors are written.
  Uint8List encodeBytes(Iterable<ZipEntryData> entries) {
    final names = <String>{};
    final written = <_WrittenEntry>[];
    final output = BytesBuilder(copy: false);
    Random? random;
    var offset = 0;

    void write(Uint8List bytes) {
      if (bytes.isEmpty) return;
      output.add(bytes);
      offset += bytes.length;
    }

    for (final entry in entries) {
      if (!entry.isDirectory && entry.name.endsWith('/')) {
        throw ArgumentError.value(
          entry.name,
          'entries',
          'file entry name must not end with "/"',
        );
      }
      final encoded = _encodeEntryNameAndComment(entry.name, entry.comment);
      final dosDateTime = _encodeDosDateTime(entry.lastModified);
      final extra = Uint8List.fromList(entry.extra);
      _validateExtra(extra);
      if (entry.encryption != null) _validateEncryptionExtra(extra);
      if (!names.add(entry.name)) {
        throw ArgumentError.value(
          entry.name,
          'entries',
          'duplicate entry name',
        );
      }
      final isDirectory = entry.isDirectory;
      final compression = isDirectory
          ? ZipCompression.store
          : entry.compression;
      final requestedLevel = ZipWriter._validateLevel(entry.compressionLevel);
      final level = compression == ZipCompression.store ? 0 : requestedLevel;
      final data = isDirectory ? Uint8List(0) : entry.data;
      final compressed = isDirectory
          ? data
          : ZipWriter._compressBytes(compression, level, data);
      final crc32 = isDirectory ? 0 : Crc32.compute(data);
      final encryption = entry.encryption;
      final encrypted = encryption == null
          ? null
          : _encryptKnownPayload(
              compressed: compressed,
              crc32: crc32,
              compression: compression,
              encryption: encryption,
              random: random ??= Random.secure(),
            );
      final body = encrypted?.body ?? compressed;
      final flags = encoded.flags | (encrypted == null ? 0 : _flagEncrypted);
      final method = encrypted?.method ?? compression.method;
      final crcField = encrypted?.crcField ?? crc32;
      final entryExtra = encrypted == null || encrypted.extra.isEmpty
          ? extra
          : _concatBytes(<Uint8List>[encrypted.extra, extra]);
      final zip64Sizes =
          _zip64 || data.length >= _maxUint32 || body.length >= _maxUint32;
      final versionNeeded =
          encrypted != null && encrypted.versionNeeded == _versionAes
          ? _versionAes
          : (zip64Sizes ? _versionZip64 : _versionDefault);
      final zip64Extra = zip64Sizes
          ? _buildZip64Extra(
              uncompressedSize: data.length,
              compressedSize: body.length,
            )
          : Uint8List(0);
      final localExtra = _concatBytes(<Uint8List>[zip64Extra, entryExtra]);
      if (localExtra.length > _maxUint16) {
        throw ZipException('Local extra field exceeds 65535 bytes');
      }
      final localHeaderOffset = offset;
      final header = _encodeLocalHeader(
        versionNeeded: versionNeeded,
        flags: flags,
        method: method,
        dosDateTime: dosDateTime,
        crc32: crcField,
        compressedSize: zip64Sizes ? _maxUint32 : body.length,
        uncompressedSize: zip64Sizes ? _maxUint32 : data.length,
        nameBytes: encoded.nameBytes,
        extra: localExtra,
      );
      write(header);
      write(body);
      written.add(
        _WrittenEntry(
          nameBytes: encoded.nameBytes,
          commentBytes: encoded.commentBytes,
          userExtra: entryExtra,
          flags: flags,
          method: method,
          dosDateTime: dosDateTime,
          crc32: crcField,
          compressedSize: body.length,
          uncompressedSize: data.length,
          localHeaderOffset: localHeaderOffset,
          versionMadeBy: _versionMadeByUnix,
          versionNeeded: versionNeeded,
          externalAttributes:
              entry.externalAttributes ??
              (isDirectory
                  ? _externalAttributesDirectory
                  : entry.isSymlink
                  ? _externalAttributesSymlink
                  : _externalAttributesFile),
          internalAttributes: 0,
          zip64Sizes: zip64Sizes,
        ),
      );
    }

    final centralDirectoryOffset = offset;
    final central = BytesBuilder(copy: false);
    for (final entry in written) {
      central.add(_encodeCentralHeader(entry));
    }
    final centralBytes = central.takeBytes();
    write(centralBytes);
    final archiveZip64 =
        _zip64 ||
        written.length >= _maxUint16 ||
        centralDirectoryOffset >= _maxUint32 ||
        centralBytes.length >= _maxUint32 ||
        centralDirectoryOffset + centralBytes.length >= _maxUint32;
    write(
      _encodeEndRecords(
        entryCount: written.length,
        centralDirectoryOffset: centralDirectoryOffset,
        centralDirectorySize: centralBytes.length,
        zip64: archiveZip64,
        commentBytes: _commentBytes,
      ),
    );
    return output.takeBytes();
  }
}
