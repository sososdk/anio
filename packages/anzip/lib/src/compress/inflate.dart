import 'dart:typed_data';

import 'bit_io.dart';
import 'compression_engine.dart';
import 'huffman.dart';
import 'tables.dart';

enum _InflateState {
  blockHeader,
  storedHeader,
  storedData,
  dynamicHeader,
  symbols,
  done,
}

final class _NeedInput implements Exception {
  const _NeedInput();
}

final HuffmanDecoder _fixedLiteralDecoder = HuffmanDecoder.fromLengths(
  deflateFixedLiteralLengths,
);
final HuffmanDecoder _fixedDistanceDecoder = HuffmanDecoder.fromLengths(
  deflateFixedDistanceLengths,
);

/// Pure Dart streaming raw DEFLATE decompressor (RFC 1951).
final class DartInflateEngine implements InflateEngine {
  /// Creates a new raw DEFLATE decompressor.
  DartInflateEngine();

  static const int _windowSize = 32768;
  static const int _windowMask = _windowSize - 1;
  static const int _outputThreshold = 32768;
  static const int _outputCapacity = _outputThreshold + 258;

  final BitReader _reader = BitReader();
  final Uint8List _window = Uint8List(_windowSize);
  final Uint8List _outBuffer = Uint8List(_outputCapacity);
  int _outLength = 0;
  int _windowPosition = 0;
  int _producedTotal = 0;

  _InflateState _state = _InflateState.blockHeader;
  bool _endOfInput = false;
  bool _finalBlock = false;
  bool _done = false;
  bool _closed = false;
  int _storedRemaining = 0;
  HuffmanDecoder? _literalDecoder;
  HuffmanDecoder? _distanceDecoder;

  @override
  void addInput(Uint8List data, int start, int end) {
    if (_closed) throw StateError('inflater is closed');
    if (_done) return;
    if (_endOfInput) throw StateError('input already finished');
    _reader.addInput(data, start, end);
  }

  @override
  void finishInput() {
    if (_closed) throw StateError('inflater is closed');
    _endOfInput = true;
  }

  @override
  bool get isFinished => _done;

  /// Returns compressed input bytes buffered but not consumed by the finished
  /// DEFLATE stream.
  ///
  /// Remaining bits in the current byte are discarded. This method is
  /// available only after [isFinished] and clears the buffered input.
  Uint8List takeRemainingInput() {
    if (_closed) throw StateError('inflater is closed');
    if (!_done) throw StateError('inflate stream is not finished');
    return _reader.takeRemainingBytes();
  }

  @override
  Uint8List? pump() {
    if (_closed) throw StateError('inflater is closed');
    if (_done) return null;
    _reader.compact();
    while (true) {
      if (_outLength >= _outputThreshold) return _takeOutput();
      switch (_state) {
        case _InflateState.blockHeader:
          final mark = _reader.mark();
          if (!_reader.ensureBits(3)) {
            _reader.restore(mark);
            if (_endOfInput) {
              throw const FormatException('Unexpected end of deflate stream');
            }
            return _takeOutput();
          }
          _finalBlock = _reader.readBits(1) == 1;
          final blockType = _reader.readBits(2);
          switch (blockType) {
            case 0:
              _reader.alignToByte();
              _state = _InflateState.storedHeader;
            case 1:
              _literalDecoder = _fixedLiteralDecoder;
              _distanceDecoder = _fixedDistanceDecoder;
              _state = _InflateState.symbols;
            case 2:
              _state = _InflateState.dynamicHeader;
            default:
              throw const FormatException('Invalid deflate block type');
          }
        case _InflateState.storedHeader:
          final mark = _reader.mark();
          _reader.alignToByte();
          final b0 = _reader.readAlignedByte();
          final b1 = _reader.readAlignedByte();
          final b2 = _reader.readAlignedByte();
          final b3 = _reader.readAlignedByte();
          if (b0 == null || b1 == null || b2 == null || b3 == null) {
            _reader.restore(mark);
            if (_endOfInput) {
              throw const FormatException('Truncated stored block header');
            }
            return _takeOutput();
          }
          final length = b0 | (b1 << 8);
          final inverse = b2 | (b3 << 8);
          if ((length ^ 0xFFFF) != inverse) {
            throw const FormatException('Invalid stored block length');
          }
          _storedRemaining = length;
          if (length == 0) {
            _finishBlock();
          } else {
            _state = _InflateState.storedData;
          }
        case _InflateState.storedData:
          while (_storedRemaining > 0) {
            if (_outLength >= _outputThreshold) return _takeOutput();
            final byte = _reader.readAlignedByte();
            if (byte == null) {
              if (_endOfInput) {
                throw const FormatException('Truncated stored block');
              }
              return _takeOutput();
            }
            _emitByte(byte);
            _storedRemaining--;
          }
          _finishBlock();
        case _InflateState.dynamicHeader:
          if (!_tryReadDynamicHeader()) return _takeOutput();
        case _InflateState.symbols:
          if (!_decodeNextSymbol()) return _takeOutput();
        case _InflateState.done:
          _done = true;
          return _takeOutput();
      }
    }
  }

  bool _decodeNextSymbol() {
    final literalDecoder = _literalDecoder!;
    final mark = _reader.mark();
    final symbol = literalDecoder.decode(_reader, endOfInput: _endOfInput);
    if (symbol == null) return false;
    if (symbol < 256) {
      _emitByte(symbol);
      return true;
    }
    if (symbol == 256) {
      _finishBlock();
      return true;
    }
    if (symbol > 285) {
      throw const FormatException('Invalid length code');
    }
    final distanceDecoder = _distanceDecoder;
    if (distanceDecoder == null) {
      throw const FormatException('Invalid distance code');
    }
    final lengthIndex = symbol - 257;
    final lengthExtra = deflateLengthExtra[lengthIndex];
    if (!_reader.ensureBits(lengthExtra)) {
      if (_endOfInput) {
        throw const FormatException('Truncated deflate stream');
      }
      _reader.restore(mark);
      return false;
    }
    final length =
        deflateLengthBase[lengthIndex] + _reader.readBits(lengthExtra);
    final distanceSymbol = distanceDecoder.decode(
      _reader,
      endOfInput: _endOfInput,
    );
    if (distanceSymbol == null) {
      _reader.restore(mark);
      return false;
    }
    if (distanceSymbol > 29) {
      throw const FormatException('Invalid distance code');
    }
    final distanceExtra = deflateDistanceExtra[distanceSymbol];
    if (!_reader.ensureBits(distanceExtra)) {
      if (_endOfInput) {
        throw const FormatException('Truncated deflate stream');
      }
      _reader.restore(mark);
      return false;
    }
    final distance =
        deflateDistanceBase[distanceSymbol] + _reader.readBits(distanceExtra);
    if (distance > _producedTotal || distance > _windowSize) {
      throw const FormatException('Invalid deflate distance');
    }
    _copyMatch(distance, length);
    return true;
  }

  void _copyMatch(int distance, int length) {
    var writePosition = _windowPosition;
    var readPosition = (writePosition - distance) & _windowMask;
    final out = _outBuffer;
    var outLength = _outLength;
    final window = _window;
    for (var i = 0; i < length; i++) {
      final byte = window[readPosition];
      out[outLength++] = byte;
      _producedTotal++;
      window[writePosition] = byte;
      writePosition = (writePosition + 1) & _windowMask;
      readPosition = (readPosition + 1) & _windowMask;
    }
    _outLength = outLength;
    _windowPosition = writePosition;
  }

  bool _tryReadDynamicHeader() {
    final mark = _reader.mark();
    try {
      _requireBits(14);
      final literalCount = _reader.readBits(5) + 257;
      final distanceCount = _reader.readBits(5) + 1;
      final codeLengthCount = _reader.readBits(4) + 4;
      if (literalCount > 286 || distanceCount > 32) {
        throw const FormatException('Invalid dynamic Huffman header');
      }
      final codeLengthLengths = List<int>.filled(19, 0);
      for (var i = 0; i < codeLengthCount; i++) {
        _requireBits(3);
        codeLengthLengths[deflateCodeLengthOrder[i]] = _reader.readBits(3);
      }
      final codeLengthDecoder = HuffmanDecoder.fromLengths(codeLengthLengths);
      final total = literalCount + distanceCount;
      final lengths = List<int>.filled(total, 0);
      var index = 0;
      while (index < total) {
        final symbol = codeLengthDecoder.decode(
          _reader,
          endOfInput: _endOfInput,
        );
        if (symbol == null) throw const _NeedInput();
        if (symbol <= 15) {
          lengths[index++] = symbol;
        } else if (symbol == 16) {
          if (index == 0) {
            throw const FormatException(
              'Repeat code without a previous code length',
            );
          }
          _requireBits(2);
          final repeat = 3 + _reader.readBits(2);
          if (index + repeat > total) {
            throw const FormatException('Huffman code lengths overflow');
          }
          final previous = lengths[index - 1];
          for (var i = 0; i < repeat; i++) {
            lengths[index++] = previous;
          }
        } else if (symbol == 17) {
          _requireBits(3);
          final repeat = 3 + _reader.readBits(3);
          if (index + repeat > total) {
            throw const FormatException('Huffman code lengths overflow');
          }
          index += repeat;
        } else if (symbol == 18) {
          _requireBits(7);
          final repeat = 11 + _reader.readBits(7);
          if (index + repeat > total) {
            throw const FormatException('Huffman code lengths overflow');
          }
          index += repeat;
        } else {
          throw const FormatException('Invalid code length symbol');
        }
      }
      final literalLengths = lengths.sublist(0, literalCount);
      final distanceLengths = lengths.sublist(literalCount);
      if (literalLengths.length <= 256 || literalLengths[256] == 0) {
        throw const FormatException('Missing end-of-block code');
      }
      _literalDecoder = HuffmanDecoder.fromLengths(literalLengths);
      final hasDistanceCodes = distanceLengths.any((length) => length != 0);
      _distanceDecoder = hasDistanceCodes
          ? HuffmanDecoder.fromLengths(distanceLengths)
          : null;
      _state = _InflateState.symbols;
      return true;
    } on _NeedInput {
      _reader.restore(mark);
      if (_endOfInput) {
        throw const FormatException('Truncated dynamic Huffman header');
      }
      return false;
    }
  }

  void _requireBits(int count) {
    if (!_reader.ensureBits(count)) throw const _NeedInput();
  }

  void _finishBlock() {
    _state = _finalBlock ? _InflateState.done : _InflateState.blockHeader;
  }

  void _emitByte(int byte) {
    _outBuffer[_outLength++] = byte;
    _producedTotal++;
    _window[_windowPosition] = byte;
    _windowPosition = (_windowPosition + 1) & _windowMask;
  }

  Uint8List? _takeOutput() {
    if (_outLength == 0) return null;
    final result = _outBuffer.sublist(0, _outLength);
    _outLength = 0;
    return result;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _done = true;
    _reader.clear();
    _outLength = 0;
  }
}
