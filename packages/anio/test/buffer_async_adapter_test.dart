import 'package:anio/anio.dart';
import 'package:test/test.dart';

void main() {
  group('BufferAsyncSource', () {
    test('reads from head in chunks and returns -1 at EOF', () async {
      final buffer = Buffer()..writeString('abcdef');
      final source = buffer.asAsyncSource();
      expect(source, isA<BufferAsyncSource>());
      expect(source.sharedBuffer, same(buffer));

      final sink = Buffer();
      expect(await source.read(sink, 4), 4);
      expect(sink.readString(), 'abcd');
      expect(await source.read(sink, 10), 2);
      expect(sink.readString(), 'ef');
      expect(await source.read(sink, 1), -1);
      expect(await source.read(Buffer(), 0), 0);
      await source.close();
    });

    test('close marks only adapter closed and preserves Buffer contents',
        () async {
      final buffer = Buffer()..writeString('keep me');
      final source = BufferAsyncSource(buffer);
      expect(await source.read(Buffer(), 4), 4); // consumes 'keep'
      await source.close();
      await source.close();

      expect(buffer.readString(), ' me');
      await expectLater(source.read(Buffer(), 1), throwsStateError);
      await expectLater(source.read(Buffer(), 0), throwsStateError);
    });

    test('negative byteCount fails Future with RangeError', () async {
      final source = BufferAsyncSource(Buffer());
      await expectLater(source.read(Buffer(), -1), throwsRangeError);
    });
  });

  group('BufferAsyncSink', () {
    test('appends to tail and consumes source in call order', () async {
      final buffer = Buffer()..writeString('start:');
      final sink = buffer.asAsyncSink();
      expect(sink, isA<BufferAsyncSink>());
      expect(sink.sharedBuffer, same(buffer));

      final s1 = Buffer()..writeString('abc');
      final s2 = Buffer()..writeString('defg');
      await Future.wait(<Future<void>>[
        sink.write(s1, 3),
        sink.write(s2, 4),
      ]);
      expect(s1.length, 0);
      expect(s2.length, 0);
      expect(buffer.readString(), 'start:abcdefg');
    });

    test('insufficient source bytes do not consume source', () async {
      final sink = BufferAsyncSink(Buffer());
      final source = Buffer()..writeString('ab');
      await expectLater(sink.write(source, 5), throwsRangeError);
      expect(source.length, 2);
      await expectLater(sink.write(source, -1), throwsRangeError);
      expect(source.length, 2);
      await sink.write(source, 0);
      expect(source.length, 2);
      await sink.flush();
      await sink.close();
      await sink.close();
      await expectLater(sink.write(source, 1), throwsStateError);
      await expectLater(sink.flush(), throwsStateError);
    });

    test('closing sink does not touch Buffer contents or clear them', () async {
      final buffer = Buffer()..writeString('preserved');
      final sink = BufferAsyncSink(buffer);
      await sink.close();
      expect(buffer.readString(), 'preserved');
    });
  });

  test('integrates into Source.buffer() and async pipelines', () async {
    final input = Buffer()..writeString('0123456789');
    final output = Buffer();
    final inputSource = input.asAsyncSource();
    final outputSink = output.asAsyncSink().buffer();

    expect(await inputSource.buffer().readAll(outputSink), 10);
    await outputSink.flush();
    expect(output.length, 10);
    expect(input.length, 0);

    final third = Buffer()..writeString('abc');
    final thirdSource = third.asAsyncSource();
    final thirdBuffered = thirdSource.buffer();
    expect(await thirdBuffered.readAll(outputSink), 3);
    expect(await thirdBuffered.exhausted(), isTrue);

    await outputSink.close();
    await inputSource.close();
    await thirdBuffered.close();
    expect(output.readString(), '0123456789abc');
  });
}
