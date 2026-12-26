import 'dart:convert' as convert;
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

ByteString _bs(String text) => ByteString.encodeUtf8(text);

Options _opts(List<String> values) =>
    Options.of([for (final v in values) _bs(v)]);

String _utf8(Uint8List bytes) => convert.utf8.decode(bytes);

void main() {
  group('Options and TypedOptions collections', () {
    test('validation rejects empty and duplicate options', () {
      expect(Options.of(const <ByteString>[]).length, 0);
      expect(() => Options.of([ByteString.empty]), throwsArgumentError);
      expect(() => _opts(['abc', '']), throwsArgumentError);
      expect(() => _opts(['abc', 'abc']), throwsArgumentError);
      expect(() => _opts(['abc', 'abd', 'abc']), throwsArgumentError);
    });

    test('Options defensively copies and is unmodifiable', () {
      final input = <ByteString>[_bs('a'), _bs('b')];
      final options = Options.of(input);
      input[0] = _bs('z');
      input.add(_bs('c'));

      expect(options.length, 2);
      expect(_utf8(options[0].toByteArray()), 'a');
      expect(() => options.length = 1, throwsUnsupportedError);
      expect(() => options[0] = _bs('x'), throwsUnsupportedError);
      expect(() => options.add(_bs('d')), throwsUnsupportedError);
      expect(() => options.clear(), throwsUnsupportedError);
    });

    test('TypedOptions encodes once per value and is unmodifiable', () {
      var encodeCount = 0;
      final values = <String>['alpha', 'beta'];
      final typed = TypedOptions<String>.of(values, (v) {
        encodeCount++;
        return _bs(v.toUpperCase());
      });
      values[0] = 'changed';

      expect(encodeCount, 2);
      expect(typed.length, 2);
      expect(typed[0], 'alpha');
      expect(typed[1], 'beta');
      expect(typed.options.length, 2);
      expect(typed.options[0].utf8(), 'ALPHA');
      expect(() => typed.length = 0, throwsUnsupportedError);
      expect(() => typed[0] = 'x', throwsUnsupportedError);
    });
  });

  group('select matching rules on Buffer', () {
    test('caller order takes precedence over shortest and longest', () {
      final b1 = Buffer()..writeString('abcdefg');
      expect(b1.select(_opts(['abc', 'abcdef'])), 0);
      expect(b1.readString(), 'defg');

      final b2 = Buffer()..writeString('abcdefg');
      expect(b2.select(_opts(['abcdef', 'abc'])), 0);
      expect(b2.readString(), 'g');

      final b3 = Buffer()..writeString('abcdefg');
      expect(b3.select(_opts(['xyz', 'bcdef'])), -1);
      expect(b3.readString(), 'abcdefg');
    });

    test('prefixesAreStripped and scanReturnsPrefix vectors', () {
      final options = _opts(['abcA', 'abc', 'abcB']);
      void check(String input, int expected) {
        final b = Buffer()..writeString(input);
        expect(b.select(options), expected, reason: 'input=$input');
        if (expected == -1) {
          expect(b.readString(), input);
        } else {
          expect(b.length, input.length - options[expected].length);
        }
      }

      check('abc', 1);
      check('abcA', 0);
      check('abcB', 1);
      check('abcC', 1);
      check('ab', -1);

      final scanOpts = _opts(['abcdefg', 'ab']);
      expect((Buffer()..writeString('ab')).select(scanOpts), 1);
      expect((Buffer()..writeString('abcd')).select(scanOpts), 1);
      expect((Buffer()..writeString('abcdefg')).select(scanOpts), 0);
      expect((Buffer()..writeString('abcdefghi')).select(scanOpts), 0);
      expect((Buffer()..writeString('abcdhi')).select(scanOpts), 1);
    });

    test('multiplePrefixesAreStripped caller index cases', () {
      expect(
          (Buffer()..writeString('abcde'))
              .select(_opts(['a', 'ab', 'abc', 'abcd', 'abcde'])),
          0);
      final o2 = _opts(['abc', 'a', 'ab', 'abe', 'abcd', 'abcf']);
      final abcd = Buffer()..writeString('abcd');
      expect(abcd.select(o2), 0); // 'abc' has caller index 0, smaller than 4.
      expect(abcd.readString(), 'd');
      expect((Buffer()..writeString('abx')).select(o2), 1);
      final o3 = _opts(['abc', 'ab', 'a']);
      expect((Buffer()..writeString('abcd')).select(o3), 0);
      expect((Buffer()..writeString('abd')).select(o3), 1);
      expect((Buffer()..writeString('ae')).select(o3), 2);
      final o4 = _opts(['abcd', 'abce', 'abc', 'abcf', 'abcg']);
      expect((Buffer()..writeString('abcx')).select(o4), 2);
      expect((Buffer()..writeString('abcdz')).select(o4), 0);
    });

    test('realistic options list from OkHttp fields', () {
      final options = _opts([
        'dispatcher',
        'proxy',
        'protocols',
        'connectionSpecs',
        'interceptors',
        'networkInterceptors',
        'eventListenerFactory',
        'proxySelector',
        'cookieJar',
        'cache',
        'internalCache',
        'socketFactory',
        'sslSocketFactory',
        'certificateChainCleaner',
        'hostnameVerifier',
        'certificatePinner',
        'proxyAuthenticator',
        'authenticator',
        'connectionPool',
        'dns',
        'followSslRedirects',
        'followRedirects',
        'retryOnConnectionFailure',
        'connectTimeout',
        'readTimeout',
        'writeTimeout',
        'pingInterval',
      ]);
      final cases = <String, int>{
        '': -1,
        'a': -1,
        'eventListenerFactor': -1,
        'dnst': 19,
        'proxyproxy': 1,
        'prox': -1,
        'proxySelector': 1,
        'proxyAuthenticator': 1,
        'proxy': 1,
        'protocols': 2,
        'certificateChainCleaner': 13,
        'pingInterval': 26,
      };
      cases.forEach((input, expected) {
        final b = Buffer()..writeString(input);
        expect(b.select(options), expected, reason: 'input=$input');
        if (expected == -1) expect(b.readString(), input);
      });
    });

    test('empty options and misses never consume or read source', () {
      final b = Buffer()..writeString('abc');
      expect(b.select(Options.of(const [])), -1);
      expect(b.length, 3);

      var reads = 0;
      final source = _CountingSource(<int>[1, 2, 3], onRead: () => reads++);
      final buffered = RealBufferedSource(source);
      expect(buffered.select(Options.of(const [])), -1);
      expect(reads, 0);
      expect(buffered.select(_opts(['xyz'])), -1);
      expect(reads, greaterThan(0));
      final leftover = Buffer();
      expect(buffered.read(leftover, 10), 3);
      expect(leftover.readByteArray(), <int>[1, 2, 3]);
    });

    test('closed RealBufferedSource throws StateError even for empty options',
        () {
      final buffered = RealBufferedSource(Buffer()..writeString('a'));
      buffered.close();
      expect(() => buffered.select(Options.of(const [])), throwsStateError);
      expect(() => buffered.selectTyped(_emptyTyped()), throwsStateError);
    });

    test('select spans segments and small source chunks', () {
      final raw = <int>[
        ...List<int>.filled(8200, 0x61),
        ..._bs('tail').toByteArray(),
      ];
      final buffered = RealBufferedSource(
        _ChunkedSyncSource(raw, chunkSize: 256),
      );
      expect(buffered.select(Options.of([_bs('a' * 8195)])), 0);
      expect(buffered.select(_opts(['aa', 'zz'])), 0);
      expect(buffered.readString(), 'aaatail');
    });

    test('TypedOptions selectTyped returns original values and null on miss',
        () {
      final first = Object();
      final second = Object();
      final typed = TypedOptions<Object>.of([first, second],
          (v) => identical(v, first) ? _bs('north') : _bs('south'));
      final b = Buffer()..writeString('northbound');
      expect(b.selectTyped(typed), same(first));
      expect(b.readString(), 'bound');

      final c = Buffer()..writeString('eastbound');
      expect(c.selectTyped(typed), isNull);
      expect(c.readString(), 'eastbound');
    });
  });

  group('interface extensions and async sources', () {
    test('BufferedSource static type routes to built-in instance methods', () {
      final BufferedSource bs = RealBufferedSource(
        _ChunkedSyncSource(_bs('GET /hello').toByteArray(), chunkSize: 1),
      );
      final opts = _opts(['POST ', 'GET ']);
      expect(bs.select(opts), 1);
      expect(bs.readString(byteCount: 6), '/hello');
    });

    test('custom BufferedSource fallback works and preserves bytes on miss',
        () {
      final source = _DelegatingBufferedSource(
        RealBufferedSource(
            _ChunkedSyncSource(_bs('abcdef').toByteArray(), chunkSize: 2)),
      );
      final BufferedSource bs = source;
      expect(bs.select(_opts(['xyz', 'abc'])), 1);
      expect(bs.readString(), 'def');

      final missSource = _DelegatingBufferedSource(
        RealBufferedSource(
          _ChunkedSyncSource(_bs('abcdef').toByteArray(), chunkSize: 2),
        ),
      );
      expect(missSource.select(_opts(['zzz'])), -1);
      expect(missSource.readString(), 'abcdef');
    });

    test('AsyncBufferedSource selects and misses preserve logical stream',
        () async {
      final source = RealAsyncBufferedSource(
        _AsyncChunkedSource(_bs('abcdef').toByteArray(), chunkSize: 1),
      );
      final AsyncBufferedSource abs = source;
      expect(await abs.select(_opts(['x', 'ab'])), 1);
      expect(await abs.readString(byteCount: 3), 'cde');
      expect(await abs.select(_opts(['zz'])), -1);
      expect(await abs.readString(), 'f');
      await abs.close();
    });

    test('async interface routes to RealAsyncBufferedSource atomic method',
        () async {
      final source = RealAsyncBufferedSource(
        _AsyncChunkedSource(_bs('aaabbbcccddd').toByteArray(), chunkSize: 1),
      );
      final AsyncBufferedSource abs = source;
      final opts = _opts(['aaa', 'bbb', 'ccc', 'ddd']);
      final futures = <Future<int>>[
        for (var i = 0; i < 4; i++) abs.select(opts),
      ];
      final results = await Future.wait(futures);
      expect(results, [0, 1, 2, 3]);
      expect(await abs.exhausted(), isTrue);
      await abs.close();
    });

    test('overlapping selectTyped on RealAsyncBufferedSource stays atomic',
        () async {
      final typed = TypedOptions<String>.of(
        ['cat', 'dog', 'bird'],
        (s) => _bs(s),
      );
      final input = 'catdogbirdcatdogbirdcatdog';
      final source = RealAsyncBufferedSource(
        _AsyncChunkedSource(_bs(input).toByteArray(), chunkSize: 2),
      );
      final results = await Future.wait(<Future<String?>>[
        for (var i = 0; i < 7; i++) source.selectTyped(typed),
      ]);
      expect(results, [
        'cat',
        'dog',
        'bird',
        'cat',
        'dog',
        'bird',
        'cat',
      ]);
      expect(await source.readString(), 'dog');
      await source.close();
    });

    test('custom AsyncBufferedSource fallback works', () async {
      final source = _DelegatingAsyncBufferedSource(
        RealAsyncBufferedSource(
          _AsyncChunkedSource(_bs('hello world').toByteArray(), chunkSize: 2),
        ),
      );
      final AsyncBufferedSource abs = source;
      expect(await abs.select(_opts(['hello', 'hi'])), 0);
      expect(await abs.readString(byteCount: 1), ' ');
      expect(await abs.select(_opts(['x'])), -1);
      expect(await abs.readString(), 'world');
      await abs.close();
    });

    test('closed RealAsyncBufferedSource throws StateError via interface',
        () async {
      final RealAsyncBufferedSource source = RealAsyncBufferedSource(
        _AsyncChunkedSource(<int>[1, 2, 3], chunkSize: 1),
      );
      final AsyncBufferedSource abs = source;
      await abs.close();
      await expectLater(abs.select(_opts(['a'])), throwsStateError);
      await expectLater(abs.selectTyped(_emptyTyped()), throwsStateError);
    });
  });

  test('randomized select matches brute-force minimum caller index model', () {
    final rng = Random(20261226);
    const alphabet = <int>[0x00, 0x61, 0x62, 0x63, 0xFF];
    for (var iteration = 0; iteration < 400; iteration++) {
      final optionCount = rng.nextInt(8);
      final unique = <List<int>>[];
      while (unique.length < optionCount) {
        final len = 1 + rng.nextInt(4);
        final candidate = <int>[
          for (var j = 0; j < len; j++) alphabet[rng.nextInt(alphabet.length)],
        ];
        if (!unique.any((u) => _listEquals(u, candidate))) {
          unique.add(candidate);
        }
      }
      final options = Options.of([
        for (final u in unique) ByteString.of(u),
      ]);

      final input = <int>[];
      if (unique.isNotEmpty && rng.nextBool()) {
        final chosen = unique[rng.nextInt(unique.length)];
        input.addAll(chosen);
      }
      final extraLen = rng.nextInt(8);
      for (var j = 0; j < extraLen; j++) {
        input.add(alphabet[rng.nextInt(alphabet.length)]);
      }

      var expected = -1;
      for (var i = 0; i < unique.length; i++) {
        final candidate = unique[i];
        if (input.length >= candidate.length && _startsWith(input, candidate)) {
          expected = i;
          break; // ascending i: first match is smallest caller index
        }
      }
      final expectedRemaining =
          expected == -1 ? input : input.sublist(unique[expected].length);

      final buffer = Buffer()..writeBytes(Uint8List.fromList(input));
      expect(buffer.select(options), expected, reason: 'iteration=$iteration');
      expect(buffer.readByteArray(), expectedRemaining);

      // Also test via BufferedSource interface with small chunks.
      final bs = RealBufferedSource(
          _ChunkedSyncSource(input, chunkSize: 1 + rng.nextInt(3)));
      final BufferedSource interfaceBs = bs;
      expect(interfaceBs.select(options), expected);
      final rest = Buffer();
      while (bs.read(rest, 16) != -1) {}
      expect(rest.readByteArray(), expectedRemaining);
    }
  });
}

TypedOptions<String> _emptyTyped() =>
    TypedOptions<String>.of(const <String>[], _bs);

bool _startsWith(List<int> input, List<int> prefix) {
  for (var i = 0; i < prefix.length; i++) {
    if (input[i] != prefix[i]) return false;
  }
  return true;
}

bool _listEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

final class _CountingSource implements Source {
  _CountingSource(this.bytes, {required this.onRead});

  final List<int> bytes;
  final void Function() onRead;
  var _pos = 0;

  @override
  int read(Buffer sink, int byteCount) {
    onRead();
    if (_pos >= bytes.length) return -1;
    final count =
        byteCount < bytes.length - _pos ? byteCount : bytes.length - _pos;
    sink.writeBytes(Uint8List.fromList(bytes.sublist(_pos, _pos + count)));
    _pos += count;
    return count;
  }

  @override
  void close() {}
}

final class _ChunkedSyncSource implements Source {
  _ChunkedSyncSource(List<int> bytes, {required this.chunkSize})
      : _bytes = Uint8List.fromList(bytes);

  final Uint8List _bytes;
  final int chunkSize;
  var _pos = 0;
  var closed = false;

  @override
  int read(Buffer sink, int byteCount) {
    if (closed) throw StateError('closed');
    if (_pos >= _bytes.length) return -1;
    final remaining = _bytes.length - _pos;
    var n = byteCount < chunkSize ? byteCount : chunkSize;
    if (n > remaining) n = remaining;
    sink.writeBytes(Uint8List.sublistView(_bytes, _pos, _pos + n));
    _pos += n;
    return n;
  }

  @override
  void close() {
    closed = true;
  }
}

final class _AsyncChunkedSource implements AsyncSource {
  _AsyncChunkedSource(List<int> bytes, {required this.chunkSize})
      : _bytes = Uint8List.fromList(bytes);

  final Uint8List _bytes;
  final int chunkSize;
  var _pos = 0;
  var closed = false;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    await Future<void>.delayed(Duration.zero);
    if (closed) throw StateError('closed');
    if (_pos >= _bytes.length) return -1;
    final remaining = _bytes.length - _pos;
    var n = byteCount < chunkSize ? byteCount : chunkSize;
    if (n > remaining) n = remaining;
    sink.writeBytes(Uint8List.sublistView(_bytes, _pos, _pos + n));
    _pos += n;
    return n;
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

/// Implements BufferedSource manually to exercise interface extensions.
final class _DelegatingBufferedSource implements BufferedSource {
  _DelegatingBufferedSource(this.inner);

  final BufferedSource inner;

  @override
  Buffer get buffer => inner.buffer;
  @override
  int read(Buffer sink, int byteCount) => inner.read(sink, byteCount);
  @override
  void close() => inner.close();
  @override
  bool exhausted() => inner.exhausted();
  @override
  bool request(int byteCount) => inner.request(byteCount);
  @override
  void require(int byteCount) => inner.require(byteCount);
  @override
  int readByte() => inner.readByte();
  @override
  Uint8List readByteArray({int? byteCount}) =>
      inner.readByteArray(byteCount: byteCount);
  @override
  int readInto(Uint8List sink, {int offset = 0, int? byteCount}) =>
      inner.readInto(sink, offset: offset, byteCount: byteCount);
  @override
  ByteString readByteString({int? byteCount}) =>
      inner.readByteString(byteCount: byteCount);
  @override
  int readAll(Sink sink) => inner.readAll(sink);
  @override
  void readFully(Buffer sink, int byteCount) =>
      inner.readFully(sink, byteCount);
  @override
  void readFullyInto(Uint8List sink) => inner.readFullyInto(sink);
  @override
  int readShort({Endian endian = Endian.big}) =>
      inner.readShort(endian: endian);
  @override
  int readInt({Endian endian = Endian.big}) => inner.readInt(endian: endian);
  @override
  int readLong({Endian endian = Endian.big}) => inner.readLong(endian: endian);
  @override
  int readDecimalLong() => inner.readDecimalLong();
  @override
  int readHexadecimalUnsignedLong() => inner.readHexadecimalUnsignedLong();
  @override
  String readString(
          {convert.Encoding encoding = convert.utf8, int? byteCount}) =>
      inner.readString(encoding: encoding, byteCount: byteCount);
  @override
  String? readUtf8Line() => inner.readUtf8Line();
  @override
  String readUtf8LineStrict({int? limit}) =>
      inner.readUtf8LineStrict(limit: limit);
  @override
  int readUtf8CodePoint() => inner.readUtf8CodePoint();
  @override
  void skip(int byteCount) => inner.skip(byteCount);
  @override
  int indexOf(int byte, {int fromIndex = 0, int? toIndex}) =>
      inner.indexOf(byte, fromIndex: fromIndex, toIndex: toIndex);
  @override
  int indexOfBytes(ByteString bytes, {int fromIndex = 0, int? toIndex}) =>
      inner.indexOfBytes(bytes, fromIndex: fromIndex, toIndex: toIndex);
  @override
  int indexOfElement(ByteString targetBytes, {int fromIndex = 0}) =>
      inner.indexOfElement(targetBytes, fromIndex: fromIndex);
  @override
  bool rangeEquals(int offset, ByteString bytes,
          {int bytesOffset = 0, int? byteCount}) =>
      inner.rangeEquals(offset, bytes,
          bytesOffset: bytesOffset, byteCount: byteCount);
  @override
  BufferedSource peek() => inner.peek();
}

final class _DelegatingAsyncBufferedSource implements AsyncBufferedSource {
  _DelegatingAsyncBufferedSource(this.inner);

  final AsyncBufferedSource inner;

  @override
  Buffer get buffer => inner.buffer;
  @override
  Future<int> read(Buffer sink, int byteCount) => inner.read(sink, byteCount);
  @override
  Future<void> close() => inner.close();
  @override
  Future<bool> exhausted() => inner.exhausted();
  @override
  Future<bool> request(int byteCount) => inner.request(byteCount);
  @override
  Future<void> require(int byteCount) => inner.require(byteCount);
  @override
  Future<int> readByte() => inner.readByte();
  @override
  Future<Uint8List> readByteArray({int? byteCount}) =>
      inner.readByteArray(byteCount: byteCount);
  @override
  Future<int> readInto(Uint8List sink, {int offset = 0, int? byteCount}) =>
      inner.readInto(sink, offset: offset, byteCount: byteCount);
  @override
  Future<ByteString> readByteString({int? byteCount}) =>
      inner.readByteString(byteCount: byteCount);
  @override
  Future<int> readAll(AsyncSink sink) => inner.readAll(sink);
  @override
  Future<void> readFully(Buffer sink, int byteCount) =>
      inner.readFully(sink, byteCount);
  @override
  Future<void> readFullyInto(Uint8List sink) => inner.readFullyInto(sink);
  @override
  Future<int> readShort({Endian endian = Endian.big}) =>
      inner.readShort(endian: endian);
  @override
  Future<int> readInt({Endian endian = Endian.big}) =>
      inner.readInt(endian: endian);
  @override
  Future<int> readLong({Endian endian = Endian.big}) =>
      inner.readLong(endian: endian);
  @override
  Future<int> readDecimalLong() => inner.readDecimalLong();
  @override
  Future<int> readHexadecimalUnsignedLong() =>
      inner.readHexadecimalUnsignedLong();
  @override
  Future<String> readString(
          {convert.Encoding encoding = convert.utf8, int? byteCount}) =>
      inner.readString(encoding: encoding, byteCount: byteCount);
  @override
  Future<String?> readUtf8Line() => inner.readUtf8Line();
  @override
  Future<String> readUtf8LineStrict({int? limit}) =>
      inner.readUtf8LineStrict(limit: limit);
  @override
  Future<int> readUtf8CodePoint() => inner.readUtf8CodePoint();
  @override
  Future<void> skip(int byteCount) => inner.skip(byteCount);
  @override
  Future<int> indexOf(int byte, {int fromIndex = 0, int? toIndex}) =>
      inner.indexOf(byte, fromIndex: fromIndex, toIndex: toIndex);
  @override
  Future<int> indexOfBytes(ByteString bytes,
          {int fromIndex = 0, int? toIndex}) =>
      inner.indexOfBytes(bytes, fromIndex: fromIndex, toIndex: toIndex);
  @override
  Future<int> indexOfElement(ByteString targetBytes, {int fromIndex = 0}) =>
      inner.indexOfElement(targetBytes, fromIndex: fromIndex);
  @override
  Future<bool> rangeEquals(int offset, ByteString bytes,
          {int bytesOffset = 0, int? byteCount}) =>
      inner.rangeEquals(offset, bytes,
          bytesOffset: bytesOffset, byteCount: byteCount);
  @override
  AsyncBufferedSource peek() => inner.peek();
}
