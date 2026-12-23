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
/// Store entries must contain their sizes in the local header. Deflate entries
/// may use a data descriptor (general purpose bit 3); those entries are decoded
/// with the pure Dart inflater so the bytes after the compressed stream can be
/// recovered. Store entries with a data descriptor cannot be parsed
/// sequentially and are rejected. Encrypted entries and unsupported compression
/// methods are also rejected.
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
/// Data descriptor entries always use the pure Dart inflater. Their descriptor
/// uses 64-bit sizes when the local header contains a ZIP64 sentinel or ZIP64
/// extra record, and 32-bit sizes otherwise. When a read consumes all currently
/// available output and that completes the DEFLATE stream, the trailing
/// descriptor is verified before the read returns.
final class ZipStreamReader with CloseGuard {
  /// Creates a sequential reader over [input].
  ///
  /// When [closeInput] is `true`, [close] also closes [input]; otherwise the
  /// caller remains responsible for closing it.
  ZipStreamReader(AsyncSource input, {bool closeInput = true})
    : _source = input,
      // ignore: prefer_initializing_formals
      _closeInput = closeInput,
      _input = _StreamInput(input);

  final AsyncSource _source;
  final bool _closeInput;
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
  /// data descriptor entry still decompresses its DEFLATE stream to locate the
  /// descriptor, so untrusted archives can consume CPU proportional to their
  /// uncompressed size.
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

    if ((flags & (_flagEncrypted | _flagStrongEncryption)) != 0 ||
        method == 99) {
      throw ZipException(
        'Encrypted entries are not supported',
        offset: headerOffset,
      );
    }
    final compression = ZipCompression.fromMethod(method);
    if (compression == null) {
      throw ZipException(
        'Unsupported compression method $method',
        offset: headerOffset,
      );
    }
    final hasDataDescriptor = (flags & _flagDataDescriptor) != 0;
    if (hasDataDescriptor && compression == ZipCompression.store) {
      throw ZipException(
        'Stored entries with data descriptors are not supported',
        offset: headerOffset,
      );
    }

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
      if (compression == ZipCompression.store &&
          knownCompressed != knownUncompressed) {
        throw ZipException(
          'Stored entry has mismatched compressed and uncompressed sizes',
          offset: headerOffset,
        );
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
/// that completes the DEFLATE stream, the trailing descriptor is verified
/// before the read returns. This may read additional source bytes; if that
/// check fails, bytes from the successful part of this `read` may already have
/// been written to [read]'s sink, so callers should discard sink contents after
/// an error.
///
/// Entry operations are serialized on the parent reader's operation queue.
/// A close call marks the entry closed immediately, so queued operations that
/// have not started will fail.
/// Data descriptor entries always use the pure Dart inflater. Their descriptor
/// uses 64-bit sizes when the local header contains a ZIP64 sentinel or ZIP64
/// extra record, and 32-bit sizes otherwise.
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

  /// The numeric compression method from the local file header.
  int get compressionMethod => _header.compressionMethod;

  /// The parsed compression method.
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
      return _produceStore();
    }
    return _header.hasDataDescriptor
        ? _produceDeflateDescriptor()
        : _produceDeflateKnown();
  }

  Future<bool> _produceStore() async {
    final size = _header.uncompressedSize!;
    if (_produced >= size) {
      if (!_finished) _verifyKnown();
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
    _crc.add(bytes);
    _produced += bytes.length;
    _compressedFed += bytes.length;
    _output.writeBytes(bytes);
    if (_produced == size) _verifyKnown();
    return true;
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
      if (_compressedFed < _header.compressedSize!) {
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
        final remaining = _header.compressedSize! - _compressedFed;
        if (remaining > 0) {
          await _input.skip(
            remaining,
            what: 'deflate entry data',
            entryName: name,
            offset: _header.dataOffset,
          );
        }
        _verifyKnown();
        return;
      }
      if (_compressedFed < _header.compressedSize!) {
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

  Future<void> _feedDeflateKnown() async {
    final remaining = _header.compressedSize! - _compressedFed;
    final byteCount = remaining < _readChunkSize ? remaining : _readChunkSize;
    final bytes = await _input.readExactly(
      byteCount,
      what: 'deflate entry data',
      entryName: name,
      offset: _header.dataOffset,
    );
    _compressedFed += bytes.length;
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
        final bytes = await _input.takeAvailable(_readChunkSize);
        if (bytes == null) {
          _inputFinished = true;
          _finishEngineInput();
          continue;
        }
        _compressedFed += bytes.length;
        _addEngineInput(bytes);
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
    _input.pushback(leftover);
    final consumedCompressed = _compressedFed - leftover.length;
    await _readDescriptor(
      verify: true,
      expectedCrc: _crc.value,
      expectedCompressedSize: consumedCompressed,
      expectedUncompressedSize: _produced,
    );
    _finished = true;
  }

  Future<void> _readDescriptor({
    required bool verify,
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
    if (crc != expectedCrc) {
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
    _crc.add(chunk);
    _produced += chunk.length;
    _output.writeBytes(chunk);
  }

  void _acceptDescriptorOutput(Uint8List chunk) {
    _crc.add(chunk);
    _produced += chunk.length;
    _output.writeBytes(chunk);
  }

  void _verifyKnown() {
    final expectedSize = _header.uncompressedSize!;
    if (_produced != expectedSize) {
      throw ZipException(
        'Entry size mismatch: expected $expectedSize bytes, got $_produced',
        entryName: name,
        offset: _header.dataOffset,
      );
    }
    final expectedCrc = _header.crc32!;
    if (_crc.value != expectedCrc) {
      throw ZipException(
        'CRC32 mismatch: expected 0x${expectedCrc.toRadixString(16)}, '
        'got 0x${_crc.value.toRadixString(16)}',
        entryName: name,
        offset: _header.dataOffset,
      );
    }
    _finished = true;
    _actualCrc = expectedCrc;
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
        if (_header.compression == ZipCompression.deflate &&
            _header.hasDataDescriptor) {
          await _drainDeflateDescriptor();
        } else {
          await _skipKnownData();
        }
      }
    } finally {
      _abandonWithoutDraining();
    }
  }

  Future<void> _skipKnownData() async {
    final remaining = _header.compressedSize! - _compressedFed;
    if (remaining > 0) {
      await _input.skip(
        remaining,
        what: 'entry data',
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
        _input.pushback(leftover);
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
        _addEngineInput(bytes);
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
    _engine?.close();
    _engine = null;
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
