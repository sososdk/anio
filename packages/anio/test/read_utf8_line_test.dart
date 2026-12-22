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
  group('Buffer readUtf8Line', () {
    test('read lines', () {
      final data = Buffer()..writeString('abc\ndef\n');
      expect(data.readUtf8LineStrict(), 'abc');
      expect(data.readUtf8LineStrict(), 'def');
      try {
        data.readUtf8LineStrict();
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
        expect(data.readUtf8LineStrict(limit: len).length, len);
        data.readString();
        data
          ..writeString('a' * len)
          ..writeString('\n')
          ..writeString('a' * len);
        expect(data.readUtf8LineStrict(limit: len).length, len);
        data.readString();
        data
          ..writeString('a' * len)
          ..writeString('\r\n');
        expect(data.readUtf8LineStrict(limit: len).length, len);
        data.readString();
        data
          ..writeString('a' * len)
          ..writeString('\r\n')
          ..writeString('a' * len);
        expect(data.readUtf8LineStrict(limit: len).length, len);
        data.readString();
      }
    });

    test('no bytes consumed on failure', () {
      final data = Buffer()..writeString('abc\n');
      try {
        data.readUtf8LineStrict(limit: 2);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message!.startsWith('\\n not found: limit=2 content=61626'),
            isTrue);
      }
      expect(data.readUtf8LineStrict(limit: 3), 'abc');
    });

    test('empty string', () {
      final data = Buffer()..writeString('\r\nabc');
      expect(data.readUtf8LineStrict(limit: 0), '');
      expect(data.readString(), 'abc');
    });

    test('non-positive limit', () {
      final data = Buffer()..writeString('\r\n');
      expect(() => data.readUtf8LineStrict(limit: -1), throwsRangeError);
    });

    test('eof exception provides limited content', () {
      final data = Buffer()..writeString('aaaaaaaabbbbbbbbccccccccdddddddde');
      try {
        data.readUtf8LineStrict();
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
      expect(data.readUtf8LineStrict(limit: 3), 'abc');
      expect(data.exhausted(), isTrue);
      data.writeString('abc\r\n');
      expect(data.readUtf8LineStrict(limit: 3), 'abc');
      expect(data.exhausted(), isTrue);
      data.writeString('abc\r');
      try {
        data.readUtf8LineStrict(limit: 3);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message, '\\n not found: limit=3 content=6162630d…');
      }
      data.readString();
      data.writeString('abc');
      try {
        data.readUtf8LineStrict(limit: 3);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message, '\\n not found: limit=3 content=616263…');
      }
    });

    test('empty lines', () {
      final data = Buffer()..writeString('\n\n\n');
      expect(data.readUtf8LineStrict(), '');
      expect(data.readUtf8LineStrict(), '');
      expect(data.readUtf8LineStrict(), '');
      expect(data.exhausted(), isTrue);
    });

    test('CR dropped preceding LF', () {
      final data = Buffer()..writeString('abc\r\ndef\r\nghi\rjkl\r\n');
      expect(data.readUtf8LineStrict(), 'abc');
      expect(data.readUtf8LineStrict(), 'def');
      expect(data.readUtf8LineStrict(), 'ghi\rjkl');
    });

    test('readUtf8Line compatible', () {
      final data = Buffer()..writeString('abc\ndef');
      expect(data.readUtf8Line(), 'abc');
      expect(data.readUtf8Line(), 'def');
      expect(data.readUtf8Line(), isNull);

      final data2 = Buffer()..writeString('abc\ndef\n');
      expect(data2.readUtf8Line(), 'abc');
      expect(data2.readUtf8Line(), 'def');
      expect(data2.readUtf8Line(), isNull);
    });
  });

  group('BufferedSource readUtf8Line', () {
    test('read lines', () {
      final data = Buffer()..writeString('abc\ndef\n');
      final source = slow(data);
      expect(source.readUtf8LineStrict(), 'abc');
      expect(source.readUtf8LineStrict(), 'def');
      try {
        source.readUtf8LineStrict();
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
        expect(source.readUtf8LineStrict(limit: len).length, len);
        source.readString();
        data
          ..writeString('a' * len)
          ..writeString('\n')
          ..writeString('a' * len);
        expect(source.readUtf8LineStrict(limit: len).length, len);
        source.readString();
        data
          ..writeString('a' * len)
          ..writeString('\r\n');
        expect(source.readUtf8LineStrict(limit: len).length, len);
        source.readString();
        data
          ..writeString('a' * len)
          ..writeString('\r\n')
          ..writeString('a' * len);
        expect(source.readUtf8LineStrict(limit: len).length, len);
        source.readString();
      }
    });

    test('no bytes consumed on failure', () {
      final data = Buffer()..writeString('abc\n');
      final source = slow(data);
      try {
        source.readUtf8LineStrict(limit: 2);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message!.startsWith('\\n not found: limit=2 content=61626'),
            isTrue);
      }
      expect(source.readUtf8LineStrict(limit: 3), 'abc');
    });

    test('empty string and non-positive limit', () {
      final data = Buffer()..writeString('\r\nabc');
      final source = slow(data);
      expect(source.readUtf8LineStrict(limit: 0), '');
      expect(source.readString(), 'abc');
      final data2 = Buffer()..writeString('\r\n');
      expect(() => slow(data2).readUtf8LineStrict(limit: -1), throwsRangeError);
    });

    test('eof content and newline at end', () {
      final data = Buffer()..writeString('aaaaaaaabbbbbbbbccccccccdddddddde');
      final source = slow(data);
      try {
        source.readUtf8LineStrict();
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
      expect(source2.readUtf8LineStrict(limit: 3), 'abc');
      expect(source2.exhausted(), isTrue);
      data2.writeString('abc\r\n');
      expect(source2.readUtf8LineStrict(limit: 3), 'abc');
      expect(source2.exhausted(), isTrue);
      data2.writeString('abc\r');
      try {
        source2.readUtf8LineStrict(limit: 3);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message, '\\n not found: limit=3 content=6162630d…');
      }
      source2.readString();
      data2.writeString('abc');
      try {
        source2.readUtf8LineStrict(limit: 3);
        fail('expected EOF');
      } on EOFException catch (e) {
        expect(e.message, '\\n not found: limit=3 content=616263…');
      }
    });

    test('empty lines, CR and compatible', () {
      final data = Buffer()..writeString('\n\n\n');
      final source = slow(data);
      expect(source.readUtf8LineStrict(), '');
      expect(source.readUtf8LineStrict(), '');
      expect(source.readUtf8LineStrict(), '');
      expect(source.exhausted(), isTrue);

      final data2 = Buffer()..writeString('abc\r\ndef\r\nghi\rjkl\r\n');
      final source2 = slow(data2);
      expect(source2.readUtf8LineStrict(), 'abc');
      expect(source2.readUtf8LineStrict(), 'def');
      expect(source2.readUtf8LineStrict(), 'ghi\rjkl');

      final data3 = Buffer()..writeString('abc\ndef');
      final source3 = slow(data3);
      expect(source3.readUtf8Line(), 'abc');
      expect(source3.readUtf8Line(), 'def');
      expect(source3.readUtf8Line(), isNull);

      final data4 = Buffer()..writeString('abc\ndef\n');
      final source4 = slow(data4);
      expect(source4.readUtf8Line(), 'abc');
      expect(source4.readUtf8Line(), 'def');
      expect(source4.readUtf8Line(), isNull);
    });
  });
}
