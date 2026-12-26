import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

void main() {
  group('IOException and EOFException hierarchy', () {
    test('EOFException extends IOException and keeps toString/message', () {
      const plain = EOFException();
      expect(plain, isA<IOException>());
      expect(plain, isA<Exception>());
      expect(plain.message, isNull);
      expect(plain.toString(), 'EOFException');

      const detailed = EOFException('bad input');
      expect(detailed.message, 'bad input');
      expect(detailed.toString(), 'EOFException: bad input');
      expect(const IOException('io').toString(), 'IOException: io');
      expect(const IOException().toString(), 'IOException');
    });
  });

  group('sync Source.limit', () {
    test('rejects negative byteCount at creation and read', () {
      final src = Buffer()..writeString('abc');
      expect(() => src.limit(-1), throwsRangeError);
      final limited = src.limit(2);
      expect(() => limited.read(Buffer(), -1), throwsRangeError);
      limited.close();
    });

    test('reads at most limit and returns -1 without reading past limit', () {
      final src = _TrackingSyncSource(List<int>.generate(20, (i) => i));
      final limited = src.limit(5);
      final sink = Buffer();

      expect(limited.read(sink, 2), 2);
      expect(limited.read(sink, 10), 3);
      expect(sink.readByteArray(), <int>[0, 1, 2, 3, 4]);
      final readsAfterLimit = src.readCalls;
      expect(limited.read(sink, 1), -1);
      expect(src.readCalls, readsAfterLimit);
      expect(limited.read(sink, 0), 0);
      expect(src.readCalls, readsAfterLimit);

      // Remaining underlying bytes are still available to the delegate.
      final rest = Buffer();
      while (src.read(rest, 20) != -1) {}
      expect(rest.length, 15);
      limited.close();
    });

    test('premature EOF throws EOFException and leaves caller sink consistent',
        () {
      final limited = (Buffer()..writeString('abc')).limit(5);
      final sink = Buffer();
      expect(limited.read(sink, 10), 3);
      expect(sink.readString(), 'abc');
      try {
        limited.read(sink, 2);
        fail('expected EOFException');
      } on EOFException catch (e) {
        expect(e, isA<IOException>());
        expect(e.message, contains('expected 5 bytes but got 3'));
      }
      // Re-reading still surfaces EOFException, not success with 0 bytes.
      expect(() => limited.read(sink, 1), throwsA(isA<EOFException>()));
      expect(sink.length, 0);
    });

    test('throwIfSourceIsLonger false ignores extra bytes', () {
      final src = _TrackingSyncSource(<int>[1, 2, 3, 4, 5]);
      final limited = src.limit(2, throwIfSourceIsLonger: false);
      final sink = Buffer();
      limited.read(sink, 10);
      expect(sink.readByteArray(), <int>[1, 2]);
      expect(limited.read(sink, 1), -1);
    });

    test('throwIfSourceIsLonger true clean EOF and overflow behavior', () {
      final exact =
          (Buffer()..writeString('abcd')).limit(4, throwIfSourceIsLonger: true);
      final sink = Buffer();
      exact.read(sink, 10);
      expect(sink.readString(), 'abcd');
      expect(exact.read(Buffer(), 1), -1);
      expect(exact.read(Buffer(), 0), 0); // Clean limit reached is not failed.
      exact.close();

      final extraSource = Buffer()..writeString('abcde');
      final overflow = extraSource.limit(4, throwIfSourceIsLonger: true);
      final callerSink = Buffer();
      overflow.read(callerSink, 10);
      expect(callerSink.readString(), 'abcd');
      // Probe must not append the extra byte into callerSink.
      try {
        overflow.read(callerSink, 10);
        fail('expected overflow IOException');
      } on IOException catch (e) {
        expect(e, isNot(isA<EOFException>()));
        expect(e.message, contains('expected 4 bytes'));
      }
      expect(callerSink.length, 0);
      // Failed state dominates even a 0-byte read.
      expect(() => overflow.read(Buffer(), 0), throwsStateError);
      expect(() => overflow.read(Buffer(), 5), throwsStateError);
      overflow.close();
    });

    test('zero limit boundary and close forwarding', () {
      final src = _TrackingSyncSource(<int>[9, 8]);
      final zero = src.limit(0, throwIfSourceIsLonger: false);
      expect(zero.read(Buffer(), 1), -1);
      expect(src.readCalls, 0);
      zero.close();
      zero.close();
      expect(src.closeCount, 1);
      expect(() => zero.read(Buffer(), 0), throwsStateError);

      final zeroStrict = src.limit(0, throwIfSourceIsLonger: true);
      expect(zeroStrict.read(Buffer(), 0), 0);
      expect(() => zeroStrict.read(Buffer(), 1), throwsA(isA<IOException>()));
      expect(() => zeroStrict.read(Buffer(), 0), throwsStateError);
      zeroStrict.close();
      expect(src.closeCount, 2);
    });

    test('integrates with buffered source exhausted checks', () {
      final exact = _TrackingSyncSource(<int>[1, 2, 3]).limit(
        3,
        throwIfSourceIsLonger: true,
      );
      final bufferedExact = exact.buffer();
      expect(bufferedExact.readByteArray(byteCount: 3), <int>[1, 2, 3]);
      expect(bufferedExact.exhausted(), isTrue);
      bufferedExact.close();

      final strict = _TrackingSyncSource(<int>[1, 2, 3]).limit(
        2,
        throwIfSourceIsLonger: true,
      );
      final bufferedStrict = strict.buffer();
      expect(bufferedStrict.readByte(), 1);
      expect(bufferedStrict.readByte(), 2);
      expect(() => bufferedStrict.exhausted(), throwsA(isA<IOException>()));
      bufferedStrict.close();
    });
  });

  group('async AsyncSource.limit', () {
    test('rejects negative byteCount synchronously at creation', () {
      final src = _AsyncTrackSource(<int>[1, 2]);
      expect(() => src.limit(-2), throwsRangeError);
    });

    test('async chunked reading, clean EOF and overflow failure state',
        () async {
      final src = _AsyncTrackSource(List<int>.generate(10, (i) => i + 1));
      final limited = src.limit(4, throwIfSourceIsLonger: true);
      final sink = Buffer();
      expect(await limited.read(sink, 3), 3);
      expect(await limited.read(sink, 0), 0);
      expect(await limited.read(sink, 3), 1);
      expect(sink.readByteArray(), <int>[1, 2, 3, 4]);
      await expectLater(limited.read(sink, 1), throwsA(isA<IOException>()));
      await expectLater(limited.read(sink, 0), throwsStateError);
      expect(sink.length, 0);

      final f1 = limited.close();
      final f2 = limited.close();
      await Future.wait(<Future<void>>[f1, f2]);
      expect(src.closeCount, 1);
      await expectLater(limited.read(Buffer(), 0), throwsStateError);
    });

    test('async clean EOF when exact and premature EOFException', () async {
      final exact = _asyncLimitedSourceFromList(<int>[7, 8], 2, true);
      expect(await exact.read(Buffer(), 5), 2);
      expect(await exact.read(Buffer(), 5), -1);
      await exact.close();

      final short = _asyncLimitedSourceFromList(<int>[7], 2, true);
      final sink = Buffer();
      expect(await short.read(sink, 5), 1);
      await expectLater(short.read(sink, 5), throwsA(isA<EOFException>()));
      await short.close();
    });

    test(
        'async limit integrates with AsyncBufferedSource exhausted and readAll',
        () async {
      final source = _AsyncTrackSource(List<int>.generate(6, (i) => i));
      final buffered = source.limit(6).buffer();
      final out = Buffer();
      final target = out.asAsyncSink();
      expect(await buffered.readAll(target), 6);
      expect(await buffered.exhausted(), isTrue);
      expect(out.readByteArray(), <int>[0, 1, 2, 3, 4, 5]);
      await target.close();
      await source.close();

      final strict = _AsyncTrackSource(<int>[1, 2, 3]).limit(
        2,
        throwIfSourceIsLonger: true,
      );
      final strictBuffered = strict.buffer();
      expect(await strictBuffered.readByte(), 1);
      expect(await strictBuffered.readByte(), 2);
      await expectLater(
          strictBuffered.exhausted(), throwsA(isA<IOException>()));
      await strict.close();
    });
  });
}

final class _TrackingSyncSource implements Source {
  _TrackingSyncSource(List<int> values) : _bytes = Uint8List.fromList(values);

  final Uint8List _bytes;
  int _pos = 0;
  int readCalls = 0;
  int closeCount = 0;

  @override
  int read(Buffer sink, int byteCount) {
    readCalls++;
    if (_pos >= _bytes.length) return -1;
    final n = _minLocal(byteCount, _bytes.length - _pos);
    sink.writeBytes(Uint8List.sublistView(_bytes, _pos, _pos + n));
    _pos += n;
    return n;
  }

  @override
  void close() {
    closeCount++;
  }
}

final class _AsyncTrackSource implements AsyncSource {
  _AsyncTrackSource(List<int> values) : _bytes = Uint8List.fromList(values);

  final Uint8List _bytes;
  int _pos = 0;
  int closeCount = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    await Future<void>.delayed(Duration.zero);
    if (_pos >= _bytes.length) return -1;
    final n = _minLocal(byteCount, _bytes.length - _pos);
    sink.writeBytes(Uint8List.sublistView(_bytes, _pos, _pos + n));
    _pos += n;
    return n;
  }

  @override
  Future<void> close() async {
    closeCount++;
  }
}

AsyncSource _asyncLimitedSourceFromList(
        List<int> values, int limit, bool strict) =>
    _AsyncTrackSource(values).limit(limit, throwIfSourceIsLonger: strict);

int _minLocal(int a, int b) => a < b ? a : b;
