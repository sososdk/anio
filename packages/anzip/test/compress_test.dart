import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:anzip/src/compress/bit_io.dart';
import 'package:anzip/src/compress/compression_engine.dart';
import 'package:anzip/src/compress/dart_codec.dart';
import 'package:anzip/src/compress/inflate.dart';
import 'package:anzip/src/compress/tables.dart';
import 'package:anzip/src/crc32.dart';
import 'package:test/test.dart';

Uint8List _literalOnlyDynamicBlock() {
  final writer = BitWriter();
  writer.writeBits(1, 1); // BFINAL.
  writer.writeBits(2, 2); // BTYPE = dynamic Huffman.
  writer.writeBits(0, 5); // HLIT = 257.
  writer.writeBits(0, 5); // HDIST = 1.
  writer.writeBits(14, 4); // HCLEN = 18.
  for (var i = 0; i < 18; i++) {
    final symbol = deflateCodeLengthOrder[i];
    final length = (symbol == 0 || symbol == 1 || symbol == 18) ? 2 : 0;
    writer.writeBits(length, 3);
  }
  // Code-length symbols 0, 1 and 18 each have a 2-bit code: 00, 01, 10.
  writer.writeCode(0x2, 2); // Symbol 18: repeat zero 11 + 127 = 138 times.
  writer.writeBits(127, 7);
  writer.writeCode(0x2, 2); // Symbol 18: repeat zero 11 + 107 = 118 times.
  writer.writeBits(107, 7);
  writer.writeCode(0x1, 2); // Symbol 1: code length 1 for symbol 256 (EOB).
  writer.writeCode(0x0, 2); // Symbol 0: distance code length 0 (no distances).
  writer.writeCode(0, 1); // End-of-block symbol 256.
  return writer.takeBytes(align: true);
}

Uint8List _deflate(
  DeflateEngine engine,
  Uint8List input, {
  int chunkSize = 4096,
}) {
  final output = BytesBuilder(copy: false);
  void drain() {
    while (true) {
      final chunk = engine.pump();
      if (chunk != null) {
        if (chunk.isNotEmpty) output.add(chunk);
        continue;
      }
      break;
    }
  }

  for (var offset = 0; offset < input.length; offset += chunkSize) {
    final end = min(offset + chunkSize, input.length);
    engine.addInput(input, offset, end);
    drain();
  }
  engine.finishInput();
  while (true) {
    final chunk = engine.pump();
    if (chunk != null) {
      if (chunk.isNotEmpty) output.add(chunk);
      continue;
    }
    if (engine.isFinished) break;
    throw StateError('deflater stalled');
  }
  engine.close();
  return output.takeBytes();
}

Uint8List _inflate(
  InflateEngine engine,
  Uint8List input, {
  int inputChunkSize = 4096,
}) {
  final output = BytesBuilder(copy: false);
  var inputOffset = 0;
  var inputFinished = false;

  void drain() {
    while (true) {
      final chunk = engine.pump();
      if (chunk != null) {
        if (chunk.isNotEmpty) output.add(chunk);
        continue;
      }
      break;
    }
  }

  while (true) {
    if (inputOffset < input.length) {
      final end = min(inputOffset + inputChunkSize, input.length);
      engine.addInput(input, inputOffset, end);
      inputOffset = end;
      drain();
      continue;
    }
    if (!inputFinished) {
      inputFinished = true;
      engine.finishInput();
      drain();
      continue;
    }
    if (engine.isFinished) break;
    throw StateError('inflater stalled');
  }
  engine.close();
  return output.takeBytes();
}

void main() {
  group('Crc32', () {
    test('matches standard vectors', () {
      expect(Crc32.compute(const <int>[]), 0);
      expect(Crc32.compute(utf8.encode('123456789')), 0xCBF43926);
      final crc = Crc32();
      final data = utf8.encode('hello world');
      crc.add(Uint8List.fromList(data.sublist(0, 5)));
      crc.add(Uint8List.fromList(data.sublist(5)));
      expect(crc.value, Crc32.compute(data));
      crc.reset();
      expect(crc.value, 0);
    });

    test('handles high bytes and unaligned ranges', () {
      final data = Uint8List.fromList(List<int>.generate(256, (i) => i));
      final crc = Crc32();
      crc.add(data, 17, 200);
      expect(crc.value, Crc32.compute(data.sublist(17, 200)));
    });
  });

  group('pure Dart deflate/inflate', () {
    const codec = DartCompressionCodec();

    for (final level in <int>[0, 1, 6, 9]) {
      test('roundtrips samples at level $level', () {
        final random = Random(42);
        final samples = <Uint8List>[
          Uint8List(0),
          Uint8List.fromList(utf8.encode('hello hello hello hello')),
          Uint8List.fromList(List<int>.generate(1000, (i) => i & 0xFF)),
          Uint8List.fromList(
            List<int>.generate(100000, (i) => (i * 31 + i ~/ 7) & 0xFF),
          ),
          Uint8List.fromList(List<int>.generate(70000, (_) => 0)),
          Uint8List.fromList(
            List<int>.generate(50000, (_) => random.nextInt(256)),
          ),
        ];
        for (final sample in samples) {
          final compressed = _deflate(codec.createDeflater(level), sample);
          final decompressed = _inflate(
            codec.createInflater(),
            compressed,
            inputChunkSize: 1,
          );
          expect(decompressed, sample);
        }
      });
    }

    test('handles split input and output boundaries', () {
      final random = Random(7);
      final data = Uint8List.fromList(
        List<int>.generate(120000, (i) => i % 17 == 0 ? 0 : random.nextInt(4)),
      );
      final compressed = _deflate(codec.createDeflater(6), data, chunkSize: 1);
      for (final chunkSize in <int>[1, 7, 4096]) {
        final decompressed = _inflate(
          codec.createInflater(),
          compressed,
          inputChunkSize: chunkSize,
        );
        expect(decompressed, data);
      }
    });

    test('rejects truncated and invalid streams', () {
      final compressed = _deflate(
        codec.createDeflater(6),
        Uint8List.fromList(utf8.encode('some data to compress' * 20)),
      );
      expect(
        () => _inflate(codec.createInflater(), compressed.sublist(0, 2)),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => _inflate(codec.createInflater(), Uint8List.fromList(<int>[0x07])),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => _inflate(
          codec.createInflater(),
          Uint8List.fromList(<int>[0x01, 0x01, 0x00, 0x00, 0x00, 0x41]),
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('accepts dynamic blocks with no distance codes', () {
      final block = _literalOnlyDynamicBlock();
      final output = _inflate(codec.createInflater(), block);
      expect(output, isEmpty);
    });

    test('selects dynamic Huffman blocks for compressible data', () {
      final data = Uint8List.fromList(
        utf8.encode('the quick brown fox jumps over the lazy dog. ' * 800),
      );
      final compressed = _deflate(codec.createDeflater(6), data);
      expect((compressed[0] >> 1) & 0x03, 2); // BTYPE = dynamic Huffman.
      expect(compressed.length, lessThan(data.length ~/ 4));
      expect(
        _inflate(codec.createInflater(), compressed, inputChunkSize: 1),
        data,
      );
    });

    test('roundtrips skewed frequencies with long Huffman codes', () {
      final data = <int>[];
      var weight = 1;
      for (var symbol = 0; symbol < 24; symbol++) {
        for (var i = 0; i < weight && data.length < 32000; i++) {
          data.add(symbol);
        }
        weight = weight < 512 ? weight * 2 : 512;
      }
      final bytes = Uint8List.fromList(data);
      final compressed = _deflate(codec.createDeflater(9), bytes);
      expect((compressed[0] >> 1) & 0x03, 2);
      expect(
        _inflate(codec.createInflater(), compressed, inputChunkSize: 3),
        bytes,
      );
    });
  });

  group('inflater remaining input', () {
    test('BitReader returns unread bytes after alignment', () {
      final reader = BitReader();
      final input = Uint8List.fromList([0x12, 0x34, 0x56]);
      reader.addInput(input, 0, input.length);
      expect(reader.ensureBits(3), isTrue);
      expect(reader.readBits(3), input[0] & 0x07);
      expect(reader.takeRemainingBytes(), Uint8List.fromList([0x34, 0x56]));
      expect(reader.takeRemainingBytes(), isEmpty);
    });

    test('BitReader returns whole bytes buffered by ensureBits', () {
      final reader = BitReader();
      final input = Uint8List.fromList([0x12, 0x34, 0x56]);
      reader.addInput(input, 0, input.length);
      expect(reader.ensureBits(11), isTrue);
      reader.readBits(3);
      expect(reader.takeRemainingBytes(), Uint8List.fromList([0x34, 0x56]));
      expect(reader.hasRemainingData, isFalse);
    });

    test('DartInflateEngine returns trailing descriptor bytes', () {
      final data = Uint8List.fromList(
        utf8.encode('descriptor trailing input test data'),
      );
      final compressed = _deflate(
        const DartCompressionCodec().createDeflater(6),
        data,
      );
      final combined = BytesBuilder(copy: false)
        ..add(compressed)
        ..add(const <int>[0xAA, 0xBB, 0xCC]);
      final bytes = combined.takeBytes();
      final engine = DartInflateEngine();
      engine.addInput(bytes, 0, bytes.length);
      engine.finishInput();
      while (true) {
        final chunk = engine.pump();
        if (chunk == null) break;
      }
      expect(engine.isFinished, isTrue);
      expect(
        engine.takeRemainingInput(),
        Uint8List.fromList([0xAA, 0xBB, 0xCC]),
      );
      engine.close();
      expect(() => engine.takeRemainingInput(), throwsStateError);
    });

    test('DartInflateEngine rejects taking input before finish', () {
      final engine = DartInflateEngine();
      engine.addInput(Uint8List.fromList([0x01]), 0, 1);
      expect(() => engine.takeRemainingInput(), throwsStateError);
      engine.close();
    });
  });
}
