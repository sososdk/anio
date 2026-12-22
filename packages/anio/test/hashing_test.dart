import 'package:anio/anio.dart';
import 'package:test/test.dart';

ByteString _hex(String value) => ByteString.decodeHex(value);

final ByteString hmacKey = _hex('0102030405060708');
final ByteString md5Abc = _hex('900150983cd24fb0d6963f7d28e17f72');
final ByteString sha1Abc = _hex('a9993e364706816aba3e25717850c26c9cd0d89d');
final ByteString hmacSha1Abc = _hex('987af8649982ff7d9fbb1b8aa35099146997af51');
final ByteString sha256Abc =
    _hex('ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
final ByteString sha256Empty =
    _hex('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
final ByteString sha256Def =
    _hex('cb8379ac2098aa165029e3938a51da0bcecfc008fd6795f401178647f96c5b34');
final ByteString sha256R32k =
    _hex('dadec7297f49bdf219895bd9942454047d394e1f20f247fbdc591080b4e8731e');
final ByteString sha512Abc = _hex(
  'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a'
  '2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f',
);
final ByteString sha512Empty = _hex(
  'cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce'
  '47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e',
);
final ByteString hmacSha256Empty = _hex(
  '9eeecd4a51b7e5cbfcd63bfa89130944d314c20b5c79979b124143fea006452a',
);
final ByteString hmacSha256Abc = _hex(
  '446d1715583cf1c30dfffbec0df4ff1f9d39d493211ab4c97ed6f3f0eb579b47',
);
final ByteString hmacSha512Empty = _hex(
  'c0bd671885fa6f2eade99e9b81bbc74b8c6aa9ee9e58d7e5c356022d2f0c1cd7'
  'a0c75124b88a1a021e4323ce781846d246a379df78c3b955461d1688cc873335',
);
final ByteString hmacSha512Abc = _hex(
  '24391790e7131050b05b606f2079a8983313894a1642a5ed97d094e7cabd00cf'
  'aa857d92c1f320ca3b6aaabb84c7155d6f1b10940dc133ded1b40baee8900be6',
);

int _toInt32(int value) {
  final masked = value & 0xFFFFFFFF;
  return masked >= 0x80000000 ? masked - 0x100000000 : masked;
}

int _ushr32(int value, int shift) => (value & 0xFFFFFFFF) >>> shift;

final class _XorWowRandom {
  _XorWowRandom(int seed)
      : x = _toInt32(seed),
        y = seed < 0 ? -1 : 0,
        z = 0,
        w = 0,
        v = _toInt32(~seed),
        addend = _toInt32(((seed << 10) & 0xFFFFFFFF) ^ _ushr32(seed, 4)) {
    for (var i = 0; i < 64; i++) {
      nextInt();
    }
  }

  int x;
  int y;
  int z;
  int w;
  int v;
  int addend;

  int nextInt() {
    var t = x;
    t = t ^ _ushr32(t, 2);
    x = y;
    y = z;
    z = w;
    w = v;
    v = _toInt32(v ^ ((v << 4) & 0xFFFFFFFF) ^ t ^ ((t << 1) & 0xFFFFFFFF));
    addend = _toInt32(addend + 362437);
    return _toInt32(v + addend);
  }
}

List<int> _randomBytes(int length) {
  final random = _XorWowRandom(0);
  final result = <int>[];
  while (result.length + 4 <= length) {
    final bits = random.nextInt();
    result
      ..add(bits & 0xFF)
      ..add(_ushr32(bits, 8) & 0xFF)
      ..add(_ushr32(bits, 16) & 0xFF)
      ..add(_ushr32(bits, 24) & 0xFF);
  }
  final remaining = length - result.length;
  if (remaining > 0) {
    final bits = random.nextInt();
    for (var i = 0; i < remaining; i++) {
      result.add(_ushr32(bits, i * 8) & 0xFF);
    }
  }
  return result;
}

final ByteString r32k = ByteString.of(_randomBytes(32768));

void main() {
  group('Hash helpers', () {
    test('byteString md5, sha1, sha256, sha512', () {
      expect(ByteString.encodeUtf8('abc').md5(), md5Abc);
      expect(ByteString.encodeUtf8('abc').sha1(), sha1Abc);
      expect(ByteString.encodeUtf8('abc').sha256(), sha256Abc);
      expect(ByteString.encodeUtf8('abc').sha512(), sha512Abc);
    });

    test('byteString hmac', () {
      expect(ByteString.encodeUtf8('abc').hmacSha1(hmacKey), hmacSha1Abc);
      expect(ByteString.encodeUtf8('abc').hmacSha256(hmacKey), hmacSha256Abc);
      expect(ByteString.encodeUtf8('abc').hmacSha512(hmacKey), hmacSha512Abc);
    });

    test('buffer hashes', () {
      expect((Buffer()..writeString('abc')).md5(), md5Abc);
      expect((Buffer()..writeString('abc')).sha1(), sha1Abc);
      expect((Buffer()..writeString('abc')).sha256(), sha256Abc);
      expect((Buffer()..writeString('abc')).sha512(), sha512Abc);
      expect(Buffer().sha256(), sha256Empty);
      expect(Buffer().sha512(), sha512Empty);
    });

    test('buffer hmac', () {
      expect((Buffer()..writeString('abc')).hmacSha1(hmacKey), hmacSha1Abc);
      expect((Buffer()..writeString('abc')).hmacSha256(hmacKey), hmacSha256Abc);
      expect((Buffer()..writeString('abc')).hmacSha512(hmacKey), hmacSha512Abc);
      expect(Buffer().hmacSha256(hmacKey), hmacSha256Empty);
      expect(Buffer().hmacSha512(hmacKey), hmacSha512Empty);
    });

    test('large hmac key and data vectors', () {
      final key = ByteString.of(List<int>.filled(131, 0xAA));
      final data = ByteString.encodeUtf8(
        'Test Using Larger Than Block-Size Key - Hash Key First',
      );
      expect(
        data.hmacSha256(key),
        _hex(
          '60e431591ee0b67f0d8a26aacbf5b77f'
          '8e0bc6213728c5140546040f0ee37f54',
        ),
      );
      expect(
        data.hmacSha512(key),
        _hex(
          '80b24263c7c1a3ebb71493c1dd7be8b4'
          '9b46d1f41b4aeec1121b013783f8f352'
          '6b56d037e05f2598bd0fd2215d6a1e52'
          '95e64f73f63f0aec8b915a985d786598',
        ),
      );

      final hashingSink = HashingSink.hmacSha256(Buffer(), key);
      for (final byte in data.toByteArray()) {
        final source = Buffer()..writeByte(byte);
        hashingSink.write(source, 1);
      }
      expect(
        hashingSink.hash,
        _hex(
          '60e431591ee0b67f0d8a26aacbf5b77f'
          '8e0bc6213728c5140546040f0ee37f54',
        ),
      );
    });

    test('buffer hash is not destructive', () {
      final buffer = Buffer();
      buffer.writeString('abc');
      expect(buffer.sha256(), sha256Abc);
      expect(buffer.readString(), 'abc');

      buffer.writeString('def');
      expect(buffer.sha256(), sha256Def);
      expect(buffer.readString(), 'def');

      buffer.writeByteString(r32k);
      expect(buffer.sha256(), sha256R32k);
      expect(buffer.readByteString(), r32k);
    });

    test('empty hmac key is rejected', () {
      expect(() => ByteString.empty.hmacSha256(ByteString.empty),
          throwsArgumentError);
      expect(() => Buffer().hmacSha256(ByteString.empty), throwsArgumentError);
    });
  });

  group('HashingSink', () {
    late Buffer source;
    late Buffer sink;

    setUp(() {
      source = Buffer();
      sink = Buffer();
    });

    test('all algorithms', () {
      final md5Sink = HashingSink.md5(sink);
      source.writeString('abc');
      md5Sink.write(source, 3);
      expect(md5Sink.hash, md5Abc);

      source.writeString('abc');
      final sha1Sink = HashingSink.sha1(sink);
      sha1Sink.write(source, 3);
      expect(sha1Sink.hash, sha1Abc);

      source.writeString('abc');
      final sha256Sink = HashingSink.sha256(sink);
      sha256Sink.write(source, 3);
      expect(sha256Sink.hash, sha256Abc);

      source.writeString('abc');
      final sha512Sink = HashingSink.sha512(sink);
      sha512Sink.write(source, 3);
      expect(sha512Sink.hash, sha512Abc);

      source.writeString('abc');
      final hmac1 = HashingSink.hmacSha1(sink, hmacKey);
      hmac1.write(source, 3);
      expect(hmac1.hash, hmacSha1Abc);

      source.writeString('abc');
      final hmac256 = HashingSink.hmacSha256(sink, hmacKey);
      hmac256.write(source, 3);
      expect(hmac256.hash, hmacSha256Abc);

      source.writeString('abc');
      final hmac512 = HashingSink.hmacSha512(sink, hmacKey);
      hmac512.write(source, 3);
      expect(hmac512.hash, hmacSha512Abc);
    });

    test('multiple writes and hashes', () {
      final hashingSink = HashingSink.sha256(sink);
      source.writeString('a');
      hashingSink.write(source, 1);
      source.writeString('b');
      hashingSink.write(source, 1);
      source.writeString('c');
      hashingSink.write(source, 1);
      expect(hashingSink.hash, sha256Abc);

      final multiple = HashingSink.sha256(sink);
      source.writeString('abc');
      multiple.write(source, 3);
      final hashAbc = multiple.hash;
      expect(hashAbc, sha256Abc);
      source.writeString('def');
      multiple.write(source, 3);
      expect(multiple.hash, sha256Def);
      expect(hashAbc, sha256Abc);
    });

    test('multiple segments', () {
      final hashingSink = HashingSink.sha256(sink);
      source.writeByteString(r32k);
      hashingSink.write(source, r32k.length);
      expect(hashingSink.hash, sha256R32k);
    });

    test('read from prefix of buffer', () {
      source.writeString('z');
      source.writeByteString(r32k);
      source.skip(1);
      source.writeString('z' * (8192 * 2 - 1));
      final hashingSink = HashingSink.sha256(sink);
      hashingSink.write(source, r32k.length);
      expect(hashingSink.hash, sha256R32k);
    });

    test('empty hmac key', () {
      expect(() => HashingSink.hmacSha256(sink, ByteString.empty),
          throwsArgumentError);
    });

    test('flush and close delegate', () {
      final hashingSink = HashingSink.sha256(sink);
      hashingSink.flush();
      hashingSink.close();
      expect(() => hashingSink.write(source, 0), throwsStateError);
    });

    test('failed write hashes only accepted bytes', () {
      final delegate = _PartialSink();
      final hashingSink = HashingSink.sha256(delegate);
      source.writeString('abc');
      expect(() => hashingSink.write(source, 3), throwsStateError);
      expect(source.snapshot().utf8(), 'bc');
      hashingSink.write(source, 2);
      expect(delegate.data.readString(), 'abc');
      expect(hashingSink.hash, sha256Abc);
    });
  });

  group('HashingSource', () {
    late Buffer source;
    late Buffer sink;

    setUp(() {
      source = Buffer();
      sink = Buffer();
    });

    test('all algorithms', () {
      source.writeString('abc');
      final md5Source = HashingSource.md5(source);
      expect(md5Source.read(sink, 1 << 30), 3);
      expect(md5Source.hash, md5Abc);

      source.writeString('abc');
      final sha1Source = HashingSource.sha1(source);
      expect(sha1Source.read(sink, 1 << 30), 3);
      expect(sha1Source.hash, sha1Abc);

      source.writeString('abc');
      final sha256Source = HashingSource.sha256(source);
      expect(sha256Source.read(sink, 1 << 30), 3);
      expect(sha256Source.hash, sha256Abc);

      source.writeString('abc');
      final sha512Source = HashingSource.sha512(source);
      expect(sha512Source.read(sink, 1 << 30), 3);
      expect(sha512Source.hash, sha512Abc);

      source.writeString('abc');
      final hmac1 = HashingSource.hmacSha1(source, hmacKey);
      expect(hmac1.read(sink, 1 << 30), 3);
      expect(hmac1.hash, hmacSha1Abc);

      source.writeString('abc');
      final hmac256 = HashingSource.hmacSha256(source, hmacKey);
      expect(hmac256.read(sink, 1 << 30), 3);
      expect(hmac256.hash, hmacSha256Abc);

      source.writeString('abc');
      final hmac512 = HashingSource.hmacSha512(source, hmacKey);
      expect(hmac512.read(sink, 1 << 30), 3);
      expect(hmac512.hash, hmacSha512Abc);
    });

    test('multiple reads', () {
      final hashingSource = HashingSource.sha256(source);
      final buffered = hashingSource.buffer();
      source.writeString('a');
      expect(buffered.readUtf8CodePoint(), 0x61);
      source.writeString('b');
      expect(buffered.readUtf8CodePoint(), 0x62);
      source.writeString('c');
      expect(buffered.readUtf8CodePoint(), 0x63);
      expect(hashingSource.hash, sha256Abc);
    });

    test('multiple hashes', () {
      final hashingSource = HashingSource.sha256(source);
      source.writeString('abc');
      expect(hashingSource.read(sink, 1 << 30), 3);
      final hashAbc = hashingSource.hash;
      expect(hashAbc, sha256Abc);
      source.writeString('def');
      expect(hashingSource.read(sink, 1 << 30), 3);
      expect(hashingSource.hash, sha256Def);
      expect(hashAbc, sha256Abc);
    });

    test('multiple segments', () {
      final hashingSource = HashingSource.sha256(source);
      final buffered = hashingSource.buffer();
      source.writeByteString(r32k);
      expect(buffered.readByteString(), r32k);
      expect(hashingSource.hash, sha256R32k);
    });

    test('read into suffix of buffer', () {
      final hashingSource = HashingSource.sha256(source);
      source.writeByteString(r32k);
      sink.writeString('z' * (8192 * 2 - 1));
      expect(hashingSource.read(sink, 1 << 30), r32k.length);
      expect(hashingSource.hash, sha256R32k);
    });

    test('empty hmac key', () {
      expect(() => HashingSource.hmacSha256(source, ByteString.empty),
          throwsArgumentError);
    });
  });

  group('Async hashing', () {
    test('async source and sink', () async {
      final source = _AsyncBufferSource(Buffer()..writeString('abc'));
      final hashingSource = AsyncHashingSource.sha256(source);
      final readBuffer = Buffer();
      expect(await hashingSource.read(readBuffer, 1 << 30), 3);
      expect(readBuffer.readString(), 'abc');
      expect(hashingSource.hash, sha256Abc);

      final sink = _RecordingAsyncSink();
      final input = Buffer()..writeString('abc');
      final hashingSink = AsyncHashingSink.sha256(sink);
      await hashingSink.write(input, 3);
      expect(input.length, 0);
      expect(hashingSink.hash, sha256Abc);
      await hashingSink.flush();
      await hashingSink.close();
      expect(sink.data.readString(), 'abc');
      expect(sink.flushCount, 1);
      expect(sink.closeCount, 1);
    });

    test('async multiple reads and hash resets', () async {
      final source = Buffer();
      final hashingSource = AsyncHashingSource.sha256(
        _AsyncBufferSource(source),
      );
      final buffered = hashingSource.buffer();
      source.writeString('a');
      expect(await buffered.readUtf8CodePoint(), 0x61);
      source.writeString('b');
      expect(await buffered.readUtf8CodePoint(), 0x62);
      source.writeString('c');
      expect(await buffered.readUtf8CodePoint(), 0x63);
      expect(hashingSource.hash, sha256Abc);

      final source2 = Buffer()..writeString('abc');
      final hashingSource2 = AsyncHashingSource.sha256(
        _AsyncBufferSource(source2),
      );
      final target = Buffer();
      expect(await hashingSource2.read(target, 1 << 30), 3);
      final hashAbc = hashingSource2.hash;
      expect(hashAbc, sha256Abc);
      source2.writeString('def');
      expect(await hashingSource2.read(target, 1 << 30), 3);
      expect(hashingSource2.hash, sha256Def);
      expect(hashAbc, sha256Abc);
    });

    test('async hmac constructors', () async {
      final hashingSource = AsyncHashingSource.hmacSha256(
        _AsyncBufferSource(Buffer()..writeString('abc')),
        hmacKey,
      );
      expect(await hashingSource.read(Buffer(), 1 << 30), 3);
      expect(hashingSource.hash, hmacSha256Abc);

      final sink = _RecordingAsyncSink();
      final hashingSink = AsyncHashingSink.hmacSha512(sink, hmacKey);
      await hashingSink.write(Buffer()..writeString('abc'), 3);
      expect(hashingSink.hash, hmacSha512Abc);
      await hashingSink.close();
      expect(sink.data.readString(), 'abc');
    });

    test('async hashing sink closed state', () async {
      final hashingSink = AsyncHashingSink.sha256(_RecordingAsyncSink());
      await hashingSink.close();
      await expectLater(
        hashingSink.write(Buffer(), 0),
        throwsStateError,
      );
      await expectLater(hashingSink.flush(), throwsStateError);
    });

    test('async failed write hashes only accepted bytes', () async {
      final delegate = _PartialAsyncSink();
      final hashingSink = AsyncHashingSink.sha256(delegate);
      final input = Buffer()..writeString('abc');
      await expectLater(hashingSink.write(input, 3), throwsStateError);
      expect(input.snapshot().utf8(), 'bc');
      await hashingSink.write(input, 2);
      expect(delegate.data.readString(), 'abc');
      expect(hashingSink.hash, sha256Abc);
    });
  });
}

final class _AsyncBufferSource implements AsyncSource {
  _AsyncBufferSource(this.data);

  final Buffer data;

  @override
  Future<int> read(Buffer sink, int byteCount) async =>
      data.read(sink, byteCount);

  @override
  Future<void> close() async {}
}

final class _RecordingAsyncSink implements AsyncSink {
  final Buffer data = Buffer();
  int flushCount = 0;
  int closeCount = 0;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    data.write(source, byteCount);
  }

  @override
  Future<void> flush() async {
    flushCount++;
  }

  @override
  Future<void> close() async {
    closeCount++;
  }
}

final class _PartialSink implements Sink {
  final Buffer data = Buffer();
  bool _failed = false;

  @override
  void write(Buffer source, int byteCount) {
    if (!_failed) {
      _failed = true;
      data.write(source, 1);
      throw StateError('partial');
    }
    data.write(source, byteCount);
  }

  @override
  void flush() {}

  @override
  void close() {}
}

final class _PartialAsyncSink implements AsyncSink {
  final Buffer data = Buffer();
  bool _failed = false;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (!_failed) {
      _failed = true;
      data.write(source, 1);
      throw StateError('partial');
    }
    data.write(source, byteCount);
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}
