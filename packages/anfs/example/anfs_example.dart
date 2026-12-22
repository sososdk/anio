import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:fs_shim/fs_memory.dart' show newFileSystemMemory;

Future<void> main() async {
  // Use an in-memory file system so the example runs on every platform.
  final fs = FileSystem.of(newFileSystemMemory());
  final dir = Path.parse('/demo', context: fs.path);
  await fs.createDirectories(dir);
  final file = dir / 'hello.txt';

  await fs.write(file, (sink) async {
    await sink.writeString('Hello, anfs!\n');
  });

  final line = await fs.read(file, (source) => source.readUtf8Line());
  print(line);

  await fs.copy(file, dir / 'copy.txt');
  for (final entry in await fs.list(dir).toList()) {
    final metadata = await fs.metadata(entry);
    print('${entry.name}: ${metadata.size} bytes');
  }

  final handle = await fs.openReadWrite(file);
  await handle.write(0, Buffer()..writeString('hello'), 5);
  await handle.flush();
  await handle.close();
  print(await fs.read(file, (source) => source.readString()));

  await fs.deleteRecursively(dir);
  print('exists after delete: ${await fs.exists(dir)}');
}
