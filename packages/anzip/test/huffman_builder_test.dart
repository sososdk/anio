import 'package:anzip/src/compress/huffman_builder.dart';
import 'package:anzip/src/compress/tables.dart';
import 'package:test/test.dart';

int _kraft(List<int> lengths, int maxBits) {
  var sum = 0;
  for (final length in lengths) {
    if (length > 0) sum += 1 << (maxBits - length);
  }
  return sum;
}

void main() {
  test('handles two symbols and forced symbols', () {
    expect(buildLengthLimitedLengths([1, 1], maxBits: 15), [1, 1]);
    expect(buildLengthLimitedLengths([5, 0, 0], maxBits: 15), [1, 1, 0]);
    expect(
      buildLengthLimitedLengths([0, 0, 0], maxBits: 15, forceAtLeastTwo: false),
      [0, 0, 0],
    );
    expect(buildLengthLimitedLengths([0, 0, 0], maxBits: 15), [1, 1, 0]);
    expect(buildLengthLimitedLengths([7], maxBits: 15), [1]);
  });

  test('produces complete length-limited codes for uniform alphabets', () {
    final uniform256 = List<int>.filled(256, 1);
    final lengths256 = buildLengthLimitedLengths(uniform256, maxBits: 15);
    expect(lengths256.every((length) => length == 8), isTrue);
    expect(_kraft(lengths256, 15), 1 << 15);

    final uniform286 = List<int>.filled(286, 1);
    final lengths286 = buildLengthLimitedLengths(uniform286, maxBits: 15);
    expect(lengths286.every((length) => length == 8 || length == 9), isTrue);
    expect(_kraft(lengths286, 15), 1 << 15);

    final uniform19 = List<int>.filled(19, 1);
    final lengths19 = buildLengthLimitedLengths(uniform19, maxBits: 7);
    expect(lengths19.every((length) => length >= 4 && length <= 5), isTrue);
    expect(_kraft(lengths19, 7), 1 << 7);
  });

  test('limits skewed distributions and remains deterministic', () {
    final frequencies = <int>[];
    var value = 1;
    for (var i = 0; i < 40; i++) {
      frequencies.add(value);
      value = value < 1000000 ? value * 2 : 1000000;
    }
    final first = buildLengthLimitedLengths(frequencies, maxBits: 15);
    final second = buildLengthLimitedLengths(frequencies, maxBits: 15);
    expect(first, second);
    expect(first.every((length) => length <= 15), isTrue);
    expect(_kraft(first, 15), 1 << 15);

    final codeLengths = buildLengthLimitedLengths(
      List<int>.generate(19, (i) => i == 0 ? 10000 : 1),
      maxBits: 7,
    );
    expect(codeLengths.every((length) => length <= 7), isTrue);
    expect(_kraft(codeLengths, 7), 1 << 7);
  });

  test('builds canonical codes', () {
    expect(canonicalCodes([1, 1]), [0, 1]);
    expect(canonicalCodes([2, 2, 2, 2]), [0, 1, 2, 3]);
    expect(canonicalCodes([0, 0, 0]), [0, 0, 0]);
    expect(deflateFixedLiteralCodes[0], 0x30);
    expect(deflateFixedLiteralCodes[256], 0);
    expect(deflateFixedDistanceCodes.length, 32);
  });

  test('rejects invalid inputs', () {
    expect(
      () => buildLengthLimitedLengths([1], maxBits: 0),
      throwsArgumentError,
    );
    expect(
      () => buildLengthLimitedLengths([-1], maxBits: 8),
      throwsArgumentError,
    );
    expect(
      () => buildLengthLimitedLengths(List<int>.filled(10, 1), maxBits: 2),
      throwsArgumentError,
    );
  });
}
