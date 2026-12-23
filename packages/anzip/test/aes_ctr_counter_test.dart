import 'dart:typed_data';

import 'package:anzip/src/zip/aes_ctr_counter.dart';
import 'package:test/test.dart';

Uint8List _counter(List<int> bytes) => Uint8List.fromList(bytes);

void main() {
  test('increments the low byte first in little-endian order', () {
    final counter = _counter(List<int>.filled(16, 0));
    incrementAesCtrCounter(counter);
    expect(counter, <int>[1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);

    counter[0] = 0xFE;
    incrementAesCtrCounter(counter);
    expect(counter[0], 0xFF);
    expect(counter.sublist(1), everyElement(0));
  });

  test('carries across byte, 32-bit, and 64-bit boundaries', () {
    final byte = _counter(<int>[0xFF, ...List<int>.filled(15, 0)]);
    incrementAesCtrCounter(byte);
    expect(byte, <int>[0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);

    final boundary32 = _counter(<int>[
      0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, //
    ]);
    incrementAesCtrCounter(boundary32);
    expect(boundary32, <int>[0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);

    final boundary64 = _counter(<int>[
      0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, //
      0, 0, 0, 0, 0, 0, 0, 0, //
    ]);
    incrementAesCtrCounter(boundary64);
    expect(boundary64, <int>[
      0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, //
    ]);
  });

  test('wraps from all 0xFF to zero without overflowing the buffer', () {
    final counter = _counter(List<int>.filled(16, 0xFF));
    incrementAesCtrCounter(counter);
    expect(counter, List<int>.filled(16, 0));
  });
}
