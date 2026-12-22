import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

Uint8List bytes(List<int> values) => Uint8List.fromList(values);

void main() {
  group('ByteString', () {
    test('get and length', () {
      final actual = ByteString.encodeUtf8('abc');
      expect(actual.length, 3);
      expect(actual.length, 3);
      expect(actual[0], 0x61);
      expect(actual[1], 0x62);
      expect(actual[2], 0x63);
      expect(() => actual[-1], throwsRangeError);
      expect(() => actual[3], throwsRangeError);
    });

    test('operator [] returns unsigned bytes matching iteration', () {
      final value = ByteString.decodeHex('ab12ff');
      expect(value[0], 0xab);
      expect(value[1], 0x12);
      expect(value[2], 0xff);
      expect(value.toList(), [0xab, 0x12, 0xff]);
      expect(value.first, value[0]);
      expect(value.contains(0xff), isTrue);
    });

    test('startsWith ByteString', () {
      final value = ByteString.decodeHex('112233');
      expect(value.startsWith(ByteString.decodeHex('')), isTrue);
      expect(value.startsWith(ByteString.decodeHex('11')), isTrue);
      expect(value.startsWith(ByteString.decodeHex('1122')), isTrue);
      expect(value.startsWith(ByteString.decodeHex('112233')), isTrue);
      expect(value.startsWith(ByteString.decodeHex('2233')), isFalse);
      expect(value.startsWith(ByteString.decodeHex('11223344')), isFalse);
      expect(value.startsWith(ByteString.decodeHex('112244')), isFalse);
    });

    test('endsWith ByteString', () {
      final value = ByteString.decodeHex('112233');
      expect(value.endsWith(ByteString.decodeHex('')), isTrue);
      expect(value.endsWith(ByteString.decodeHex('33')), isTrue);
      expect(value.endsWith(ByteString.decodeHex('2233')), isTrue);
      expect(value.endsWith(ByteString.decodeHex('112233')), isTrue);
      expect(value.endsWith(ByteString.decodeHex('1122')), isFalse);
      expect(value.endsWith(ByteString.decodeHex('00112233')), isFalse);
      expect(value.endsWith(ByteString.decodeHex('002233')), isFalse);
    });

    test('startsWith and endsWith byte arrays', () {
      final value = ByteString.decodeHex('112233');
      expect(value.startsWith(bytes([])), isTrue);
      expect(value.startsWith(bytes([0x11])), isTrue);
      expect(value.startsWith(bytes([0x11, 0x22])), isTrue);
      expect(value.startsWith(bytes([0x11, 0x22, 0x33])), isTrue);
      expect(value.startsWith(bytes([0x22, 0x33])), isFalse);
      expect(value.endsWith(bytes([0x33])), isTrue);
      expect(value.endsWith(bytes([0x22, 0x33])), isTrue);
      expect(value.endsWith(bytes([0x11, 0x22])), isFalse);
    });

    test('indexOf ByteString', () {
      final value = ByteString.decodeHex('112233');
      expect(value.indexOf(ByteString.decodeHex('112233')), 0);
      expect(value.indexOf(ByteString.decodeHex('1122')), 0);
      expect(value.indexOf(ByteString.decodeHex('11')), 0);
      expect(value.indexOf(ByteString.decodeHex('11'), 0), 0);
      expect(value.indexOf(ByteString.decodeHex('')), 0);
      expect(value.indexOf(ByteString.decodeHex(''), 0), 0);
      expect(value.indexOf(ByteString.decodeHex('2233')), 1);
      expect(value.indexOf(ByteString.decodeHex('22')), 1);
      expect(value.indexOf(ByteString.decodeHex('22'), 1), 1);
      expect(value.indexOf(ByteString.decodeHex(''), 1), 1);
      expect(value.indexOf(ByteString.decodeHex('33')), 2);
      expect(value.indexOf(ByteString.decodeHex('33'), 2), 2);
      expect(value.indexOf(ByteString.decodeHex(''), 2), 2);
      expect(value.indexOf(ByteString.decodeHex(''), 3), 3);
      expect(value.indexOf(ByteString.decodeHex('112233'), 1), -1);
      expect(value.indexOf(ByteString.decodeHex('44')), -1);
      expect(value.indexOf(ByteString.decodeHex('11223344')), -1);
      expect(value.indexOf(ByteString.decodeHex('112244')), -1);
      expect(value.indexOf(ByteString.decodeHex('2233'), 2), -1);
      expect(value.indexOf(ByteString.decodeHex('33'), 3), -1);
      expect(value.indexOf(ByteString.decodeHex(''), 4), -1);
    });

    test('indexOf with offsets', () {
      final value = ByteString.decodeHex('112233112233');
      expect(value.indexOf(ByteString.decodeHex('112233'), -1), 0);
      expect(value.indexOf(ByteString.decodeHex('112233'), 0), 0);
      expect(value.indexOf(ByteString.decodeHex('112233')), 0);
      expect(value.indexOf(ByteString.decodeHex('112233'), 1), 3);
      expect(value.indexOf(ByteString.decodeHex('112233'), 2), 3);
      expect(value.indexOf(ByteString.decodeHex('112233'), 3), 3);
      expect(value.indexOf(ByteString.decodeHex('112233'), 4), -1);
    });

    test('indexOf byte array', () {
      final value = ByteString.decodeHex('112233');
      expect(value.indexOf(bytes([0x11, 0x22, 0x33])), 0);
      expect(value.indexOf(bytes([0x22, 0x33])), 1);
      expect(value.indexOf(bytes([0x33])), 2);
      expect(value.indexOf(bytes([0x11, 0x22, 0x44])), -1);
    });

    test('lastIndexOf ByteString', () {
      final value = ByteString.decodeHex('112233');
      expect(value.lastIndexOf(ByteString.decodeHex('112233')), 0);
      expect(value.lastIndexOf(ByteString.decodeHex('1122')), 0);
      expect(value.lastIndexOf(ByteString.decodeHex('11')), 0);
      expect(value.lastIndexOf(ByteString.decodeHex('11'), 3), 0);
      expect(value.lastIndexOf(ByteString.decodeHex('11'), 0), 0);
      expect(value.lastIndexOf(ByteString.decodeHex(''), 0), 0);
      expect(value.lastIndexOf(ByteString.decodeHex('2233')), 1);
      expect(value.lastIndexOf(ByteString.decodeHex('22')), 1);
      expect(value.lastIndexOf(ByteString.decodeHex('22'), 3), 1);
      expect(value.lastIndexOf(ByteString.decodeHex('22'), 1), 1);
      expect(value.lastIndexOf(ByteString.decodeHex(''), 1), 1);
      expect(value.lastIndexOf(ByteString.decodeHex('33')), 2);
      expect(value.lastIndexOf(ByteString.decodeHex('33'), 3), 2);
      expect(value.lastIndexOf(ByteString.decodeHex('33'), 2), 2);
      expect(value.lastIndexOf(ByteString.decodeHex(''), 2), 2);
      expect(value.lastIndexOf(ByteString.decodeHex(''), 3), 3);
      expect(value.lastIndexOf(ByteString.decodeHex('')), 3);
      expect(value.lastIndexOf(ByteString.decodeHex('112233'), -1), -1);
      expect(value.lastIndexOf(ByteString.decodeHex('112233'), -2), -1);
      expect(value.lastIndexOf(ByteString.decodeHex('44')), -1);
      expect(value.lastIndexOf(ByteString.decodeHex('11223344')), -1);
      expect(value.lastIndexOf(ByteString.decodeHex('112244')), -1);
      expect(value.lastIndexOf(ByteString.decodeHex('2233'), 0), -1);
      expect(value.lastIndexOf(ByteString.decodeHex('33'), 1), -1);
      expect(value.lastIndexOf(ByteString.decodeHex(''), -1), -1);
    });

    test('lastIndexOf byte array', () {
      final value = ByteString.decodeHex('112233');
      expect(value.lastIndexOf(bytes([0x11, 0x22, 0x33])), 0);
      expect(value.lastIndexOf(bytes([0x22, 0x33])), 1);
      expect(value.lastIndexOf(bytes([0x33])), 2);
      expect(value.lastIndexOf(bytes([])), 3);
    });

    test('equality and hashCode', () {
      final value = ByteString.decodeHex('000102');
      expect(value, ByteString.decodeHex('000102'));
      expect(value, isNot(ByteString.decodeHex('000201')));
      expect(ByteString.decodeHex(''), ByteString.empty);
      expect(ByteString.decodeHex(''), ByteString.of());
      expect(value.hashCode, ByteString.decodeHex('000102').hashCode);
    });

    test('constant time equality', () {
      final value = ByteString.decodeHex('000102');
      expect(value.equals(ByteString.decodeHex('000102'), constantTime: true),
          isTrue);
      expect(value.equals(ByteString.decodeHex('800102'), constantTime: true),
          isFalse);
      expect(value.equals(ByteString.decodeHex('000180'), constantTime: true),
          isFalse);
      expect(value.equals(ByteString.decodeHex('0001'), constantTime: true),
          isFalse);
      expect(value.equals(ByteString.decodeHex('00010203'), constantTime: true),
          isFalse);
      expect(ByteString.empty.equals(ByteString.empty, constantTime: true),
          isTrue);
      expect(
          ByteString.empty
              .equals(ByteString.decodeHex('00'), constantTime: true),
          isFalse);
    });

    test('non-constant time equality', () {
      final value = ByteString.decodeHex('000102');
      expect(value.equals(ByteString.decodeHex('000102'), constantTime: false),
          isTrue);
      expect(value.equals(ByteString.decodeHex('800102'), constantTime: false),
          isFalse);
      expect(value.equals(ByteString.decodeHex('000180'), constantTime: false),
          isFalse);
      expect(value.equals(ByteString.decodeHex('0001'), constantTime: false),
          isFalse);
      expect(
          value.equals(ByteString.decodeHex('00010203'), constantTime: false),
          isFalse);
    });

    test('utf8 decoding', () {
      expect(ByteString.encodeUtf8('hello').utf8(), 'hello');
      expect(ByteString.encodeUtf8('На берегу пустынных волн').utf8(),
          'На берегу пустынных волн');
      expect(ByteString.decodeHex('e282ac').utf8(), '€');
      expect(ByteString.decodeHex('f09f9880').utf8(), '😀');
      expect(ByteString.decodeHex('ff').utf8(), '\uFFFD');
      expect(ByteString.decodeHex('c080').utf8(), '\uFFFD');
    });

    test('toAsciiLowercase and toAsciiUppercase', () {
      expect(ByteString.encodeUtf8('hello').toAsciiUppercase().utf8(), 'HELLO');
      expect(ByteString.encodeUtf8('HELLO').toAsciiLowercase().utf8(), 'hello');
      expect(
          ByteString.encodeUtf8('aBc123').toAsciiUppercase().utf8(), 'ABC123');
      expect(
          ByteString.encodeUtf8('aBc123').toAsciiLowercase().utf8(), 'abc123');
      final unchanged = ByteString.encodeUtf8('123');
      expect(identical(unchanged.toAsciiUppercase(), unchanged), isTrue);
      expect(identical(unchanged.toAsciiLowercase(), unchanged), isTrue);
    });

    test('substring', () {
      final value = ByteString.encodeUtf8('Hello, World!');
      expect(value.substring(0), value);
      expect(value.substring(0, 5).utf8(), 'Hello');
      expect(value.substring(7).utf8(), 'World!');
      expect(value.substring(6, 6), ByteString.empty);
      expect(value.substring().utf8(), 'Hello, World!');
      expect(() => value.substring(-1), throwsRangeError);
      expect(() => value.substring(0, 14), throwsRangeError);
      expect(() => value.substring(8, 7), throwsRangeError);
    });

    test('hex encoding', () {
      expect(ByteString.of([0, 1, 2]).hex(), '000102');
      expect(ByteString.decodeHex('cafebabe').hex(), 'cafebabe');
      expect(ByteString.decodeHex('CAFEBABE').hex(), 'cafebabe');
    });

    test('hex decoding', () {
      expect(
          ByteString.decodeHex('CAFEBABE'), ByteString.of([-54, -2, -70, -66]));
      expect(ByteString.decodeHex('CAFEBABE', ignoreWhitespace: true),
          ByteString.of([-54, -2, -70, -66]));
      expect(() => ByteString.decodeHex(' C\tA\rFE\n B   AB\t\tE\r\n'),
          throwsFormatException);
      expect(
          ByteString.decodeHex(' C\tA\rFE\n B   AB\t\tE\r\n',
              ignoreWhitespace: true),
          ByteString.of([-54, -2, -70, -66]));
      expect(() => ByteString.decodeHex('aaa'), throwsFormatException);
      expect(() => ByteString.decodeHex('aa a', ignoreWhitespace: true),
          throwsFormatException);
      expect(() => ByteString.decodeHex('aaa', ignoreWhitespace: true),
          throwsFormatException);
      expect(() => ByteString.decodeHex('a\u0000'), throwsFormatException);
      expect(() => ByteString.decodeHex('a\u0000', ignoreWhitespace: true),
          throwsFormatException);
    });

    test('base64 encoding', () {
      expect(ByteString.empty.base64(), '');
      expect(ByteString.encodeUtf8('\u0000').base64(), 'AA==');
      expect(ByteString.encodeUtf8('\u0000\u0000').base64(), 'AAA=');
      expect(ByteString.encodeUtf8('\u0000\u0000\u0000').base64(), 'AAAA');
      expect(ByteString.empty.base64(includePadding: false), '');
      expect(
          ByteString.encodeUtf8('\u0000').base64(includePadding: false), 'AA');
      expect(
          ByteString.encodeUtf8('\u0000\u0000').base64(includePadding: false),
          'AAA');
      expect(
          ByteString.encodeUtf8('\u0000\u0000\u0000')
              .base64(includePadding: false),
          'AAAA');
    });

    test('base64Url encoding', () {
      expect(ByteString.empty.base64Url(), '');
      expect(ByteString.encodeUtf8('\u0000').base64Url(), 'AA==');
      expect(ByteString.encodeUtf8('\u0000\u0000').base64Url(), 'AAA=');
      expect(ByteString.encodeUtf8('\u0000\u0000\u0000').base64Url(), 'AAAA');
      expect(ByteString.empty.base64Url(includePadding: false), '');
      expect(ByteString.encodeUtf8('\u0000').base64Url(includePadding: false),
          'AA');
      expect(
          ByteString.encodeUtf8('\u0000\u0000')
              .base64Url(includePadding: false),
          'AAA');
      expect(
          ByteString.encodeUtf8('\u0000\u0000\u0000')
              .base64Url(includePadding: false),
          'AAAA');
    });

    test('base64 decoding', () {
      expect(ByteString.decodeBase64('====')!.utf8(), '');
      expect(ByteString.decodeBase64('AAAA====')!.utf8(), '\u0000\u0000\u0000');
      expect(ByteString.decodeBase64('')!.utf8(), '');
      expect(ByteString.decodeBase64('/==='), isNull);
      expect(ByteString.decodeBase64('//=='), ByteString.decodeHex('ff'));
      expect(ByteString.decodeBase64('__=='), ByteString.decodeHex('ff'));
      expect(ByteString.decodeBase64('///='), ByteString.decodeHex('ffff'));
      expect(ByteString.decodeBase64('___='), ByteString.decodeHex('ffff'));
      expect(ByteString.decodeBase64('////'), ByteString.decodeHex('ffffff'));
      expect(ByteString.decodeBase64('____'), ByteString.decodeHex('ffffff'));
      expect(ByteString.decodeBase64('////////'),
          ByteString.decodeHex('ffffffffffff'));
      expect(ByteString.decodeBase64('________'),
          ByteString.decodeHex('ffffffffffff'));
      expect(ByteString.decodeBase64('__//'), ByteString.decodeHex('ffffff'));
    });

    test('base64 decoding with whitespace', () {
      expect(ByteString.decodeBase64(' AA AA ')!.utf8(), '\u0000\u0000\u0000');
      expect(
          ByteString.decodeBase64(' AA A\r\nA ')!.utf8(), '\u0000\u0000\u0000');
      expect(ByteString.decodeBase64('AA AA')!.utf8(), '\u0000\u0000\u0000');
      expect(ByteString.decodeBase64('A    AAA')!.utf8(), '\u0000\u0000\u0000');
      expect(ByteString.decodeBase64('    ')!.utf8(), '');
    });

    test('debug toString on empty', () {
      expect(ByteString.decodeHex('').toString(), '[size=0]');
    });

    test('debug toString on short text', () {
      expect(ByteString.encodeUtf8('Tyrannosaur').toString(),
          '[text=Tyrannosaur]');
      expect(
          ByteString.decodeHex('74c999cb8872616ec999cb8c73c3b472').toString(),
          '[text=təˈranəˌsôr]');
    });

    test('debug toString on long text is truncated', () {
      final raw =
          "Um, I'll tell you the problem with the scientific power that you're using here, "
          "it didn't require any discipline to attain it. You read what others had done and you "
          "took the next step. You didn't earn the knowledge for yourselves, so you don't take any "
          "responsibility for it. You stood on the shoulders of geniuses to accomplish something "
          "as fast as you could, and before you even knew what you had, you patented it, and "
          "packaged it, and slapped it on a plastic lunchbox, and now you're selling it, you wanna "
          "sell it.";
      expect(ByteString.encodeUtf8(raw).toString(),
          "[size=517 text=Um, I'll tell you the problem with the scientific power that you…]");
    });

    test('debug toString truncates long text by code points', () {
      expect(ByteString.encodeUtf8('a' * 64).toString(), '[text=${'a' * 64}]');
      expect(ByteString.encodeUtf8('a' * 100000).toString(),
          '[size=100000 text=${'a' * 64}…]');
      expect(ByteString.encodeUtf8('é' * 100).toString(),
          '[size=200 text=${'é' * 64}…]');
      expect(ByteString.encodeUtf8('😀' * 100).toString(),
          '[size=400 text=${'😀' * 64}…]');
      expect((Buffer()..writeString('b' * 100000)).toString(),
          '[size=100000 text=${'b' * 64}…]');
    });

    test('debug toString escapes newlines and backslashes', () {
      expect(ByteString.encodeUtf8('a\r\nb\nc\rd\\e').toString(),
          '[text=a\\r\\nb\\nc\\rd\\\\e]');
    });

    test('debug toString on binary data', () {
      final value = ByteString.decodeHex(
        '60b420bb3851d9d47acb933dbe70399bf6c92da33af01d4fb770e98c0325f41d'
        '3ebaf8986da712c82bcd4d554bf0b54023c29b624de9ef9c2f931efc580f9afb',
      );
      expect(value.toString(),
          '[hex=60b420bb3851d9d47acb933dbe70399bf6c92da33af01d4fb770e98c0325f41d3ebaf8986da712c82bcd4d554bf0b54023c29b624de9ef9c2f931efc580f9afb]');
    });

    test('debug toString on long binary data is truncated', () {
      final value = ByteString.decodeHex(
        '60b420bb3851d9d47acb933dbe70399bf6c92da33af01d4fb770e98c0325f41d'
        '3ebaf8986da712c82bcd4d554bf0b54023c29b624de9ef9c2f931efc580f9afba1',
      );
      expect(value.toString(),
          '[size=65 hex=60b420bb3851d9d47acb933dbe70399bf6c92da33af01d4fb770e98c0325f41d3ebaf8986da712c82bcd4d554bf0b54023c29b624de9ef9c2f931efc580f9afb…]');
    });

    test('compareTo single bytes', () {
      final values = [
        ByteString.decodeHex('00'),
        ByteString.decodeHex('01'),
        ByteString.decodeHex('7e'),
        ByteString.decodeHex('7f'),
        ByteString.decodeHex('80'),
        ByteString.decodeHex('81'),
        ByteString.decodeHex('fe'),
        ByteString.decodeHex('ff'),
      ];
      final shuffled = List<ByteString>.of(values)..shuffle();
      shuffled.sort();
      expect(shuffled, values);
    });

    test('compareTo multiple bytes', () {
      final values = [
        ByteString.decodeHex(''),
        ByteString.decodeHex('00'),
        ByteString.decodeHex('0000'),
        ByteString.decodeHex('000000'),
        ByteString.decodeHex('00000000'),
        ByteString.decodeHex('0000000000'),
        ByteString.decodeHex('0000000001'),
        ByteString.decodeHex('000001'),
        ByteString.decodeHex('00007f'),
        ByteString.decodeHex('0000ff'),
        ByteString.decodeHex('000100'),
        ByteString.decodeHex('000101'),
        ByteString.decodeHex('007f00'),
        ByteString.decodeHex('00ff00'),
        ByteString.decodeHex('010000'),
        ByteString.decodeHex('010001'),
        ByteString.decodeHex('01007f'),
        ByteString.decodeHex('0100ff'),
        ByteString.decodeHex('010100'),
        ByteString.decodeHex('01010000'),
        ByteString.decodeHex('0101000000'),
        ByteString.decodeHex('0101000001'),
        ByteString.decodeHex('010101'),
        ByteString.decodeHex('7f0000'),
        ByteString.decodeHex('7f0000ffff'),
        ByteString.decodeHex('ffffff'),
      ];
      final shuffled = List<ByteString>.of(values)..shuffle();
      shuffled.sort();
      expect(shuffled, values);
    });

    test('copyInto', () {
      final source = ByteString.encodeUtf8('abcdefghij');
      final target = Uint8List(10);
      source.copyInto(target);
      expect(utf8.decode(target), 'abcdefghij');
    });

    test('copyInto full range', () {
      final source = ByteString.encodeUtf8('abcdefghij');
      final target = Uint8List(10);
      source.copyInto(target, offset: 0, targetOffset: 0, byteCount: 10);
      expect(utf8.decode(target), 'abcdefghij');
    });

    test('copyInto with target offset', () {
      final source = ByteString.encodeUtf8('abcdefghij');
      final target = Uint8List(12);
      source.copyInto(target, targetOffset: 2);
      expect(utf8.decode(target.sublist(2)), 'abcdefghij');
      expect(target.sublist(0, 2), [0, 0]);
    });

    test('copyInto with source offset', () {
      final source = ByteString.encodeUtf8('abcdefghij');
      final target = Uint8List(10);
      source.copyInto(target, offset: 3);
      expect(utf8.decode(target.sublist(0, 7)), 'defghij');
    });

    test('copyInto with all parameters', () {
      final source = ByteString.encodeUtf8('abcdefghij');
      final target = Uint8List(10);
      source.copyInto(target, offset: 1, targetOffset: 2, byteCount: 5);
      expect(utf8.decode(target.sublist(2, 7)), 'bcdef');
    });

    test('copyInto bounds checks', () {
      final source = ByteString.encodeUtf8('abc');
      expect(
          () => source.copyInto(
                Uint8List(3),
                offset: -1,
              ),
          throwsRangeError);
      expect(
          () => source.copyInto(
                Uint8List(3),
                byteCount: 4,
              ),
          throwsRangeError);
      expect(
          () => source.copyInto(
                Uint8List(3),
                targetOffset: -1,
              ),
          throwsRangeError);
    });

    test('of copies input', () {
      final source = Uint8List.fromList([1, 2, 3]);
      final value = ByteString.of(source);
      source[0] = 9;
      expect(value, ByteString.of([1, 2, 3]));
    });

    test('of copy range', () {
      final source = Uint8List.fromList([1, 2, 3, 4, 5]);
      final value = ByteString.of(source, 1, 3);
      expect(value, ByteString.of([2, 3, 4]));
      expect(() => ByteString.of(source, -1), throwsRangeError);
      expect(() => ByteString.of(source, 0, 6), throwsRangeError);
    });

    test('rangeEquals', () {
      final value = ByteString.encodeUtf8('abcdef');
      expect(value.rangeEquals(0, ByteString.encodeUtf8('abc'), 0, 3), isTrue);
      expect(value.rangeEquals(1, ByteString.encodeUtf8('bcd'), 0, 3), isTrue);
      expect(value.rangeEquals(0, ByteString.encodeUtf8('abd'), 0, 3), isFalse);
      expect(
          value.rangeEquals(-1, ByteString.encodeUtf8('abc'), 0, 3), isFalse);
      expect(value.rangeEquals(4, ByteString.encodeUtf8('ef'), 0, 3), isFalse);
      expect(value.rangeEquals(0, ByteString.encodeUtf8('abc'), 0, 0), isTrue);
      expect(value.rangeEquals(0, bytes([0x61, 0x62]), 0, 2), isTrue);
    });

    test('segmented ByteString behaves like a regular value', () {
      final buffer = Buffer();
      final source = Uint8List.fromList(
        List<int>.generate(10000, (i) => i % 256),
      );
      buffer.writeBytes(source);
      final value = buffer.readByteString();
      expect(value.length, 10000);
      expect(value[0], 0);
      expect(value[100], 100);
      expect(value[9000], 9000 % 256 >= 128 ? 9000 % 256 - 256 : 9000 % 256);
      expect(value.toByteArray(), source);
      expect(value.substring(100, 200).toByteArray(), source.sublist(100, 200));
      expect(value.rangeEquals(500, value, 500, 100), isTrue);
      final slice = value.substring(9000, 9010);
      expect(slice.toByteArray(), source.sublist(9000, 9010));
      expect(value.indexOf(slice), isNonNegative);
      expect(value.lastIndexOf(slice), isNonNegative);
      expect(value.hashCode, ByteString.of(source).hashCode);
    });

    test('encodeString uses requested encoding', () {
      expect(ByteString.encodeString('abc', ascii).utf8(), 'abc');
      expect(ByteString.encodeString('abc', utf8).string(ascii), 'abc');
    });
  });
}
