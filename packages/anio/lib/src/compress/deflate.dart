import 'dart:typed_data';

import 'bit_io.dart';
import 'compression_engine.dart';
import 'huffman_builder.dart';
import 'tables.dart';

/// Pure Dart streaming raw DEFLATE compressor (RFC 1951).
///
/// Uses LZ77 matching and chooses the smallest of stored, fixed Huffman, and
/// dynamic Huffman blocks for each block. Level `0` emits only stored blocks;
/// levels `1` to `9` control the hash-chain search depth.
final class DartDeflateEngine implements DeflateEngine {
  /// Creates a compressor with the given compression [level] (`0` to `9`).
  DartDeflateEngine(int level) : _level = _checkLevel(level);

  static const int _blockSize = 32768;
  static const int _windowSize = 32768;
  static const int _hashBits = 15;
  static const int _hashSize = 1 << _hashBits;
  static const int _hashMask = _hashSize - 1;

  final int _level;
  final BitWriter _writer = BitWriter();
  final List<int> _pending = <int>[];
  int _pendingOffset = 0;
  Uint8List _history = Uint8List(0);
  bool _finishedInput = false;
  bool _finalEmitted = false;
  bool _done = false;
  bool _closed = false;

  static int _checkLevel(int level) {
    if (level < 0 || level > 9) {
      throw RangeError.range(level, 0, 9, 'level');
    }
    return level;
  }

  @override
  void addInput(Uint8List data, int start, int end) {
    if (_closed) throw StateError('deflater is closed');
    if (_finishedInput) throw StateError('input already finished');
    RangeError.checkValidRange(start, end, data.length);
    if (start == end) return;
    if (_pendingOffset > 0 &&
        (_pendingOffset * 2 >= _pending.length ||
            _pendingOffset >= 4 * _blockSize)) {
      _pending.removeRange(0, _pendingOffset);
      _pendingOffset = 0;
    }
    if (start == 0 && end == data.length) {
      _pending.addAll(data);
    } else {
      _pending.addAll(data.sublist(start, end));
    }
  }

  @override
  void finishInput() {
    if (_closed) throw StateError('deflater is closed');
    _finishedInput = true;
  }

  @override
  bool get isFinished => _done;

  @override
  Uint8List? pump() {
    if (_closed) throw StateError('deflater is closed');
    if (_done) return null;
    final pendingLength = _pending.length - _pendingOffset;
    if (pendingLength >= _blockSize) {
      final end = _pendingOffset + _blockSize;
      final block = Uint8List.fromList(_pending.sublist(_pendingOffset, end));
      _pendingOffset = end;
      if (_pendingOffset == _pending.length) {
        _pending.clear();
        _pendingOffset = 0;
      }
      _compressBlock(block, finalBlock: false);
      final output = _writer.takeBytes();
      if (output.isEmpty) return pump();
      return output;
    }
    if (_finishedInput) {
      if (!_finalEmitted) {
        final block = Uint8List.fromList(
          _pending.sublist(_pendingOffset, _pending.length),
        );
        _pending.clear();
        _pendingOffset = 0;
        _compressBlock(block, finalBlock: true);
        _finalEmitted = true;
        final output = _writer.takeBytes(align: true);
        _done = true;
        return output.isEmpty ? null : output;
      }
      _done = true;
      return null;
    }
    return null;
  }

  void _compressBlock(Uint8List block, {required bool finalBlock}) {
    if (_level == 0) {
      _writeStoredBlock(block, finalBlock: finalBlock);
      _updateHistory(block);
      return;
    }
    final tokens = _tokenize(block);
    final fixedBits = _fixedBitCount(tokens);
    final dynamicPlan = _buildDynamicPlan(tokens);
    final dynamicBits = dynamicPlan?.totalBits;
    final pendingBits = _writer.pendingBitCount;
    final storedBits =
        3 + ((8 - ((pendingBits + 3) & 7)) & 7) + 32 + block.length * 8;
    if (storedBits <= fixedBits &&
        (dynamicBits == null || storedBits <= dynamicBits)) {
      _writeStoredBlock(block, finalBlock: finalBlock);
    } else if (dynamicPlan != null && dynamicBits! < fixedBits) {
      _writeDynamicBlock(dynamicPlan, tokens, finalBlock: finalBlock);
    } else {
      _writeFixedBlock(tokens, finalBlock: finalBlock);
    }
    _updateHistory(block);
  }

  void _writeStoredBlock(Uint8List block, {required bool finalBlock}) {
    _writer.writeBits(finalBlock ? 1 : 0, 1);
    _writer.writeBits(0, 2);
    _writer.alignToByte();
    final length = block.length;
    _writer.writeBits(length & 0xFF, 8);
    _writer.writeBits((length >>> 8) & 0xFF, 8);
    final inverse = (~length) & 0xFFFF;
    _writer.writeBits(inverse & 0xFF, 8);
    _writer.writeBits((inverse >>> 8) & 0xFF, 8);
    _writer.writeBytes(block);
  }

  int _fixedBitCount(_Tokens tokens) {
    var bits = 3 + 7; // Header and end-of-block symbol.
    for (var i = 0; i < tokens.symbols.length; i++) {
      final symbol = tokens.symbols[i];
      bits += deflateFixedLiteralLengths[symbol];
      final distance = tokens.distances[i];
      if (distance != 0) {
        bits += deflateLengthExtra[symbol - 257];
        final distanceCode = _distanceCode(distance);
        bits += deflateFixedDistanceLengths[distanceCode] +
            deflateDistanceExtra[distanceCode];
      }
    }
    return bits;
  }

  void _writeFixedBlock(_Tokens tokens, {required bool finalBlock}) {
    _writer.writeBits(finalBlock ? 1 : 0, 1);
    _writer.writeBits(1, 2);
    for (var i = 0; i < tokens.symbols.length; i++) {
      final symbol = tokens.symbols[i];
      _writer.writeCode(
        deflateFixedLiteralCodes[symbol],
        deflateFixedLiteralLengths[symbol],
      );
      final distance = tokens.distances[i];
      if (distance != 0) {
        final length = tokens.lengths[i];
        final lengthIndex = symbol - 257;
        _writer.writeBits(
          length - deflateLengthBase[lengthIndex],
          deflateLengthExtra[lengthIndex],
        );
        final distanceCode = _distanceCode(distance);
        _writer.writeCode(
          deflateFixedDistanceCodes[distanceCode],
          deflateFixedDistanceLengths[distanceCode],
        );
        _writer.writeBits(
          distance - deflateDistanceBase[distanceCode],
          deflateDistanceExtra[distanceCode],
        );
      }
    }
    _writer.writeCode(
      deflateFixedLiteralCodes[256],
      deflateFixedLiteralLengths[256],
    );
  }

  _DynamicPlan? _buildDynamicPlan(_Tokens tokens) {
    final literalFreq = List<int>.filled(286, 0);
    final distanceFreq = List<int>.filled(30, 0);
    for (var i = 0; i < tokens.symbols.length; i++) {
      final symbol = tokens.symbols[i];
      if (symbol > 285) return null;
      literalFreq[symbol]++;
      final distance = tokens.distances[i];
      if (distance != 0) {
        final distanceCode = _distanceCode(distance);
        if (distanceCode > 29) return null;
        distanceFreq[distanceCode]++;
      }
    }
    literalFreq[256]++; // End-of-block symbol.
    final List<int> literalLengths;
    final List<int> distanceLengths;
    try {
      literalLengths = buildLengthLimitedLengths(literalFreq, maxBits: 15);
      distanceLengths = buildLengthLimitedLengths(distanceFreq, maxBits: 15);
    } on ArgumentError {
      return null;
    }
    var lastLiteral = 285;
    while (lastLiteral > 0 && literalLengths[lastLiteral] == 0) {
      lastLiteral--;
    }
    final hlit = lastLiteral + 1 < 257 ? 257 : lastLiteral + 1;
    if (hlit > 286) return null;
    var lastDistance = 29;
    while (lastDistance > 0 && distanceLengths[lastDistance] == 0) {
      lastDistance--;
    }
    final hdist = lastDistance + 1 < 2 ? 2 : lastDistance + 1;
    if (hdist > 30) return null;

    final sequence = <int>[
      ...literalLengths.sublist(0, hlit),
      ...distanceLengths.sublist(0, hdist),
    ];
    final rleCodes = _encodeCodeLengths(sequence);
    final codeLengthFreq = List<int>.filled(19, 0);
    for (final code in rleCodes) {
      codeLengthFreq[code.symbol]++;
    }
    final List<int> codeLengths;
    try {
      codeLengths = buildLengthLimitedLengths(codeLengthFreq, maxBits: 7);
    } on ArgumentError {
      return null;
    }
    var hclen = 4;
    for (var index = 18; index >= 0; index--) {
      final symbol = deflateCodeLengthOrder[index];
      if (codeLengths[symbol] != 0) {
        if (index + 1 > hclen) hclen = index + 1;
        break;
      }
    }
    var headerBits = 3 + 5 + 5 + 4 + 3 * hclen;
    for (final code in rleCodes) {
      final length = codeLengths[code.symbol];
      if (length == 0) return null;
      headerBits += length + code.extraBits;
    }
    var dataBits = literalLengths[256];
    for (var i = 0; i < tokens.symbols.length; i++) {
      final symbol = tokens.symbols[i];
      final literalLength = literalLengths[symbol];
      if (literalLength == 0) return null;
      dataBits += literalLength;
      final distance = tokens.distances[i];
      if (distance != 0) {
        dataBits += deflateLengthExtra[symbol - 257];
        final distanceCode = _distanceCode(distance);
        final distanceLength = distanceLengths[distanceCode];
        if (distanceLength == 0) return null;
        dataBits += distanceLength + deflateDistanceExtra[distanceCode];
      }
    }
    return _DynamicPlan(
      literalLengths: literalLengths,
      literalCodes: canonicalCodes(literalLengths),
      distanceLengths: distanceLengths,
      distanceCodes: canonicalCodes(distanceLengths),
      codeLengths: codeLengths,
      codeLengthCodes: canonicalCodes(codeLengths),
      hlit: hlit,
      hdist: hdist,
      hclen: hclen,
      rleCodes: rleCodes,
      headerBits: headerBits,
      dataBits: dataBits,
    );
  }

  void _writeDynamicBlock(
    _DynamicPlan plan,
    _Tokens tokens, {
    required bool finalBlock,
  }) {
    _writer.writeBits(finalBlock ? 1 : 0, 1);
    _writer.writeBits(2, 2);
    _writer.writeBits(plan.hlit - 257, 5);
    _writer.writeBits(plan.hdist - 1, 5);
    _writer.writeBits(plan.hclen - 4, 4);
    for (var index = 0; index < plan.hclen; index++) {
      _writer.writeBits(plan.codeLengths[deflateCodeLengthOrder[index]], 3);
    }
    for (final code in plan.rleCodes) {
      _writer.writeCode(
        plan.codeLengthCodes[code.symbol],
        plan.codeLengths[code.symbol],
      );
      if (code.extraBits > 0) {
        _writer.writeBits(code.extraValue, code.extraBits);
      }
    }
    for (var i = 0; i < tokens.symbols.length; i++) {
      final symbol = tokens.symbols[i];
      _writer.writeCode(plan.literalCodes[symbol], plan.literalLengths[symbol]);
      final distance = tokens.distances[i];
      if (distance != 0) {
        final length = tokens.lengths[i];
        final lengthIndex = symbol - 257;
        _writer.writeBits(
          length - deflateLengthBase[lengthIndex],
          deflateLengthExtra[lengthIndex],
        );
        final distanceCode = _distanceCode(distance);
        _writer.writeCode(
          plan.distanceCodes[distanceCode],
          plan.distanceLengths[distanceCode],
        );
        _writer.writeBits(
          distance - deflateDistanceBase[distanceCode],
          deflateDistanceExtra[distanceCode],
        );
      }
    }
    _writer.writeCode(plan.literalCodes[256], plan.literalLengths[256]);
  }

  static List<_RleCode> _encodeCodeLengths(List<int> lengths) {
    final codes = <_RleCode>[];
    var index = 0;
    while (index < lengths.length) {
      final value = lengths[index];
      var run = 1;
      while (index + run < lengths.length && lengths[index + run] == value) {
        run++;
      }
      if (value == 0) {
        var remaining = run;
        while (remaining > 0) {
          if (remaining >= 11) {
            var take = remaining > 138 ? 138 : remaining;
            final leftover = remaining - take;
            if (leftover > 0 && leftover < 3 && take >= 3 + leftover) {
              take -= 3 - leftover;
            }
            codes.add(_RleCode(18, 7, take - 11));
            remaining -= take;
          } else if (remaining >= 3) {
            final take = remaining > 10 ? 10 : remaining;
            codes.add(_RleCode(17, 3, take - 3));
            remaining -= take;
          } else {
            for (var i = 0; i < remaining; i++) {
              codes.add(const _RleCode(0, 0, 0));
            }
            remaining = 0;
          }
        }
      } else {
        codes.add(_RleCode(value, 0, 0));
        var remaining = run - 1;
        while (remaining > 0) {
          if (remaining >= 3) {
            final take = remaining > 6 ? 6 : remaining;
            codes.add(_RleCode(16, 2, take - 3));
            remaining -= take;
          } else {
            for (var i = 0; i < remaining; i++) {
              codes.add(_RleCode(value, 0, 0));
            }
            remaining = 0;
          }
        }
      }
      index += run;
    }
    return codes;
  }

  _Tokens _tokenize(Uint8List block) {
    final historyLength = _history.length;
    final data = Uint8List(historyLength + block.length);
    data.setAll(0, _history);
    data.setAll(historyLength, block);
    final start = historyLength;
    final end = data.length;
    final head = List<int>.filled(_hashSize, -1);
    final previous = List<int>.filled(data.length, -1);
    for (var position = 0; position < start; position++) {
      if (position + 2 < end) {
        _insertHash(data, position, head, previous);
      }
    }
    final symbols = <int>[];
    final lengths = <int>[];
    final distances = <int>[];
    final maxChain = _maxChain(_level);
    var position = start;
    while (position < end) {
      var bestLength = 0;
      var bestDistance = 0;
      if (position + 2 < end) {
        final hash = _hash(data, position);
        var candidate = head[hash];
        var chain = 0;
        final maxLength = (end - position) < 258 ? end - position : 258;
        while (candidate >= 0 &&
            position - candidate <= _windowSize &&
            chain < maxChain) {
          final distance = position - candidate;
          if (data[candidate] == data[position] &&
              data[candidate + 1] == data[position + 1] &&
              data[candidate + 2] == data[position + 2]) {
            var length = 3;
            while (length < maxLength &&
                data[candidate + length] == data[position + length]) {
              length++;
            }
            if (length > bestLength) {
              bestLength = length;
              bestDistance = distance;
              if (bestLength == 258) break;
            }
          }
          candidate = previous[candidate];
          chain++;
        }
        previous[position] = head[hash];
        head[hash] = position;
      }
      if (bestLength >= 3) {
        final lengthIndex = _lengthCode(bestLength);
        symbols.add(257 + lengthIndex);
        lengths.add(bestLength);
        distances.add(bestDistance);
        for (var offset = 1; offset < bestLength; offset++) {
          final next = position + offset;
          if (next + 2 < end) {
            _insertHash(data, next, head, previous);
          }
        }
        position += bestLength;
      } else {
        symbols.add(data[position]);
        lengths.add(0);
        distances.add(0);
        position++;
      }
    }
    return _Tokens(symbols, lengths, distances);
  }

  void _insertHash(
    Uint8List data,
    int position,
    List<int> head,
    List<int> previous,
  ) {
    final hash = _hash(data, position);
    previous[position] = head[hash];
    head[hash] = position;
  }

  static int _hash(Uint8List data, int position) =>
      ((data[position] << 10) ^
          (data[position + 1] << 5) ^
          data[position + 2]) &
      _hashMask;

  static int _maxChain(int level) {
    switch (level) {
      case 1:
        return 4;
      case 2:
        return 8;
      case 3:
        return 16;
      case 4:
        return 32;
      case 5:
        return 64;
      case 6:
        return 128;
      case 7:
        return 256;
      case 8:
        return 512;
      default:
        return 1024;
    }
  }

  static int _lengthCode(int length) {
    for (var index = deflateLengthBase.length - 1; index >= 0; index--) {
      if (length >= deflateLengthBase[index]) return index;
    }
    throw StateError('length out of range: $length');
  }

  static int _distanceCode(int distance) {
    for (var index = deflateDistanceBase.length - 1; index >= 0; index--) {
      if (distance >= deflateDistanceBase[index]) return index;
    }
    throw StateError('distance out of range: $distance');
  }

  void _updateHistory(Uint8List block) {
    final total = _history.length + block.length;
    if (total <= _windowSize) {
      final combined = Uint8List(total);
      combined.setAll(0, _history);
      combined.setAll(_history.length, block);
      _history = combined;
      return;
    }
    final combined = Uint8List(total);
    combined.setAll(0, _history);
    combined.setAll(_history.length, block);
    _history = combined.sublist(total - _windowSize);
  }

  /// Flushes all pending uncompressed input into non-final DEFLATE blocks and
  /// appends a byte-aligning empty stored block, keeping the stream open.
  ///
  /// The returned bytes are all compressed bytes produced by this flush.
  /// More data can be supplied with [addInput] after calling [syncFlush].
  /// Aggressive flushing reduces the compression ratio.
  ///
  /// Throws a [StateError] if this engine is closed or input is already
  /// finished.
  Uint8List syncFlush() {
    if (_closed) throw StateError('deflater is closed');
    if (_finishedInput || _done) throw StateError('input already finished');
    if (_pendingOffset < _pending.length) {
      final all = Uint8List.fromList(_pending.sublist(_pendingOffset));
      _pending.clear();
      _pendingOffset = 0;
      var offset = 0;
      while (offset < all.length) {
        final end =
            offset + _blockSize < all.length ? offset + _blockSize : all.length;
        _compressBlock(Uint8List.sublistView(all, offset, end),
            finalBlock: false);
        offset = end;
      }
    }
    _writeStoredBlock(Uint8List(0), finalBlock: false);
    return _writer.takeBytes();
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _done = true;
    _pending.clear();
    _pendingOffset = 0;
    _history = Uint8List(0);
    _writer.clear();
  }
}

final class _Tokens {
  _Tokens(this.symbols, this.lengths, this.distances);

  final List<int> symbols;
  final List<int> lengths;
  final List<int> distances;
}

final class _RleCode {
  const _RleCode(this.symbol, this.extraBits, this.extraValue);

  final int symbol;
  final int extraBits;
  final int extraValue;
}

final class _DynamicPlan {
  const _DynamicPlan({
    required this.literalLengths,
    required this.literalCodes,
    required this.distanceLengths,
    required this.distanceCodes,
    required this.codeLengths,
    required this.codeLengthCodes,
    required this.hlit,
    required this.hdist,
    required this.hclen,
    required this.rleCodes,
    required this.headerBits,
    required this.dataBits,
  });

  final List<int> literalLengths;
  final List<int> literalCodes;
  final List<int> distanceLengths;
  final List<int> distanceCodes;
  final List<int> codeLengths;
  final List<int> codeLengthCodes;
  final int hlit;
  final int hdist;
  final int hclen;
  final List<_RleCode> rleCodes;
  final int headerBits;
  final int dataBits;

  int get totalBits => headerBits + dataBits;
}
