import 'dart:convert';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

Buffer _bufOf(List<int> b) =>
    Buffer()..writeBytes(b is Uint8List ? b : Uint8List.fromList(b));

Uint8List _readAllSync(Source s, {List<int>? sizes}) {
  final b = BytesBuilder();
  final tmp = Buffer();
  final chunks = sizes ?? const <int>[4096];
  var i = 0;
  while (true) {
    final n = s.read(tmp, chunks[i++ % chunks.length]);
    if (n == -1) break;
    b.add(tmp.readByteArray());
  }
  expect(s.read(Buffer(), 32), -1);
  return b.takeBytes();
}

Future<Uint8List> _readAllAsync(AsyncSource s, {List<int>? sizes}) async {
  final b = BytesBuilder();
  final tmp = Buffer();
  final chunks = sizes ?? const <int>[4096];
  var i = 0;
  while (true) {
    final n = await s.read(tmp, chunks[i++ % chunks.length]);
    if (n == -1) break;
    b.add(tmp.readByteArray());
  }
  expect(await s.read(Buffer(), 32), -1);
  return b.takeBytes();
}

Uint8List _encryptSync(List<int> plain, CipherEngine Function() factory,
    {List<int> chunkSizes = const <int>[8192]}) {
  final out = Buffer();
  final sink = CipherSink(out, factory());
  var off = 0;
  var i = 0;
  while (off < plain.length) {
    final req = chunkSizes[i++ % chunkSizes.length];
    final n = req < plain.length - off ? req : plain.length - off;
    sink.write(_bufOf(plain.sublist(off, off + n)), n);
    off += n;
  }
  sink.close();
  return out.readByteArray();
}

Future<Uint8List> _encryptAsync(
    List<int> plain, CipherEngine Function() factory,
    {List<int> chunkSizes = const <int>[8192]}) async {
  final out = Buffer();
  final sink = AsyncCipherSink(out.asAsyncSink(), factory());
  var off = 0;
  var i = 0;
  while (off < plain.length) {
    final req = chunkSizes[i++ % chunkSizes.length];
    final n = req < plain.length - off ? req : plain.length - off;
    await sink.write(_bufOf(plain.sublist(off, off + n)), n);
    off += n;
  }
  await sink.close();
  return out.readByteArray();
}

final class _RecordingEngine implements CipherEngine {
  _RecordingEngine(this.inner);

  final CipherEngine inner;
  int finishCalls = 0;
  int disposeCalls = 0;
  int updateCalls = 0;

  @override
  Uint8List update(Uint8List input, [int offset = 0, int? length]) {
    updateCalls++;
    return inner.update(input, offset, length);
  }

  @override
  Uint8List finish() {
    finishCalls++;
    return inner.finish();
  }

  @override
  void dispose() {
    disposeCalls++;
    inner.dispose();
  }
}

final class _FailWriteSink implements Sink {
  bool fail = true;
  int closeCount = 0;

  @override
  void write(Buffer source, int byteCount) {
    if (fail) throw StateError('downstream write failed');
    source.skip(byteCount);
  }

  @override
  void flush() {}

  @override
  void close() {
    closeCount++;
  }
}

final class _CloseFailSource implements Source {
  _CloseFailSource(this._inner);
  final Source _inner;

  @override
  int read(Buffer sink, int byteCount) => _inner.read(sink, byteCount);

  @override
  void close() {
    throw StateError('upstream close failed');
  }
}

final class _ZeroReadSource implements Source {
  @override
  int read(Buffer sink, int byteCount) => 0;
  @override
  void close() {}
}

void main() {
  final aesKey = List<int>.generate(16, (i) => (i * 3) & 0xFF);

  Map<String, CipherEngine Function(bool)> factories() =>
      <String, CipherEngine Function(bool)>{
        'aesCtr': (enc) => CipherEngines.aesCtr(
            key: aesKey,
            nonce: List<int>.generate(16, (i) => i),
            forEncryption: enc),
        'aesCbcPkcs7': (enc) => CipherEngines.aesCbcPkcs7(
            key: aesKey,
            iv: List<int>.generate(16, (i) => 15 - i),
            forEncryption: enc),
        'chacha20': (enc) => CipherEngines.chacha20(
            key: List<int>.generate(32, (i) => i),
            nonce: List<int>.generate(12, (i) => i * 2),
            forEncryption: enc),
        'aesGcm': (enc) => CipherEngines.aesGcm(
            key: aesKey,
            nonce: List<int>.filled(12, 7),
            aad: <int>[9, 8, 7],
            forEncryption: enc),
      };

  test('sync/async cross roundtrips for all 4 engines across sizes and chunks',
      () async {
    final rng = Random(1234);
    final plainSamples = <List<int>>[
      <int>[],
      <int>[42],
      Uint8List.fromList(List<int>.generate(15, (i) => i)),
      Uint8List.fromList(List<int>.generate(16, (i) => i)),
      Uint8List.fromList(List<int>.generate(17, (i) => i)),
      Uint8List.fromList(
          <int>[for (var i = 0; i < 20003; i++) rng.nextInt(256)]),
    ];

    for (final entry in factories().entries) {
      for (final plain in plainSamples) {
        final ctSync = _encryptSync(plain, () => entry.value(true),
            chunkSizes: <int>[1, 13, 8191, 64]);
        final ctAsync = await _encryptAsync(plain, () => entry.value(true),
            chunkSizes: <int>[3, 1025]);
        expect(ctSync, ctAsync, reason: '${entry.key} deterministic ct');

        // Sync decrypt sync and async.
        final decSync = CipherSource(_bufOf(ctSync), entry.value(false));
        expect(_readAllSync(decSync, sizes: <int>[1, 7, 64, 4096]), plain,
            reason: entry.key);
        final decAsyncOfSync = AsyncCipherSource(
            BufferAsyncSource(_bufOf(ctSync)), entry.value(false));
        expect(
            await _readAllAsync(decAsyncOfSync, sizes: <int>[5, 4096]), plain);

        // Async encrypt decrypt via sync source too (stream already completed).
        final decSyncOfAsync =
            CipherSource(_bufOf(ctAsync), entry.value(false));
        expect(_readAllSync(decSyncOfAsync), plain);
      }
    }
  });

  test(
      'GCM tampered tag on stream throws CipherException before -1 and poisons source',
      () {
    final plain = List<int>.filled(5000, 0x55);
    final ct = _encryptSync(
        plain,
        () => CipherEngines.aesGcm(
            key: aesKey, nonce: List<int>.filled(12, 3), forEncryption: true));
    ct[ct.length - 1] ^= 0x01; // corrupt tag last byte
    final s = CipherSource(
        _bufOf(ct),
        CipherEngines.aesGcm(
            key: aesKey, nonce: List<int>.filled(12, 3), forEncryption: false));
    try {
      _readAllSync(s, sizes: <int>[13, 4096]);
      fail('expected tag failure');
    } on CipherException catch (e) {
      expect(e, isA<IOException>());
    }
    expect(() => s.read(Buffer(), 0), throwsStateError);
    expect(() => s.read(Buffer(), 100), throwsStateError);
    s.close();
  });

  test(
      'early close on decrypting GCM source skips tag verification and disposes engine',
      () {
    final plain = List<int>.filled(100, 1);
    final ct = _encryptSync(
        plain,
        () => CipherEngines.aesGcm(
            key: aesKey, nonce: List<int>.filled(12, 4), forEncryption: true));
    ct[ct.length - 1] ^= 0xFF; // invalid tag
    final tracker = _RecordingEngine(CipherEngines.aesGcm(
        key: aesKey, nonce: List<int>.filled(12, 4), forEncryption: false));
    final trackingSrc = _TrackCloseSyncSource(_bufOf(ct));
    final s = CipherSource(trackingSrc, tracker);
    expect(s.engine, same(tracker));
    expect(s.read(Buffer(), 32), greaterThan(0));
    s.close();
    s.close();
    expect(s.isClosed, isTrue);
    expect(tracker.finishCalls, 0);
    expect(tracker.disposeCalls, 1);
    expect(trackingSrc.closeCount, 1);
    expect(() => s.read(Buffer(), 1), throwsStateError);
  });

  test('Source.close still disposes engine when upstream close throws', () {
    final engine = _RecordingEngine(CipherEngines.aesCtr(
        key: aesKey, nonce: List<int>.filled(16, 0), forEncryption: true));
    final s = CipherSource(_CloseFailSource(_bufOf(<int>[1, 2, 3])), engine);
    expect(s.close, throwsA(isA<StateError>()));
    expect(engine.disposeCalls, 1);
    s.close();
    expect(engine.disposeCalls,
        1); // CloseGuard beginClose makes close idempotent (no retry of close body)
  });

  test(
      'zero byte read does not pull upstream; zero from upstream poisons source',
      () {
    var pulls = 0;
    final src = _CountingSyncSource(<int>[1, 2, 3], onRead: () => pulls++);
    final s = CipherSource(
        src,
        CipherEngines.aesCtr(
            key: aesKey, nonce: List<int>.filled(16, 0), forEncryption: false));
    expect(s.read(Buffer(), 0), 0);
    expect(pulls, 0);
    expect(s.read(Buffer(), 5), greaterThan(0));
    s.close();

    final bad = CipherSource(
        _ZeroReadSource(),
        CipherEngines.aesCtr(
            key: aesKey, nonce: List<int>.filled(16, 0), forEncryption: false));
    expect(() => bad.read(Buffer(), 10), throwsStateError);
    expect(() => bad.read(Buffer(), 0), throwsStateError);
  });

  test('CipherSink flush does not emit tag/pad; close emits remainder',
      () async {
    // GCM 20-byte input: ciphertext before close lacks full final block + tag.
    final out = Buffer();
    final sink = CipherSink(
        out,
        CipherEngines.aesGcm(
            key: aesKey, nonce: List<int>.filled(12, 8), forEncryption: true));
    final payload = List<int>.generate(20, (i) => i);
    sink.write(_bufOf(payload), payload.length);
    sink.flush();
    final lenAfterFlush = out.length;
    sink.close();
    final full = out.readByteArray();
    expect(full.length,
        payload.length + 16); // GCM total overhead is exactly 16 tag bytes
    expect(lenAfterFlush, lessThan(full.length));

    // Async variant for CBC: close emits final padding block(s) even if flush was called.
    final outAsync = Buffer();
    final asyncSink = AsyncCipherSink(
        outAsync.asAsyncSink(),
        CipherEngines.aesCbcPkcs7(
            key: aesKey, iv: List<int>.filled(16, 2), forEncryption: true));
    await asyncSink.write(_bufOf(payload), payload.length);
    await asyncSink.flush();
    final beforeClose = outAsync.length;
    await asyncSink.close();
    expect(outAsync.length, greaterThan(beforeClose));
  });

  test(
      'sink downstream write failure consumes no failed chunk and close skips finish/disposes engine',
      () {
    final failSink = _FailWriteSink();
    final inner = CipherEngines.aesCtr(
        key: aesKey, nonce: List<int>.filled(16, 0), forEncryption: true);
    final rec = _RecordingEngine(inner);
    final sink = CipherSink(failSink, rec);
    final src = _bufOf(List<int>.filled(
        40000, 9)); // CTR output len == input len -> immediate downstream write
    expect(() => sink.write(src, src.length), throwsA(isA<StateError>()));
    expect(src.length, 40000); // failed chunk not consumed
    expect(() => sink.write(Buffer(), 1), throwsStateError);
    expect(() => sink.flush(), throwsStateError);
    failSink.fail = false;
    sink.close();
    sink.close();
    expect(rec.finishCalls, 0); // failed sink skips finish
    expect(rec.disposeCalls, 1);
    expect(failSink.closeCount, 1);
  });

  test('extensions and .use() roundtrip file/stream style for GCM and CBC',
      () async {
    final plain = utf8.encode('use and extension cipher roundtrip' * 20);
    for (final isGcm in <bool>[true, false]) {
      CipherEngine makeEngine(bool enc) => isGcm
          ? CipherEngines.aesGcm(
              key: aesKey, nonce: List<int>.filled(12, 5), forEncryption: enc)
          : CipherEngines.aesCbcPkcs7(
              key: aesKey, iv: List<int>.filled(16, 6), forEncryption: enc);

      final out = Buffer();
      final Sink rawOut = out;
      final cs =
          rawOut.cipherSink(makeEngine(true)); // Sink.cipherSink extension
      expect(cs, isA<CipherSink>());
      expect(cs.engine, isA<CipherEngine>());
      cs.buffer().use((b) {
        b.writeBytes(Uint8List.fromList(plain));
      }); // closes buffered -> closes cs -> finish + tag

      final decSourceRaw = _bufOf(out.readByteArray());
      final Source srcTyped = decSourceRaw;
      final cipherSrc =
          srcTyped.cipherSource(makeEngine(false)); // Source.cipherSource
      expect(cipherSrc, isA<CipherSource>());
      final recovered = cipherSrc.buffer().use((s) => s.readString());
      expect(recovered, utf8.decode(plain));

      // Async extensions roundtrip:
      final outAsync = Buffer();
      final asyncCs = outAsync.asAsyncSink().cipherSink(makeEngine(true));
      expect(asyncCs, isA<AsyncCipherSink>());
      await asyncCs.buffer().use((b) async {
        await b.writeString(utf8.decode(plain));
      });
      final asyncCsSrc =
          outAsync.asAsyncSource().cipherSource(makeEngine(false));
      expect(asyncCsSrc, isA<AsyncCipherSource>());
      expect(await asyncCsSrc.buffer().use((s) => s.readString()),
          utf8.decode(plain));
    }
  });

  group('CipherSink close-time decryption finish failures', () {
    // Returns ciphertext whose final block/tag fails verification.
    List<int> badGcmCiphertext(int plainLength) {
      final plain = List<int>.generate(plainLength, (i) => i * 3 & 0xFF);
      final ct = _encryptSync(
          plain,
          () => CipherEngines.aesGcm(
              key: aesKey,
              nonce: List<int>.filled(12, 21),
              forEncryption: true));
      ct[ct.length - 1] ^= 0x01;
      return ct;
    }

    List<int> badCbcPaddingCiphertext() {
      // Encrypt exactly 16 bytes -> 32-byte ct (P2 is a full 0x10 block).
      // Flipping C0[15] changes decrypted P2's last byte from 16 to 17.
      final ct = _encryptSync(
          List<int>.filled(16, 0x42),
          () => CipherEngines.aesCbcPkcs7(
              key: aesKey, iv: List<int>.filled(16, 9), forEncryption: true));
      ct[15] ^= 0x01;
      return ct;
    }

    CipherEngine makeGcmDec() => CipherEngines.aesGcm(
        key: aesKey, nonce: List<int>.filled(12, 21), forEncryption: false);
    CipherEngine makeCbcDec() => CipherEngines.aesCbcPkcs7(
        key: aesKey, iv: List<int>.filled(16, 9), forEncryption: false);

    final cases =
        <String, (List<int> Function(), CipherEngine Function(), int)>{
      'GCM bad tag (no tail plaintext leaked)': (
        () => badGcmCiphertext(12), // 28 bytes: update emits 0 bytes.
        makeGcmDec,
        0,
      ),
      'CBC invalid padding (tail block withheld)': (
        badCbcPaddingCiphertext,
        makeCbcDec,
        16, // P1 emitted by update; P2 withheld by finish.
      ),
      'CBC non-multiple length': (
        () => List<int>.generate(20, (i) => i),
        makeCbcDec,
        0,
      ),
    };

    for (final entry in cases.entries) {
      test('sync: ${entry.key}', () {
        final ct = entry.value.$1();
        final raw = _TrackingSink();
        final rec = _RecordingEngine(entry.value.$2());
        final expectedPriorBytes = entry.value.$3;
        final sink = CipherSink(raw, rec);
        sink.write(_bufOf(ct), ct.length);
        expect(() => sink.close(), throwsA(isA<CipherException>()));
        expect(raw.closeCount, 1);
        expect(rec.finishCalls, 1);
        expect(rec.disposeCalls, 1);
        expect(raw.bytes.length, expectedPriorBytes);
        // Idempotent close does not rerun side effects or throw again.
        sink.close();
        expect(raw.closeCount, 1);
        expect(rec.disposeCalls, 1);
      });

      test('async: ${entry.key}', () async {
        final ct = entry.value.$1();
        final raw = _TrackingAsyncSink();
        final rec = _RecordingEngine(entry.value.$2());
        final expectedPriorBytes = entry.value.$3;
        final sink = AsyncCipherSink(raw, rec);
        await sink.write(_bufOf(ct), ct.length);
        final f1 = sink.close();
        final f2 = sink.close();
        expect(identical(f1, f2), isTrue);
        await expectLater(f1, throwsA(isA<CipherException>()));
        await expectLater(sink.close(), throwsA(isA<CipherException>()));
        expect(raw.closeCount, 1);
        expect(rec.finishCalls, 1);
        expect(rec.disposeCalls, 1);
        expect(raw.bytes.length, expectedPriorBytes);
      });
    }
  });

  test(
      'AsyncCipherSink downstream write failure poisons write/flush and close skips finish',
      () async {
    final raw = _TrackingAsyncSink()..failWrite = true;
    final rec = _RecordingEngine(CipherEngines.aesCtr(
        key: aesKey, nonce: List<int>.filled(16, 0), forEncryption: true));
    final sink = AsyncCipherSink(raw, rec);
    // 40000 bytes exceeds the 8192-byte internal segment so update output is
    // emitted downstream during write rather than staying buffered.
    final src = _bufOf(List<int>.filled(40000, 7));
    await expectLater(sink.write(src, src.length), throwsStateError);
    expect(src.length, 40000); // failed chunk not consumed

    raw.failWrite = false;
    await expectLater(sink.write(_bufOf(<int>[1]), 1), throwsStateError);
    await expectLater(sink.flush(), throwsStateError);
    await sink.close();
    expect(rec.finishCalls, 0);
    expect(rec.disposeCalls, 1);
    expect(raw.closeCount, 1);
  });

  test('AsyncCipherSink flush failure poisons subsequent write and flush',
      () async {
    final raw = _TrackingAsyncSink()..failFlush = true;
    final sink = AsyncCipherSink(
        raw,
        CipherEngines.aesCtr(
            key: aesKey, nonce: List<int>.filled(16, 1), forEncryption: true));
    await expectLater(sink.flush(), throwsStateError);
    raw.failFlush = false;
    await expectLater(sink.flush(), throwsStateError);
    await expectLater(sink.write(_bufOf(<int>[1]), 1), throwsStateError);
    await sink.close();
    expect(raw.closeCount, 1);
  });

  test('AsyncCipherSource failure states and closeOnce failure caching',
      () async {
    // Upstream read error poisons source.
    final failReadUpstream = _FailReadAsyncSource();
    final s1 = AsyncCipherSource(
        failReadUpstream,
        CipherEngines.aesCtr(
            key: aesKey, nonce: List<int>.filled(16, 0), forEncryption: false));
    await expectLater(s1.read(Buffer(), 16), throwsStateError);
    await expectLater(s1.read(Buffer(), 0), throwsStateError);
    await s1.close();

    // GCM finish tag failure poisons source after CipherException.
    final tampered = _encryptSync(
        List<int>.filled(20, 3),
        () => CipherEngines.aesGcm(
            key: aesKey, nonce: List<int>.filled(12, 22), forEncryption: true));
    tampered[tampered.length - 1] ^= 0x80;
    final s2 = AsyncCipherSource(
        BufferAsyncSource(_bufOf(tampered)),
        CipherEngines.aesGcm(
            key: aesKey,
            nonce: List<int>.filled(12, 22),
            forEncryption: false));
    await expectLater(() async {
      final tmp = Buffer();
      while (await s2.read(tmp, 64) != -1) {
        tmp.clear();
      }
    }(), throwsA(isA<CipherException>()));
    await expectLater(s2.read(Buffer(), 1), throwsStateError);
    await s2.close();

    // Upstream close failure is cached in closeOnce and dispose runs once.
    final closeFailUpstream = _CloseFailAsyncSource();
    final rec = _RecordingEngine(CipherEngines.aesCtr(
        key: aesKey, nonce: List<int>.filled(16, 0), forEncryption: false));
    final s3 = AsyncCipherSource(closeFailUpstream, rec);
    final f1 = s3.close();
    final f2 = s3.close();
    expect(identical(f1, f2), isTrue);
    await expectLater(f1, throwsStateError);
    await expectLater(s3.close(), throwsStateError);
    expect(closeFailUpstream.closeCount, 1);
    expect(rec.disposeCalls, 1);
  });

  test('partial write consumption and RangeError do not poison wrappers',
      () async {
    final out = Buffer();
    final sink = CipherSink(
        out,
        CipherEngines.aesCtr(
            key: aesKey, nonce: List<int>.filled(16, 2), forEncryption: true));
    final src = _bufOf(List<int>.generate(25, (i) => i));
    expect(() => sink.write(src, -1), throwsRangeError);
    expect(() => sink.write(src, 26), throwsRangeError);
    expect(src.length, 25);
    sink.write(src, 10); // consumes only first 10 bytes
    expect(src.length, 15);
    expect(src.copy().readByteArray(), List<int>.generate(15, (i) => i + 10));
    sink.write(src, 15);
    sink.close();
    expect(out.length, 25); // CTR preserves length

    final enc32 = _encryptSync(
        List<int>.generate(32, (i) => i),
        () => CipherEngines.aesCtr(
            key: aesKey, nonce: List<int>.filled(16, 2), forEncryption: true));
    final cipherSrc = CipherSource(
        _bufOf(enc32),
        CipherEngines.aesCtr(
            key: aesKey, nonce: List<int>.filled(16, 2), forEncryption: false));
    expect(() => cipherSrc.read(Buffer(), -5), throwsRangeError);
    final sinkBuf = Buffer();
    expect(cipherSrc.read(sinkBuf, 5), 5);
    expect(sinkBuf.readByteArray(), <int>[0, 1, 2, 3, 4]);
    cipherSrc.close();

    final asyncOut = Buffer();
    final asyncSink = AsyncCipherSink(
        asyncOut.asAsyncSink(),
        CipherEngines.aesCtr(
            key: aesKey, nonce: List<int>.filled(16, 2), forEncryption: true));
    final asrc = _bufOf(List<int>.generate(30, (i) => i));
    await expectLater(asyncSink.write(asrc, 31), throwsRangeError);
    await asyncSink.write(asrc, 12);
    expect(asrc.length, 18);
    await asyncSink.write(asrc, 18);
    await asyncSink.close();
    expect(asyncOut.length, 30);
  });
}

final class _TrackCloseSyncSource implements Source {
  _TrackCloseSyncSource(this._inner);
  final Source _inner;
  int closeCount = 0;
  @override
  int read(Buffer sink, int byteCount) => _inner.read(sink, byteCount);
  @override
  void close() {
    closeCount++;
  }
}

final class _CountingSyncSource implements Source {
  _CountingSyncSource(this.bytes, {required this.onRead});
  final List<int> bytes;
  final void Function() onRead;
  var _pos = 0;
  @override
  int read(Buffer sink, int byteCount) {
    onRead();
    if (_pos >= bytes.length) return -1;
    sink.writeByte(bytes[_pos++]);
    return 1;
  }

  @override
  void close() {}
}

final class _TrackingSink implements Sink {
  final BytesBuilder bytes = BytesBuilder();
  int closeCount = 0;

  @override
  void write(Buffer source, int byteCount) {
    bytes.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  void flush() {}

  @override
  void close() {
    closeCount++;
  }
}

final class _TrackingAsyncSink implements AsyncSink {
  final BytesBuilder bytes = BytesBuilder();
  bool failWrite = false;
  bool failFlush = false;
  int closeCount = 0;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (failWrite) throw StateError('async downstream write failed');
    bytes.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  Future<void> flush() async {
    if (failFlush) throw StateError('async downstream flush failed');
  }

  @override
  Future<void> close() async {
    closeCount++;
  }
}

final class _FailReadAsyncSource implements AsyncSource {
  int closeCount = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    throw StateError('upstream read failed');
  }

  @override
  Future<void> close() async {
    closeCount++;
  }
}

final class _CloseFailAsyncSource implements AsyncSource {
  int closeCount = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async => -1;

  @override
  Future<void> close() async {
    closeCount++;
    throw StateError('upstream close failed');
  }
}
