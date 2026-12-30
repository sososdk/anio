part of '../../anzip.dart';

int _readZip64Value(
  Uint8List data,
  int offset, {
  String? entryName,
  required int errorOffset,
}) {
  try {
    return _readUint64(data, offset);
  } on ZipException catch (error) {
    throw ZipException(
      error.message,
      entryName: entryName,
      offset: errorOffset,
      cause: error,
    );
  }
}

/// Sequentially parses a ZIP archive from a non-seekable [AsyncSource].
///
/// Unlike [ZipReader], this reader does not locate the central directory.
/// Instead it reads local file headers in archive order and streams entry data
/// while it is being received. Consequently only local-header metadata is
/// available: entry comments, external attributes, symbolic-link attributes,
/// and the archive comment are not exposed.
///
/// Store entries must contain their sizes in the local header or use a data
/// descriptor (general purpose bit 3), with or without a `PK\x07\x08` signature.
/// Non-encrypted Store descriptors and ZipCrypto/WinZip AES Store descriptors
/// are located by scanning for self-consistent size fields (encrypted descriptor
/// sizes include encryption header overhead and AES authentication trailers).
/// If the first word `0x08074B50` can be a signature or an unsigned CRC32, a
/// size-matching signed descriptor takes priority; otherwise a size-matching
/// unsigned layout at that offset throws [ZipException]. Deflate entries may
/// use a data descriptor decoded with the pure Dart inflater so bytes after the
/// compressed stream can be recovered. Other compression methods are rejected.
///
/// Because Store descriptors are located by self-consistent size fields, an
/// adversarial payload containing fake self-consistent size words could mimic
/// a descriptor boundary: CRC32, AES HMAC, and size checks catch this on reads,
/// but skipping entries deliberately does not verify CRC or HMAC tags so fake
/// candidates could be accepted during a skip. Use [ZipReader] with central
/// directory metadata for fully untrusted archives.
///
/// Encrypted entries can be decrypted by passing [password] (UTF-8 encoded;
/// an empty string is a valid empty password). ZipCrypto and WinZip AES
/// (AE-1/AE-2, AES-128/192/256) Store and Deflate entries are supported.
/// Missing passwords, malformed encryption metadata, and passwords that fail
/// the early ZipCrypto check byte or WinZip AES password verifier fail in
/// [nextEntry]. Because those early checks are short, a wrong password can
/// pass them and fail later during decompression, CRC32, or AES HMAC
/// verification while reading the entry. AES authentication tags are verified
/// at the end of the entry; closing an entry early skips final verification.
/// Plaintext produced before the end has not yet been authenticated, so callers
/// reading untrusted data incrementally should discard already consumed output
/// if a later read fails. Unencrypted entries ignore [password].
///
/// When `closeInput` is `true`, the reader owns [input] and [close] closes it.
/// A failed read leaves the reader in a failed state; close it to release
/// resources and (when configured) the input source. Calling [nextEntry] after
/// reaching the end returns `null`; it does not rewind or parse the central
/// directory.
///
/// The reader and its entries share one operation queue. Do not run overlapping
/// `nextEntry`, `close`, or entry read operations without awaiting the previous
/// future; a close call marks the reader closed immediately, so queued
/// operations that have not started will fail.
///
/// Deflate data descriptor entries use the pure Dart inflater. Their descriptor
/// uses 64-bit sizes when the local header contains a ZIP64 sentinel or ZIP64
/// extra record, and 32-bit sizes otherwise (the same applies to Store data
/// descriptors). When a read consumes all currently available output and that
/// completes the DEFLATE stream or locates the trailing Store descriptor, the
/// trailing descriptor is verified before the read returns.
final class ZipStreamReader with CloseGuard {
  /// Creates a sequential reader over [input].
  ///
  /// When [closeInput] is `true`, [close] also closes [input]; otherwise the
  /// caller remains responsible for closing it. Pass [password] to decrypt
  /// encrypted entries; unencrypted entries ignore it.
  ZipStreamReader(AsyncSource input, {bool closeInput = true, String? password})
    : _source = input,
      // ignore: prefer_initializing_formals
      _closeInput = closeInput,
      // ignore: prefer_initializing_formals
      _password = password,
      _input = _StreamInput(input);

  /// Creates a sequential reader over the concatenated logical byte stream of
  /// [parts] in order (disk 0 first).
  ///
  /// Use this for byte-split segments (such as `.zip.001` parts) or parts
  /// produced by `ZipWriter` with `partSize`. It concatenates the raw byte
  /// streams without inspecting disk numbers, so local headers, compressed
  /// data, and data descriptors may cross part boundaries; for PKZIP multi-disk
  /// random access with per-disk offset checks, use [ZipReader.openParts].
  ///
  /// An optional four-byte `PK\x07\x08` spanning signature at the very start of
  /// the global stream is skipped once. Later part starts are never stripped,
  /// so a data descriptor signature at the start of a part is preserved. Empty
  /// parts are skipped seamlessly.
  ///
  /// [parts] must not be empty; throws [ArgumentError] without closing any part
  /// otherwise. The list is copied defensively. Close and password behavior
  /// match [ZipStreamReader.new]: reaching a central directory or EOF does not
  /// close parts, failed reads do not close parts, and [close] closes all parts
  /// (including already exhausted or unread parts, attempting every close and
  /// rethrowing the first close error) only when [closeInput] is `true`.
  factory ZipStreamReader.fromParts(
    List<AsyncSource> parts, {
    bool closeInput = true,
    String? password,
  }) {
    if (parts.isEmpty) {
      throw ArgumentError.value(parts, 'parts', 'must not be empty');
    }
    final composite = _MultiPartStreamSource(parts);
    return ZipStreamReader(
      composite,
      closeInput: closeInput,
      password: password,
    );
  }

  final AsyncSource _source;
  final bool _closeInput;
  final String? _password;
  final _StreamInput _input;
  final OperationQueue _queue = OperationQueue();
  ZipStreamEntry? _entry;
  bool _atEnd = false;
  bool _failed = false;

  /// Reads the next entry in archive order, or returns `null` at the end.
  ///
  /// The end is reached at a clean EOF, a central-directory header, or an end
  /// of central directory record. Subsequent calls also return `null`. Any
  /// entry that was not fully read is skipped first; its remaining bytes are
  /// drained without verifying CRC32 or sizes, although structural errors such
  /// as a truncated entry or invalid data descriptor still fail. Skipping a
  /// data descriptor entry still decompresses its DEFLATE stream or scans the
  /// Store data to locate the descriptor, so untrusted archives can consume
  /// CPU proportional to their uncompressed size.
  Future<ZipStreamEntry?> nextEntry() => _queue.schedule(_nextEntry);

  /// Releases buffered data and the inflater, then closes the input source
  /// when `closeInput` is `true`.
  ///
  /// Repeated calls return the same future. The current entry is not drained
  /// and is not verified.
  Future<void> close() => closeOnce(() => _queue.schedule(() => _closeNow()));

  Future<ZipStreamEntry?> _nextEntry() async {
    checkOpen('reader is closed');
    if (_failed) throw StateError('reader is in a failed state');
    if (_atEnd) return null;
    try {
      final current = _entry;
      if (current != null) {
        await current._drainAndAbandon();
        _entry = null;
      }
      if (_atEnd) return null;

      final signatureBytes = await _input.readSignature();
      if (signatureBytes == null) {
        _atEnd = true;
        return null;
      }
      final signature = _readUint32(signatureBytes, 0);
      if (signature == _signatureCentralHeader ||
          signature == _signatureEndOfCentralDirectory ||
          signature == _signatureZip64EndOfCentralDirectory) {
        _atEnd = true;
        return null;
      }
      if (signature != _signatureLocalHeader) {
        throw ZipException(
          'Invalid local file header signature',
          offset: _input.position - 4,
        );
      }
      final header = await _parseLocalHeader();
      final entry = ZipStreamEntry._(
        reader: this,
        input: _input,
        header: header,
      );
      _entry = entry;
      return entry;
    } catch (error, stackTrace) {
      _failed = true;
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<_StreamHeader> _parseLocalHeader() async {
    final headerOffset = _input.position - 4;
    final fixed = await _input.readExactly(
      26,
      what: 'local file header',
      offset: headerOffset,
    );
    final flags = _readUint16(fixed, 2);
    final method = _readUint16(fixed, 4);
    final modTime = _readUint16(fixed, 6);
    final modDate = _readUint16(fixed, 8);
    final crc32 = _readUint32(fixed, 10);
    final compressed32 = _readUint32(fixed, 14);
    final uncompressed32 = _readUint32(fixed, 18);
    final nameLength = _readUint16(fixed, 22);
    final extraLength = _readUint16(fixed, 24);

    final nameBytes = await _input.readExactly(
      nameLength,
      what: 'entry name',
      entryName: null,
      offset: headerOffset,
    );
    final extra = await _input.readExactly(
      extraLength,
      what: 'local extra field',
      offset: headerOffset,
    );
    final dataOffset = _input.position;
    final String name;
    try {
      name = _decodeEntryText(nameBytes, flags, 'entry name');
    } on ZipException catch (error) {
      throw ZipException(error.message, offset: headerOffset, cause: error);
    }

    var zip64ExtraSeen = false;
    int? zip64Uncompressed;
    int? zip64Compressed;
    var extraOffset = 0;
    while (extraOffset < extra.length) {
      if (extraOffset + 4 > extra.length) {
        throw ZipException('Truncated extra field', offset: headerOffset);
      }
      final id = _readUint16(extra, extraOffset);
      final size = _readUint16(extra, extraOffset + 2);
      final payloadOffset = extraOffset + 4;
      final payloadEnd = payloadOffset + size;
      if (payloadEnd > extra.length) {
        throw ZipException(
          'Extra field exceeds the local header',
          offset: headerOffset,
        );
      }
      if (id == _zip64ExtraId) {
        zip64ExtraSeen = true;
        var offset = payloadOffset;
        if (uncompressed32 == _maxUint32) {
          if (offset + 8 > payloadEnd) {
            throw ZipException(
              'Missing ZIP64 uncompressed size',
              offset: headerOffset,
            );
          }
          zip64Uncompressed = _readZip64Value(
            extra,
            offset,
            entryName: name,
            errorOffset: headerOffset,
          );
          offset += 8;
        }
        if (compressed32 == _maxUint32) {
          if (offset + 8 > payloadEnd) {
            throw ZipException(
              'Missing ZIP64 compressed size',
              offset: headerOffset,
            );
          }
          zip64Compressed = _readZip64Value(
            extra,
            offset,
            entryName: name,
            errorOffset: headerOffset,
          );
        }
      }
      extraOffset = payloadEnd;
    }

    final isZip64 =
        uncompressed32 == _maxUint32 ||
        compressed32 == _maxUint32 ||
        zip64ExtraSeen;
    final hasDataDescriptor = (flags & _flagDataDescriptor) != 0;
    final encryptionInfo = _parseCentralEncryptionInfo(
      method: method,
      flags: flags,
      extra: extra,
    );
    if (encryptionInfo != null &&
        encryptionInfo.kind == _ZipEncryptionKind.unsupported) {
      throw ZipException(
        encryptionInfo.error ?? 'Encrypted entries are not supported',
        offset: headerOffset,
      );
    }
    final isEncrypted = encryptionInfo != null;
    final isAes = encryptionInfo?.kind == _ZipEncryptionKind.winZipAes;
    final int effectiveMethod;
    final ZipCompression? compression;
    if (isAes) {
      effectiveMethod = encryptionInfo!.aesCompressionMethod!;
      compression = ZipCompression.fromMethod(effectiveMethod);
    } else {
      effectiveMethod = method;
      compression = ZipCompression.fromMethod(method);
    }
    if (compression == null) {
      throw ZipException(
        'Unsupported compression method $effectiveMethod',
        offset: headerOffset,
      );
    }

    int? knownCrc;
    int? knownCompressed;
    int? knownUncompressed;
    if (!hasDataDescriptor) {
      if (uncompressed32 == _maxUint32 && zip64Uncompressed == null) {
        throw ZipException(
          'Missing ZIP64 uncompressed size',
          offset: headerOffset,
        );
      }
      if (compressed32 == _maxUint32 && zip64Compressed == null) {
        throw ZipException(
          'Missing ZIP64 compressed size',
          offset: headerOffset,
        );
      }
      knownCrc = crc32;
      knownCompressed = zip64Compressed ?? compressed32;
      knownUncompressed = zip64Uncompressed ?? uncompressed32;
      if (!isEncrypted &&
          compression == ZipCompression.store &&
          knownCompressed != knownUncompressed) {
        throw ZipException(
          'Stored entry has mismatched compressed and uncompressed sizes',
          offset: headerOffset,
        );
      }
    }

    var headerOverhead = 0;
    var trailerOverhead = 0;
    var verifyCrc = true;
    int? knownCiphertext;
    if (isEncrypted) {
      final keyLength = isAes
          ? switch (encryptionInfo.aesStrength!) {
              1 => 16,
              2 => 24,
              _ => 32,
            }
          : 0;
      if (isAes) {
        headerOverhead = keyLength ~/ 2 + 2;
        trailerOverhead = 10;
        verifyCrc = encryptionInfo.aesVersion == 1;
      } else {
        headerOverhead = 12;
      }
      if (!hasDataDescriptor) {
        final ciphertextSize =
            knownCompressed! - headerOverhead - trailerOverhead;
        if (ciphertextSize < 0) {
          throw ZipException(
            'Encrypted entry is truncated',
            entryName: name,
            offset: headerOffset,
          );
        }
        if (compression == ZipCompression.store &&
            ciphertextSize != knownUncompressed) {
          throw ZipException(
            'Stored entry has mismatched compressed and uncompressed sizes',
            entryName: name,
            offset: headerOffset,
          );
        }
        knownCiphertext = ciphertextSize;
      }
      if (_password == null) {
        throw ZipException(
          'Password required for encrypted entry',
          entryName: name,
          offset: headerOffset,
        );
      }
      final passwordBytes = Uint8List.fromList(utf8.encode(_password));
      _ZipDecryptor? decryptor;
      try {
        if (!isAes) {
          final encryptedHeader = await _input.readExactly(
            12,
            what: 'encryption header',
            entryName: name,
            offset: headerOffset,
          );
          final zipCrypto = _ZipCryptoDecryptor(passwordBytes);
          decryptor = zipCrypto;
          final plainHeader = zipCrypto.decryptHeader(encryptedHeader);
          final expectedCheck =
              (hasDataDescriptor ? (modTime >>> 8) : (crc32 >>> 24)) & 0xFF;
          if (!_constantTimeEquals(
            Uint8List.fromList(<int>[plainHeader[11]]),
            <int>[expectedCheck],
          )) {
            throw ZipException(
              'Invalid password',
              entryName: name,
              offset: headerOffset,
            );
          }
        } else {
          final saltLength = keyLength ~/ 2;
          final saltAndVerifier = await _input.readExactly(
            saltLength + 2,
            what: 'encryption header',
            entryName: name,
            offset: headerOffset,
          );
          final salt = Uint8List.sublistView(saltAndVerifier, 0, saltLength);
          final passwordVerifier = Uint8List.sublistView(
            saltAndVerifier,
            saltLength,
          );
          final derived = _deriveAesMaterial(passwordBytes, salt, keyLength);
          try {
            final derivedVerifier = Uint8List.sublistView(
              derived,
              2 * keyLength,
            );
            if (!_constantTimeEquals(derivedVerifier, passwordVerifier)) {
              throw ZipException(
                'Invalid password',
                entryName: name,
                offset: headerOffset,
              );
            }
            decryptor = _WinZipAesDecryptor.fromDerived(
              derived,
              keyLength,
              verifyCrc: encryptionInfo.aesVersion == 1,
            );
          } finally {
            derived.fillRange(0, derived.length, 0);
          }
        }
        return _StreamHeader(
          name: name,
          flags: flags,
          compressionMethod: method,
          compression: compression,
          lastModified: _decodeDosDateTime((modDate << 16) | modTime),
          extra: Uint8List.fromList(extra),
          isDirectory: name.endsWith('/'),
          hasDataDescriptor: hasDataDescriptor,
          isZip64: isZip64,
          crc32: knownCrc,
          compressedSize: knownCompressed,
          uncompressedSize: knownUncompressed,
          dataOffset: _input.position,
          isEncrypted: true,
          isAes: isAes,
          verifyCrc: verifyCrc,
          headerOverhead: headerOverhead,
          trailerOverhead: trailerOverhead,
          ciphertextSize: knownCiphertext,
          decryptor: decryptor,
        );
      } catch (error) {
        decryptor?.dispose();
        rethrow;
      } finally {
        passwordBytes.fillRange(0, passwordBytes.length, 0);
      }
    }

    return _StreamHeader(
      name: name,
      flags: flags,
      compressionMethod: method,
      compression: compression,
      lastModified: _decodeDosDateTime((modDate << 16) | modTime),
      extra: Uint8List.fromList(extra),
      isDirectory: name.endsWith('/'),
      hasDataDescriptor: hasDataDescriptor,
      isZip64: isZip64,
      crc32: knownCrc,
      compressedSize: knownCompressed,
      uncompressedSize: knownUncompressed,
      dataOffset: dataOffset,
      isEncrypted: false,
      isAes: false,
      verifyCrc: true,
      headerOverhead: 0,
      trailerOverhead: 0,
      ciphertextSize: knownCompressed,
      decryptor: null,
    );
  }

  Future<void> _closeNow() async {
    final current = _entry;
    _entry = null;
    if (current != null) current._abandonWithoutDraining();
    _input.clear();
    if (_closeInput) await _source.close();
  }
}

/// A sequentially read ZIP entry whose content is an [AsyncSource].
///
/// The entry streams data from the parent [ZipStreamReader]; reading it does
/// not allocate the whole entry in memory. When the stream reaches the end of
/// the entry, its CRC32 and uncompressed size are verified. For entries using
/// a data descriptor, the descriptor's compressed and uncompressed sizes are
/// verified as well.
///
/// Entry metadata comes only from the local file header. Therefore
/// [crc32], [compressedSize], and [uncompressedSize] are `null` for data
/// descriptor entries until the entry has been read to completion. There is no
/// entry comment, external attribute, or symbolic-link metadata. Call [close]
/// before [ZipStreamReader.nextEntry] to skip the remaining data without
/// verification; `nextEntry` also skips an entry that was left open. For data
/// descriptor entries, when a read consumes all currently available output and
/// that completes the DEFLATE stream or locates the Store descriptor, the
/// trailing descriptor is verified before the read returns. This may read
/// additional source bytes; if that check fails, bytes from the successful
/// part of this `read` may already have been written to [read]'s sink, so
/// callers should discard sink contents after an error.
///
/// Entry operations are serialized on the parent reader's operation queue.
/// A close call marks the entry closed immediately, so queued operations that
/// have not started will fail.
/// Deflate data descriptor entries use the pure Dart inflater. Descriptors use
/// 64-bit sizes when the local header contains a ZIP64 sentinel or ZIP64 extra
/// record, and 32-bit sizes otherwise. Store data descriptors may be signed
/// (`PK\x07\x08`) or unsigned, and encrypted (ZipCrypto/WinZip AES) or
/// non-encrypted. For encrypted entries, descriptor `compressedSize` includes
/// encryption header overhead and authentication trailers. If `0x08074B50`
/// could be either signature or unsigned CRC32, size-matching signed layouts
/// take priority; an unsigned-only size match at that word is rejected.
final class ZipStreamEntry with CloseGuard implements AsyncSource {
  ZipStreamEntry._({
    required this._reader,
    required this._input,
    required this._header,
  });

  static const int _readChunkSize = 16384;

  final ZipStreamReader _reader;
  final _StreamInput _input;
  final _StreamHeader _header;
  final Buffer _output = Buffer();
  final Crc32 _crc = Crc32();
  InflateEngine? _engine;
  Uint8List? _pendingRawChunk;
  int _compressedFed = 0;
  int _produced = 0;
  int? _actualCrc;
  int? _actualCompressedSize;
  int? _actualUncompressedSize;
  bool _inputFinished = false;
  bool _finished = false;
  bool _failed = false;
  bool _active = true;

  /// The entry name decoded from the local file header.
  String get name => _header.name;

  /// Whether the entry name ends with `/`.
  bool get isDirectory => _header.isDirectory;

  /// Whether the entry is encrypted (ZipCrypto or WinZip AES).
  bool get isEncrypted => _header.isEncrypted;

  /// The numeric compression method from the local file header.
  ///
  /// WinZip AES entries store method `99` here; the effective compression
  /// method is exposed by [compression].
  int get compressionMethod => _header.compressionMethod;

  /// The parsed compression method.
  ///
  /// For WinZip AES entries this is the effective Store/Deflate method from
  /// the `0x9901` extra field.
  ZipCompression get compression => _header.compression;

  /// The general purpose bit flags from the local file header.
  int get flags => _header.flags;

  /// Whether the local file header uses a data descriptor.
  bool get hasDataDescriptor => _header.hasDataDescriptor;

  /// The DOS modification time, or `null` when absent or invalid.
  DateTime? get lastModified => _header.lastModified;

  /// Whether the local file header uses ZIP64 fields.
  bool get isZip64 => _header.isZip64;

  /// The raw local extra-field bytes.
  Uint8List get extra => _header.extra;

  /// The entry CRC32, or `null` until known.
  int? get crc32 => _header.crc32 ?? _actualCrc;

  /// The compressed size in bytes, or `null` until known.
  int? get compressedSize => _header.compressedSize ?? _actualCompressedSize;

  /// The uncompressed size in bytes, or `null` until known.
  int? get uncompressedSize =>
      _header.uncompressedSize ?? _actualUncompressedSize;

  @override
  Future<int> read(Buffer sink, int byteCount) {
    return _reader._queue.schedule(() async {
      RangeError.checkNotNegative(byteCount, 'byteCount');
      checkOpen('entry is closed');
      if (_reader.isClosed) throw StateError('reader is closed');
      if (_reader._failed) throw StateError('reader is in a failed state');
      if (_failed) throw StateError('entry is in an error state');
      if (!_active) throw StateError('entry is no longer active');
      if (byteCount == 0) return 0;
      try {
        while (_output.isEmpty) {
          if (_finished) return -1;
          final hasOutput = await _produce();
          if (!hasOutput) {
            if (_finished) return -1;
            throw StateError('Source returned 0 bytes');
          }
        }
        final count = byteCount < _output.length ? byteCount : _output.length;
        final readCount = _output.read(sink, count);
        if (readCount <= 0) throw StateError('Source returned 0 bytes');
        if (_output.isEmpty &&
            !_finished &&
            !_failed &&
            _header.hasDataDescriptor) {
          // Advancing to the end of the current output may complete the
          // DEFLATE stream. Verify the trailing descriptor before reporting
          // that the caller has consumed every currently available byte.
          final hasMoreOutput = await _produce();
          if (!hasMoreOutput && !_finished) {
            throw StateError('Source returned 0 bytes');
          }
        }
        return readCount;
      } catch (error, stackTrace) {
        _failed = true;
        _reader._failed = true;
        _output.clear();
        Error.throwWithStackTrace(error, stackTrace);
      }
    });
  }

  /// Marks the entry closed without draining or verifying remaining data.
  ///
  /// Repeated calls return the same future. The parent reader closes the
  /// underlying inflater when it moves to the next entry or closes.
  @override
  Future<void> close() => closeOnce(
    () => _reader._queue.schedule(() async {
      _active = false;
      _output.clear();
      if (!_header.hasDataDescriptor) {
        _engine?.close();
        _engine = null;
        _header.decryptor?.dispose();
      }
    }),
  );

  InflateEngine _ensureEngine() {
    final existing = _engine;
    if (existing != null) return existing;
    final engine = _header.hasDataDescriptor
        ? DartInflateEngine()
        : createDefaultCompressionCodec().createInflater();
    _engine = engine;
    return engine;
  }

  Future<bool> _produce() async {
    if (_header.compression == ZipCompression.store) {
      return _header.hasDataDescriptor
          ? _produceStoreDescriptor()
          : _produceStore();
    }
    return _header.hasDataDescriptor
        ? _produceDeflateDescriptor()
        : _produceDeflateKnown();
  }

  Future<bool> _produceStore() async {
    final size = _header.uncompressedSize!;
    if (_produced >= size) {
      if (!_finished) await _verifyKnown();
      return false;
    }
    final remaining = size - _produced;
    final byteCount = remaining < _readChunkSize ? remaining : _readChunkSize;
    final bytes = await _input.readExactly(
      byteCount,
      what: 'stored entry data',
      entryName: name,
      offset: _header.dataOffset,
    );
    _header.decryptor?.decrypt(bytes, 0, bytes.length);
    if (_header.verifyCrc) _crc.add(bytes);
    _produced += bytes.length;
    _compressedFed += bytes.length;
    _output.writeBytes(bytes);
    if (_produced == size) await _verifyKnown();
    return true;
  }

  Future<bool> _produceStoreDescriptor() async {
    final stoppedForOutput = await _scanStoreDescriptor(produceOutput: true);
    if (stoppedForOutput) return true;
    _finished = true;
    return _output.isNotEmpty;
  }

  Future<void> _drainStoreDescriptor() async {
    await _scanStoreDescriptor(produceOutput: false);
  }

  /// Locates the next self-consistent Store data descriptor (signed or unsigned)
  /// and consumes it, returning `false`; returns `true` early when producing
  /// output once enough ordinary data bytes have been buffered.
  ///
  /// A candidate commits once its size fields match the position-dependent
  /// expected values. Read paths verify AES authentication tags (when present),
  /// CRC32 (when applicable), and descriptor sizes; skip paths deliberately do
  /// not verify CRC32 or authentication tags.
  Future<bool> _scanStoreDescriptor({required bool produceOutput}) async {
    final signedLen = _header.isZip64 ? 24 : 16;
    final unsignedLen = _header.isZip64 ? 20 : 12;
    final sizeBytes = _header.isZip64 ? 8 : 4;
    final keepTail = signedLen + _header.trailerOverhead;
    final headerOverhead = _header.headerOverhead;
    final trailerOverhead = _header.trailerOverhead;
    var dataLength = _produced;

    int? readSize(Uint8List window, int offset) {
      try {
        return _header.isZip64
            ? _readUint64(window, offset)
            : _readUint32(window, offset);
      } on ZipException {
        return null;
      }
    }

    bool sizesMatch(
      Uint8List window,
      int start,
      int sizeBase, {
      required int expectedCompressed,
      required int expectedUncompressed,
    }) {
      final compressedOffset = start + sizeBase;
      final uncompressedOffset = compressedOffset + sizeBytes;
      final compressed = readSize(window, compressedOffset);
      final uncompressed = readSize(window, uncompressedOffset);
      return compressed != null &&
          uncompressed != null &&
          compressed == expectedCompressed &&
          uncompressed == expectedUncompressed;
    }

    Future<bool> consumeOrdinary(int count) async {
      var remaining = count;
      while (remaining > 0) {
        final step = remaining < _readChunkSize ? remaining : _readChunkSize;
        if (!produceOutput) {
          _input.discard(step);
        } else {
          final bytes = _input.take(step);
          if (_header.isEncrypted) {
            _header.decryptor!.decrypt(bytes, 0, bytes.length);
          }
          if (_header.verifyCrc) _crc.add(bytes);
          _produced += bytes.length;
          _output.writeBytes(bytes);
        }
        dataLength += step;
        remaining -= step;
        if (produceOutput && _output.length >= _readChunkSize) return true;
      }
      return false;
    }

    Future<void> commitCandidate(
      int index,
      int expectedCompressed,
      int expectedUncompressed,
    ) async {
      final plainLength = index - trailerOverhead;
      if (!produceOutput) {
        _input.discard(index);
        dataLength += plainLength;
      } else {
        final raw = _input.take(index);
        final plain = Uint8List.sublistView(raw, 0, plainLength);
        if (_header.isEncrypted && plainLength > 0) {
          _header.decryptor!.decrypt(plain, 0, plainLength);
        }
        if (trailerOverhead > 0) {
          final tag = Uint8List.sublistView(raw, plainLength, index);
          if (!_header.decryptor!.verifyTag(tag)) {
            throw ZipException(
              'Encrypted entry authentication failed',
              entryName: name,
              offset: _input.position,
            );
          }
        }
        if (_header.verifyCrc && plainLength > 0) _crc.add(plain);
        _produced += plainLength;
        dataLength += plainLength;
        if (plainLength > 0) _output.writeBytes(plain);
      }
      await _readDescriptor(
        verify: produceOutput,
        verifyCrc: _header.verifyCrc,
        expectedCrc: _crc.value,
        expectedCompressedSize: expectedCompressed,
        expectedUncompressedSize: expectedUncompressed,
      );
    }

    while (true) {
      final avail = _input.bufferedLength;
      if (avail >= 4) {
        final window = _input.peek(avail);
        for (var i = 0; i + 4 <= avail; i++) {
          final expectedUncompressed = dataLength + i - trailerOverhead;
          final expectedCompressed = headerOverhead + dataLength + i;
          if (_readUint32(window, i) == _signatureDataDescriptor) {
            if (i >= trailerOverhead && i + signedLen <= avail) {
              if (sizesMatch(
                window,
                i,
                8,
                expectedCompressed: expectedCompressed,
                expectedUncompressed: expectedUncompressed,
              )) {
                await commitCandidate(
                  i,
                  expectedCompressed,
                  expectedUncompressed,
                );
                return false;
              }
              // Complete signed candidate did not match. Only now compare the
              // unsigned layout (avoid misclassifying a partial signed record).
              if (i + unsignedLen <= avail &&
                  sizesMatch(
                    window,
                    i,
                    4,
                    expectedCompressed: expectedCompressed,
                    expectedUncompressed: expectedUncompressed,
                  )) {
                throw ZipException(
                  'Unsigned data descriptor CRC collides with its signature',
                  entryName: name,
                  offset: _input.position + i,
                );
              }
            }
          } else if (i >= trailerOverhead && i + unsignedLen <= avail) {
            if (sizesMatch(
              window,
              i,
              4,
              expectedCompressed: expectedCompressed,
              expectedUncompressed: expectedUncompressed,
            )) {
              await commitCandidate(
                i,
                expectedCompressed,
                expectedUncompressed,
              );
              return false;
            }
          }
        }
      }
      if (_input.eof) {
        throw ZipException(
          'Truncated data descriptor',
          entryName: name,
          offset: _input.position,
        );
      }
      if (avail > keepTail) {
        if (await consumeOrdinary(avail - keepTail)) return true;
      } else {
        // Request only one additional byte so a complete descriptor already in
        // the buffer can match on the next pass without waiting for extra bytes.
        await _input.ensure(avail + 1);
      }
    }
  }

  Future<bool> _produceDeflateKnown() async {
    final engine = _ensureEngine();
    while (true) {
      final chunk = _pumpEngine();
      if (chunk != null && chunk.isNotEmpty) {
        _acceptKnownOutput(chunk);
        if (engine.isFinished || _produced == _header.uncompressedSize) {
          await _finishDeflateKnown();
        }
        return _output.isNotEmpty;
      }
      if (engine.isFinished) {
        await _finishDeflateKnown();
        return _output.isNotEmpty;
      }
      if (_compressedFed < _header.ciphertextSize!) {
        await _feedDeflateKnown();
        continue;
      }
      if (!_inputFinished) {
        _inputFinished = true;
        _finishEngineInput();
        continue;
      }
      throw ZipException(
        'Truncated deflate stream',
        entryName: name,
        offset: _header.dataOffset,
      );
    }
  }

  Future<void> _finishDeflateKnown() async {
    final engine = _ensureEngine();
    while (true) {
      final chunk = _pumpEngine();
      if (chunk != null && chunk.isNotEmpty) {
        throw ZipException(
          'Entry data exceeds its declared uncompressed size',
          entryName: name,
          offset: _header.dataOffset,
        );
      }
      if (engine.isFinished) {
        final remaining = _header.ciphertextSize! - _compressedFed;
        if (remaining > 0) {
          await _consumeRemainingCiphertext(remaining);
        }
        await _verifyKnown();
        return;
      }
      if (_compressedFed < _header.ciphertextSize!) {
        await _feedDeflateKnown();
        continue;
      }
      if (!_inputFinished) {
        _inputFinished = true;
        _finishEngineInput();
        continue;
      }
      throw ZipException(
        'Truncated deflate stream',
        entryName: name,
        offset: _header.dataOffset,
      );
    }
  }

  Future<void> _consumeRemainingCiphertext(int count) async {
    if (_header.isEncrypted && _header.isAes) {
      var remaining = count;
      while (remaining > 0) {
        final byteCount = remaining < _readChunkSize
            ? remaining
            : _readChunkSize;
        final bytes = await _input.readExactly(
          byteCount,
          what: 'deflate entry data',
          entryName: name,
          offset: _header.dataOffset,
        );
        _header.decryptor!.authenticateOnly(bytes, 0, bytes.length);
        _compressedFed += bytes.length;
        remaining -= bytes.length;
      }
      return;
    }
    await _input.skip(
      count,
      what: 'deflate entry data',
      entryName: name,
      offset: _header.dataOffset,
    );
    _compressedFed += count;
  }

  Future<void> _feedDeflateKnown() async {
    final remaining = _header.ciphertextSize! - _compressedFed;
    final byteCount = remaining < _readChunkSize ? remaining : _readChunkSize;
    final bytes = await _input.readExactly(
      byteCount,
      what: 'deflate entry data',
      entryName: name,
      offset: _header.dataOffset,
    );
    _compressedFed += bytes.length;
    _header.decryptor?.decrypt(bytes, 0, bytes.length);
    _addEngineInput(bytes);
  }

  Future<bool> _produceDeflateDescriptor() async {
    final engine = _ensureEngine() as DartInflateEngine;
    while (true) {
      final chunk = _pumpEngine();
      if (chunk != null && chunk.isNotEmpty) {
        _acceptDescriptorOutput(chunk);
        if (engine.isFinished) {
          await _finishDeflateDescriptor();
        }
        return _output.isNotEmpty;
      }
      if (engine.isFinished) {
        await _finishDeflateDescriptor();
        return false;
      }
      if (!_input.eof) {
        if (_header.isEncrypted) {
          final pending = _pendingRawChunk;
          if (pending != null) {
            if (_header.isAes) {
              _header.decryptor!.authenticateOnly(pending, 0, pending.length);
            }
            _pendingRawChunk = null;
          }
        }
        final bytes = await _input.takeAvailable(_readChunkSize);
        if (bytes == null) {
          _inputFinished = true;
          _finishEngineInput();
          continue;
        }
        _compressedFed += bytes.length;
        if (_header.isEncrypted) {
          final plain = Uint8List.fromList(bytes);
          _header.decryptor!.decryptWithoutAuthentication(
            plain,
            0,
            plain.length,
          );
          _pendingRawChunk = bytes;
          _addEngineInput(plain);
        } else {
          _addEngineInput(bytes);
        }
        continue;
      }
      if (!_inputFinished) {
        _inputFinished = true;
        _finishEngineInput();
        continue;
      }
      throw ZipException(
        'Truncated deflate stream',
        entryName: name,
        offset: _header.dataOffset,
      );
    }
  }

  Future<void> _finishDeflateDescriptor() async {
    final engine = _ensureEngine() as DartInflateEngine;
    if (!engine.isFinished) {
      throw ZipException(
        'Truncated deflate stream',
        entryName: name,
        offset: _header.dataOffset,
      );
    }
    final leftover = engine.takeRemainingInput();
    final int consumedCompressed;
    if (_header.isEncrypted) {
      final pending = _pendingRawChunk;
      if (pending == null || leftover.length > pending.length) {
        throw ZipException(
          'Invalid deflate data',
          entryName: name,
          offset: _header.dataOffset,
        );
      }
      final consumedInPending = pending.length - leftover.length;
      if (_header.isAes && consumedInPending > 0) {
        _header.decryptor!.authenticateOnly(pending, 0, consumedInPending);
      }
      _input.pushback(Uint8List.sublistView(pending, consumedInPending));
      _pendingRawChunk = null;
      consumedCompressed = _compressedFed - leftover.length;
      if (_header.isAes) {
        final tag = await _input.readExactly(
          _header.trailerOverhead,
          what: 'authentication tag',
          entryName: name,
          offset: _header.dataOffset,
        );
        if (!_header.decryptor!.verifyTag(tag)) {
          throw ZipException(
            'Encrypted entry authentication failed',
            entryName: name,
            offset: _header.dataOffset,
          );
        }
      }
    } else {
      _input.pushback(leftover);
      consumedCompressed = _compressedFed - leftover.length;
    }
    final expectedCompressedSize = _header.isEncrypted
        ? _header.headerOverhead + consumedCompressed + _header.trailerOverhead
        : consumedCompressed;
    await _readDescriptor(
      verify: true,
      verifyCrc: _header.verifyCrc,
      expectedCrc: _crc.value,
      expectedCompressedSize: expectedCompressedSize,
      expectedUncompressedSize: _produced,
    );
    _finished = true;
  }

  Future<void> _readDescriptor({
    required bool verify,
    bool verifyCrc = true,
    int? expectedCrc,
    int? expectedCompressedSize,
    int? expectedUncompressedSize,
  }) async {
    final descriptorOffset = _input.position;
    final first = await _input.readExactly(
      4,
      what: 'data descriptor',
      entryName: name,
      offset: descriptorOffset,
    );
    final firstValue = _readUint32(first, 0);
    final hasSignature = firstValue == _signatureDataDescriptor;
    int crc;
    if (hasSignature) {
      final crcBytes = await _input.readExactly(
        4,
        what: 'data descriptor CRC32',
        entryName: name,
        offset: descriptorOffset,
      );
      crc = _readUint32(crcBytes, 0);
    } else {
      crc = firstValue;
    }

    int compressedSize;
    int uncompressedSize;
    if (_header.isZip64) {
      final compressedBytes = await _input.readExactly(
        8,
        what: 'data descriptor compressed size',
        entryName: name,
        offset: descriptorOffset,
      );
      compressedSize = _readZip64Value(
        compressedBytes,
        0,
        entryName: name,
        errorOffset: descriptorOffset,
      );
      final uncompressedBytes = await _input.readExactly(
        8,
        what: 'data descriptor uncompressed size',
        entryName: name,
        offset: descriptorOffset,
      );
      uncompressedSize = _readZip64Value(
        uncompressedBytes,
        0,
        entryName: name,
        errorOffset: descriptorOffset,
      );
    } else {
      final compressedBytes = await _input.readExactly(
        4,
        what: 'data descriptor compressed size',
        entryName: name,
        offset: descriptorOffset,
      );
      compressedSize = _readUint32(compressedBytes, 0);
      final uncompressedBytes = await _input.readExactly(
        4,
        what: 'data descriptor uncompressed size',
        entryName: name,
        offset: descriptorOffset,
      );
      uncompressedSize = _readUint32(uncompressedBytes, 0);
    }

    if (!verify) return;
    if (verifyCrc && crc != expectedCrc) {
      throw ZipException(
        'CRC32 mismatch: expected 0x${expectedCrc!.toRadixString(16)}, '
        'got 0x${crc.toRadixString(16)}',
        entryName: name,
        offset: descriptorOffset,
      );
    }
    if (compressedSize != expectedCompressedSize) {
      throw ZipException(
        'Compressed size mismatch: expected $expectedCompressedSize, '
        'got $compressedSize',
        entryName: name,
        offset: descriptorOffset,
      );
    }
    if (uncompressedSize != expectedUncompressedSize) {
      throw ZipException(
        'Uncompressed size mismatch: expected $expectedUncompressedSize, '
        'got $uncompressedSize',
        entryName: name,
        offset: descriptorOffset,
      );
    }
    _actualCrc = crc;
    _actualCompressedSize = compressedSize;
    _actualUncompressedSize = uncompressedSize;
  }

  void _acceptKnownOutput(Uint8List chunk) {
    final expected = _header.uncompressedSize!;
    if (_produced + chunk.length > expected) {
      throw ZipException(
        'Entry data exceeds its declared uncompressed size',
        entryName: name,
        offset: _header.dataOffset,
      );
    }
    if (_header.verifyCrc) _crc.add(chunk);
    _produced += chunk.length;
    _output.writeBytes(chunk);
  }

  void _acceptDescriptorOutput(Uint8List chunk) {
    if (_header.verifyCrc) _crc.add(chunk);
    _produced += chunk.length;
    _output.writeBytes(chunk);
  }

  Future<void> _verifyKnown() async {
    final expectedSize = _header.uncompressedSize!;
    if (_produced != expectedSize) {
      throw ZipException(
        'Entry size mismatch: expected $expectedSize bytes, got $_produced',
        entryName: name,
        offset: _header.dataOffset,
      );
    }
    final decryptor = _header.decryptor;
    if (decryptor != null && _header.trailerOverhead > 0) {
      final tag = await _input.readExactly(
        decryptor.authTagLength,
        what: 'authentication tag',
        entryName: name,
        offset: _header.dataOffset,
      );
      if (!decryptor.verifyTag(tag)) {
        throw ZipException(
          'Encrypted entry authentication failed',
          entryName: name,
          offset: _header.dataOffset,
        );
      }
    }
    if (_header.verifyCrc) {
      final expectedCrc = _header.crc32!;
      if (_crc.value != expectedCrc) {
        throw ZipException(
          'CRC32 mismatch: expected 0x${expectedCrc.toRadixString(16)}, '
          'got 0x${_crc.value.toRadixString(16)}',
          entryName: name,
          offset: _header.dataOffset,
        );
      }
    }
    _finished = true;
    _actualCrc = _header.crc32;
    _actualCompressedSize = _header.compressedSize;
    _actualUncompressedSize = expectedSize;
  }

  void _addEngineInput(Uint8List bytes) {
    try {
      _engine!.addInput(bytes, 0, bytes.length);
    } on FormatException catch (error) {
      throw ZipException(
        'Invalid deflate data',
        entryName: name,
        offset: _header.dataOffset,
        cause: error,
      );
    }
  }

  void _finishEngineInput() {
    try {
      _engine!.finishInput();
    } on StateError catch (error) {
      throw ZipException(
        'Deflate decompression failed',
        entryName: name,
        offset: _header.dataOffset,
        cause: error,
      );
    }
  }

  Uint8List? _pumpEngine() {
    try {
      return _engine!.pump();
    } on ZipException {
      rethrow;
    } on FormatException catch (error) {
      throw ZipException(
        'Invalid deflate data',
        entryName: name,
        offset: _header.dataOffset,
        cause: error,
      );
    } on StateError catch (error) {
      throw ZipException(
        'Deflate decompression failed',
        entryName: name,
        offset: _header.dataOffset,
        cause: error,
      );
    }
  }

  Future<void> _drainAndAbandon() async {
    try {
      if (!_finished && !_failed) {
        if (_header.hasDataDescriptor) {
          if (_header.compression == ZipCompression.store) {
            await _drainStoreDescriptor();
          } else {
            await _drainDeflateDescriptor();
          }
        } else {
          await _skipKnownData();
        }
      }
    } finally {
      _abandonWithoutDraining();
    }
  }

  Future<void> _skipKnownData() async {
    final remaining = _header.ciphertextSize! - _compressedFed;
    if (remaining > 0) {
      await _input.skip(
        remaining,
        what: 'entry data',
        entryName: name,
        offset: _header.dataOffset,
      );
    }
    if (_header.trailerOverhead > 0) {
      await _input.skip(
        _header.trailerOverhead,
        what: 'authentication tag',
        entryName: name,
        offset: _header.dataOffset,
      );
    }
  }

  Future<void> _drainDeflateDescriptor() async {
    final engine = _ensureEngine() as DartInflateEngine;
    while (true) {
      final chunk = _pumpEngine();
      if (chunk != null && chunk.isNotEmpty) continue;
      if (engine.isFinished) {
        final leftover = engine.takeRemainingInput();
        if (_header.isEncrypted) {
          final pending = _pendingRawChunk;
          if (pending == null || leftover.length > pending.length) {
            throw ZipException(
              'Invalid deflate data',
              entryName: name,
              offset: _header.dataOffset,
            );
          }
          final consumedInPending = pending.length - leftover.length;
          _input.pushback(Uint8List.sublistView(pending, consumedInPending));
          _pendingRawChunk = null;
          if (_header.trailerOverhead > 0) {
            await _input.skip(
              _header.trailerOverhead,
              what: 'authentication tag',
              entryName: name,
              offset: _header.dataOffset,
            );
          }
        } else {
          _input.pushback(leftover);
        }
        await _readDescriptor(verify: false);
        return;
      }
      if (!_input.eof) {
        final bytes = await _input.takeAvailable(_readChunkSize);
        if (bytes == null) {
          _inputFinished = true;
          _finishEngineInput();
          continue;
        }
        _compressedFed += bytes.length;
        if (_header.isEncrypted) {
          _pendingRawChunk = null;
          final plain = Uint8List.fromList(bytes);
          _header.decryptor!.decryptWithoutAuthentication(
            plain,
            0,
            plain.length,
          );
          _pendingRawChunk = bytes;
          _addEngineInput(plain);
        } else {
          _addEngineInput(bytes);
        }
        continue;
      }
      if (!_inputFinished) {
        _inputFinished = true;
        _finishEngineInput();
        continue;
      }
      throw ZipException(
        'Truncated deflate stream',
        entryName: name,
        offset: _header.dataOffset,
      );
    }
  }

  void _abandonWithoutDraining() {
    _active = false;
    _pendingRawChunk = null;
    _engine?.close();
    _engine = null;
    _header.decryptor?.dispose();
    _output.clear();
    if (!beginClose()) return;
  }
}

final class _StreamHeader {
  const _StreamHeader({
    required this.name,
    required this.flags,
    required this.compressionMethod,
    required this.compression,
    required this.lastModified,
    required this.extra,
    required this.isDirectory,
    required this.hasDataDescriptor,
    required this.isZip64,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.dataOffset,
    required this.isEncrypted,
    required this.isAes,
    required this.verifyCrc,
    required this.headerOverhead,
    required this.trailerOverhead,
    required this.ciphertextSize,
    required this.decryptor,
  });

  final String name;
  final int flags;
  final int compressionMethod;
  final ZipCompression compression;
  final DateTime? lastModified;
  final Uint8List extra;
  final bool isDirectory;
  final bool hasDataDescriptor;
  final bool isZip64;
  final int? crc32;
  final int? compressedSize;
  final int? uncompressedSize;
  final int dataOffset;
  final bool isEncrypted;
  final bool isAes;
  final bool verifyCrc;
  final int headerOverhead;
  final int trailerOverhead;
  final int? ciphertextSize;
  final _ZipDecryptor? decryptor;
}

final class _StreamInput {
  _StreamInput(this._source);

  static const int chunkSize = 16384;

  final AsyncSource _source;
  final Buffer _readBuffer = Buffer();
  final List<Uint8List> _chunks = <Uint8List>[];
  int _chunkIndex = 0;
  int _chunkOffset = 0;
  int _buffered = 0;
  Uint8List? _pushback;
  int _pushbackOffset = 0;
  bool _eof = false;
  int _position = 0;

  bool get eof => _eof;
  int get position => _position;

  bool get _hasPushback =>
      _pushback != null && _pushbackOffset < _pushback!.length;

  int get bufferedLength =>
      (_hasPushback ? _pushback!.length - _pushbackOffset : 0) + _buffered;

  Future<bool> ensure(int count) async {
    RangeError.checkNotNegative(count, 'count');
    if (bufferedLength >= count) return true;
    if (_eof) return false;
    while (bufferedLength < count) {
      final readCount = await _source.read(_readBuffer, chunkSize);
      if (readCount == -1) {
        _eof = true;
        return false;
      }
      if (readCount == 0) throw StateError('Source returned 0 bytes');
      final bytes = _readBuffer.readByteArray();
      if (bytes.isEmpty) throw StateError('Source returned 0 bytes');
      _compact();
      _chunks.add(bytes);
      _buffered += bytes.length;
    }
    return true;
  }

  Uint8List take(int count) {
    RangeError.checkNotNegative(count, 'count');
    if (count == 0) return Uint8List(0);
    if (count > bufferedLength) {
      throw StateError('Not enough buffered bytes');
    }
    final output = BytesBuilder(copy: false);
    var remaining = count;
    while (remaining > 0 && _hasPushback) {
      final bytes = _pushback!;
      final take = remaining < bytes.length - _pushbackOffset
          ? remaining
          : bytes.length - _pushbackOffset;
      output.add(
        Uint8List.fromList(
          Uint8List.sublistView(bytes, _pushbackOffset, _pushbackOffset + take),
        ),
      );
      _pushbackOffset += take;
      _position += take;
      remaining -= take;
      if (_pushbackOffset == bytes.length) {
        _pushback = null;
        _pushbackOffset = 0;
      }
    }
    while (remaining > 0) {
      if (_chunkIndex >= _chunks.length) {
        throw StateError('Not enough buffered bytes');
      }
      final chunk = _chunks[_chunkIndex];
      final available = chunk.length - _chunkOffset;
      if (available == 0) {
        _chunkIndex++;
        _chunkOffset = 0;
        continue;
      }
      final take = remaining < available ? remaining : available;
      output.add(
        Uint8List.fromList(
          Uint8List.sublistView(chunk, _chunkOffset, _chunkOffset + take),
        ),
      );
      _chunkOffset += take;
      _buffered -= take;
      _position += take;
      remaining -= take;
      if (_chunkOffset == chunk.length) {
        _chunkIndex++;
        _chunkOffset = 0;
      }
    }
    return output.takeBytes();
  }

  Future<Uint8List?> takeAvailable(int maxCount) async {
    RangeError.checkNotNegative(maxCount, 'maxCount');
    if (maxCount == 0) return Uint8List(0);
    if (bufferedLength == 0 && !await ensure(1)) return null;
    final count = maxCount < bufferedLength ? maxCount : bufferedLength;
    return take(count);
  }

  Uint8List peek(int count) {
    RangeError.checkNotNegative(count, 'count');
    if (count > bufferedLength) {
      throw StateError('Not enough buffered bytes');
    }
    if (count == 0) return Uint8List(0);
    final output = Uint8List(count);
    var written = 0;
    if (_hasPushback) {
      final bytes = _pushback!;
      final available = bytes.length - _pushbackOffset;
      final take = available < count ? available : count;
      output.setRange(0, take, bytes, _pushbackOffset);
      written = take;
    }
    var chunkIndex = _chunkIndex;
    var chunkOffset = _chunkOffset;
    while (written < count) {
      final chunk = _chunks[chunkIndex];
      if (chunkOffset >= chunk.length) {
        chunkIndex++;
        chunkOffset = 0;
        continue;
      }
      final available = chunk.length - chunkOffset;
      final remaining = count - written;
      final take = available < remaining ? available : remaining;
      output.setRange(written, written + take, chunk, chunkOffset);
      written += take;
      chunkOffset += take;
    }
    return output;
  }

  Future<Uint8List> readExactly(
    int count, {
    required String what,
    String? entryName,
    int? offset,
  }) async {
    final start = position;
    if (!await ensure(count)) {
      throw ZipException(
        'Truncated $what',
        entryName: entryName,
        offset: offset ?? start,
      );
    }
    return take(count);
  }

  Future<void> skip(
    int count, {
    required String what,
    String? entryName,
    int? offset,
  }) async {
    RangeError.checkNotNegative(count, 'count');
    var remaining = count;
    while (remaining > 0) {
      if (bufferedLength == 0 && !await ensure(1)) {
        throw ZipException(
          'Truncated $what',
          entryName: entryName,
          offset: offset ?? position,
        );
      }
      final available = bufferedLength;
      final take = remaining < available ? remaining : available;
      discard(take);
      remaining -= take;
    }
  }

  void discard(int count) {
    RangeError.checkNotNegative(count, 'count');
    if (count > bufferedLength) {
      throw StateError('Not enough buffered bytes');
    }
    var remaining = count;
    while (remaining > 0 && _hasPushback) {
      final bytes = _pushback!;
      final take = remaining < bytes.length - _pushbackOffset
          ? remaining
          : bytes.length - _pushbackOffset;
      _pushbackOffset += take;
      _position += take;
      remaining -= take;
      if (_pushbackOffset == bytes.length) {
        _pushback = null;
        _pushbackOffset = 0;
      }
    }
    while (remaining > 0) {
      if (_chunkIndex >= _chunks.length) {
        throw StateError('Not enough buffered bytes');
      }
      final chunk = _chunks[_chunkIndex];
      final available = chunk.length - _chunkOffset;
      if (available == 0) {
        _chunkIndex++;
        _chunkOffset = 0;
        continue;
      }
      final take = remaining < available ? remaining : available;
      _chunkOffset += take;
      _buffered -= take;
      _position += take;
      remaining -= take;
      if (_chunkOffset == chunk.length) {
        _chunkIndex++;
        _chunkOffset = 0;
      }
    }
  }

  void pushback(Uint8List bytes) {
    if (bytes.isEmpty) return;
    if (_pushback != null && _hasPushback) {
      final output = BytesBuilder(copy: false);
      output.add(
        Uint8List.fromList(Uint8List.sublistView(_pushback!, _pushbackOffset)),
      );
      output.add(Uint8List.fromList(bytes));
      _pushback = output.takeBytes();
      _pushbackOffset = 0;
    } else {
      _pushback = Uint8List.fromList(bytes);
      _pushbackOffset = 0;
    }
    _position -= bytes.length;
  }

  Future<Uint8List?> readSignature() async {
    final start = position;
    if (!await ensure(4)) {
      if (bufferedLength == 0 && _eof) return null;
      throw ZipException(
        'Truncated local file header signature',
        offset: start,
      );
    }
    return take(4);
  }

  void _compact() {
    if (_chunkIndex == 0 && _chunkOffset == 0) return;
    if (_chunkIndex < _chunks.length) {
      _chunks[_chunkIndex] = Uint8List.sublistView(
        _chunks[_chunkIndex],
        _chunkOffset,
      );
    } else {
      _chunks.clear();
      _chunkIndex = 0;
    }
    if (_chunkIndex > 0) _chunks.removeRange(0, _chunkIndex);
    _chunkIndex = 0;
    _chunkOffset = 0;
  }

  void clear() {
    _readBuffer.clear();
    _chunks.clear();
    _chunkIndex = 0;
    _chunkOffset = 0;
    _buffered = 0;
    _pushback = null;
    _pushbackOffset = 0;
    _eof = true;
  }
}

final class _MultiPartStreamSource with CloseGuard implements AsyncSource {
  _MultiPartStreamSource(List<AsyncSource> parts)
    : _parts = List<AsyncSource>.unmodifiable(parts);

  static const int _markerSize = 4;

  final List<AsyncSource> _parts;
  int _partIndex = 0;
  bool _prefixRead = false;
  Uint8List? _pending;
  int _pendingOffset = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    checkOpen('source is closed');
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;

    if (!_prefixRead) await _readPrefix();

    final pending = _pending;
    if (pending != null && _pendingOffset < pending.length) {
      final remaining = pending.length - _pendingOffset;
      final count = byteCount < remaining ? byteCount : remaining;
      sink.writeBytes(
        Uint8List.sublistView(pending, _pendingOffset, _pendingOffset + count),
      );
      _pendingOffset += count;
      if (_pendingOffset == pending.length) {
        _pending = null;
        _pendingOffset = 0;
      }
      return count;
    }
    return _readFromParts(sink, byteCount);
  }

  Future<void> _readPrefix() async {
    _prefixRead = true;
    final bytes = Uint8List(_markerSize);
    var count = 0;
    while (count < _markerSize) {
      final n = await _readRaw(bytes, count, _markerSize - count);
      if (n == -1) break;
      count += n;
    }
    if (count == _markerSize &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x07 &&
        bytes[3] == 0x08) {
      return;
    }
    if (count > 0) {
      _pending = Uint8List.fromList(Uint8List.sublistView(bytes, 0, count));
      _pendingOffset = 0;
    }
  }

  Future<int> _readRaw(Uint8List destination, int offset, int length) async {
    while (true) {
      if (_partIndex >= _parts.length) return -1;
      final buffer = Buffer();
      final count = await _parts[_partIndex].read(buffer, length);
      if (count == -1) {
        _partIndex++;
        continue;
      }
      if (count == 0) throw StateError('Source returned 0 bytes');
      if (count < 0 || count > length) {
        throw StateError('Source returned invalid byte count');
      }
      final bytes = buffer.readByteArray();
      if (bytes.length != count) {
        throw StateError('Source returned invalid byte count');
      }
      destination.setRange(offset, offset + count, bytes);
      return count;
    }
  }

  Future<int> _readFromParts(Buffer sink, int byteCount) async {
    while (true) {
      if (_partIndex >= _parts.length) return -1;
      final buffer = Buffer();
      final count = await _parts[_partIndex].read(buffer, byteCount);
      if (count == -1) {
        _partIndex++;
        continue;
      }
      if (count == 0) throw StateError('Source returned 0 bytes');
      if (count < 0 || count > byteCount) {
        throw StateError('Source returned invalid byte count');
      }
      final bytes = buffer.readByteArray();
      if (bytes.length != count) {
        throw StateError('Source returned invalid byte count');
      }
      sink.writeBytes(bytes);
      return count;
    }
  }

  @override
  Future<void> close() => closeOnce(() async {
    Object? firstError;
    StackTrace? firstStackTrace;
    for (final part in _parts) {
      try {
        await part.close();
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(
        firstError,
        firstStackTrace ?? StackTrace.current,
      );
    }
  });
}
