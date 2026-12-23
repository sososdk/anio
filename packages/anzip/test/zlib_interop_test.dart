@TestOn('vm')
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:anzip/src/compress/compression_engine.dart';
import 'package:anzip/src/compress/dart_codec.dart';
import 'package:anzip/src/compress/zlib_codec.dart';
import 'package:test/test.dart';

Uint8List _deflate(DeflateEngine engine, Uint8List input) {
  final output = BytesBuilder(copy: false);
  for (var offset = 0; offset < input.length; offset += 4096) {
    final end = min(offset + 4096, input.length);
    engine.addInput(input, offset, end);
    while (true) {
      final chunk = engine.pump();
      if (chunk == null) break;
      if (chunk.isNotEmpty) output.add(chunk);
    }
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

Uint8List _inflate(InflateEngine engine, Uint8List input) {
  final output = BytesBuilder(copy: false);
  for (var offset = 0; offset < input.length; offset += 7) {
    final end = min(offset + 7, input.length);
    engine.addInput(input, offset, end);
    while (true) {
      final chunk = engine.pump();
      if (chunk == null) break;
      if (chunk.isNotEmpty) output.add(chunk);
    }
  }
  engine.finishInput();
  while (true) {
    final chunk = engine.pump();
    if (chunk != null) {
      if (chunk.isNotEmpty) output.add(chunk);
      continue;
    }
    if (engine.isFinished) break;
    throw StateError('inflater stalled');
  }
  engine.close();
  return output.takeBytes();
}

void main() {
  const dart = DartCompressionCodec();
  const zlib = ZlibCompressionCodec();
  final random = Random(123);
  final samples = <Uint8List>[
    Uint8List(0),
    Uint8List.fromList(utf8.encode('hello hello hello hello world')),
    Uint8List.fromList(
      List<int>.generate(20000, (i) => (i * 7 + i ~/ 11) & 0xFF),
    ),
    Uint8List.fromList(List<int>.generate(80000, (_) => random.nextInt(256))),
    Uint8List.fromList(List<int>.generate(50000, (_) => 0)),
  ];

  test('pure Dart inflate decodes zlib-compressed dynamic streams', () {
    for (final sample in samples) {
      for (final level in <int>[1, 6, 9]) {
        final compressed = _deflate(zlib.createDeflater(level), sample);
        final decompressed = _inflate(dart.createInflater(), compressed);
        expect(decompressed, sample, reason: 'level $level');
      }
    }
  });

  test('zlib inflate decodes pure Dart compressed streams', () {
    for (final sample in samples) {
      for (final level in <int>[0, 1, 6, 9]) {
        final compressed = _deflate(dart.createDeflater(level), sample);
        final decompressed = _inflate(zlib.createInflater(), compressed);
        expect(decompressed, sample, reason: 'level $level');
      }
    }
  });
}
