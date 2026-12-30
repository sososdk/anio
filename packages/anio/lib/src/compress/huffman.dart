import 'dart:typed_data';

import 'bit_io.dart';

/// Decoder for a canonical Huffman code.
final class HuffmanDecoder {
  HuffmanDecoder._(
    this._counts,
    this._symbols,
    this.maxBits,
    this._tableBits,
    this._table,
  );

  /// Builds a decoder from per-symbol code [lengths].
  ///
  /// Zero lengths mean the symbol is unused. Throws [FormatException] when
  /// the lengths are empty, exceed 15 bits, or describe an oversubscribed
  /// code.
  factory HuffmanDecoder.fromLengths(List<int> lengths) {
    var maxBits = 0;
    for (final length in lengths) {
      if (length < 0 || length > 15) {
        throw const FormatException('Invalid Huffman code length');
      }
      if (length > maxBits) maxBits = length;
    }
    if (maxBits == 0) {
      throw const FormatException('Empty Huffman code');
    }
    final counts = List<int>.filled(maxBits + 1, 0);
    for (final length in lengths) {
      if (length > 0) counts[length]++;
    }
    var left = 1;
    for (var bits = 1; bits <= maxBits; bits++) {
      left = (left << 1) - counts[bits];
      if (left < 0) {
        throw const FormatException('Oversubscribed Huffman code');
      }
    }
    final offsets = List<int>.filled(maxBits + 1, 0);
    var total = 0;
    for (var bits = 1; bits <= maxBits; bits++) {
      offsets[bits] = total;
      total += counts[bits];
    }
    final symbols = List<int>.filled(total, 0);
    final next = List<int>.from(offsets);
    for (var symbol = 0; symbol < lengths.length; symbol++) {
      final length = lengths[symbol];
      if (length > 0) {
        symbols[next[length]++] = symbol;
      }
    }
    final tableBits = maxBits < 9 ? maxBits : 9;
    final table = Uint32List(1 << tableBits);
    final nextCode = List<int>.filled(maxBits + 1, 0);
    var code = 0;
    for (var bits = 1; bits <= maxBits; bits++) {
      code = (code + counts[bits - 1]) << 1;
      nextCode[bits] = code;
    }
    for (var symbol = 0; symbol < lengths.length; symbol++) {
      final length = lengths[symbol];
      if (length == 0) continue;
      final symbolCode = nextCode[length]++;
      if (length > tableBits) continue;
      final reversed = _reverseBits(symbolCode, length);
      final entry = (length << 16) | symbol;
      final step = 1 << length;
      for (var index = reversed; index < table.length; index += step) {
        table[index] = entry;
      }
    }
    return HuffmanDecoder._(
      List<int>.unmodifiable(counts),
      List<int>.unmodifiable(symbols),
      maxBits,
      tableBits,
      table,
    );
  }

  final List<int> _counts;
  final List<int> _symbols;
  final int _tableBits;
  final Uint32List _table;

  /// The maximum code length in bits.
  final int maxBits;

  /// Decodes one symbol.
  ///
  /// Returns `null` without consuming input when more bits are needed and
  /// [endOfInput] is false. Throws [FormatException] when the code is invalid
  /// or the stream ends in the middle of a code.
  int? decode(BitReader reader, {required bool endOfInput}) {
    final mark = reader.mark();
    if (reader.ensureBits(maxBits)) {
      final entry = _table[reader.peekBits(_tableBits)];
      if (entry != 0) {
        final length = entry >>> 16;
        reader.readBits(length);
        return entry & 0xFFFF;
      }
    } else {
      reader.restore(mark);
      if (!reader.hasRemainingData) {
        if (!endOfInput) return null;
        throw const FormatException('Unexpected end of deflate stream');
      }
    }
    try {
      return _decodeBitwise(reader);
    } on FormatException catch (error) {
      reader.restore(mark);
      if (!endOfInput && error.message == 'Truncated Huffman code') {
        return null;
      }
      rethrow;
    }
  }

  int _decodeBitwise(BitReader reader) {
    var code = 0;
    var first = 0;
    var index = 0;
    for (var length = 1; length <= maxBits; length++) {
      if (!reader.ensureBits(1)) {
        throw const FormatException('Truncated Huffman code');
      }
      code = (code << 1) | reader.readBits(1);
      final count = _counts[length];
      final offset = code - first;
      if (offset >= 0 && offset < count) {
        return _symbols[index + offset];
      }
      index += count;
      first = (first + count) << 1;
    }
    throw const FormatException('Invalid Huffman code');
  }

  static int _reverseBits(int value, int length) {
    var result = 0;
    for (var index = 0; index < length; index++) {
      result = (result << 1) | (value & 1);
      value >>>= 1;
    }
    return result;
  }
}
