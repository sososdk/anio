import 'package:anio/anio.dart';
import 'package:test/test.dart';

const int replacement = 0xFFFD;

void expectCodePoints(String hex, List<int> expected) {
  final actual = ByteString.decodeHex(hex).utf8().runes.toList();
  expect(actual, expected, reason: hex);
}

void main() {
  group('UTF-8', () {
    test('one byte characters', () {
      expectCodePoints('00', [0x00]);
      expectCodePoints('20', [0x20]);
      expectCodePoints('7e', [0x7E]);
      expectCodePoints('7f', [0x7F]);
    });

    test('two byte characters', () {
      expectCodePoints('c280', [0x0080]);
      expectCodePoints('c3bf', [0x00FF]);
      expectCodePoints('c480', [0x0100]);
      expectCodePoints('dfbf', [0x07FF]);
    });

    test('three byte characters', () {
      expectCodePoints('e0a080', [0x0800]);
      expectCodePoints('e0bfbf', [0x0FFF]);
      expectCodePoints('e18080', [0x1000]);
      expectCodePoints('e1bfbf', [0x1FFF]);
      expectCodePoints('ed8080', [0xD000]);
      expectCodePoints('ed9fbf', [0xD7FF]);
      expectCodePoints('ee8080', [0xE000]);
      expectCodePoints('eebfbf', [0xEFFF]);
      expectCodePoints('ef8080', [0xF000]);
      expectCodePoints('efbfbf', [0xFFFF]);
    });

    test('four byte characters', () {
      expectCodePoints('f0908080', [0x10000]);
      expectCodePoints('f48fbfbf', [0x10FFFF]);
    });

    test('unknown bytes', () {
      expectCodePoints('f8', [replacement]);
      expectCodePoints('f0f8', [replacement, replacement]);
      expectCodePoints('ff', [replacement]);
      expectCodePoints('f0ff', [replacement, replacement]);
      expectCodePoints('80', [replacement]);
      expectCodePoints('bf', [replacement]);
    });

    test('overlong sequences', () {
      expectCodePoints('c080', [replacement]);
      expectCodePoints('e08080', [replacement]);
      expectCodePoints('f0808080', [replacement]);
      expectCodePoints('c1bf', [replacement]);
      expectCodePoints('e09fbf', [replacement]);
      expectCodePoints('f08fbfbf', [replacement]);
    });

    test('surrogate sequences', () {
      expectCodePoints('eda080', [replacement]);
      expectCodePoints('edb080', [replacement]);
      expectCodePoints('edbfbf', [replacement]);
      expectCodePoints('edb080edb080', [replacement, replacement]);
      expectCodePoints('eda080eda080', [replacement, replacement]);
      expectCodePoints('edb080eda080', [replacement, replacement]);
    });

    test('surrogate pairs and following bytes', () {
      expectCodePoints('f090ee8080', [replacement, 0xE000]);
      expectCodePoints('f09061', [replacement, 0x61]);
    });

    test('encoding strings and code points', () {
      expect(ByteString.encodeUtf8('\u0000').hex(), '00');
      expect(ByteString.encodeUtf8(' ').hex(), '20');
      expect(ByteString.encodeUtf8('~').hex(), '7e');
      expect(ByteString.encodeUtf8('\u007f').hex(), '7f');
      expect(ByteString.encodeUtf8('\u0080').hex(), 'c280');
      expect(ByteString.encodeUtf8('\u07ff').hex(), 'dfbf');
      expect(ByteString.encodeUtf8('\u0800').hex(), 'e0a080');
      expect(ByteString.encodeUtf8('\ud7ff').hex(), 'ed9fbf');
      expect(ByteString.encodeUtf8('\ue000').hex(), 'ee8080');
      expect(ByteString.encodeUtf8('\uffff').hex(), 'efbfbf');
      expect(ByteString.encodeUtf8('\u{10000}').hex(), 'f0908080');
      expect(ByteString.encodeUtf8('\u{10ffff}').hex(), 'f48fbfbf');
    });

    test('unpaired surrogates encode as question mark', () {
      expect(ByteString.encodeUtf8('\ud800').hex(), '3f');
      expect(ByteString.encodeUtf8('\udc00').hex(), '3f');
      expect(ByteString.encodeUtf8('\udfff').hex(), '3f');
      expect(ByteString.encodeUtf8('\ud800\ue000').hex(), '3fee8080');
      expect(ByteString.encodeUtf8('\ud800a').hex(), '3f61');
      expect(ByteString.encodeUtf8('\udc00\udc00').hex(), '3f3f');
      expect(ByteString.encodeUtf8('\ud800\ud800').hex(), '3f3f');
      expect(ByteString.encodeUtf8('\udc00\ud800').hex(), '3f3f');
    });

    test('writeUtf8CodePoint', () {
      final buffer = Buffer();
      buffer
        ..writeUtf8CodePoint(0x00)
        ..writeUtf8CodePoint(0x7F)
        ..writeUtf8CodePoint(0x80)
        ..writeUtf8CodePoint(0x7FF)
        ..writeUtf8CodePoint(0x800)
        ..writeUtf8CodePoint(0xFFFF)
        ..writeUtf8CodePoint(0x10000)
        ..writeUtf8CodePoint(0x10FFFF);
      expect(buffer.readString(),
          '\u0000\u007f\u0080\u07ff\u0800\uffff\u{10000}\u{10ffff}');
      buffer.writeUtf8CodePoint(0xD800);
      expect(buffer.readString(), '?');
      buffer.writeUtf8CodePoint(0xDFFF);
      expect(buffer.readString(), '?');
      expect(() => buffer.writeUtf8CodePoint(0x110000), throwsArgumentError);
      expect(() => buffer.writeUtf8CodePoint(-1), throwsArgumentError);
    });

    test('readUtf8CodePoint on malformed bytes', () {
      final leading = Buffer()..writeByte(0xBF);
      expect(leading.readUtf8CodePoint(), replacement);
      expect(leading.exhausted(), isTrue);

      final nonContinuation = Buffer()
        ..writeBytes(ByteString.decodeHex('df20').toByteArray());
      expect(nonContinuation.readUtf8CodePoint(), replacement);
      expect(nonContinuation.readUtf8CodePoint(), 0x20);
      expect(nonContinuation.exhausted(), isTrue);

      final tooLarge = Buffer()
        ..writeBytes(ByteString.decodeHex('f888808080').toByteArray());
      for (var i = 0; i < 5; i++) {
        expect(tooLarge.readUtf8CodePoint(), replacement);
      }
      expect(tooLarge.exhausted(), isTrue);

      final beyondMax = Buffer()
        ..writeBytes(ByteString.decodeHex('f4908080').toByteArray());
      expect(beyondMax.readUtf8CodePoint(), replacement);
      expect(beyondMax.exhausted(), isTrue);

      final surrogate = Buffer()
        ..writeBytes(ByteString.decodeHex('eda080').toByteArray());
      expect(surrogate.readUtf8CodePoint(), replacement);
      expect(surrogate.exhausted(), isTrue);

      final overlong = Buffer()
        ..writeBytes(ByteString.decodeHex('c080').toByteArray());
      expect(overlong.readUtf8CodePoint(), replacement);
      expect(overlong.exhausted(), isTrue);
    });

    test('readUtf8CodePoint throws on empty and truncated', () {
      expect(() => Buffer().readUtf8CodePoint(), throwsA(isA<EOFException>()));
      final truncated = Buffer()..writeByte(0xDF);
      expect(() => truncated.readUtf8CodePoint(), throwsA(isA<EOFException>()));
      expect(truncated.exhausted(), isFalse);
      final truncated3 = Buffer()
        ..writeBytes(ByteString.decodeHex('e282').toByteArray());
      expect(
          () => truncated3.readUtf8CodePoint(), throwsA(isA<EOFException>()));
      expect(truncated3.length, 2);
    });

    test('readString replaces malformed sequences', () {
      expect(ByteString.decodeHex('f8').utf8(), '\uFFFD');
      expect(ByteString.decodeHex('f0f8').utf8(), '\uFFFD\uFFFD');
      expect(ByteString.decodeHex('f0ff').utf8(), '\uFFFD\uFFFD');
      expect(ByteString.decodeHex('c080').utf8(), '\uFFFD');
      expect(ByteString.decodeHex('e08080').utf8(), '\uFFFD');
      expect(ByteString.decodeHex('f0808080').utf8(), '\uFFFD');
      expect(ByteString.decodeHex('eda080').utf8(), '\uFFFD');
      expect(ByteString.decodeHex('f090ee8080').utf8(), '\uFFFD\ue000');
      expect(ByteString.decodeHex('f09061').utf8(), '\uFFFDa');
    });

    test('readString spanning segments', () {
      final buffer = Buffer()
        ..writeString('a' * 8191)
        ..writeString('€')
        ..writeString('b');
      expect(buffer.readString(), '${'a' * 8191}€b');
    });

    test('writeString slices and invalid bounds', () {
      final buffer = Buffer()..writeString('təˈranəˌsôr', start: 3, end: 7);
      expect(buffer.readString(), 'ranə');
      expect(() => buffer.writeString('abc', start: -1), throwsRangeError);
      expect(
          () => buffer.writeString('abc', start: 2, end: 1), throwsRangeError);
      expect(() => buffer.writeString('abc', end: 4), throwsRangeError);
    });
  });
}
