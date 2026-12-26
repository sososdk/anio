import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

int _crcRef(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (0xEDB88320 ^ (crc >>> 1)) : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Buffer _buf(List<int> b) =>
    Buffer()..writeBytes(b is Uint8List ? b : Uint8List.fromList(b));

Uint8List _compressZlib(List<int> plain, {int level = 0}) {
  final out = Buffer();
  DeflaterSink(out, level: level)
    ..write(_buf(plain), plain.length)
    ..close();
  return out.readByteArray();
}

Uint8List _readAllSync(Source s) {
  final b = BytesBuilder();
  final tmp = Buffer();
  while (true) {
    final n = s.read(tmp, 64);
    if (n == -1) break;
    b.add(tmp.readByteArray());
  }
  return b.takeBytes();
}

Future<Uint8List> _readAllAsync(AsyncSource s) async {
  final b = BytesBuilder();
  final tmp = Buffer();
  while (true) {
    final n = await s.read(tmp, 64);
    if (n == -1) break;
    b.add(tmp.readByteArray());
  }
  return b.takeBytes();
}

/// Raw (non-buffered) sync source returning at most [chunkSize] bytes per read.
final class _RawSync implements Source {
  _RawSync(List<int> bytes, {this.chunkSize = 8192})
      : _b = Uint8List.fromList(bytes);
  final Uint8List _b;
  final int chunkSize;
  int _pos = 0;
  int remainingUpstreamBytes() => _b.length - _pos;

  @override
  int read(Buffer sink, int byteCount) {
    if (_pos >= _b.length) return -1;
    var n = byteCount < chunkSize ? byteCount : chunkSize;
    final rem = _b.length - _pos;
    if (n > rem) n = rem;
    sink.writeBytes(Uint8List.sublistView(_b, _pos, _pos + n));
    _pos += n;
    return n;
  }

  @override
  void close() {}
}

final class _RawAsync implements AsyncSource {
  _RawAsync(List<int> bytes, {this.chunkSize = 8192})
      : _b = Uint8List.fromList(bytes);
  final Uint8List _b;
  final int chunkSize;
  int _pos = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_pos >= _b.length) return -1;
    var n = byteCount < chunkSize ? byteCount : chunkSize;
    final rem = _b.length - _pos;
    if (n > rem) n = rem;
    sink.writeBytes(Uint8List.sublistView(_b, _pos, _pos + n));
    _pos += n;
    return n;
  }

  @override
  Future<void> close() async {}
}

final class _FlushFailSink implements Sink {
  bool failOnFlush = false;
  bool failOnWrite = false;
  int closeCount = 0;
  int flushCount = 0;

  @override
  void write(Buffer source, int byteCount) {
    if (failOnWrite) throw StateError('write failed');
    source.skip(byteCount);
  }

  @override
  void flush() {
    flushCount++;
    if (failOnFlush) throw StateError('flush failed');
  }

  @override
  void close() {
    closeCount++;
  }
}

void main() {
  group('H1 regression: zlib mode takeRemainingCompressed never loses tail',
      () {
    test(
        'sync exact 8192-byte frame + small tail via raw Source (review repro)',
        () {
      // DeflaterSink(level:0) on 8185 bytes:
      // 2 header + (5 stored header + 8185 data) + 4 Adler = 8196 total frame.
      // Compute exact deflate boundary dynamically: find frame length via raw mode:
      final rawBody = () {
        final o = Buffer();
        DeflaterSink(o, level: 0, nowrap: true)
          ..write(_buf(List<int>.filled(8185, 0x33)), 8185)
          ..close();
        return o.length;
      }();
      final frameLen = 2 + rawBody + 4;
      final plain = List<int>.filled(8185, 0x33);
      final fullFrame = _compressZlib(plain, level: 0);
      expect(fullFrame.length, frameLen);

      // Tail small (10 bytes): trailer fallback readByte pulls tail into internal
      // buffer; must still be recovered in full.
      final tail = Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
      final raw = _RawSync(<int>[...fullFrame, ...tail], chunkSize: 8192);
      final s =
          InflaterSource(raw); // raw Source -> internal RealBufferedSource
      expect(_readAllSync(s), plain);
      final got = s.takeRemainingCompressed();
      expect(got, tail);
      expect(raw.remainingUpstreamBytes(), 0);
      s.close();

      // Also test frame sized so deflate body + 2 header is exactly 8192:
      // choose plain length so rawBody + 2 == 8192 -> rawBody == 8190 -> stored 5 -> plain 8185 (checked).
      final alignedTail =
          Uint8List.fromList(<int>[for (var i = 0; i < 50; i++) i]);
      final rawAligned =
          _RawSync(<int>[...fullFrame, ...alignedTail], chunkSize: 8192);
      final sAligned = InflaterSource(rawAligned);
      expect(_readAllSync(sAligned), plain);
      final internal = sAligned.takeRemainingCompressed();
      final stillUpstream = _readAllSync(rawAligned);
      expect(<int>[...internal, ...stillUpstream], alignedTail);
      sAligned.close();

      // Large tail (>8192) spanning internal buffer and unread upstream.
      final bigTail =
          Uint8List.fromList(<int>[for (var i = 0; i < 20000; i++) i & 0xFF]);
      final rawBig = _RawSync(<int>[...fullFrame, ...bigTail], chunkSize: 8192);
      final sBig = InflaterSource(rawBig);
      expect(_readAllSync(sBig), plain);
      final combined = <int>[
        ...sBig.takeRemainingCompressed(),
        ..._readAllSync(rawBig),
      ];
      expect(combined, bigTail);
      sBig.close();
    });

    test('async zlib tail via Buffer.asAsyncSource (raw AsyncSource)',
        () async {
      final plain = List<int>.filled(8185, 0x44);
      final frame = _compressZlib(plain, level: 0);
      final tail = Uint8List.fromList(<int>[9, 8, 7, 6, 5]);
      final s = AsyncInflaterSource(
        (Buffer()..writeBytes(Uint8List.fromList(<int>[...frame, ...tail])))
            .asAsyncSource(),
      );
      expect(await _readAllAsync(s), plain);
      expect(s.takeRemainingCompressed(), tail);
      expect(s.takeRemainingCompressed(), isEmpty);
      await s.close();

      // Large tail async via custom raw async source.
      final bigTail =
          Uint8List.fromList(<int>[for (var i = 0; i < 18000; i++) i & 0xFF]);
      final raw2 = _RawAsync(<int>[...frame, ...bigTail], chunkSize: 8192);
      final s2 = AsyncInflaterSource(
        raw2,
      );
      expect(await _readAllAsync(s2), plain);
      expect(
          <int>[...s2.takeRemainingCompressed(), ...await _readAllAsync(raw2)],
          bigTail);
      await s2.close();
    });

    test('caller-supplied shared BufferedSource keeps its own buffer intact',
        () {
      final plain = utf8.encode('shared buffered source');
      final frame = _compressZlib(plain, level: 1);
      final tail = <int>[10, 20, 30, 40];
      final shared =
          _buf(<int>[...frame, ...tail]); // Buffer implements BufferedSource
      final s = InflaterSource(shared);
      expect(_readAllSync(s), plain);
      // Buffer was read directly by driver; leftover already returned via engine
      // takeRemainingInput in backlog, and shared source remaining tail still there:
      final internal = s.takeRemainingCompressed();
      final rest = shared.readByteArray();
      expect(<int>[...internal, ...rest], tail);
      s.close();
    });
  });

  group('L2 regression coverage', () {
    test('flush failure marks sink failed, close still closes downstream', () {
      final sink = _FlushFailSink()..failOnFlush = true;
      final ds = DeflaterSink(sink);
      ds.write(_buf(utf8.encode('data to flush')), 12);
      expect(ds.flush, throwsA(isA<StateError>()));
      expect(ds.isClosed, isFalse);
      expect(() => ds.write(_buf(<int>[1]), 1), throwsStateError);
      expect(() => ds.flush(), throwsStateError);
      sink.failOnFlush = false;
      ds.close();
      ds.close();
      expect(sink.closeCount, 1);
    });

    test('write consumes only requested byteCount prefix of source Buffer', () {
      final out = Buffer();
      final ds = GzipSink(out, level: 6);
      final src = _buf(utf8.encode('ABCDEFGHIJ')); // 10 bytes
      ds.write(src, 4); // write only ABCD
      expect(src.length, 6);
      expect(src[0], utf8.encode('E')[0]);
      ds.write(src, 6);
      expect(src.length, 0);
      ds.close();
      final plain = _readAllSync(GzipSource(_buf(out.readByteArray())));
      expect(utf8.decode(plain), 'ABCDEFGHIJ');
    });

    test(
        'large FEXTRA (20000 bytes) with FHCRC and non-FHCRC across boundaries',
        () async {
      final plain = utf8.encode('big extra body');
      final rawBody = () {
        final o = Buffer();
        DeflaterSink(o, nowrap: true)
          ..write(_buf(plain), plain.length)
          ..close();
        return o.readByteArray();
      }();
      for (final withCrc in <bool>[false, true]) {
        final flags = 0x04 | (withCrc ? 0x02 : 0) | 0x08;
        final xextra = List<int>.generate(20000, (i) => i & 0xFF);
        final h = BytesBuilder()
          ..add(<int>[0x1f, 0x8b, 8, flags, 0, 0, 0, 0, 0, 0xff])
          ..add(<int>[20000 & 0xFF, (20000 >>> 8) & 0xFF])
          ..add(xextra)
          ..add(utf8.encode('n'))
          ..addByte(0);
        final header = h.takeBytes();
        final frame = BytesBuilder()..add(header);
        if (withCrc) {
          final c = _crcRef(header);
          frame.add(<int>[c & 0xFF, (c >>> 8) & 0xFF]);
        }
        frame.add(rawBody);
        final crc = _crcRef(plain);
        frame.add(<int>[
          crc & 0xFF,
          (crc >>> 8) & 0xFF,
          (crc >>> 16) & 0xFF,
          (crc >>> 24) & 0xFF
        ]);
        frame.add(<int>[plain.length & 0xFF, 0, 0, 0]);

        final bytes = frame.takeBytes();
        expect(_readAllSync(GzipSource(_buf(bytes))), plain);
        expect(
            await _readAllAsync(AsyncGzipSource(_buf(bytes).asAsyncSource())),
            plain);
      }
    });
  });
}
