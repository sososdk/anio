part of '../../anzip.dart';

/// Writes a ZIP archive to an [AsyncSink].
///
/// Entries are written in order. The writer tracks offsets and sizes, writes
/// the central directory and end records on [close], and closes the underlying
/// sink by default. Operations are serialized; callers must not await writer
/// methods from inside a source's read callback.
final class ZipWriter with CloseGuard {
  /// Creates a writer that writes to [sink].
  ///
  /// [zip64] forces ZIP64 headers and end records for every entry. When it is
  /// false, known-size entries automatically use ZIP64 when a size reaches the
  /// 32-bit sentinel. Streamed entries with unknown size require [zip64] to
  /// exceed 4 GiB.
  ///
  /// [closeSink] controls whether [close] closes the sink(s); when false,
  /// [close] only flushes them. [compressionLevel] is the default level for
  /// Deflate entries. [comment] is the archive comment.
  ///
  /// When [partSize] is provided, multi-volume/split output is enabled:
  /// [sink] is the sink for disk `0` and [openPartSink] is called lazily with
  /// the 0-based disk number for each additional part. [partSize] is the maximum
  /// byte size of each part and must be large enough to hold the end records.
  /// Local headers, central directory records, and end records never cross part
  /// boundaries; entry data and descriptors may cross parts. [spanningMarker]
  /// writes a four-byte spanning signature at the start of disk `0`.
  ZipWriter(
    AsyncSink sink, {
    bool zip64 = false,
    bool closeSink = true,
    int compressionLevel = 6,
    String? comment,
    int? partSize,
    FutureOr<AsyncSink> Function(int diskNumber)? openPartSink,
    bool spanningMarker = false,
  }) : _sink = sink,
       // ignore: prefer_initializing_formals
       _zip64 = zip64,
       // ignore: prefer_initializing_formals
       _closeSink = closeSink,
       _defaultCompressionLevel = _validateLevel(compressionLevel),
       _commentBytes = _encodeArchiveComment(comment),
       // ignore: prefer_initializing_formals
       _partSize = partSize,
       // ignore: prefer_initializing_formals
       _openPartSink = openPartSink,
       // ignore: prefer_initializing_formals
       _spanningMarker = spanningMarker {
    _volumes.add(_WriterVolume(sink));
    if ((partSize == null) != (openPartSink == null)) {
      throw ArgumentError(
        'partSize and openPartSink must be provided together',
      );
    }
    if (partSize != null) {
      final minimumPartSize = 98 + _commentBytes.length;
      if (partSize < minimumPartSize || partSize > _maxSafeInteger) {
        throw ArgumentError.value(
          partSize,
          'partSize',
          'must be between $minimumPartSize and $_maxSafeInteger',
        );
      }
    }
    if (spanningMarker && partSize == null) {
      throw ArgumentError('spanningMarker requires multi-part output');
    }
  }

  AsyncSink _sink;
  final List<_WriterVolume> _volumes = <_WriterVolume>[];
  final bool _zip64;
  final bool _closeSink;
  final int _defaultCompressionLevel;
  final Uint8List _commentBytes;
  final int? _partSize;
  final FutureOr<AsyncSink> Function(int diskNumber)? _openPartSink;
  final bool _spanningMarker;
  bool _spanningMarkerWritten = false;
  int _diskNumber = 0;
  final OperationQueue _queue = OperationQueue();
  final List<_WrittenEntry> _entries = <_WrittenEntry>[];
  final Set<String> _names = <String>{};
  Random? _random;
  int _offset = 0;

  Random get _secureRandom => _random ??= Random.secure();
  Object? _failure;
  StackTrace? _failureStack;
  Future<void>? _closeFuture;

  /// Adds an in-memory file entry.
  ///
  /// [extra] is written to both the local header and central directory; it
  /// must contain complete `(id, size, data)` records and must not contain a
  /// ZIP64 (`0x0001`) record. When [encryption] is provided, [extra] must also
  /// not contain an AES (`0x9901`) record; the writer adds the required AES
  /// metadata. [externalAttributes] overrides the default Unix file attributes.
  Future<void> addBytes(
    String name,
    List<int> bytes, {
    ZipCompression compression = ZipCompression.deflate,
    int? compressionLevel,
    DateTime? lastModified,
    String? comment,
    List<int>? extra,
    int? externalAttributes,
    ZipEncryptionOptions? encryption,
  }) {
    checkOpen();
    if (name.endsWith('/')) {
      throw ArgumentError.value(
        name,
        'name',
        'file entry name must not end with "/"',
      );
    }
    final level = _resolveLevel(compression, compressionLevel);
    final encoded = _encodeEntryNameAndComment(name, comment);
    final dosDateTime = _encodeDosDateTime(lastModified ?? DateTime.now());
    final data = Uint8List.fromList(bytes);
    final userExtra = _copyUserExtra(extra);
    if (encryption != null) _validateEncryptionExtra(userExtra);
    final encryptionOverhead = encryption == null
        ? 0
        : (encryption.encryption._isAes ? 28 : 12);
    _checkUserExtraLength(
      userExtra,
      _zip64 || data.length + encryptionOverhead >= _maxUint32
          ? _zip64ExtraLength
          : 0,
      encryptionExtraLength: encryption != null && encryption.encryption._isAes
          ? 11
          : 0,
    );
    final attributes =
        _validateExternalAttributes(externalAttributes) ??
        _externalAttributesFile;
    return _queue.schedule(
      () => _addBytes(
        name: name,
        encoded: encoded,
        dosDateTime: dosDateTime,
        compression: compression,
        level: level,
        data: data,
        userExtra: userExtra,
        externalAttributes: attributes,
        encryption: encryption,
      ),
    );
  }

  /// Adds a file entry whose uncompressed bytes are read from [source].
  ///
  /// The writer does not close [source]. The entry uses a data descriptor
  /// because its sizes are not known before the source is consumed.
  ///
  /// [extra] is written to both the local header and central directory; it
  /// must contain complete `(id, size, data)` records and must not contain a
  /// ZIP64 (`0x0001`) record. When [encryption] is provided, [extra] must also
  /// not contain an AES (`0x9901`) record. [externalAttributes] overrides the
  /// default Unix file attributes.
  Future<void> addSource(
    String name,
    AsyncSource source, {
    ZipCompression compression = ZipCompression.deflate,
    int? compressionLevel,
    DateTime? lastModified,
    String? comment,
    List<int>? extra,
    int? externalAttributes,
    ZipEncryptionOptions? encryption,
  }) {
    checkOpen();
    if (name.endsWith('/')) {
      throw ArgumentError.value(
        name,
        'name',
        'file entry name must not end with "/"',
      );
    }
    final level = _resolveLevel(compression, compressionLevel);
    final encoded = _encodeEntryNameAndComment(name, comment);
    final dosDateTime = _encodeDosDateTime(lastModified ?? DateTime.now());
    final userExtra = _copyUserExtra(extra);
    if (encryption != null) _validateEncryptionExtra(userExtra);
    _checkUserExtraLength(
      userExtra,
      _zip64 ? _zip64ExtraLength : 0,
      encryptionExtraLength: encryption != null && encryption.encryption._isAes
          ? 11
          : 0,
    );
    final attributes =
        _validateExternalAttributes(externalAttributes) ??
        _externalAttributesFile;
    return _queue.schedule(
      () => _addSource(
        name: name,
        encoded: encoded,
        dosDateTime: dosDateTime,
        compression: compression,
        level: level,
        source: source,
        userExtra: userExtra,
        externalAttributes: attributes,
        encryption: encryption,
      ),
    );
  }

  /// Adds an empty directory entry.
  ///
  /// A trailing `/` is appended to [name] when missing. [extra] must contain
  /// complete `(id, size, data)` records and must not contain a ZIP64 record.
  /// [externalAttributes] overrides the default Unix directory attributes.
  Future<void> addDirectory(
    String name, {
    DateTime? lastModified,
    String? comment,
    List<int>? extra,
    int? externalAttributes,
  }) {
    checkOpen();
    if (name.isEmpty) {
      throw ArgumentError.value(name, 'name', 'must not be empty');
    }
    final directoryName = name.endsWith('/') ? name : '$name/';
    final encoded = _encodeEntryNameAndComment(directoryName, comment);
    final dosDateTime = _encodeDosDateTime(lastModified ?? DateTime.now());
    final userExtra = _copyUserExtra(extra);
    _checkUserExtraLength(userExtra, _zip64 ? _zip64ExtraLength : 0);
    final attributes =
        _validateExternalAttributes(externalAttributes) ??
        _externalAttributesDirectory;
    return _queue.schedule(
      () => _addDirectory(
        directoryName,
        encoded: encoded,
        dosDateTime: dosDateTime,
        userExtra: userExtra,
        externalAttributes: attributes,
      ),
    );
  }

  /// Adds a symbolic-link entry whose content is the UTF-8 [target].
  ///
  /// Symbolic links default to Store compression and Unix symlink attributes
  /// (`0120777 << 16`). [name] must not end with `/` and [target] must not be
  /// empty. [extra] must not contain a ZIP64 (`0x0001`) record, or an AES
  /// (`0x9901`) record when [encryption] is provided.
  Future<void> addSymlink(
    String name,
    String target, {
    ZipCompression compression = ZipCompression.store,
    int? compressionLevel,
    DateTime? lastModified,
    String? comment,
    List<int>? extra,
    int? externalAttributes,
    ZipEncryptionOptions? encryption,
  }) {
    checkOpen();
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
    final level = _resolveLevel(compression, compressionLevel);
    final encoded = _encodeEntryNameAndComment(name, comment);
    final dosDateTime = _encodeDosDateTime(lastModified ?? DateTime.now());
    final data = Uint8List.fromList(utf8.encode(target));
    final userExtra = _copyUserExtra(extra);
    if (encryption != null) _validateEncryptionExtra(userExtra);
    final encryptionOverhead = encryption == null
        ? 0
        : (encryption.encryption._isAes ? 28 : 12);
    _checkUserExtraLength(
      userExtra,
      _zip64 || data.length + encryptionOverhead >= _maxUint32
          ? _zip64ExtraLength
          : 0,
      encryptionExtraLength: encryption != null && encryption.encryption._isAes
          ? 11
          : 0,
    );
    final attributes =
        _validateExternalAttributes(externalAttributes) ??
        _externalAttributesSymlink;
    return _queue.schedule(
      () => _addBytes(
        name: name,
        encoded: encoded,
        dosDateTime: dosDateTime,
        compression: compression,
        level: level,
        data: data,
        userExtra: userExtra,
        externalAttributes: attributes,
        encryption: encryption,
      ),
    );
  }

  Future<void> _addBytes({
    required String name,
    required _EncodedName encoded,
    required int dosDateTime,
    required ZipCompression compression,
    required int level,
    required Uint8List data,
    required Uint8List userExtra,
    required int externalAttributes,
    ZipEncryptionOptions? encryption,
  }) async {
    _throwIfFailed();
    final compressed = _compressBytes(compression, level, data);
    final crc32 = Crc32.compute(data);
    final encrypted = encryption == null
        ? null
        : _encryptKnownPayload(
            compressed: compressed,
            crc32: crc32,
            compression: compression,
            encryption: encryption,
            random: _secureRandom,
          );
    final body = encrypted?.body ?? compressed;
    final flags = encoded.flags | (encrypted == null ? 0 : _flagEncrypted);
    final method = encrypted?.method ?? compression.method;
    final crcField = encrypted?.crcField ?? crc32;
    final entryExtra = encrypted == null || encrypted.extra.isEmpty
        ? userExtra
        : _concatBytes(<Uint8List>[encrypted.extra, userExtra]);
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
    final extra = _concatBytes(<Uint8List>[zip64Extra, entryExtra]);
    final header = _encodeLocalHeader(
      versionNeeded: versionNeeded,
      flags: flags,
      method: method,
      dosDateTime: dosDateTime,
      crc32: crcField,
      compressedSize: zip64Sizes ? _maxUint32 : body.length,
      uncompressedSize: zip64Sizes ? _maxUint32 : data.length,
      nameBytes: encoded.nameBytes,
      extra: extra,
    );
    final preview = _previewRecordPosition(header.length);
    _checkCentralExtraLength(
      entryExtra,
      zip64Sizes: zip64Sizes,
      localHeaderOffset: preview.offsetInDisk,
      diskNumber: preview.diskNumber,
    );
    _reserveName(name);
    late final ({int diskNumber, int offsetInDisk}) headerPosition;
    try {
      headerPosition = await _writeRecord(header, entryName: name);
      await _writeBytes(body);
    } catch (error, stackTrace) {
      _recordFailure(error, stackTrace);
      rethrow;
    }
    _entries.add(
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
        localHeaderOffset: headerPosition.offsetInDisk,
        versionMadeBy: _versionMadeByUnix,
        versionNeeded: versionNeeded,
        externalAttributes: externalAttributes,
        internalAttributes: 0,
        zip64Sizes: zip64Sizes,
        diskNumber: headerPosition.diskNumber,
      ),
    );
  }

  Future<void> _addSource({
    required String name,
    required _EncodedName encoded,
    required int dosDateTime,
    required ZipCompression compression,
    required int level,
    required AsyncSource source,
    required Uint8List userExtra,
    required int externalAttributes,
    ZipEncryptionOptions? encryption,
  }) async {
    _throwIfFailed();
    if (encryption != null) {
      return _addSourceEncrypted(
        name: name,
        encoded: encoded,
        dosDateTime: dosDateTime,
        compression: compression,
        level: level,
        source: source,
        userExtra: userExtra,
        externalAttributes: externalAttributes,
        encryption: encryption,
      );
    }
    final zip64Sizes = _zip64;
    final flags = encoded.flags | _flagDataDescriptor;
    final versionNeeded = zip64Sizes ? _versionZip64 : _versionDefault;
    final zip64Extra = zip64Sizes
        ? _buildZip64Extra(uncompressedSize: 0, compressedSize: 0)
        : Uint8List(0);
    final extra = _concatBytes(<Uint8List>[zip64Extra, userExtra]);
    final header = _encodeLocalHeader(
      versionNeeded: versionNeeded,
      flags: flags,
      method: compression.method,
      dosDateTime: dosDateTime,
      crc32: 0,
      compressedSize: zip64Sizes ? _maxUint32 : 0,
      uncompressedSize: zip64Sizes ? _maxUint32 : 0,
      nameBytes: encoded.nameBytes,
      extra: extra,
    );
    final preview = _previewRecordPosition(header.length);
    _checkCentralExtraLength(
      userExtra,
      zip64Sizes: zip64Sizes,
      localHeaderOffset: preview.offsetInDisk,
      diskNumber: preview.diskNumber,
    );
    _reserveName(name);
    DeflateEngine? engine;
    if (compression == ZipCompression.deflate) {
      engine = createDefaultCompressionCodec().createDeflater(level);
    }
    final crc = Crc32();
    final buffer = Buffer();
    var compressedSize = 0;
    var uncompressedSize = 0;
    late final ({int diskNumber, int offsetInDisk}) headerPosition;
    try {
      headerPosition = await _writeRecord(header, entryName: name);
      while (true) {
        final count = await source.read(buffer, 65536);
        if (count == -1) break;
        if (count == 0) throw StateError('Source returned 0 bytes');
        final chunk = buffer.readByteArray();
        crc.add(chunk);
        uncompressedSize += chunk.length;
        if (compression == ZipCompression.store) {
          await _writeBytes(chunk);
          compressedSize += chunk.length;
        } else {
          engine!.addInput(chunk, 0, chunk.length);
          while (true) {
            final output = engine.pump();
            if (output != null) {
              if (output.isNotEmpty) {
                await _writeBytes(output);
                compressedSize += output.length;
              }
              continue;
            }
            break;
          }
        }
      }
      if (engine != null) {
        engine.finishInput();
        while (true) {
          final output = engine.pump();
          if (output != null) {
            if (output.isNotEmpty) {
              await _writeBytes(output);
              compressedSize += output.length;
            }
            continue;
          }
          if (engine.isFinished) break;
          throw ZipException('Deflate compressor stalled');
        }
      }
      if (compressedSize > _maxSafeInteger ||
          uncompressedSize > _maxSafeInteger) {
        throw ZipException(
          'Entry size exceeds the supported integer range',
          entryName: name,
        );
      }
      if (!zip64Sizes &&
          (compressedSize >= _maxUint32 || uncompressedSize >= _maxUint32)) {
        throw ZipException(
          'Streamed entry exceeds the 32-bit ZIP limit; enable zip64',
          entryName: name,
        );
      }
      final descriptor = _encodeDataDescriptor(
        crc32: crc.value,
        compressedSize: compressedSize,
        uncompressedSize: uncompressedSize,
        zip64: zip64Sizes,
      );
      await _writeBytes(descriptor);
      _entries.add(
        _WrittenEntry(
          nameBytes: encoded.nameBytes,
          commentBytes: encoded.commentBytes,
          userExtra: userExtra,
          flags: flags,
          method: compression.method,
          dosDateTime: dosDateTime,
          crc32: crc.value,
          compressedSize: compressedSize,
          uncompressedSize: uncompressedSize,
          localHeaderOffset: headerPosition.offsetInDisk,
          versionMadeBy: _versionMadeByUnix,
          versionNeeded: versionNeeded,
          externalAttributes: externalAttributes,
          internalAttributes: 0,
          zip64Sizes: zip64Sizes,
          diskNumber: headerPosition.diskNumber,
        ),
      );
    } catch (error, stackTrace) {
      _recordFailure(error, stackTrace);
      rethrow;
    } finally {
      engine?.close();
    }
  }

  Future<void> _addSourceEncrypted({
    required String name,
    required _EncodedName encoded,
    required int dosDateTime,
    required ZipCompression compression,
    required int level,
    required AsyncSource source,
    required Uint8List userExtra,
    required int externalAttributes,
    required ZipEncryptionOptions encryption,
  }) async {
    _throwIfFailed();
    final isAes = encryption.encryption._isAes;
    final encryptionExtra = isAes
        ? _buildAesExtra(
            strength: encryption.encryption._aesStrength,
            compressionMethod: compression.method,
          )
        : Uint8List(0);
    final entryExtra = encryptionExtra.isEmpty
        ? userExtra
        : _concatBytes(<Uint8List>[encryptionExtra, userExtra]);
    final zip64Sizes = _zip64;
    final flags = encoded.flags | _flagDataDescriptor | _flagEncrypted;
    final method = isAes ? 99 : compression.method;
    final versionNeeded = isAes
        ? _versionAes
        : (zip64Sizes ? _versionZip64 : _versionDefault);
    final zip64Extra = zip64Sizes
        ? _buildZip64Extra(uncompressedSize: 0, compressedSize: 0)
        : Uint8List(0);
    final extra = _concatBytes(<Uint8List>[zip64Extra, entryExtra]);
    final header = _encodeLocalHeader(
      versionNeeded: versionNeeded,
      flags: flags,
      method: method,
      dosDateTime: dosDateTime,
      crc32: 0,
      compressedSize: zip64Sizes ? _maxUint32 : 0,
      uncompressedSize: zip64Sizes ? _maxUint32 : 0,
      nameBytes: encoded.nameBytes,
      extra: extra,
    );
    final preview = _previewRecordPosition(header.length);
    _checkCentralExtraLength(
      entryExtra,
      zip64Sizes: zip64Sizes,
      localHeaderOffset: preview.offsetInDisk,
      diskNumber: preview.diskNumber,
    );
    _reserveName(name);
    final encryptor = _createZipEncryptor(
      encryption,
      checkByte: (dosDateTime >>> 8) & 0xFF,
      random: _secureRandom,
    );
    DeflateEngine? engine;
    if (compression == ZipCompression.deflate) {
      engine = createDefaultCompressionCodec().createDeflater(level);
    }
    final crc = Crc32();
    final buffer = Buffer();
    var compressedSize = encryptor.headerLength;
    var uncompressedSize = 0;
    late final ({int diskNumber, int offsetInDisk}) headerPosition;
    try {
      headerPosition = await _writeRecord(header, entryName: name);
      await _writeBytes(encryptor.header);
      while (true) {
        final count = await source.read(buffer, 65536);
        if (count == -1) break;
        if (count == 0) throw StateError('Source returned 0 bytes');
        final chunk = buffer.readByteArray();
        crc.add(chunk);
        uncompressedSize += chunk.length;
        if (compression == ZipCompression.store) {
          final encrypted = Uint8List.fromList(chunk);
          encryptor.encrypt(encrypted, 0, encrypted.length);
          await _writeBytes(encrypted);
          compressedSize += encrypted.length;
        } else {
          engine!.addInput(chunk, 0, chunk.length);
          while (true) {
            final output = engine.pump();
            if (output != null) {
              if (output.isNotEmpty) {
                final encrypted = Uint8List.fromList(output);
                encryptor.encrypt(encrypted, 0, encrypted.length);
                await _writeBytes(encrypted);
                compressedSize += encrypted.length;
              }
              continue;
            }
            break;
          }
        }
      }
      if (engine != null) {
        engine.finishInput();
        while (true) {
          final output = engine.pump();
          if (output != null) {
            if (output.isNotEmpty) {
              final encrypted = Uint8List.fromList(output);
              encryptor.encrypt(encrypted, 0, encrypted.length);
              await _writeBytes(encrypted);
              compressedSize += encrypted.length;
            }
            continue;
          }
          if (engine.isFinished) break;
          throw ZipException('Deflate compressor stalled');
        }
      }
      final tag = encryptor.finish();
      if (tag.isNotEmpty) {
        await _writeBytes(tag);
        compressedSize += tag.length;
      }
      if (compressedSize > _maxSafeInteger ||
          uncompressedSize > _maxSafeInteger) {
        throw ZipException(
          'Entry size exceeds the supported integer range',
          entryName: name,
        );
      }
      if (!zip64Sizes &&
          (compressedSize >= _maxUint32 || uncompressedSize >= _maxUint32)) {
        throw ZipException(
          'Streamed entry exceeds the 32-bit ZIP limit; enable zip64',
          entryName: name,
        );
      }
      final crcField = isAes ? 0 : crc.value;
      final descriptor = _encodeDataDescriptor(
        crc32: crcField,
        compressedSize: compressedSize,
        uncompressedSize: uncompressedSize,
        zip64: zip64Sizes,
      );
      await _writeBytes(descriptor);
      _entries.add(
        _WrittenEntry(
          nameBytes: encoded.nameBytes,
          commentBytes: encoded.commentBytes,
          userExtra: entryExtra,
          flags: flags,
          method: method,
          dosDateTime: dosDateTime,
          crc32: crcField,
          compressedSize: compressedSize,
          uncompressedSize: uncompressedSize,
          localHeaderOffset: headerPosition.offsetInDisk,
          versionMadeBy: _versionMadeByUnix,
          versionNeeded: versionNeeded,
          externalAttributes: externalAttributes,
          internalAttributes: 0,
          zip64Sizes: zip64Sizes,
          diskNumber: headerPosition.diskNumber,
        ),
      );
    } catch (error, stackTrace) {
      _recordFailure(error, stackTrace);
      rethrow;
    } finally {
      engine?.close();
      encryptor.dispose();
    }
  }

  Future<void> _addDirectory(
    String name, {
    required _EncodedName encoded,
    required int dosDateTime,
    required Uint8List userExtra,
    required int externalAttributes,
  }) async {
    _throwIfFailed();
    final zip64Sizes = _zip64;
    final versionNeeded = zip64Sizes ? _versionZip64 : _versionDefault;
    final zip64Extra = zip64Sizes
        ? _buildZip64Extra(uncompressedSize: 0, compressedSize: 0)
        : Uint8List(0);
    final extra = _concatBytes(<Uint8List>[zip64Extra, userExtra]);
    final header = _encodeLocalHeader(
      versionNeeded: versionNeeded,
      flags: encoded.flags,
      method: ZipCompression.store.method,
      dosDateTime: dosDateTime,
      crc32: 0,
      compressedSize: zip64Sizes ? _maxUint32 : 0,
      uncompressedSize: zip64Sizes ? _maxUint32 : 0,
      nameBytes: encoded.nameBytes,
      extra: extra,
    );
    final preview = _previewRecordPosition(header.length);
    _checkCentralExtraLength(
      userExtra,
      zip64Sizes: zip64Sizes,
      localHeaderOffset: preview.offsetInDisk,
      diskNumber: preview.diskNumber,
    );
    _reserveName(name);
    late final ({int diskNumber, int offsetInDisk}) headerPosition;
    try {
      headerPosition = await _writeRecord(header, entryName: name);
    } catch (error, stackTrace) {
      _recordFailure(error, stackTrace);
      rethrow;
    }
    _entries.add(
      _WrittenEntry(
        nameBytes: encoded.nameBytes,
        commentBytes: encoded.commentBytes,
        userExtra: userExtra,
        flags: encoded.flags,
        method: ZipCompression.store.method,
        dosDateTime: dosDateTime,
        crc32: 0,
        compressedSize: 0,
        uncompressedSize: 0,
        localHeaderOffset: headerPosition.offsetInDisk,
        versionMadeBy: _versionMadeByUnix,
        versionNeeded: versionNeeded,
        externalAttributes: externalAttributes,
        internalAttributes: 0,
        zip64Sizes: zip64Sizes,
        diskNumber: headerPosition.diskNumber,
      ),
    );
  }

  ({int diskNumber, int offsetInDisk}) _previewRecordPosition(int length) {
    if (_partSize == null) {
      return (diskNumber: 0, offsetInDisk: _offset);
    }
    if (length > _partSize) {
      throw ZipException('Record exceeds partSize');
    }
    final used = _offset + (_spanningMarker && !_spanningMarkerWritten ? 4 : 0);
    var disk = _diskNumber;
    var offset = used;
    if (used + length > _partSize) {
      disk += 1;
      offset = 0;
    }
    return (diskNumber: disk, offsetInDisk: offset);
  }

  Future<void> _ensureSpanningMarker() async {
    if (!_spanningMarker || _spanningMarkerWritten) return;
    _spanningMarkerWritten = true;
    await _writeRaw(Uint8List.fromList(const <int>[0x50, 0x4B, 0x07, 0x08]));
  }

  Future<void> _writeRaw(Uint8List bytes) async {
    if (bytes.isEmpty) return;
    final buffer = Buffer()..writeBytes(bytes);
    await _sink.write(buffer, bytes.length);
    _offset += bytes.length;
  }

  Future<({int diskNumber, int offsetInDisk})> _writeRecord(
    Uint8List bytes, {
    String? entryName,
  }) async {
    if (_partSize == null) {
      final offset = _offset;
      await _writeRaw(bytes);
      return (diskNumber: 0, offsetInDisk: offset);
    }
    await _ensureSpanningMarker();
    if (bytes.length > _partSize) {
      throw ZipException(
        'Record of ${bytes.length} bytes exceeds partSize $_partSize',
        entryName: entryName,
      );
    }
    if (_offset + bytes.length > _partSize) {
      await _rotatePart();
    }
    final position = (diskNumber: _diskNumber, offsetInDisk: _offset);
    await _writeRaw(bytes);
    return position;
  }

  Future<void> _writeBytes(Uint8List bytes) async {
    if (bytes.isEmpty) return;
    if (_partSize == null) {
      await _writeRaw(bytes);
      return;
    }
    await _ensureSpanningMarker();
    var start = 0;
    while (start < bytes.length) {
      if (_offset >= _partSize) {
        await _rotatePart();
      }
      final space = _partSize - _offset;
      final remaining = bytes.length - start;
      final count = remaining < space ? remaining : space;
      await _writeRaw(Uint8List.sublistView(bytes, start, start + count));
      start += count;
    }
  }

  Future<void> _rotatePart() async {
    final current = _volumes.last;
    if (!current.flushAttempted) {
      current.flushAttempted = true;
      await current.sink.flush();
    }
    if (_closeSink && !current.closeAttempted) {
      current.closeAttempted = true;
      await current.sink.close();
    }
    final nextDisk = _diskNumber + 1;
    final nextSink = await _openPartSink!(nextDisk);
    _volumes.add(_WriterVolume(nextSink));
    _sink = nextSink;
    _diskNumber = nextDisk;
    _offset = 0;
  }

  Future<void> _closeVolumes({bool ignoreErrors = false}) async {
    Object? firstError;
    StackTrace? firstStackTrace;
    for (final volume in _volumes) {
      try {
        if (_closeSink) {
          if (!volume.closeAttempted) {
            volume.closeAttempted = true;
            await volume.sink.close();
          }
        } else if (!volume.flushAttempted) {
          volume.flushAttempted = true;
          await volume.sink.flush();
        }
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }
    if (!ignoreErrors && firstError != null) {
      Error.throwWithStackTrace(
        firstError,
        firstStackTrace ?? StackTrace.current,
      );
    }
  }

  Future<void> _finishMultiPartClose() async {
    final failure = _failure;
    if (failure != null) {
      await _closeVolumes(ignoreErrors: true);
      Error.throwWithStackTrace(failure, _failureStack ?? StackTrace.current);
    }
    try {
      await _ensureSpanningMarker();
      final centralCountPerDisk = <int, int>{};
      var centralSize = 0;
      var cdDisk = _diskNumber;
      var cdOffset = _offset;
      var hasCentral = false;
      for (final entry in _entries) {
        final record = _encodeCentralHeader(entry);
        final position = await _writeRecord(record);
        if (!hasCentral) {
          hasCentral = true;
          cdDisk = position.diskNumber;
          cdOffset = position.offsetInDisk;
        }
        centralSize += record.length;
        centralCountPerDisk[position.diskNumber] =
            (centralCountPerDisk[position.diskNumber] ?? 0) + 1;
      }

      bool needsZip64(int lastDisk) {
        return _zip64 ||
            _entries.length >= _maxUint16 ||
            cdOffset >= _maxUint32 ||
            centralSize >= _maxUint32 ||
            cdOffset + centralSize >= _maxUint32 ||
            lastDisk >= _maxUint16 ||
            cdDisk >= _maxUint16 ||
            _entries.any(
              (entry) =>
                  entry.zip64Sizes ||
                  entry.localHeaderOffset >= _maxUint32 ||
                  entry.diskNumber >= _maxUint16,
            );
      }

      while (true) {
        if (!hasCentral) {
          cdDisk = _diskNumber;
          cdOffset = _offset;
        }
        final candidateZip64 = needsZip64(_diskNumber);
        final endLength = (candidateZip64 ? 98 : 22) + _commentBytes.length;
        if (_offset + endLength <= _partSize!) break;
        await _rotatePart();
      }

      final lastDisk = _diskNumber;
      final archiveZip64 = needsZip64(lastDisk);
      final entriesOnDisk = centralCountPerDisk[lastDisk] ?? 0;
      final endRecords = _encodeEndRecords(
        entryCount: _entries.length,
        centralDirectoryOffset: cdOffset,
        centralDirectorySize: centralSize,
        zip64: archiveZip64,
        commentBytes: _commentBytes,
        diskNumber: lastDisk,
        centralDirectoryDisk: cdDisk,
        entriesOnDisk: entriesOnDisk,
        diskWithZip64: lastDisk,
        zip64OffsetInDisk: _offset,
        totalDisks: lastDisk + 1,
      );
      await _writeRaw(endRecords);
      if (!_volumes.last.flushAttempted) {
        _volumes.last.flushAttempted = true;
        await _sink.flush();
      }
      await _closeVolumes();
    } catch (error, stackTrace) {
      _recordFailure(error, stackTrace);
      await _closeVolumes(ignoreErrors: true);
      rethrow;
    }
  }

  void _reserveName(String name) {
    if (!_names.add(name)) {
      throw ArgumentError.value(name, 'name', 'duplicate entry name');
    }
  }

  static const int _zip64ExtraLength = 20;

  static void _checkUserExtraLength(
    Uint8List userExtra,
    int zip64ExtraLength, {
    int encryptionExtraLength = 0,
  }) {
    if (userExtra.length + zip64ExtraLength + encryptionExtraLength >
        _maxUint16) {
      throw ZipException('Local extra field exceeds 65535 bytes');
    }
  }

  static void _checkCentralExtraLength(
    Uint8List userExtra, {
    required bool zip64Sizes,
    required int localHeaderOffset,
    int diskNumber = 0,
  }) {
    var extraLength = userExtra.length;
    var zip64PayloadLength = 0;
    if (zip64Sizes) zip64PayloadLength += 16;
    if (localHeaderOffset >= _maxUint32) zip64PayloadLength += 8;
    if (diskNumber >= _maxUint16) zip64PayloadLength += 4;
    if (zip64PayloadLength > 0) {
      extraLength += 4 + zip64PayloadLength;
    }
    if (extraLength > _maxUint16) {
      throw ZipException('Extra field exceeds 65535 bytes');
    }
  }

  void _throwIfFailed() {
    if (_failure != null) {
      throw StateError('writer is in a failed state');
    }
  }

  void _recordFailure(Object error, StackTrace stackTrace) {
    if (_failure == null) {
      _failure = error;
      _failureStack = stackTrace;
    }
  }

  /// Finalizes the archive, flushes the sink, and optionally closes it.
  ///
  /// After a failure that happened after writing started, the archive cannot
  /// be finalized; this method closes the sink when configured and completes
  /// with the original error.
  Future<void> close() {
    final existing = _closeFuture;
    if (existing != null) return existing;
    if (isClosed) return Future<void>.value();
    markClosed();
    final future = _queue.schedule(_finishClose);
    _closeFuture = future;
    return future;
  }

  Future<void> _finishClose() async {
    if (_partSize != null) {
      return _finishMultiPartClose();
    }
    var sinkCloseAttempted = false;
    Future<void> closeSinkIfConfigured() async {
      if (!_closeSink || sinkCloseAttempted) return;
      sinkCloseAttempted = true;
      await _sink.close();
    }

    final failure = _failure;
    if (failure != null) {
      try {
        await closeSinkIfConfigured();
      } catch (_) {
        // Preserve the original failure.
      }
      Error.throwWithStackTrace(failure, _failureStack ?? StackTrace.current);
    }
    try {
      final central = BytesBuilder(copy: false);
      final centralDirectoryOffset = _offset;
      for (final entry in _entries) {
        central.add(_encodeCentralHeader(entry));
      }
      final centralBytes = central.takeBytes();
      await _writeBytes(centralBytes);
      final centralDirectorySize = centralBytes.length;
      final archiveZip64 =
          _zip64 ||
          _entries.length >= _maxUint16 ||
          centralDirectoryOffset >= _maxUint32 ||
          centralDirectorySize >= _maxUint32 ||
          centralDirectoryOffset + centralDirectorySize >= _maxUint32;
      final endRecords = _encodeEndRecords(
        entryCount: _entries.length,
        centralDirectoryOffset: centralDirectoryOffset,
        centralDirectorySize: centralDirectorySize,
        zip64: archiveZip64,
        commentBytes: _commentBytes,
      );
      await _writeBytes(endRecords);
      await _sink.flush();
      await closeSinkIfConfigured();
    } catch (error, stackTrace) {
      _recordFailure(error, stackTrace);
      try {
        await closeSinkIfConfigured();
      } catch (_) {
        // Preserve the original failure.
      }
      rethrow;
    }
  }

  static int _validateLevel(int level) {
    if (level < 0 || level > 9) {
      throw RangeError.range(level, 0, 9, 'compressionLevel');
    }
    return level;
  }

  int _resolveLevel(ZipCompression compression, int? level) {
    final resolved = _validateLevel(level ?? _defaultCompressionLevel);
    return compression == ZipCompression.store ? 0 : resolved;
  }

  static Uint8List _compressBytes(
    ZipCompression compression,
    int level,
    Uint8List data,
  ) {
    if (compression == ZipCompression.store) return data;
    final engine = createDefaultCompressionCodec().createDeflater(level);
    try {
      engine.addInput(data, 0, data.length);
      engine.finishInput();
      final output = BytesBuilder(copy: false);
      while (true) {
        final chunk = engine.pump();
        if (chunk != null) {
          if (chunk.isNotEmpty) output.add(chunk);
          continue;
        }
        if (engine.isFinished) break;
        throw ZipException('Deflate compressor stalled');
      }
      return output.takeBytes();
    } finally {
      engine.close();
    }
  }
}

final class _WriterVolume {
  _WriterVolume(this.sink);

  final AsyncSink sink;
  bool flushAttempted = false;
  bool closeAttempted = false;
}
