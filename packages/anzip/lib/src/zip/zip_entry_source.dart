part of '../../anzip.dart';

/// A streaming, decompressed view of one entry in a [ZipReader].
///
/// The source verifies the entry's CRC32 and uncompressed size once the whole
/// entry has been read. Closing the source early skips verification and does
/// not close the reader or its underlying input.
final class ZipEntrySource with CloseGuard implements AsyncSource {
  ZipEntrySource._({
    required this._reader,
    required this._input,
    required this._entry,
    required this._dataOffset,
    required this._compression,
  }) {
    if (_compression == ZipCompression.deflate) {
      _engine = createDefaultCompressionCodec().createInflater();
    }
  }

  static const int _readChunkSize = 16384;

  final ZipReader _reader;
  final ZipRandomAccess _input;
  final ZipEntry _entry;
  final int _dataOffset;
  final ZipCompression _compression;
  final OperationQueue _queue = OperationQueue();
  final Buffer _output = Buffer();
  final Crc32 _crc = Crc32();
  InflateEngine? _engine;
  int _compressedRead = 0;
  int _produced = 0;
  bool _inputFinished = false;
  bool _finished = false;
  bool _failed = false;

  @override
  Future<int> read(Buffer sink, int byteCount) {
    return _queue.schedule(() async {
      RangeError.checkNotNegative(byteCount, 'byteCount');
      checkOpen();
      if (_reader.isClosed) throw StateError('reader is closed');
      if (_failed) throw StateError('source is in an error state');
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
        return readCount;
      } catch (_) {
        _failed = true;
        rethrow;
      }
    });
  }

  Future<bool> _produce() async {
    if (_compression == ZipCompression.store) {
      return _produceStore();
    }
    return _produceDeflate();
  }

  Future<bool> _produceStore() async {
    if (_produced >= _entry.uncompressedSize) {
      if (!_finished) _verifyFinal();
      return false;
    }
    final remaining = _entry.uncompressedSize - _produced;
    final size = remaining < _readChunkSize ? remaining : _readChunkSize;
    final bytes = await _readExact(_input, _dataOffset + _produced, size);
    _crc.add(bytes);
    _produced += bytes.length;
    _output.writeBytes(bytes);
    if (_produced == _entry.uncompressedSize) {
      _verifyFinal();
    }
    return true;
  }

  Future<bool> _produceDeflate() async {
    while (true) {
      final chunk = _pumpEngine();
      if (chunk != null && chunk.isNotEmpty) {
        _acceptOutput(chunk);
        if (_produced == _entry.uncompressedSize) {
          await _finishDeflate();
          return _output.isNotEmpty;
        }
        return true;
      }
      if (_engine!.isFinished) {
        if (!_finished) _verifyFinal();
        return _output.isNotEmpty;
      }
      if (_compressedRead < _entry.compressedSize) {
        await _feedCompressed();
        continue;
      }
      if (!_inputFinished) {
        _inputFinished = true;
        _finishEngineInput();
        continue;
      }
      throw ZipException(
        'Truncated deflate stream',
        entryName: _entry.name,
        offset: _dataOffset,
      );
    }
  }

  Future<void> _finishDeflate() async {
    while (true) {
      final chunk = _pumpEngine();
      if (chunk != null && chunk.isNotEmpty) {
        throw ZipException(
          'Entry data exceeds its declared uncompressed size',
          entryName: _entry.name,
          offset: _dataOffset,
        );
      }
      if (_engine!.isFinished) {
        if (!_finished) _verifyFinal();
        return;
      }
      if (_compressedRead < _entry.compressedSize) {
        await _feedCompressed();
        continue;
      }
      if (!_inputFinished) {
        _inputFinished = true;
        _finishEngineInput();
        continue;
      }
      throw ZipException(
        'Truncated deflate stream',
        entryName: _entry.name,
        offset: _dataOffset,
      );
    }
  }

  Future<void> _feedCompressed() async {
    final remaining = _entry.compressedSize - _compressedRead;
    final size = remaining < _readChunkSize ? remaining : _readChunkSize;
    final bytes = await _readExact(_input, _dataOffset + _compressedRead, size);
    _compressedRead += bytes.length;
    try {
      _engine!.addInput(bytes, 0, bytes.length);
    } on FormatException catch (error) {
      throw ZipException(
        'Invalid deflate data',
        entryName: _entry.name,
        offset: _dataOffset,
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
        entryName: _entry.name,
        offset: _dataOffset,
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
        entryName: _entry.name,
        offset: _dataOffset,
        cause: error,
      );
    } on StateError catch (error) {
      throw ZipException(
        'Deflate decompression failed',
        entryName: _entry.name,
        offset: _dataOffset,
        cause: error,
      );
    }
  }

  void _acceptOutput(Uint8List chunk) {
    if (_produced + chunk.length > _entry.uncompressedSize) {
      throw ZipException(
        'Entry data exceeds its declared uncompressed size',
        entryName: _entry.name,
        offset: _dataOffset,
      );
    }
    _crc.add(chunk);
    _produced += chunk.length;
    _output.writeBytes(chunk);
  }

  void _verifyFinal() {
    if (_produced != _entry.uncompressedSize) {
      throw ZipException(
        'Entry size mismatch: expected ${_entry.uncompressedSize} bytes, '
        'got $_produced',
        entryName: _entry.name,
        offset: _dataOffset,
      );
    }
    if (_crc.value != _entry.crc32) {
      throw ZipException(
        'CRC32 mismatch: expected 0x${_entry.crc32.toRadixString(16)}, '
        'got 0x${_crc.value.toRadixString(16)}',
        entryName: _entry.name,
        offset: _dataOffset,
      );
    }
    _finished = true;
  }

  @override
  Future<void> close() => closeOnce(
    () => _queue.schedule(() async {
      _engine?.close();
      _engine = null;
      _output.clear();
    }),
  );
}
