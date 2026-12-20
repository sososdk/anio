import 'package:anio/anio.dart';
import 'package:test/test.dart';

final bool _isJs = identical(1, 1.0);

final class _OneByteSource implements Source {
  _OneByteSource(this.data);

  final Buffer data;

  @override
  int read(Buffer sink, int byteCount) =>
      data.read(sink, byteCount < 1 ? byteCount : 1);

  @override
  void close() {}
}

BufferedSource slow(Buffer data) => _OneByteSource(data).buffer();

void main() {
  group('Decimal and hexadecimal numbers', () {
    test('hex values', () {
      void check(String hex, int expected) {
        final buffer = Buffer()..writeString(hex);
        expect(buffer.readHexadecimalUnsignedLong(), expected);
        final source = slow(Buffer()..writeString(hex));
        expect(source.readHexadecimalUnsignedLong(), expected);
      }

      check('0000000000000000', 0);
      check('0000000000000001', 1);
      check('FF', 0xFF);
      check('00000000000000001', 1);
      check('0000000000000000ffffffffffffffff', -1);
    });

    test('hex 64-bit values', () {
      void check(String hex, int expected) {
        final buffer = Buffer()..writeString(hex);
        expect(buffer.readHexadecimalUnsignedLong(), expected);
        final source = slow(Buffer()..writeString(hex));
        expect(source.readHexadecimalUnsignedLong(), expected);
      }

      check('7999999999999999', BigInt.parse('0x7999999999999999').toInt());
      check(
        '00000000000000007fffffffffffffff',
        BigInt.parse('0x7fffffffffffffff').toInt(),
      );
    }, skip: _isJs);

    test('hex across segments', () {
      final buffer = Buffer()
        ..writeString('a' * (8192 - 8))
        ..writeString('FFFFFFFFFFFFFFFF');
      buffer.skip(8192 - 8);
      expect(buffer.readHexadecimalUnsignedLong(), -1);

      final source = slow(Buffer()
        ..writeString('a' * (8192 - 8))
        ..writeString('FFFFFFFFFFFFFFFF'));
      source.skip(8192 - 8);
      expect(source.readHexadecimalUnsignedLong(), -1);
    });

    test('hex errors', () {
      final tooLong = Buffer()..writeString('fffffffffffffffff');
      expect(
        () => tooLong.readHexadecimalUnsignedLong(),
        throwsA(isA<FormatException>().having((e) => e.message, 'message',
            'Number too large: fffffffffffffffff')),
      );

      final tooShort = Buffer()..writeString(' ');
      expect(
        () => tooShort.readHexadecimalUnsignedLong(),
        throwsA(isA<FormatException>().having((e) => e.message, 'message',
            'Expected leading [0-9a-fA-F] character but was 0x20')),
      );

      expect(() => Buffer().readHexadecimalUnsignedLong(),
          throwsA(isA<EOFException>()));

      final source = slow(Buffer()..writeString('fffffffffffffffff'));
      expect(() => source.readHexadecimalUnsignedLong(),
          throwsA(isA<FormatException>()));
    });

    test('decimal values', () {
      void check(String value, int expected) {
        final buffer = Buffer()..writeString(value);
        expect(buffer.readDecimalLong(), expected);
        final source = slow(Buffer()..writeString(value));
        expect(source.readDecimalLong(), expected);
      }

      check('-1', -1);
      check('0', 0);
      check('1', 1);
      check('1234567890', 1234567890);
      check('00000001', 1);
      check('-000001', -1);
      check('00000000000000001', 1);
    });

    test('decimal across segments', () {
      final buffer = Buffer()
        ..writeString('a' * (8192 - 8))
        ..writeString('1234567890123456')
        ..writeString('zzz');
      buffer.skip(8192 - 8);
      expect(buffer.readDecimalLong(), 1234567890123456);
      expect(buffer.readString(), 'zzz');

      final source = slow(Buffer()
        ..writeString('a' * (8192 - 8))
        ..writeString('1234567890123456')
        ..writeString('zzz'));
      source.skip(8192 - 8);
      expect(source.readDecimalLong(), 1234567890123456);
      expect(source.readString(), 'zzz');
    });

    test('decimal errors', () {
      final tooLong = Buffer()..writeString('12345678901234567890');
      expect(
        () => tooLong.readDecimalLong(),
        throwsA(isA<FormatException>().having((e) => e.message, 'message',
            'Number too large: 12345678901234567890')),
      );

      final tooHigh = Buffer()..writeString('9223372036854775808');
      expect(
        () => tooHigh.readDecimalLong(),
        throwsA(isA<FormatException>().having((e) => e.message, 'message',
            'Number too large: 9223372036854775808')),
      );

      final tooLow = Buffer()..writeString('-9223372036854775809');
      expect(
        () => tooLow.readDecimalLong(),
        throwsA(isA<FormatException>().having((e) => e.message, 'message',
            'Number too large: -9223372036854775809')),
      );

      final tooShort = Buffer()..writeString(' ');
      expect(
        () => tooShort.readDecimalLong(),
        throwsA(isA<FormatException>().having((e) => e.message, 'message',
            "Expected a digit or '-' but was 0x20")),
      );

      expect(() => Buffer().readDecimalLong(), throwsA(isA<EOFException>()));
      expect(() => (Buffer()..writeString('-')).readDecimalLong(),
          throwsA(isA<EOFException>()));
      expect(() => (Buffer()..writeString('- ')).readDecimalLong(),
          throwsFormatException);

      final source = slow(Buffer()..writeString('12345678901234567890'));
      expect(() => source.readDecimalLong(), throwsFormatException);
    });

    test('decimal with many leading zeros', () {
      final value = '0' * (8192 + 1) + '1';
      final buffer = Buffer()..writeString(value);
      expect(buffer.readDecimalLong(), 1);
      final source = slow(Buffer()..writeString(value));
      expect(source.readDecimalLong(), 1);
    });

    test('decimal writes', () {
      final buffer = Buffer();
      buffer
        ..writeDecimalLong(0)
        ..writeString(',')
        ..writeDecimalLong(-1)
        ..writeString(',')
        ..writeDecimalLong(1234567890);
      expect(buffer.readString(), '0,-1,1234567890');
    });

    test('decimal 64-bit writes', () {
      final max = BigInt.parse('9223372036854775807').toInt();
      final min = BigInt.parse('-9223372036854775808').toInt();
      final buffer = Buffer();
      buffer
        ..writeDecimalLong(max)
        ..writeString(',')
        ..writeDecimalLong(min);
      expect(buffer.readString(), '9223372036854775807,-9223372036854775808');
    }, skip: _isJs);
  });
}
