import 'dart:convert';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';

Future<void> main() async {
  // Create a ZIP archive in memory.
  final archiveBytes = ZipEncoder(comment: 'anzip example').encodeBytes([
    ZipEntryData.bytes(
      'hello.txt',
      utf8.encode('Hello, anzip!\n'),
      extra: const <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB],
    ),
    ZipEntryData.bytes(
      'stored.txt',
      utf8.encode('stored without compression'),
      compression: ZipCompression.store,
    ),
    ZipEntryData.directory('empty'),
    ZipEntryData.symlink('link.txt', 'hello.txt'),
  ]);

  // Parse the central directory and stream each file entry.
  final reader = await ZipReader.openBytes(archiveBytes);
  print('Archive comment: ${reader.comment}');
  for (final entry in (await reader.readEntries())) {
    if (entry.isDirectory) {
      print('${entry.name} (directory)');
      continue;
    }
    final source = (await reader.openRead(entry)).buffer();
    try {
      final text = await source.readString();
      print('${entry.name}: ${entry.uncompressedSize} bytes: $text');
    } finally {
      await source.close();
    }
  }
  await reader.close();

  // Read a single entry's bytes directly after verification.
  final reader2 = await ZipReader.openBytes(archiveBytes);
  final bytes = await reader2.readBytes(
    (await reader2.findEntry('hello.txt'))!,
  );
  print('hello.txt (verified): ${utf8.decode(bytes).trim()}');
  await reader2.close();
}
