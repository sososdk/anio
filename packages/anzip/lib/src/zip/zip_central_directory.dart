part of '../../anzip.dart';

/// Reads central-directory records on demand through a bounded window cache.
final class _CentralDirectoryCursor {
  _CentralDirectoryCursor({
    required this._input,
    required this._directoryOffset,
    required this._directorySize,
    required this._entryCount,
    required this._ownerToken,
    required ZipReaderOptions options,
    this._partStarts,
    this._partLengths,
  }) : _windowSize = options.centralDirectoryWindowSize,
       _maxCachedWindows = options.centralDirectoryCacheWindows;

  final ZipRandomAccess _input;
  final int _directoryOffset;
  final int _directorySize;
  final int _entryCount;
  final Object _ownerToken;
  final int _windowSize;
  final int _maxCachedWindows;
  final List<int>? _partStarts;
  final List<int>? _partLengths;

  final LinkedHashMap<int, Uint8List> _windows =
      LinkedHashMap<int, Uint8List>();
  int _position = 0;
  int _parsedCount = 0;
  bool _finished = false;

  /// Returns the next entry, or `null` after all entries have been parsed.
  Future<ZipEntry?> nextEntry() async {
    if (_parsedCount >= _entryCount) {
      _validateFinished();
      return null;
    }
    if (_position + 46 > _directorySize) {
      throw ZipException('Truncated central directory entry');
    }
    final header = await _readRelative(_position, 46);
    if (_readUint32(header, 0) != _signatureCentralHeader) {
      throw ZipException('Invalid central directory entry signature');
    }
    final nameLength = _readUint16(header, 28);
    final extraLength = _readUint16(header, 30);
    final commentLength = _readUint16(header, 32);
    final recordLength = 46 + nameLength + extraLength + commentLength;
    if (_position + recordLength > _directorySize) {
      throw ZipException('Truncated central directory entry fields');
    }
    final record = await _readRelative(_position, recordLength);
    final entry = _parseCentralDirectoryEntry(
      data: record,
      owner: _ownerToken,
      partStarts: _partStarts,
      partLengths: _partLengths,
    );
    _position += recordLength;
    _parsedCount++;
    if (_parsedCount == _entryCount) {
      _validateFinished();
    }
    return entry;
  }

  void _validateFinished() {
    if (_finished) return;
    if (_position != _directorySize) {
      throw ZipException('Unexpected trailing data in central directory');
    }
    _finished = true;
  }

  Future<Uint8List> _readRelative(int offset, int length) async {
    if (length == 0) return Uint8List(0);
    final startWindow = offset ~/ _windowSize;
    final endWindow = (offset + length - 1) ~/ _windowSize;
    if (startWindow == endWindow) {
      final window = await _readWindow(startWindow);
      final localStart = offset - startWindow * _windowSize;
      return Uint8List.fromList(
        Uint8List.sublistView(window, localStart, localStart + length),
      );
    }
    final result = Uint8List(length);
    var written = 0;
    for (
      var windowIndex = startWindow;
      windowIndex <= endWindow;
      windowIndex++
    ) {
      final window = await _readWindow(windowIndex);
      final windowStart = windowIndex * _windowSize;
      final from = offset > windowStart ? offset - windowStart : 0;
      final to = offset + length - windowStart < window.length
          ? offset + length - windowStart
          : window.length;
      if (to > from) {
        result.setRange(written, written + (to - from), window, from);
        written += to - from;
      }
    }
    return result;
  }

  Future<Uint8List> _readWindow(int index) async {
    final cached = _windows.remove(index);
    if (cached != null) {
      _windows[index] = cached;
      return cached;
    }
    final start = index * _windowSize;
    final remaining = _directorySize - start;
    if (remaining <= 0) return Uint8List(0);
    final length = remaining < _windowSize ? remaining : _windowSize;
    final bytes = await _readExact(_input, _directoryOffset + start, length);
    _windows[index] = bytes;
    while (_windows.length > _maxCachedWindows) {
      _windows.remove(_windows.keys.first);
    }
    return bytes;
  }
}
