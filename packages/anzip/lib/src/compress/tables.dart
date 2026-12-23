/// Length base values for DEFLATE symbols 257..285.
const List<int> deflateLengthBase = <int>[
  3,
  4,
  5,
  6,
  7,
  8,
  9,
  10,
  11,
  13,
  15,
  17,
  19,
  23,
  27,
  31,
  35,
  43,
  51,
  59,
  67,
  83,
  99,
  115,
  131,
  163,
  195,
  227,
  258,
];

/// Extra bit counts for DEFLATE length symbols 257..285.
const List<int> deflateLengthExtra = <int>[
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  1,
  1,
  1,
  1,
  2,
  2,
  2,
  2,
  3,
  3,
  3,
  3,
  4,
  4,
  4,
  4,
  5,
  5,
  5,
  5,
  0,
];

/// Distance base values for DEFLATE distance codes 0..29.
const List<int> deflateDistanceBase = <int>[
  1,
  2,
  3,
  4,
  5,
  7,
  9,
  13,
  17,
  25,
  33,
  49,
  65,
  97,
  129,
  193,
  257,
  385,
  513,
  769,
  1025,
  1537,
  2049,
  3073,
  4097,
  6145,
  8193,
  12289,
  16385,
  24577,
];

/// Extra bit counts for DEFLATE distance codes 0..29.
const List<int> deflateDistanceExtra = <int>[
  0,
  0,
  0,
  0,
  1,
  1,
  2,
  2,
  3,
  3,
  4,
  4,
  5,
  5,
  6,
  6,
  7,
  7,
  8,
  8,
  9,
  9,
  10,
  10,
  11,
  11,
  12,
  12,
  13,
  13,
];

/// Code-length alphabet order used in dynamic DEFLATE headers.
const List<int> deflateCodeLengthOrder = <int>[
  16,
  17,
  18,
  0,
  8,
  7,
  9,
  6,
  10,
  5,
  11,
  4,
  12,
  3,
  13,
  2,
  14,
  1,
  15,
];

/// Fixed literal/length code lengths.
final List<int> deflateFixedLiteralLengths = List<int>.unmodifiable(<int>[
  ...List<int>.filled(144, 8),
  ...List<int>.filled(112, 9),
  ...List<int>.filled(24, 7),
  ...List<int>.filled(8, 8),
]);

/// Fixed distance code lengths.
final List<int> deflateFixedDistanceLengths = List<int>.unmodifiable(
  List<int>.filled(32, 5),
);

/// Fixed literal/length canonical codes.
final List<int> deflateFixedLiteralCodes = canonicalCodes(
  deflateFixedLiteralLengths,
);

/// Fixed distance canonical codes.
final List<int> deflateFixedDistanceCodes = canonicalCodes(
  deflateFixedDistanceLengths,
);

/// Builds canonical Huffman codes for the given per-symbol [lengths].
List<int> canonicalCodes(List<int> lengths) {
  var maxBits = 0;
  for (final length in lengths) {
    if (length > maxBits) maxBits = length;
  }
  final counts = List<int>.filled(maxBits + 1, 0);
  for (final length in lengths) {
    if (length > 0) counts[length]++;
  }
  final nextCode = List<int>.filled(maxBits + 1, 0);
  var code = 0;
  for (var bits = 1; bits <= maxBits; bits++) {
    code = (code + counts[bits - 1]) << 1;
    nextCode[bits] = code;
  }
  final codes = List<int>.filled(lengths.length, 0);
  for (var symbol = 0; symbol < lengths.length; symbol++) {
    final length = lengths[symbol];
    if (length > 0) {
      codes[symbol] = nextCode[length]++;
    }
  }
  return List<int>.unmodifiable(codes);
}
