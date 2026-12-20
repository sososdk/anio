import 'dart:io';

import 'package:anio/anio.dart';

Future<void> main() async {
  // Synchronous in-memory buffer and immutable byte strings.
  final buffer = Buffer()
    ..writeString('hello')
    ..writeInt(42);
  stdout.writeln(buffer.readString(byteCount: 5));
  stdout.writeln(buffer.readInt());

  final digest = ByteString.encodeUtf8('anio').sha256();
  stdout.writeln('sha256: ${digest.hex()}');

  // Asynchronous stream parsing with buffered reads.
  final source = Stream<List<int>>.fromIterable([
    'first line\nsec'.codeUnits,
    'ond line\n'.codeUnits,
  ]).asSource().buffer();
  while (true) {
    final line = await source.readLine();
    if (line == null) break;
    stdout.writeln('line: $line');
  }

  // A bounded asynchronous pipe.
  final pipe = Pipe();
  final writer = pipe.sink();
  final reader = pipe.source();
  await writer.writeString('piped data');
  await writer.close();
  final bytes = await reader.readByteString();
  stdout.writeln('pipe: ${bytes.utf8()} (${bytes.size} bytes)');
}
