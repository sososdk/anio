import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

void main() {
  test('ZipRandomAccess rejects overflowing offset + length', () async {
    final input = ZipRandomAccess.fromBytes(
      Uint8List.fromList(const [1, 2, 3]),
    );
    final huge = int.parse('9223372036854775807');
    await expectLater(input.read(huge, 4), throwsRangeError);
    await expectLater(input.read(2, huge), throwsRangeError);
    expect(await input.read(0, 3), [1, 2, 3]);
    await input.close();
  });

  test(
    'closing a known-size stream entry still skips cleanly on nextEntry',
    () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes(
          'first.bin',
          List<int>.filled(40000, 7),
          compression: ZipCompression.deflate,
        ),
        ZipEntryData.bytes(
          'second.txt',
          'second value'.codeUnits,
          compression: ZipCompression.store,
        ),
      ]);
      final input = Buffer()..writeBytes(bytes);
      final reader = ZipStreamReader(input.asAsyncSource());
      final first = (await reader.nextEntry())!;
      expect(await first.read(Buffer(), 100), 100);
      await first.close();
      await first.close();

      final second = (await reader.nextEntry())!;
      expect(second.name, 'second.txt');
      final body = Buffer();
      while (true) {
        final count = await second.read(body, 16);
        if (count == -1) break;
      }
      expect(body.readString(), 'second value');
      expect(await reader.nextEntry(), isNull);
      await reader.close();
    },
  );
}
