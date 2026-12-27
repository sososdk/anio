import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:disk_cache/disk_cache.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;

Future<void> main() async {
  // In a real application use FileSystem.system() and a directory on disk.
  final fileSystem = FileSystem.of(fs_memory.newFileSystemMemory());
  final cache = await DiskCache.open(
    fileSystem,
    directory: '/example_cache',
    maxSize: 64 * 1024,
  );

  await cache.putBytes('greeting', Uint8List.fromList(<int>[104, 105]));
  final snapshot = await cache.get('greeting');
  if (snapshot != null) {
    try {
      print('greeting: ${await snapshot.readBytes(0)}');
    } finally {
      await snapshot.close();
    }
  }

  await cache.putStream(
    'streamed',
    Stream<List<int>>.fromIterable(<List<int>>[
      <int>[1, 2],
      <int>[3, 4, 5],
    ]),
  );
  print(
    'streamed length: ${cache.entries.firstWhere((e) => e.key == 'streamed').lengths}',
  );

  final multi = await DiskCache.open(
    fileSystem,
    directory: '/example_multi_cache',
    maxSize: 64 * 1024,
    valueCount: 2,
  );
  final editor = await multi.edit('item');
  if (editor != null) {
    await editor.use((e) async {
      await e.writeBytes(0, <int>[1, 2, 3]);
      await e.writeBytes(1, <int>[4, 5]);
      await e.commit();
    });
  }
  final multiSnapshot = await multi.get('item');
  if (multiSnapshot != null) {
    try {
      print('multi lengths: ${multiSnapshot.lengths}');
      print('value 0: ${await multiSnapshot.readBytes(0)}');
      print('value 1: ${await multiSnapshot.readBytes(1)}');
    } finally {
      await multiSnapshot.close();
    }
  }

  await multi.close();
  await cache.close();
}
