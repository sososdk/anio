import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

ByteString _bs(String text) => ByteString.encodeUtf8(text);

void main() {
  group('select and peek invalidation semantics', () {
    test('Buffer peek invalid after hit, still valid after miss', () {
      final hit = Buffer()..writeString('abc');
      final peekHit = hit.peek();
      expect(hit.select(Options.of([_bs('ab')])), 0);
      expect(() => peekHit.readByte(), throwsStateError);
      peekHit.close();

      final miss = Buffer()..writeString('abc');
      final peekMiss = miss.peek();
      expect(miss.select(Options.of([_bs('xyz')])), -1);
      expect(peekMiss.readByte(), 0x61); // Peek still valid and unconsumed.
      peekMiss.close();
      expect(miss.readString(), 'abc');
    });

    test('RealBufferedSource peek lifetime after hit and miss', () {
      final hit = RealBufferedSource(Buffer()..writeString('abcdef'));
      final peekHit = hit.peek();
      expect(hit.select(Options.of([_bs('ab')])), 0);
      expect(() => peekHit.read(Buffer(), 1), throwsStateError);
      peekHit.close();

      final miss = RealBufferedSource(Buffer()..writeString('abcdef'));
      final peekMiss = miss.peek();
      expect(miss.select(Options.of([_bs('zz')])), -1);
      final sink = Buffer();
      expect(peekMiss.read(sink, 2), 2);
      expect(sink.readString(), 'ab');
      peekMiss.close();
      expect(miss.readString(), 'abcdef');
      miss.close();
    });

    test('RealAsyncBufferedSource peek lifetime after hit and miss', () async {
      final hit = RealAsyncBufferedSource(
          (Buffer()..writeString('abcdef')).asAsyncSource());
      final peekHit = hit.peek();
      expect(await hit.select(Options.of([_bs('ab')])), 0);
      await expectLater(peekHit.read(Buffer(), 1), throwsStateError);
      await peekHit.close();

      final miss = RealAsyncBufferedSource(
          (Buffer()..writeString('abcdef')).asAsyncSource());
      final peekMiss = miss.peek();
      expect(await miss.select(Options.of([_bs('zz')])), -1);
      final sink = Buffer();
      expect(await peekMiss.read(sink, 2), 2);
      expect(sink.readString(), 'ab');
      await peekMiss.close();
      expect(await miss.readString(), 'abcdef');
      await miss.close();
    });
  });

  test('async select matches brute-force model including NUL and EOF cases',
      () async {
    final rng = Random(998877);
    const alphabet = <int>[0x00, 0x61, 0x62, 0x63, 0xFF];

    for (var iteration = 0; iteration < 160; iteration++) {
      final optionCount = rng.nextInt(7);
      final unique = <List<int>>[];
      while (unique.length < optionCount) {
        final len = 1 + rng.nextInt(4);
        final candidate = <int>[
          for (var j = 0; j < len; j++) alphabet[rng.nextInt(alphabet.length)],
        ];
        if (!unique.any((u) => _listEq(u, candidate))) {
          unique.add(candidate);
        }
      }
      final options = Options.of([for (final u in unique) ByteString.of(u)]);
      final input = <int>[];
      if (unique.isNotEmpty && rng.nextBool()) {
        input.addAll(unique[rng.nextInt(unique.length)]);
      }
      for (var j = 0; j < rng.nextInt(6); j++) {
        input.add(alphabet[rng.nextInt(alphabet.length)]);
      }

      var expected = -1;
      for (var i = 0; i < unique.length; i++) {
        if (input.length >= unique[i].length && _startsWith(input, unique[i])) {
          expected = i;
          break;
        }
      }
      final expectedRest =
          expected == -1 ? input : input.sublist(unique[expected].length);

      final RealAsyncBufferedSource source = RealAsyncBufferedSource(
        _ChunkedAsyncBytes(input, chunkSize: 1 + rng.nextInt(3)),
      );
      final AsyncBufferedSource viaInterface = source;
      expect(await viaInterface.select(options), expected,
          reason: 'iteration=$iteration');

      final rest = Buffer();
      while (await viaInterface.read(rest, 32) != -1) {
        // Drain remaining bytes through interface.
      }
      expect(rest.readByteArray(), expectedRest);
      await viaInterface.close();
    }
  });
}

bool _startsWith(List<int> input, List<int> prefix) {
  for (var i = 0; i < prefix.length; i++) {
    if (input[i] != prefix[i]) return false;
  }
  return true;
}

bool _listEq(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

final class _ChunkedAsyncBytes implements AsyncSource {
  _ChunkedAsyncBytes(List<int> bytes, {required this.chunkSize})
      : _bytes = Uint8List.fromList(bytes);

  final Uint8List _bytes;
  final int chunkSize;
  var _pos = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_pos >= _bytes.length) return -1;
    final remaining = _bytes.length - _pos;
    var n = byteCount < chunkSize ? byteCount : chunkSize;
    if (n > remaining) n = remaining;
    sink.writeBytes(Uint8List.sublistView(_bytes, _pos, _pos + n));
    _pos += n;
    return n;
  }

  @override
  Future<void> close() async {}
}
