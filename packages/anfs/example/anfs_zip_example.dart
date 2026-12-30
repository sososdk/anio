import 'dart:convert';

import 'package:anfs/anfs.dart';
import 'package:anfs/zip.dart';
import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:fs_shim/fs_memory.dart' show newFileSystemMemory;

Future<void> main() async {
  final fs = FileSystem.of(newFileSystemMemory());
  final zipPath = Path.parse('/example.zip', context: fs.path);

  // Create a ZIP archive in memory and store it in the file system.
  final archiveBytes = ZipEncoder(comment: 'anfs zip example').encodeBytes([
    ZipEntryData.bytes('docs/hello.txt', utf8.encode('Hello, anfs zip!\n')),
    ZipEntryData.directory('empty'),
  ]);
  await fs.write(zipPath, (sink) async {
    await sink.writeBytes(archiveBytes);
  });

  // Read it as a streaming ZipReader.
  final reader = await fs.openZipReader(zipPath);
  print('Archive comment: ${reader.comment}');
  final entry = (await reader.findEntry('docs/hello.txt'))!;
  print('Entry: ${entry.name} (${entry.uncompressedSize} bytes)');
  final source = (await reader.openRead(entry)).buffer();
  print(await source.readString());
  await source.close();
  await reader.close();

  // Browse and read it as a read-only FileSystem with POSIX paths.
  final zipFs = await fs.openZip(zipPath);
  for (final path
      in await zipFs
          .listRecursively(Path.parse('/', context: zipFs.path))
          .toList()) {
    final metadata = await zipFs.metadata(path);
    print(
      '$path: ${metadata.isDirectory ? 'directory' : 'file'} ${metadata.size}',
    );
  }
  final text = await zipFs.read(
    Path.parse('/docs/hello.txt', context: zipFs.path),
    (source) => source.readString(),
  );
  print('ZipFileSystem read: ${text.trim()}');
  await zipFs.close();

  // Rewrite the archive in place (via a temporary sibling file).
  await updateZip(fs, zipPath, (rewriter) async {
    await rewriter.copyAll(where: (entry) => entry.name != 'docs/hello.txt');
    await rewriter.addBytes(
      'docs/updated.txt',
      utf8.encode('Updated via updateZip\n'),
    );
  }, comment: 'updated');
  final updated = await fs.openZipReader(zipPath);
  print('Updated comment: ${updated.comment}');
  print(
    'Updated entries: ${(await updated.readEntries()).map((entry) => entry.name).join(', ')}',
  );
  await updated.close();
}
