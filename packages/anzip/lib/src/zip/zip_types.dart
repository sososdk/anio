part of '../../anzip.dart';

/// Encryption method used when writing ZIP entries.
enum ZipEncryption {
  /// Traditional PKZIP ZipCrypto encryption.
  zipCrypto,

  /// WinZip AES-128 with AE-2 authentication.
  winZipAes128,

  /// WinZip AES-192 with AE-2 authentication.
  winZipAes192,

  /// WinZip AES-256 with AE-2 authentication.
  winZipAes256,
}

/// Per-entry encryption settings for ZIP writing.
///
/// Passwords are encoded as UTF-8. An empty password is valid. WinZip AES
/// entries are always written as AE-2, which stores a zero CRC field and
/// authenticates the ciphertext with HMAC-SHA1.
final class ZipEncryptionOptions {
  /// Creates encryption settings with [password] and [encryption].
  ///
  /// [encryption] defaults to [ZipEncryption.winZipAes256].
  const ZipEncryptionOptions({
    required this.password,
    this.encryption = ZipEncryption.winZipAes256,
  });

  /// Password used to encrypt the entry.
  final String password;

  /// Encryption algorithm used for the entry.
  final ZipEncryption encryption;
}

/// Compression methods supported by `anzip`.
enum ZipCompression {
  /// No compression (method 0).
  store(0),

  /// Raw DEFLATE compression (method 8).
  deflate(8);

  const ZipCompression(this.method);

  /// The numeric ZIP compression method.
  final int method;

  /// Returns the compression for [method], or `null` when unsupported.
  static ZipCompression? fromMethod(int method) {
    return switch (method) {
      0 => ZipCompression.store,
      8 => ZipCompression.deflate,
      _ => null,
    };
  }
}

/// Metadata of a file or directory stored in a ZIP archive.
final class ZipEntry {
  ZipEntry._({
    required this.name,
    required this.isDirectory,
    required this.isSymlink,
    required this.isEncrypted,
    required this.compressionMethod,
    required this.compression,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
    required this.flags,
    required this.versionMadeBy,
    required this.versionNeeded,
    required this.externalAttributes,
    required this.internalAttributes,
    required this.lastModified,
    required this.comment,
    required this.extra,
    required this.isZip64,
    required this._rawNameBytes,
    required this._owner,
    required this._encryptionInfo,
  });

  /// Entry name as stored in the archive.
  final String name;

  /// Whether this entry is a directory.
  final bool isDirectory;

  /// Whether this entry is marked as a symbolic link in its Unix mode bits.
  final bool isSymlink;

  /// Whether this entry is encrypted (ZipCrypto or WinZip AES).
  ///
  /// Reading ZipCrypto and WinZip AES entries is supported through
  /// [ZipReader.openRead] / [ZipReader.readBytes] with a password.
  final bool isEncrypted;

  /// Numeric compression method from the central directory.
  ///
  /// WinZip AES entries store method `99` here; the actual compression method
  /// is exposed by [compression].
  final int compressionMethod;

  /// Parsed compression method, or `null` when unsupported.
  ///
  /// For WinZip AES entries this is the actual compression method from the
  /// `0x9901` extra field.
  final ZipCompression? compression;

  /// Uncompressed CRC-32 checksum as an unsigned 32-bit integer.
  final int crc32;

  /// Compressed size in bytes.
  ///
  /// For encrypted entries this includes the encryption header or salt and
  /// password verifier and the authentication trailer, when present.
  final int compressedSize;

  /// Uncompressed size in bytes.
  final int uncompressedSize;

  /// Offset of the local file header in the archive.
  ///
  /// For multi-disk archives opened with [ZipReader.openParts], this is the
  /// offset in the concatenated logical byte stream of all parts.
  final int localHeaderOffset;

  /// General purpose bit flags.
  final int flags;

  /// Version-made-by field.
  final int versionMadeBy;

  /// Version-needed field.
  final int versionNeeded;

  /// External file attributes.
  final int externalAttributes;

  /// Internal file attributes.
  final int internalAttributes;

  /// Modification time decoded from the DOS date and time fields, or `null`
  /// when the fields are zero or invalid.
  final DateTime? lastModified;

  /// Entry comment, or `null` when the entry has no comment.
  final String? comment;

  /// Raw extra-field bytes from the central directory.
  final Uint8List extra;

  /// Whether the entry used ZIP64 fields for its sizes or offset.
  final bool isZip64;

  final Uint8List _rawNameBytes;
  final Object _owner;
  final _ZipEncryptionInfo? _encryptionInfo;
}

/// In-memory entry description used with [ZipEncoder].
final class ZipEntryData {
  /// Creates a file entry with [bytes] as its uncompressed content.
  ///
  /// [encryption] encrypts this entry when provided; `null` writes plaintext.
  ZipEntryData.bytes(
    this.name,
    List<int> bytes, {
    this.compression = ZipCompression.deflate,
    this.compressionLevel = 6,
    DateTime? lastModified,
    this.comment,
    List<int>? extra,
    int? externalAttributes,
    this.encryption,
  }) : data = Uint8List.fromList(bytes),
       extra = extra == null ? Uint8List(0) : Uint8List.fromList(extra),
       lastModified = lastModified ?? DateTime.now(),
       isDirectory = false,
       isSymlink = false,
       externalAttributes = _validateExternalAttributes(externalAttributes) {
    if (name.endsWith('/')) {
      throw ArgumentError.value(
        name,
        'name',
        'file entry name must not end with "/"',
      );
    }
  }

  /// Creates an empty directory entry.
  ///
  /// The stored name always ends with `/`. Directories use Store compression
  /// and are never encrypted.
  ZipEntryData.directory(
    String name, {
    DateTime? lastModified,
    this.comment,
    List<int>? extra,
    int? externalAttributes,
  }) : name = name.endsWith('/') ? name : '$name/',
       data = Uint8List(0),
       extra = extra == null ? Uint8List(0) : Uint8List.fromList(extra),
       lastModified = lastModified ?? DateTime.now(),
       compression = ZipCompression.store,
       compressionLevel = 0,
       isDirectory = true,
       isSymlink = false,
       encryption = null,
       externalAttributes = _validateExternalAttributes(externalAttributes);

  /// Creates a symbolic-link entry whose content is the UTF-8 [target].
  ///
  /// Symbolic links default to Store compression and Unix symlink attributes
  /// (`0120777 << 16`). [name] must not end with `/` and [target] must not be
  /// empty. [encryption] encrypts this entry when provided; `null` writes
  /// plaintext.
  ZipEntryData.symlink(
    String name,
    String target, {
    this.compression = ZipCompression.store,
    this.compressionLevel = 6,
    DateTime? lastModified,
    this.comment,
    List<int>? extra,
    int? externalAttributes,
    this.encryption,
  }) : name = name,
       data = Uint8List.fromList(utf8.encode(target)),
       extra = extra == null ? Uint8List(0) : Uint8List.fromList(extra),
       lastModified = lastModified ?? DateTime.now(),
       isDirectory = false,
       isSymlink = true,
       externalAttributes = _validateExternalAttributes(externalAttributes) {
    if (name.endsWith('/')) {
      throw ArgumentError.value(
        name,
        'name',
        'file entry name must not end with "/"',
      );
    }
    if (target.isEmpty) {
      throw ArgumentError.value(target, 'target', 'must not be empty');
    }
  }

  /// Entry name stored in the archive.
  final String name;

  /// Uncompressed content bytes; empty for directories.
  final Uint8List data;

  /// Compression method to use when encoding.
  final ZipCompression compression;

  /// Compression level (`0` to `9`) used with [ZipCompression.deflate].
  final int compressionLevel;

  /// Modification time written to the DOS date and time fields.
  final DateTime lastModified;

  /// Optional entry comment.
  final String? comment;

  /// Optional extra-field bytes.
  final Uint8List extra;

  /// Whether this entry is a directory.
  final bool isDirectory;

  /// Whether this entry represents a symbolic link.
  final bool isSymlink;

  /// Optional raw external attributes (`0..0xFFFFFFFF`).
  ///
  /// When `null`, the encoder uses the default Unix attributes for the entry
  /// kind: directory, symbolic link, or regular file.
  final int? externalAttributes;

  /// Optional per-entry encryption settings, or `null` for plaintext.
  ///
  /// Always `null` for directory entries.
  final ZipEncryptionOptions? encryption;
}

/// How entry payloads are read by [ZipReader.openRead] and [ZipReader.readBytes].
enum ZipEntryReadMode {
  /// Reads small entries in one range and streams larger entries in chunks.
  ///
  /// [ZipReader.openRead] defaults to [chunked]; [ZipReader.readBytes]
  /// defaults to [auto].
  auto,

  /// Always reads entries in chunks of [ZipEntryReadOptions.chunkSize].
  chunked,

  /// Reads the complete compressed payload in one range.
  whole,
}

const int _maxZipReadBufferSize = 8 * 1024 * 1024;

/// Options controlling ZIP random-access reading.
final class ZipReaderOptions {
  /// Creates reader options.
  const ZipReaderOptions({
    this.readChunkSize = 16 * 1024,
    this.centralDirectoryWindowSize = 64 * 1024,
    this.centralDirectoryCacheWindows = 4,
    this.wholeEntryReadThreshold = 64 * 1024,
  });

  /// Chunk size used when streaming entry payloads.
  final int readChunkSize;

  /// Size of each window used to read the central directory on demand.
  final int centralDirectoryWindowSize;

  /// Maximum number of central-directory windows kept in memory.
  final int centralDirectoryCacheWindows;

  /// Compressed payload size at or below which [ZipEntryReadMode.auto]
  /// reads the payload in one range. Set to `0` to disable whole-entry reads.
  final int wholeEntryReadThreshold;

  void _validate() {
    if (readChunkSize <= 0) {
      throw ArgumentError.value(
        readChunkSize,
        'readChunkSize',
        'must be positive',
      );
    }
    if (readChunkSize > _maxZipReadBufferSize) {
      throw RangeError.range(
        readChunkSize,
        1,
        _maxZipReadBufferSize,
        'readChunkSize',
      );
    }
    if (centralDirectoryWindowSize <= 0) {
      throw ArgumentError.value(
        centralDirectoryWindowSize,
        'centralDirectoryWindowSize',
        'must be positive',
      );
    }
    if (centralDirectoryWindowSize > _maxZipReadBufferSize) {
      throw RangeError.range(
        centralDirectoryWindowSize,
        1,
        _maxZipReadBufferSize,
        'centralDirectoryWindowSize',
      );
    }
    if (centralDirectoryCacheWindows <= 0) {
      throw ArgumentError.value(
        centralDirectoryCacheWindows,
        'centralDirectoryCacheWindows',
        'must be positive',
      );
    }
    if (wholeEntryReadThreshold < 0) {
      throw RangeError.range(
        wholeEntryReadThreshold,
        0,
        null,
        'wholeEntryReadThreshold',
      );
    }
  }
}

/// Options controlling how one entry is read.
final class ZipEntryReadOptions {
  /// Creates per-entry read options.
  const ZipEntryReadOptions({
    this.chunkSize,
    this.mode = ZipEntryReadMode.chunked,
    this.wholeEntryReadThreshold,
  });

  /// Overrides [ZipReaderOptions.readChunkSize] for this entry.
  final int? chunkSize;

  /// Selects chunked, whole-entry, or automatic reading.
  final ZipEntryReadMode mode;

  /// Overrides [ZipReaderOptions.wholeEntryReadThreshold] for this entry.
  final int? wholeEntryReadThreshold;

  void _validate() {
    final value = chunkSize;
    if (value != null) {
      if (value <= 0) {
        throw ArgumentError.value(value, 'chunkSize', 'must be positive');
      }
      if (value > _maxZipReadBufferSize) {
        throw RangeError.range(value, 1, _maxZipReadBufferSize, 'chunkSize');
      }
    }
    final threshold = wholeEntryReadThreshold;
    if (threshold != null && threshold < 0) {
      throw RangeError.range(threshold, 0, null, 'wholeEntryReadThreshold');
    }
  }
}

int? _validateExternalAttributes(int? value) {
  if (value == null) return null;
  if (value < 0 || value > _maxUint32) {
    throw RangeError.range(value, 0, _maxUint32, 'externalAttributes');
  }
  return value;
}

Uint8List _copyUserExtra(List<int>? extra) {
  if (extra == null || extra.isEmpty) return Uint8List(0);
  final bytes = Uint8List.fromList(extra);
  _validateExtra(bytes);
  return bytes;
}
