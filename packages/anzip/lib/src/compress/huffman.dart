import 'bit_io.dart';

/// Decoder for a canonical Huffman code.
final class HuffmanDecoder {
  HuffmanDecoder._(this._counts, this._symbols, this.maxBits);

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
    return HuffmanDecoder._(
      List<int>.unmodifiable(counts),
      List<int>.unmodifiable(symbols),
      maxBits,
    );
  }

  final List<int> _counts;
  final List<int> _symbols;

  /// The maximum code length in bits.
  final int maxBits;

  /// Decodes one symbol.
  ///
  /// Returns `null` without consuming input when more bits are needed and
  /// [endOfInput] is false. Throws [FormatException] when the code is invalid
  /// or the stream ends in the middle of a code.
  int? decode(BitReader reader, {required bool endOfInput}) {
    final mark = reader.mark();
    if (!reader.ensureBits(maxBits)) {
      if (!endOfInput) {
        reader.restore(mark);
        return null;
      }
      reader.restore(mark);
      if (!reader.ensureBits(1)) {
        throw const FormatException('Unexpected end of deflate stream');
      }
    }
    var code = 0;
    var first = 0;
    var index = 0;
    for (var length = 1; length <= maxBits; length++) {
      if (!reader.ensureBits(1)) {
        if (!endOfInput) {
          reader.restore(mark);
          return null;
        }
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
}
