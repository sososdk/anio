part of '../../anio.dart';

int _checkDeflateLevel(int level) {
  if (level < 0 || level > 9) {
    throw RangeError.range(level, 0, 9, 'level');
  }
  return level;
}

final class _Crc32 {
  static final Uint32List _table = _buildTable();
  int _crc = 0xFFFFFFFF;

  int get value => (_crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;

  void addByte(int byte) {
    _crc = (_table[(_crc ^ byte) & 0xFF] ^ (_crc >>> 8)) & 0xFFFFFFFF;
  }

  void add(Uint8List data, [int start = 0, int? end]) {
    final stop = end ?? data.length;
    RangeError.checkValidRange(start, stop, data.length);
    var crc = _crc;
    for (var i = start; i < stop; i++) {
      crc = (_table[(crc ^ data[i]) & 0xFF] ^ (crc >>> 8)) & 0xFFFFFFFF;
    }
    _crc = crc;
  }

  static Uint32List _buildTable() {
    final table = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var value = i;
      for (var bit = 0; bit < 8; bit++) {
        value = (value & 1) != 0 ? (0xEDB88320 ^ (value >>> 1)) : (value >>> 1);
      }
      table[i] = value & 0xFFFFFFFF;
    }
    return table;
  }
}

final class _Adler32 {
  int _s1 = 1;
  int _s2 = 0;

  int get value => ((_s2 & 0xFFFF) << 16 | (_s1 & 0xFFFF)) & 0xFFFFFFFF;

  void add(Uint8List data, [int start = 0, int? end]) {
    final stop = end ?? data.length;
    RangeError.checkValidRange(start, stop, data.length);
    var i = start;
    while (i < stop) {
      final chunkEnd = i + 5552 < stop ? i + 5552 : stop;
      var s1 = _s1;
      var s2 = _s2;
      for (; i < chunkEnd; i++) {
        s1 += data[i];
        s2 += s1;
      }
      _s1 = s1 % 65521;
      _s2 = s2 % 65521;
    }
  }
}

Uint8List _u32LeBytes(int value) => Uint8List.fromList(<int>[
      (value >>> 0) & 0xFF,
      (value >>> 8) & 0xFF,
      (value >>> 16) & 0xFF,
      (value >>> 24) & 0xFF,
    ]);

Uint8List _u32BeBytes(int value) => Uint8List.fromList(<int>[
      (value >>> 24) & 0xFF,
      (value >>> 16) & 0xFF,
      (value >>> 8) & 0xFF,
      (value >>> 0) & 0xFF,
    ]);

int _readLe32(List<int> bytes, int offset) =>
    bytes[offset] +
    bytes[offset + 1] * 0x100 +
    bytes[offset + 2] * 0x10000 +
    bytes[offset + 3] * 0x1000000;

int _readBe32(List<int> bytes, int offset) =>
    bytes[offset] * 0x1000000 +
    bytes[offset + 1] * 0x10000 +
    bytes[offset + 2] * 0x100 +
    bytes[offset + 3];

Uint8List _zlibHeaderBytes(int level) {
  final flevel = level <= 1 ? 0 : (level <= 5 ? 1 : (level == 6 ? 2 : 3));
  const cmf = 0x78;
  var flg = flevel << 6;
  flg |= (31 - (((cmf << 8) | flg) % 31)) % 31;
  return Uint8List.fromList(<int>[cmf, flg]);
}

void _validateZlibHeader(int cmf, int flg) {
  if ((cmf & 0x0F) != 8) {
    throw IOException('Unsupported zlib compression method: ${cmf & 0x0F}');
  }
  if ((cmf >>> 4) > 7) {
    throw IOException('Invalid zlib window size info: ${cmf >>> 4}');
  }
  if (((cmf << 8) | flg) % 31 != 0) {
    throw IOException('Invalid zlib header check bits');
  }
  if ((flg & 0x20) != 0) {
    throw IOException('zlib preset dictionaries (FDICT) are not supported');
  }
}

/// Internal raw-DEFLATE compressor driver shared by Deflate and Gzip sinks.
final class _DeflateCompressorDriver {
  _DeflateCompressorDriver(this.level) : engine = DartDeflateEngine(level);

  final int level;
  final DartDeflateEngine engine;

  Uint8List feedAndDrain(Uint8List input) {
    engine.addInput(input, 0, input.length);
    return _drainPump();
  }

  Uint8List finishAndDrain() {
    engine.finishInput();
    final bytes = _drainPump();
    if (!engine.isFinished) {
      throw StateError('deflater did not finish');
    }
    return bytes;
  }

  Uint8List syncFlushBytes() => engine.syncFlush();

  Uint8List _drainPump() {
    final builder = BytesBuilder(copy: false);
    while (true) {
      final produced = engine.pump();
      if (produced == null) break;
      if (produced.isNotEmpty) builder.add(produced);
    }
    return builder.takeBytes();
  }

  void dispose() {
    engine.close();
  }
}

/// Shared state and trailer helpers for raw/zlib/Gzip inflater wrappers.
abstract class _InflateDriverBase {
  final DartInflateEngine engine = DartInflateEngine();
  final Buffer backlog = Buffer();
  final Buffer out = Buffer();
  bool inputFinished = false;
  bool engineFinished = false;
  bool failed = false;

  void completeEngine() {
    if (engineFinished) return;
    engineFinished = true;
    final remaining = engine.takeRemainingInput();
    if (remaining.isNotEmpty) backlog.writeBytes(remaining);
  }

  Uint8List? pumpGuarded() {
    try {
      return engine.pump();
    } on FormatException catch (e) {
      failed = true;
      if (inputFinished) {
        throw EOFException('Unexpected end of deflate stream: ${e.message}');
      }
      throw IOException('Invalid deflate stream: ${e.message}');
    }
  }

  void handleProduced(
    Uint8List? produced,
    void Function(Uint8List) onPlaintext,
  ) {
    if (produced != null && produced.isNotEmpty) {
      out.writeBytes(produced);
      onPlaintext(produced);
    }
  }

  void feedBytes(Uint8List bytes) {
    try {
      engine.addInput(bytes, 0, bytes.length);
    } catch (e, st) {
      failed = true;
      Error.throwWithStackTrace(e, st);
    }
  }

  int backlogByteOr(int Function() fallback) =>
      backlog.isNotEmpty ? backlog.readByte() & 0xFF : fallback();
}

final class _SyncInflateDriver extends _InflateDriverBase {
  void step(BufferedSource upstream, void Function(Uint8List) onPlaintext) {
    if (engineFinished || failed) return;
    final produced = pumpGuarded();
    handleProduced(produced, onPlaintext);
    if (engine.isFinished) {
      completeEngine();
      return;
    }
    if (produced != null) return;

    if (!inputFinished) {
      final scratch = Buffer();
      final n = upstream.read(scratch, 8192);
      if (n == -1) {
        inputFinished = true;
        engine.finishInput();
      } else if (n == 0) {
        failed = true;
        throw StateError('Source returned 0 bytes');
      } else {
        feedBytes(scratch.readByteArray());
      }
      return;
    }
    failed = true;
    throw StateError('inflate engine stalled');
  }

  int readTrailerByte(BufferedSource upstream) =>
      backlogByteOr(() => upstream.readByte() & 0xFF);
}

final class _AsyncInflateDriver extends _InflateDriverBase {
  Future<void> step(
    AsyncBufferedSource upstream,
    void Function(Uint8List) onPlaintext,
  ) async {
    if (engineFinished || failed) return;
    final produced = pumpGuarded();
    handleProduced(produced, onPlaintext);
    if (engine.isFinished) {
      completeEngine();
      return;
    }
    if (produced != null) return;

    if (!inputFinished) {
      final scratch = Buffer();
      final n = await upstream.read(scratch, 8192);
      if (n == -1) {
        inputFinished = true;
        engine.finishInput();
      } else if (n == 0) {
        failed = true;
        throw StateError('Source returned 0 bytes');
      } else {
        feedBytes(scratch.readByteArray());
      }
      return;
    }
    failed = true;
    throw StateError('inflate engine stalled');
  }

  Future<int> readTrailerByte(AsyncBufferedSource upstream) async =>
      backlog.isNotEmpty
          ? backlog.readByte() & 0xFF
          : (await upstream.readByte()) & 0xFF;
}

int _readByteSync(BufferedSource upstream) => upstream.readByte() & 0xFF;

Future<int> _readByteAsync(AsyncBufferedSource upstream) async =>
    (await upstream.readByte()) & 0xFF;
