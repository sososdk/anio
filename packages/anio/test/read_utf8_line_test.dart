import 'package:anio/anio.dart';
import 'package:test/test.dart';

final class _SlowSource implements Source {
  _SlowSource(this.data);

  final Buffer data;

  @override
  int read(Buffer sink, int byteCount) {
    final count = byteCount < 1 ? byteCount : 1;
    return data.read(sink, count);
  }

  @override
  void close() {}
}

BufferedSource slow(Buffer data) => _SlowSource(data).buffer();

void main() {
  group('Buffer readLine', () {
    test('read lines', () {
      final data = Buffer()..writeString('abc\ndef\n');
      expect(data.readLineStrict(), 'abc');
      expect(data.readLineStrict(), 'def');
      try {
        data.readLineStrict();
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message, '\\n not found: limit=0 content=…');
      }
    });

    test('limits', () {
      final data = Buffer();
      for (final len in [1, 8190, 8191, 8192, 81920]) {
        data
          ..writeString('a' * len)
          ..writeString('\n');
        expect(data.readLineStrict(limit: len).length, len);
        data.readString();
        data
          ..writeString('a' * len)
          ..writeString('\n')
          ..writeString('a' * len);
        expect(data.readLineStrict(limit: len).length, len);
        data.readString();
        data
          ..writeString('a' * len)
          ..writeString('\r\n');
        expect(data.readLineStrict(limit: len).length, len);
        data.readString();
        data
          ..writeString('a' * len)
          ..writeString('\r\n')
          ..writeString('a' * len);
        expect(data.readLineStrict(limit: len).length, len);
        data.readString();
      }
    });

    test('no bytes consumed on failure', () {
      final data = Buffer()..writeString('abc\n');
      try {
        data.readLineStrict(limit: 2);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message!.startsWith('\\n not found: limit=2 content=61626'),
            isTrue);
      }
      expect(data.readLineStrict(limit: 3), 'abc');
    });

    test('empty string', () {
      final data = Buffer()..writeString('\r\nabc');
      expect(data.readLineStrict(limit: 0), '');
      expect(data.readString(), 'abc');
    });

    test('non-positive limit', () {
      final data = Buffer()..writeString('\r\n');
      expect(() => data.readLineStrict(limit: -1), throwsRangeError);
    });

    test('eof exception provides limited content', () {
      final data = Buffer()..writeString('aaaaaaaabbbbbbbbccccccccdddddddde');
      try {
        data.readLineStrict();
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(
            e.message,
            '\\n not found: limit=33 '
            'content=616161616161616162626262626262626363636363636363'
            '6464646464646464…');
      }
    });

    test('newline at end', () {
      final data = Buffer();
      data.writeString('abc\n');
      expect(data.readLineStrict(limit: 3), 'abc');
      expect(data.exhausted(), isTrue);
      data.writeString('abc\r\n');
      expect(data.readLineStrict(limit: 3), 'abc');
      expect(data.exhausted(), isTrue);
      data.writeString('abc\r');
      try {
        data.readLineStrict(limit: 3);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message, '\\n not found: limit=3 content=6162630d…');
      }
      data.readString();
      data.writeString('abc');
      try {
        data.readLineStrict(limit: 3);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message, '\\n not found: limit=3 content=616263…');
      }
    });

    test('empty lines', () {
      final data = Buffer()..writeString('\n\n\n');
      expect(data.readLineStrict(), '');
      expect(data.readLineStrict(), '');
      expect(data.readLineStrict(), '');
      expect(data.exhausted(), isTrue);
    });

    test('CR dropped preceding LF', () {
      final data = Buffer()..writeString('abc\r\ndef\r\nghi\rjkl\r\n');
      expect(data.readLineStrict(), 'abc');
      expect(data.readLineStrict(), 'def');
      expect(data.readLineStrict(), 'ghi\rjkl');
    });

    test('readLine compatible', () {
      final data = Buffer()..writeString('abc\ndef');
      expect(data.readLine(), 'abc');
      expect(data.readLine(), 'def');
      expect(data.readLine(), isNull);

      final data2 = Buffer()..writeString('abc\ndef\n');
      expect(data2.readLine(), 'abc');
      expect(data2.readLine(), 'def');
      expect(data2.readLine(), isNull);
    });
  });

  group('BufferedSource readLine', () {
    test('read lines', () {
      final data = Buffer()..writeString('abc\ndef\n');
      final source = slow(data);
      expect(source.readLineStrict(), 'abc');
      expect(source.readLineStrict(), 'def');
      try {
        source.readLineStrict();
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message, '\\n not found: limit=0 content=…');
      }
    });

    test('limits', () {
      final data = Buffer();
      final source = slow(data);
      for (final len in [1, 8190, 8191, 8192, 81920]) {
        data
          ..writeString('a' * len)
          ..writeString('\n');
        expect(source.readLineStrict(limit: len).length, len);
        source.readString();
        data
          ..writeString('a' * len)
          ..writeString('\n')
          ..writeString('a' * len);
        expect(source.readLineStrict(limit: len).length, len);
        source.readString();
        data
          ..writeString('a' * len)
          ..writeString('\r\n');
        expect(source.readLineStrict(limit: len).length, len);
        source.readString();
        data
          ..writeString('a' * len)
          ..writeString('\r\n')
          ..writeString('a' * len);
        expect(source.readLineStrict(limit: len).length, len);
        source.readString();
      }
    });

    test('no bytes consumed on failure', () {
      final data = Buffer()..writeString('abc\n');
      final source = slow(data);
      try {
        source.readLineStrict(limit: 2);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message!.startsWith('\\n not found: limit=2 content=61626'),
            isTrue);
      }
      expect(source.readLineStrict(limit: 3), 'abc');
    });

    test('empty string and non-positive limit', () {
      final data = Buffer()..writeString('\r\nabc');
      final source = slow(data);
      expect(source.readLineStrict(limit: 0), '');
      expect(source.readString(), 'abc');
      final data2 = Buffer()..writeString('\r\n');
      expect(() => slow(data2).readLineStrict(limit: -1), throwsRangeError);
    });

    test('eof content and newline at end', () {
      final data = Buffer()..writeString('aaaaaaaabbbbbbbbccccccccdddddddde');
      final source = slow(data);
      try {
        source.readLineStrict();
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(
            e.message,
            '\\n not found: limit=33 '
            'content=616161616161616162626262626262626363636363636363'
            '6464646464646464…');
      }

      final data2 = Buffer();
      final source2 = slow(data2);
      data2.writeString('abc\n');
      expect(source2.readLineStrict(limit: 3), 'abc');
      expect(source2.exhausted(), isTrue);
      data2.writeString('abc\r\n');
      expect(source2.readLineStrict(limit: 3), 'abc');
      expect(source2.exhausted(), isTrue);
      data2.writeString('abc\r');
      try {
        source2.readLineStrict(limit: 3);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message, '\\n not found: limit=3 content=6162630d…');
      }
      source2.readString();
      data2.writeString('abc');
      try {
        source2.readLineStrict(limit: 3);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message, '\\n not found: limit=3 content=616263…');
      }
    });

    test('empty lines, CR and compatible', () {
      final data = Buffer()..writeString('\n\n\n');
      final source = slow(data);
      expect(source.readLineStrict(), '');
      expect(source.readLineStrict(), '');
      expect(source.readLineStrict(), '');
      expect(source.exhausted(), isTrue);

      final data2 = Buffer()..writeString('abc\r\ndef\r\nghi\rjkl\r\n');
      final source2 = slow(data2);
      expect(source2.readLineStrict(), 'abc');
      expect(source2.readLineStrict(), 'def');
      expect(source2.readLineStrict(), 'ghi\rjkl');

      final data3 = Buffer()..writeString('abc\ndef');
      final source3 = slow(data3);
      expect(source3.readLine(), 'abc');
      expect(source3.readLine(), 'def');
      expect(source3.readLine(), isNull);

      final data4 = Buffer()..writeString('abc\ndef\n');
      final source4 = slow(data4);
      expect(source4.readLine(), 'abc');
      expect(source4.readLine(), 'def');
      expect(source4.readLine(), isNull);
    });
  });
}
