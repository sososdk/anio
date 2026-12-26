@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

Buffer _bufOf(List<int> bytes) =>
    Buffer()..writeBytes(Uint8List.fromList(bytes));

Uint8List _readAllSync(Source s) {
  final b = BytesBuilder();
  final tmp = Buffer();
  while (true) {
    final n = s.read(tmp, 4096);
    if (n == -1) break;
    b.add(tmp.readByteArray());
  }
  return b.takeBytes();
}

Future<Uint8List> _readAllAsync(AsyncSource s) async {
  final b = BytesBuilder();
  final tmp = Buffer();
  while (true) {
    final n = await s.read(tmp, 4096);
    if (n == -1) break;
    b.add(tmp.readByteArray());
  }
  return b.takeBytes();
}

/// Feeds compressed bytes into a native inflate filter (without end-of-stream)
/// and returns all plaintext currently available.
Uint8List _nativeStep(RawZLibFilter filter, Uint8List bytes) {
  final out = BytesBuilder();
  if (bytes.isNotEmpty) filter.process(bytes, 0, bytes.length);
  while (true) {
    final o = filter.processed();
    if (o == null || o.isEmpty) break;
    out.add(o);
  }
  return out.takeBytes();
}

void main() {
  final rng = Random(2026);
  final randomBytes = Uint8List.fromList(
      <int>[for (var i = 0; i < 90000; i++) rng.nextInt(256)]);
  final textBytes = Uint8List.fromList(
      'native interop payload with repetitive words native interop payload'
          .codeUnits);
  final inputs = <String, Uint8List>{
    'empty': Uint8List(0),
    'short': textBytes,
    'random': randomBytes,
  };

  test('GzipSink output decodes with dart:io gzip at all levels (sync/async)',
      () async {
    for (final level in <int>[0, 1, 6, 9]) {
      for (final entry in inputs.entries) {
        final gzOut = Buffer();
        GzipSink(gzOut, level: level)
          ..write(_bufOf(entry.value), entry.value.length)
          ..close();
        expect(gzip.decode(gzOut.readByteArray()), entry.value,
            reason: 'sync level $level ${entry.key}');

        final asyncOut = Buffer();
        final ags = AsyncGzipSink(BufferAsyncSink(asyncOut), level: level);
        await ags.write(_bufOf(entry.value), entry.value.length);
        await ags.close();
        expect(gzip.decode(asyncOut.readByteArray()), entry.value);
      }
    }
  });

  test('DeflaterSink zlib and raw output decode with dart:io codecs', () async {
    for (final level in <int>[0, 1, 6, 9]) {
      for (final entry in inputs.entries) {
        final zOut = Buffer();
        DeflaterSink(zOut, level: level)
          ..write(_bufOf(entry.value), entry.value.length)
          ..close();
        expect(zlib.decode(zOut.readByteArray()), entry.value);

        final rOut = Buffer();
        final ars = AsyncDeflaterSink(BufferAsyncSink(rOut),
            level: level, nowrap: true);
        await ars.write(_bufOf(entry.value), entry.value.length);
        await ars.close();
        expect(ZLibCodec(raw: true).decode(rOut.readByteArray()), entry.value);
      }
    }
  });

  test('our sources decode native dart:io gzip, zlib and raw deflate outputs',
      () async {
    for (final level in <int>[0, 3, 6, 9]) {
      for (final entry in inputs.entries) {
        final nativeGz =
            Uint8List.fromList(GZipCodec(level: level).encode(entry.value));
        expect(_readAllSync(GzipSource(_bufOf(nativeGz))), entry.value);
        expect(
            await _readAllAsync(
                AsyncGzipSource(BufferAsyncSource(_bufOf(nativeGz)))),
            entry.value);

        final nativeZ =
            Uint8List.fromList(ZLibCodec(level: level).encode(entry.value));
        expect(_readAllSync(InflaterSource(_bufOf(nativeZ))), entry.value);

        final rawNative = Uint8List.fromList(
            ZLibCodec(level: level, raw: true).encode(entry.value));
        expect(_readAllSync(InflaterSource(_bufOf(rawNative), nowrap: true)),
            entry.value);
      }
    }
  });

  test('native RawZLibFilter decodes cumulative stream across sync flushes',
      () {
    final sinkBuffer = Buffer();
    final sink = DeflaterSink(sinkBuffer, level: 6);
    final native = RawZLibFilter.inflateFilter(raw: false);
    final decodedSoFar = BytesBuilder();

    final parts = <List<int>>[
      'native incremental one '.codeUnits,
      'native incremental two two two '.codeUnits,
      'native incremental three '.codeUnits,
      'final part'.codeUnits,
    ];
    final expectedSoFar = BytesBuilder();
    var delivered = 0;

    for (var i = 0; i < parts.length - 1; i++) {
      sink.write(_bufOf(parts[i]), parts[i].length);
      sink.flush();
      final snapshot = sinkBuffer.snapshot().toByteArray();
      final delta = Uint8List.sublistView(snapshot, delivered);
      delivered = snapshot.length;
      expectedSoFar.add(parts[i]);
      decodedSoFar.add(_nativeStep(native, delta));
      expect(decodedSoFar.toBytes(), expectedSoFar.toBytes(),
          reason: 'native filter decoded prefix after flush $i');
    }

    sink.write(_bufOf(parts.last), parts.last.length);
    sink.close();
    final full = sinkBuffer.readByteArray();
    expect(zlib.decode(full), <int>[for (final p in parts) ...p]);
  });
}
