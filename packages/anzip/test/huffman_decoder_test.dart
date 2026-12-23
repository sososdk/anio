import 'dart:typed_data';

import 'package:anzip/src/compress/bit_io.dart';
import 'package:anzip/src/compress/huffman.dart';
import 'package:anzip/src/compress/tables.dart';
import 'package:test/test.dart';

void main() {
  test('decodes long codes through the slow path with one-byte input', () {
    final lengths = <int>[
      for (var length = 1; length <= 15; length++) length,
      15,
    ];
    final codes = canonicalCodes(lengths);
    final decoder = HuffmanDecoder.fromLengths(lengths);
    final symbols = <int>[0, 5, 14, 15, 13, 1, 15, 14];
    final writer = BitWriter();
    for (final symbol in symbols) {
      writer.writeCode(codes[symbol], lengths[symbol]);
    }
    final bytes = writer.takeBytes(align: true);
    final reader = BitReader();
    final decoded = <int>[];
    var offset = 0;
    while (decoded.length < symbols.length) {
      if (offset < bytes.length) {
        reader.addInput(bytes, offset, offset + 1);
        offset++;
      }
      final endOfInput = offset >= bytes.length;
      final symbol = decoder.decode(reader, endOfInput: endOfInput);
      if (symbol != null) {
        decoded.add(symbol);
        continue;
      }
      if (endOfInput) fail('decoder stalled after ${decoded.length} symbols');
    }
    expect(decoded, symbols);
  });

  test('throws when a long code is truncated at end of input', () {
    final lengths = <int>[
      for (var length = 1; length <= 15; length++) length,
      15,
    ];
    final codes = canonicalCodes(lengths);
    final writer = BitWriter();
    writer.writeCode(codes[14], lengths[14]);
    final full = writer.takeBytes(align: true);
    final truncated = Uint8List.fromList(full.sublist(0, 1));
    final reader = BitReader()..addInput(truncated, 0, truncated.length);
    final decoder = HuffmanDecoder.fromLengths(lengths);
    expect(
      () => decoder.decode(reader, endOfInput: true),
      throwsA(isA<FormatException>()),
    );
  });

  test('falls back to slow path for invalid prefixes', () {
    final decoder = HuffmanDecoder.fromLengths(<int>[2, 2, 2]);
    final reader = BitReader()..addInput(Uint8List.fromList(<int>[0x03]), 0, 1);
    expect(
      () => decoder.decode(reader, endOfInput: false),
      throwsA(isA<FormatException>()),
    );
  });
}
