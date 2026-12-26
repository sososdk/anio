import 'dart:convert';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anio/compression.dart';
import 'package:test/test.dart';

// Independent bitwise CRC-32 reference (does not share a table with library).
int _refCrc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= b;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? (0xEDB88320 ^ (crc >>> 1)) : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Buffer _bufOf(List<int> bytes) => Buffer()
  ..writeBytes(bytes is Uint8List ? bytes : Uint8List.fromList(bytes));

Uint8List _u32le(int v) => Uint8List.fromList(<int>[
      v & 0xFF,
      (v >>> 8) & 0xFF,
      (v >>> 16) & 0xFF,
      (v >>> 24) & 0xFF,
    ]);

Uint8List _readAllSync(Source source, {List<int>? readSizes}) {
  final out = BytesBuilder(copy: false);
  final sizes = readSizes ?? const <int>[4096];
  var i = 0;
  while (true) {
    final size = sizes[i++ % sizes.length];
    final sink = Buffer();
    final n = source.read(sink, size);
    if (n == -1) break;
    expect(n, greaterThan(0));
    out.add(sink.readByteArray());
  }
  expect(source.read(Buffer(), 16), -1);
  return out.takeBytes();
}

Future<Uint8List> _readAllAsync(
  AsyncSource source, {
  List<int>? readSizes,
}) async {
  final out = BytesBuilder(copy: false);
  final sizes = readSizes ?? const <int>[4096];
  var i = 0;
  while (true) {
    final size = sizes[i++ % sizes.length];
    final sink = Buffer();
    final n = await source.read(sink, size);
    if (n == -1) break;
    expect(n, greaterThan(0));
    out.add(sink.readByteArray());
  }
  expect(await source.read(Buffer(), 16), -1);
  return out.takeBytes();
}

Uint8List _decodeGzSync(List<int> data, {List<int>? readSizes}) =>
    _readAllSync(GzipSource(_bufOf(data)), readSizes: readSizes);

Future<Uint8List> _decodeGzAsync(List<int> data, {List<int>? readSizes}) =>
    _readAllAsync(AsyncGzipSource(_bufOf(data).asAsyncSource()),
        readSizes: readSizes);

Uint8List _decodeDefSync(List<int> data,
        {bool nowrap = false, List<int>? readSizes}) =>
    _readAllSync(InflaterSource(_bufOf(data), nowrap: nowrap),
        readSizes: readSizes);

Future<Uint8List> _decodeDefAsync(List<int> data,
        {bool nowrap = false, List<int>? readSizes}) =>
    _readAllAsync(
        AsyncInflaterSource(_bufOf(data).asAsyncSource(), nowrap: nowrap),
        readSizes: readSizes);

Uint8List _compressSync(
  List<int> input,
  Sink Function(Sink) wrap, {
  List<int> chunkSizes = const <int>[8192],
}) {
  final bytes = input is Uint8List ? input : Uint8List.fromList(input);
  final downstream = Buffer();
  final sink = wrap(downstream);
  var offset = 0;
  var idx = 0;
  while (offset < bytes.length) {
    final requested = chunkSizes[idx++ % chunkSizes.length];
    final n =
        requested < bytes.length - offset ? requested : bytes.length - offset;
    final src = Buffer()
      ..writeBytes(Uint8List.sublistView(bytes, offset, offset + n));
    sink.write(src, n);
    expect(src.length, 0, reason: 'write should consume accepted bytes');
    offset += n;
  }
  sink.close();
  return downstream.readByteArray();
}

Future<Uint8List> _compressAsync(
  List<int> input,
  AsyncSink Function(AsyncSink) wrap, {
  List<int> chunkSizes = const <int>[8192],
}) async {
  final bytes = input is Uint8List ? input : Uint8List.fromList(input);
  final downstream = Buffer();
  final sink = wrap(downstream.asAsyncSink());
  var offset = 0;
  var idx = 0;
  while (offset < bytes.length) {
    final requested = chunkSizes[idx++ % chunkSizes.length];
    final n =
        requested < bytes.length - offset ? requested : bytes.length - offset;
    final src = Buffer()
      ..writeBytes(Uint8List.sublistView(bytes, offset, offset + n));
    await sink.write(src, n);
    expect(src.length, 0);
    offset += n;
  }
  await sink.close();
  return downstream.readByteArray();
}

/// Decodes a partial (still open) stream's deflate body with the raw engine.
Uint8List _decodePartialBody(List<int> emitted, int mode) {
  final body = mode == 0
      ? emitted.sublist(10)
      : mode == 1
          ? emitted.sublist(2)
          : emitted;
  final engine = DartInflateEngine();
  try {
    engine.addInput(Uint8List.fromList(body), 0, body.length);
    final out = BytesBuilder(copy: false);
    while (true) {
      final p = engine.pump();
      if (p == null) break;
      if (p.isNotEmpty) out.add(p);
    }
    expect(engine.isFinished, isFalse,
        reason: 'sync-flushed stream still open');
    return out.takeBytes();
  } finally {
    engine.close();
  }
}

Uint8List _drainEngine(DartDeflateEngine engine) {
  final b = BytesBuilder(copy: false);
  while (true) {
    final p = engine.pump();
    if (p == null) break;
    if (p.isNotEmpty) b.add(p);
  }
  return b.takeBytes();
}

/// Builds a GZIP frame with arbitrary RFC 1952 flags and independent checksums.
Uint8List _buildGzipFrame(
  List<int> plain, {
  bool fhcrc = false,
  List<int>? extra,
  List<int>? name,
  List<int>? comment,
}) {
  var flags = 0;
  if (fhcrc) flags |= 0x02;
  if (extra != null) flags |= 0x04;
  if (name != null) flags |= 0x08;
  if (comment != null) flags |= 0x10;

  final h = BytesBuilder(copy: false)
    ..add(<int>[0x1f, 0x8b, 0x08, flags, 1, 2, 3, 4, 0, 3]);
  if (extra != null) {
    h.add(<int>[extra.length & 0xFF, (extra.length >>> 8) & 0xFF]);
    h.add(extra);
  }
  if (name != null) {
    h.add(name);
    h.addByte(0);
  }
  if (comment != null) {
    h.add(comment);
    h.addByte(0);
  }
  final headerBytes = h.takeBytes();
  final out = BytesBuilder(copy: false)..add(headerBytes);
  if (fhcrc) {
    out.add(_u32le(_refCrc32(headerBytes)).sublist(0, 2));
  }
  out.add(_compressSync(plain, (s) => DeflaterSink(s, level: 6, nowrap: true)));
  out.add(_u32le(_refCrc32(plain)));
  out.add(_u32le(plain.length));
  return out.takeBytes();
}

Uint8List _zlibHeaderWithFlg(int cmf, int flgBase) {
  final flg = flgBase | (31 - (((cmf << 8) | flgBase) % 31)) % 31;
  return Uint8List.fromList(<int>[cmf, flg]);
}

final class _FailingDownstreamSink implements Sink {
  bool failOnWrite = false;
  bool failOnClose = false;
  int closeCount = 0;
  final Buffer data = Buffer();

  @override
  void write(Buffer source, int byteCount) {
    if (failOnWrite) throw StateError('downstream write failed');
    data.write(source, byteCount);
  }

  @override
  void flush() {
    if (failOnWrite) throw StateError('downstream flush failed');
  }

  @override
  void close() {
    closeCount++;
    if (failOnClose) throw StateError('downstream close failed');
  }
}

final class _FailingAsyncDownstream implements AsyncSink {
  bool failOnWrite = false;
  bool failOnClose = false;
  int closeCount = 0;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (failOnWrite) throw StateError('async write failed');
  }

  @override
  Future<void> flush() async {
    if (failOnWrite) throw StateError('async flush failed');
  }

  @override
  Future<void> close() async {
    closeCount++;
    if (failOnClose) throw StateError('async close failed');
  }
}

final class _CloseTrackingSyncSource implements Source {
  _CloseTrackingSyncSource(List<int> bytes) : _inner = _bufOf(bytes);

  final Buffer _inner;
  int closeCount = 0;

  @override
  int read(Buffer sink, int byteCount) => _inner.read(sink, byteCount);

  @override
  void close() {
    closeCount++;
  }
}

final class _SwitchFailSink implements Sink {
  bool fail = false;
  int closeCount = 0;

  @override
  void write(Buffer source, int byteCount) {
    if (fail) throw StateError('sink write failed');
    source.skip(byteCount);
  }

  @override
  void flush() {
    if (fail) throw StateError('sink flush failed');
  }

  @override
  void close() {
    closeCount++;
  }
}

void main() {
  group('roundtrips across wrappers and levels (sync + async)', () {
    final samples = <String, List<int>>{
      'empty': <int>[],
      'one byte': <int>[0x42],
      'short text': utf8.encode('hello hello hello, Gzip and zlib!'),
      'repetitive': <int>[for (var i = 0; i < 60000; i++) (i ~/ 7) % 13],
      'random': (() {
        final r = Random(42);
        return <int>[for (var i = 0; i < 70000; i++) r.nextInt(256)];
      })(),
    };

    for (final level in <int>[0, 1, 6, 9]) {
      test('sync Gzip/Deflate zlib/Deflate raw level $level', () {
        for (final entry in samples.entries) {
          final plain = entry.value;
          final gz = _compressSync(plain, (s) => GzipSink(s, level: level),
              chunkSizes: <int>[1, 17, 4097, 800]);
          expect(_decodeGzSync(gz, readSizes: <int>[1, 7, 4096, 13]), plain,
              reason: 'gzip ${entry.key} level $level');

          final z = _compressSync(plain, (s) => DeflaterSink(s, level: level),
              chunkSizes: <int>[3, 8191, 33]);
          expect(_decodeDefSync(z, readSizes: <int>[2, 11, 1024]), plain);

          final raw = _compressSync(
              plain, (s) => DeflaterSink(s, level: level, nowrap: true));
          expect(_decodeDefSync(raw, nowrap: true, readSizes: <int>[5, 4096]),
              plain);
        }
      });

      test('async Gzip/Deflate level $level and cross sync/async decode',
          () async {
        for (final entry in samples.entries) {
          final plain = entry.value;
          final gzAsync = await _compressAsync(
              plain, (s) => AsyncGzipSink(s, level: level),
              chunkSizes: <int>[5, 1023, 64]);
          expect(
              await _decodeGzAsync(gzAsync, readSizes: <int>[3, 2048]), plain);

          final zAsync = await _compressAsync(
              plain, (s) => AsyncDeflaterSink(s, level: level));
          expect(
              await _decodeDefAsync(zAsync, readSizes: <int>[7, 512]), plain);

          final gzSync = _compressSync(plain, (s) => GzipSink(s, level: level));
          expect(await _decodeGzAsync(gzSync), plain);
          expect(_decodeGzSync(gzAsync), plain);

          final zSync =
              _compressSync(plain, (s) => DeflaterSink(s, level: level));
          expect(await _decodeDefAsync(zSync), plain);
          expect(_decodeDefSync(zAsync), plain);
        }
      });
    }

    test('extensions resolve cleanly on typed Source/Sink and roundtrip',
        () async {
      expect(GzipSink(Buffer()), isA<GzipSink>());
      expect(DeflaterSink(Buffer()), isA<DeflaterSink>());
      expect(InflaterSource(Buffer()), isA<InflaterSource>());
      expect(AsyncGzipSource(Buffer().asAsyncSource()), isA<AsyncGzipSource>());
      expect(AsyncGzipSink(Buffer().asAsyncSink()), isA<AsyncGzipSink>());
      expect(AsyncInflaterSource(Buffer().asAsyncSource()),
          isA<AsyncInflaterSource>());
      expect(
          AsyncDeflaterSink(Buffer().asAsyncSink()), isA<AsyncDeflaterSink>());
      final s = DeflaterSink(Buffer(), level: 4, nowrap: true);
      expect(s.level, 4);
      expect(s.nowrap, isTrue);
      expect(InflaterSource(Buffer(), nowrap: true).nowrap, isTrue);
      expect(GzipSink(Buffer()).level, 6);

      final payload = utf8.encode('extension roundtrip');
      final Sink rawOut = Buffer();
      final Sink gzSink = rawOut.gzip(level: 3); // Sink.gzip() extension
      final srcChunk = _bufOf(payload);
      gzSink.write(srcChunk, srcChunk.length);
      gzSink.close();

      final rawDefOut = Buffer();
      final Sink defSinkExt = rawDefOut.deflate(level: 2);
      final srcIn = _bufOf(payload);
      defSinkExt.write(srcIn, srcIn.length);
      defSinkExt.close();

      final Source srcTyped = Buffer()..writeBytes(rawDefOut.readByteArray());
      final InflaterSource infExt = srcTyped.inflate();
      expect(_readAllSync(infExt), payload);

      final asyncRawOut = Buffer();
      final AsyncSink asyncDefOut = asyncRawOut.asAsyncSink().deflate(level: 2);
      await asyncDefOut.write(_bufOf(payload), payload.length);
      await asyncDefOut.close();
      final AsyncSource asyncSrcTyped = asyncRawOut.asAsyncSource();
      expect(await _readAllAsync(asyncSrcTyped.inflate()), payload);
    });

    test('level out of range throws RangeError synchronously', () {
      for (final bad in <int>[-1, 10]) {
        expect(() => DeflaterSink(Buffer(), level: bad), throwsRangeError);
        expect(() => GzipSink(Buffer(), level: bad), throwsRangeError);
        expect(() => AsyncDeflaterSink(Buffer().asAsyncSink(), level: bad),
            throwsRangeError);
        expect(() => AsyncGzipSink(Buffer().asAsyncSink(), level: bad),
            throwsRangeError);
      }
    });

    test('zlib header bytes match Okio/zlib FLEVEL mapping', () {
      for (final level in <int>[0, 1]) {
        final bytes =
            _compressSync(<int>[1, 2, 3], (s) => DeflaterSink(s, level: level));
        expect(bytes.sublist(0, 2), <int>[0x78, 0x01]);
      }
      expect(
          _compressSync(<int>[1], (s) => DeflaterSink(s, level: 3))
              .sublist(0, 2),
          <int>[0x78, 0x5e]);
      expect(
          _compressSync(<int>[1], (s) => DeflaterSink(s, level: 6))
              .sublist(0, 2),
          <int>[0x78, 0x9c]);
      expect(
          _compressSync(<int>[1], (s) => DeflaterSink(s, level: 9))
              .sublist(0, 2),
          <int>[0x78, 0xda]);
    });
  });

  group('sync flush liveness without closing', () {
    test('sync Gzip and Deflate multiple flushes decode incrementally', () {
      for (final mode in <int>[0, 1, 2]) {
        final downstream = Buffer();
        final Sink outSink = downstream;
        final Sink sink = switch (mode) {
          0 => outSink.gzip(),
          1 => outSink.deflate(level: 6),
          _ => outSink.deflate(level: 0, nowrap: true),
        };
        final chunkA = utf8.encode('first part: abcdefgh' * 100);
        final chunkB = utf8.encode('second part: 1234567890' * 150);
        final chunkC = utf8.encode('final tail');

        sink.write(_bufOf(chunkA), chunkA.length);
        sink.flush();
        expect(_decodePartialBody(downstream.snapshot().toByteArray(), mode),
            chunkA);

        sink.flush();
        sink.flush();
        expect(_decodePartialBody(downstream.snapshot().toByteArray(), mode),
            chunkA);

        sink.write(_bufOf(chunkB), chunkB.length);
        sink.flush();
        expect(_decodePartialBody(downstream.snapshot().toByteArray(), mode),
            <int>[...chunkA, ...chunkB]);

        sink.write(_bufOf(chunkC), chunkC.length);
        sink.close();
        final fullBytes = downstream.readByteArray();
        final fullPlain = mode == 0
            ? _decodeGzSync(fullBytes)
            : _decodeDefSync(fullBytes, nowrap: mode == 2);
        expect(fullPlain, <int>[...chunkA, ...chunkB, ...chunkC]);
      }
    });

    test('async flush emits data immediately and supports more writes',
        () async {
      for (final mode in <int>[0, 1]) {
        final downstream = Buffer();
        final AsyncSink asyncOut = downstream.asAsyncSink();
        final AsyncSink sink = mode == 0 ? asyncOut.gzip() : asyncOut.deflate();
        final partA = utf8.encode('async first segment ' * 50);
        final partB = utf8.encode('async second segment ' * 60);
        await sink.write(_bufOf(partA), partA.length);
        await sink.flush();
        expect(_decodePartialBody(downstream.snapshot().toByteArray(), mode),
            partA);
        await sink.write(_bufOf(partB), partB.length);
        await sink.close();
        final full = downstream.readByteArray();
        final decoded = mode == 0
            ? await _decodeGzAsync(full)
            : await _decodeDefAsync(full);
        expect(decoded, <int>[...partA, ...partB]);
      }
    });

    test('syncFlush after pump and large unpumped input chunks safely', () {
      final r = Random(77);
      final input1 = Uint8List.fromList(
          <int>[for (var i = 0; i < 100000; i++) r.nextInt(256)]);
      final input2 = Uint8List.fromList(List<int>.filled(70000, 0x61));
      final input3 = utf8.encode('final short tail');
      for (final level in <int>[0, 6]) {
        final engine = DartDeflateEngine(level);
        final emitted = BytesBuilder(copy: false);
        engine.addInput(input1, 0, input1.length);
        emitted.add(_drainEngine(engine));
        emitted.add(engine.syncFlush());
        emitted.add(engine.syncFlush());
        engine.addInput(input2, 0, input2.length);
        emitted.add(engine.syncFlush());
        engine.addInput(input3, 0, input3.length);
        engine.finishInput();
        emitted.add(_drainEngine(engine));
        engine.close();

        expect(
          _decodeDefSync(emitted.takeBytes(), nowrap: true),
          <int>[...input1, ...input2, ...input3],
        );
      }
    });
  });

  group('Gzip header flags and strict verification', () {
    final textPlain = utf8.encode('gzip optional header fields body ' * 30);

    test('all optional header combinations decode', () async {
      final frames = <Uint8List>[
        _buildGzipFrame(textPlain),
        _buildGzipFrame(textPlain, name: utf8.encode('测试文件 name.txt')),
        _buildGzipFrame(textPlain, comment: utf8.encode('注释 comment ü')),
        _buildGzipFrame(textPlain,
            extra: <int>[for (var i = 0; i < 3000; i++) i & 0xFF]),
        _buildGzipFrame(textPlain, name: const <int>[], comment: const <int>[]),
        _buildGzipFrame(textPlain,
            fhcrc: true,
            extra: const <int>[1, 2, 3, 4, 5],
            name: utf8.encode('name-with-crc'),
            comment: utf8.encode('comment-with-crc')),
      ];
      for (final frame in frames) {
        expect(_decodeGzSync(frame, readSizes: <int>[1, 64, 4096]), textPlain);
        expect(await _decodeGzAsync(frame, readSizes: <int>[2, 77]), textPlain);
      }
    });

    test('GzipSink produces valid CRC32 trailer independently verified', () {
      final compressed = _compressSync(textPlain, (s) => GzipSink(s, level: 7));
      expect(
          compressed.sublist(0, 10), <int>[0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0]);
      final trailerCrc = compressed[compressed.length - 8] +
          compressed[compressed.length - 7] * 0x100 +
          compressed[compressed.length - 6] * 0x10000 +
          compressed[compressed.length - 5] * 0x1000000;
      expect(trailerCrc, _refCrc32(textPlain));
      expect(_decodeGzSync(compressed), textPlain);
    });

    test('corrupt gzip fields, truncation, trailing bytes and failure state',
        () async {
      final base =
          _buildGzipFrame(textPlain, fhcrc: true, extra: const <int>[1, 2]);

      final badMagic = Uint8List.fromList(base)..[0] = 0x00;
      expect(() => _decodeGzSync(badMagic), throwsA(isA<IOException>()));

      final badCm = Uint8List.fromList(base)..[2] = 7;
      expect(() => _decodeGzSync(badCm), throwsA(isA<IOException>()));

      final fhcrcOnly = _buildGzipFrame(textPlain, fhcrc: true);
      final badFhcrc = Uint8List.fromList(fhcrcOnly)..[10] ^= 0xFF;
      expect(() => _decodeGzSync(badFhcrc), throwsA(isA<IOException>()));

      final badBodyCrc = Uint8List.fromList(base)..[base.length - 8] ^= 0xFF;
      expect(() => _decodeGzSync(badBodyCrc), throwsA(isA<IOException>()));

      final badSize = Uint8List.fromList(base)..[base.length - 1] ^= 0x01;
      expect(() => _decodeGzSync(badSize), throwsA(isA<IOException>()));

      expect(() => _decodeGzSync(base.sublist(0, 6)),
          throwsA(isA<EOFException>()));

      final unterminatedName = BytesBuilder()
        ..add(<int>[0x1f, 0x8b, 0x08, 0x08, 0, 0, 0, 0, 0, 0])
        ..add(utf8.encode('no-zero-terminator'));
      expect(() => _decodeGzSync(unterminatedName.toBytes()),
          throwsA(isA<EOFException>()));

      final shortTrailer = fhcrcOnly.sublist(0, fhcrcOnly.length - 5);
      expect(() => _decodeGzSync(shortTrailer), throwsA(isA<EOFException>()));

      final shortBody = base.sublist(0, 11);
      expect(() => _decodeGzSync(shortBody), throwsA(isA<EOFException>()));

      expect(() => _decodeGzSync(Uint8List.fromList(<int>[...base, 0x00])),
          throwsA(isA<IOException>()));

      final twoMembers = Uint8List.fromList(<int>[...base, ...base]);
      final twoSrc = GzipSource(_bufOf(twoMembers));
      expect(() => _readAllSync(twoSrc), throwsA(isA<IOException>()));
      expect(() => twoSrc.read(Buffer(), 0), throwsStateError);
      await expectLater(
          _decodeGzAsync(twoMembers), throwsA(isA<IOException>()));

      final failedSrc = GzipSource(_bufOf(badBodyCrc));
      expect(() => _readAllSync(failedSrc), throwsA(isA<IOException>()));
      expect(() => failedSrc.read(Buffer(), 0), throwsStateError);
      expect(() => failedSrc.read(Buffer(), 1), throwsStateError);
    });

    test('Inflater errors: zlib header, FDICT, FCHECK, Adler32, truncation',
        () async {
      final good = _compressSync(utf8.encode('adler check data' * 20),
          (s) => DeflaterSink(s, level: 6));

      final badAdler = Uint8List.fromList(good)..[good.length - 1] ^= 0xFF;
      expect(() => _decodeDefSync(badAdler), throwsA(isA<IOException>()));

      final shortAdler = good.sublist(0, good.length - 2);
      expect(() => _decodeDefSync(shortAdler), throwsA(isA<EOFException>()));

      final badCheck = Uint8List.fromList(good)..[1] = 0x9D;
      expect(() => _decodeDefSync(badCheck), throwsA(isA<IOException>()));

      final hFdict = _zlibHeaderWithFlg(0x78, 0x20 | 0x80);
      expect((hFdict[1] & 0x20) != 0, isTrue);
      final fdict = Uint8List.fromList(<int>[...hFdict, 0, 0, 0, 0, 0, 0]);
      try {
        _decodeDefSync(fdict);
        fail('expected FDICT rejection');
      } on IOException catch (e) {
        expect(e.message, contains('FDICT'));
      }

      final hBadMethod = _zlibHeaderWithFlg(0x77, 0);
      final badMethod =
          Uint8List.fromList(<int>[...hBadMethod, 3, 0, 0, 0, 0, 0]);
      expect(() => _decodeDefSync(badMethod), throwsA(isA<IOException>()));

      final hCinfo = _zlibHeaderWithFlg(0x88, 0);
      final badWindow = Uint8List.fromList(<int>[...hCinfo, 3, 0, 0, 0, 0, 0]);
      expect(() => _decodeDefSync(badWindow), throwsA(isA<IOException>()));

      expect(() => _decodeDefSync(<int>[0x78]), throwsA(isA<EOFException>()));
      final badAdlerAsync = Uint8List.fromList(good)..[good.length - 1] ^= 0xFF;
      await expectLater(
          _decodeDefAsync(badAdlerAsync), throwsA(isA<IOException>()));
      await expectLater(
          _decodeDefAsync(<int>[0x78]), throwsA(isA<EOFException>()));
    });

    test('takeRemainingCompressed plus remaining upstream recovers exact tail',
        () async {
      final plain = utf8.encode('tiny payload');
      final raw = _compressSync(plain, (s) => DeflaterSink(s, nowrap: true));

      // Large tail spanning engine leftover and unread upstream bytes.
      final tail =
          Uint8List.fromList(<int>[for (var i = 0; i < 25000; i++) i & 0xFF]);
      final combined = Uint8List.fromList(<int>[...raw, ...tail]);
      final rawSrc = _CountingRawSource(combined, chunkSize: 9000);
      final s2 = InflaterSource(rawSrc, nowrap: true);
      expect(s2.takeRemainingCompressed, throwsStateError);
      expect(_readAllSync(s2, readSizes: <int>[5]), plain);
      final pulledLeftover = s2.takeRemainingCompressed();
      expect(pulledLeftover, isNotEmpty);
      expect(s2.takeRemainingCompressed(), isEmpty);
      // Bytes never pulled from rawSrc are still readable from rawSrc in order.
      final unreadTail = Buffer();
      while (true) {
        final n = rawSrc.read(unreadTail, 4096);
        if (n == -1) break;
      }
      expect(<int>[...pulledLeftover, ...unreadTail.readByteArray()], tail);
      s2.close();
      expect(s2.takeRemainingCompressed, throwsStateError);

      // Async variant: read to -1, combine internal leftover + remaining upstream.
      final asyncRaw = _CountingAsyncRawSource(combined, chunkSize: 8192);
      final s3 = AsyncInflaterSource(asyncRaw, nowrap: true);
      final firstBuf = Buffer();
      expect(await s3.read(firstBuf, 1), 1);
      expect(firstBuf.readByteArray(), <int>[plain[0]]);
      expect(s3.takeRemainingCompressed, throwsStateError);
      final restSink = Buffer();
      while (true) {
        final n = await s3.read(restSink, 7);
        if (n == -1) break;
      }
      expect(<int>[plain[0], ...restSink.readByteArray()], plain);
      final asyncLeftover = s3.takeRemainingCompressed();
      final asyncUnread = await _readAllAsync(asyncRaw);
      expect(<int>[...asyncLeftover, ...asyncUnread], tail);
      await s3.close();
    });
  });

  group('sink/source lifecycle, failure semantics and use()', () {
    test('invalid byteCount and closed behavior', () async {
      final ds = DeflaterSink(Buffer());
      expect(() => ds.write(Buffer(), -1), throwsRangeError);
      final small = Buffer()..writeString('a');
      expect(() => ds.write(small, 5), throwsRangeError);
      expect(small.length, 1);
      ds.close();
      expect(() => ds.write(Buffer(), 1), throwsStateError);

      final asyncDs = AsyncDeflaterSink(Buffer().asAsyncSink());
      await expectLater(
          asyncDs.write(Buffer(), -1), throwsA(isA<RangeError>()));
      await asyncDs.close();
      await expectLater(asyncDs.write(Buffer(), 1), throwsStateError);
      await asyncDs.close();

      final valid = _compressSync(<int>[1, 2, 3], (s) => DeflaterSink(s));
      final vs = InflaterSource(_bufOf(valid));
      expect(vs.read(Buffer(), 0), 0);
      expect(() => vs.read(Buffer(), -1), throwsRangeError);
      vs.close();
      expect(() => vs.read(Buffer(), 0), throwsStateError);
    });

    test(
        'downstream failures mark failed and preserve unaccepted bytes; close is clean',
        () async {
      final failing = _FailingDownstreamSink()..failOnWrite = true;
      final s = DeflaterSink(failing, level: 0);
      final src = _bufOf(List<int>.filled(40000, 0x61));
      expect(() => s.write(src, src.length), throwsA(isA<StateError>()));
      expect(src.length, allOf(greaterThan(0), lessThan(40000)));
      expect(() => s.write(Buffer(), 1), throwsStateError);
      expect(() => s.flush(), throwsStateError);
      failing.failOnWrite = false; // allow clean close after recovery
      s.close();
      s.close();
      expect(failing.closeCount, 1);

      final asyncFail = _FailingAsyncDownstream()..failOnWrite = true;
      final ags = AsyncGzipSink(asyncFail, level: 0);
      final asrc = _bufOf(List<int>.filled(40000, 0x42));
      await expectLater(
          ags.write(asrc, asrc.length), throwsA(isA<StateError>()));
      expect(asrc.length, allOf(greaterThan(0), lessThan(40000)));
      await expectLater(ags.flush(), throwsStateError);
      asyncFail.failOnWrite = false;
      await ags.close();
      expect(asyncFail.closeCount, 1);

      final closeFail = _FailingDownstreamSink()..failOnClose = true;
      final cs = DeflaterSink(closeFail);
      expect(cs.close, throwsA(isA<StateError>()));
      cs.close();
      expect(closeFail.closeCount, 1);

      final asyncCloseFail = _FailingAsyncDownstream()..failOnClose = true;
      final acs = AsyncDeflaterSink(asyncCloseFail);
      final f1 = acs.close();
      final f2 = acs.close();
      expect(identical(f1, f2), isTrue);
      await expectLater(f1, throwsA(isA<StateError>()));
      expect(asyncCloseFail.closeCount, 1);

      final switchSink = _SwitchFailSink();
      final gs = GzipSink(switchSink, level: 0);
      gs.write(_bufOf(List<int>.filled(30000, 5)), 30000);
      gs.flush();
      switchSink.fail = true;
      expect(gs.close, throwsA(isA<StateError>()));
      expect(switchSink.closeCount, 1);
      expect(gs.isClosed, isTrue);
    });

    test('.use() closes compression sinks and buffered sources correctly',
        () async {
      final outSync = Buffer();
      final Sink outSyncTyped = outSync;
      (outSyncTyped.gzip()).buffer().use((b) {
        b.writeString('scoped gzip payload');
      });
      expect(_decodeGzSync(outSync.readByteArray()),
          utf8.encode('scoped gzip payload'));

      final outAsync = Buffer();
      final gzAsync = outAsync.asAsyncSink().gzip();
      await gzAsync.use((s) async {
        final b = s.buffer();
        await b.writeString('scoped async gzip');
        await b.close();
      });
      expect(await _decodeGzAsync(outAsync.readByteArray()),
          utf8.encode('scoped async gzip'));

      final gzBytes =
          _compressSync(utf8.encode('use source'), (s) => GzipSink(s));
      final tracking = _CloseTrackingSyncSource(gzBytes);
      final Source gzRawSource = tracking;
      final gzSrc = gzRawSource.gzip(); // Source.gzip() extension
      final plain = gzSrc.use((s) => _readAllSync(s));
      expect(plain, utf8.encode('use source'));
      expect(tracking.closeCount, 1);
      expect(() => gzSrc.read(Buffer(), 1), throwsStateError);

      // Source.inflate() and Sink.deflate() extension roundtrip with typed refs.
      final plainPayload = utf8.encode('deflate extension roundtrip');
      final rawSink = Buffer();
      final Sink sinkTyped = rawSink;
      sinkTyped.deflate().use((s) {
        final b = s.buffer();
        b.writeBytes(Uint8List.fromList(plainPayload));
        b.close();
      });
      final rawSrc = Buffer()..writeBytes(rawSink.readByteArray());
      final Source srcTyped = rawSrc;
      final InflaterSource infExt = srcTyped.inflate();
      expect(_readAllSync(infExt), plainPayload);
    });
  });
}

final class _CountingRawSource implements Source {
  _CountingRawSource(List<int> bytes, {required this.chunkSize})
      : _bytes = Uint8List.fromList(bytes);

  final Uint8List _bytes;
  final int chunkSize;
  var _pos = 0;

  @override
  int read(Buffer sink, int byteCount) {
    if (_pos >= _bytes.length) return -1;
    var n = byteCount < chunkSize ? byteCount : chunkSize;
    final rem = _bytes.length - _pos;
    if (n > rem) n = rem;
    sink.writeBytes(Uint8List.sublistView(_bytes, _pos, _pos + n));
    _pos += n;
    return n;
  }

  @override
  void close() {}
}

final class _CountingAsyncRawSource implements AsyncSource {
  _CountingAsyncRawSource(List<int> bytes, {required this.chunkSize})
      : _bytes = Uint8List.fromList(bytes);

  final Uint8List _bytes;
  final int chunkSize;
  var _pos = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_pos >= _bytes.length) return -1;
    var n = byteCount < chunkSize ? byteCount : chunkSize;
    final rem = _bytes.length - _pos;
    if (n > rem) n = rem;
    sink.writeBytes(Uint8List.sublistView(_bytes, _pos, _pos + n));
    _pos += n;
    return n;
  }

  @override
  Future<void> close() async {}
}
