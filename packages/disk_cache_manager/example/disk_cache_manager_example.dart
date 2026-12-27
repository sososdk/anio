import 'package:anfs/anfs.dart';
import 'package:disk_cache_manager/disk_cache_manager.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;

/// A tiny in-memory [Fetcher] used by this cross-platform example.
final class ExampleFetcher implements Fetcher {
  int calls = 0;

  @override
  Future<CacheResponse> fetch(
    String url, {
    Options options = const Options(),
  }) async {
    calls++;
    final body = 'payload #$calls for $url'.codeUnits;
    return CacheResponse(
      url,
      options.method,
      {
        'Content-Type': ['text/plain'],
        'Cache-Control': ['max-age=60'],
        'ETag': ['"v$calls"'],
      },
      200,
      body.length,
      Stream<List<int>>.value(body),
    );
  }

  @override
  Future<void> close() async {}
}

Future<void> main() async {
  final fileSystem = FileSystem.of(fs_memory.newFileSystemMemory());
  final fetcher = ExampleFetcher();
  final manager = await DiskCacheManager.open(
    fileSystem,
    directory: 'example_cache',
    maxSize: 1 << 20,
    fetcher: fetcher,
  );

  const url = 'https://example.com/data';
  final first = await manager.fetch(url);
  final firstBody = await first.body.bytesToString();
  await first.close();
  print('first fromCache=${first.fromCache}: $firstBody');

  final second = await manager.fetch(url);
  final secondBody = await second.body.bytesToString();
  await second.close();
  print('second fromCache=${second.fromCache}: $secondBody');
  print('fetcher calls=${fetcher.calls}, hits=${manager.hitCount}');

  await manager.cache(
    'https://example.com/forever',
    options: const Options(cachePolicy: CachePolicy.neverExpires()),
  );
  print('urls=${await manager.urls()}');
  print('size=${manager.size}, entries=${manager.entryCount}');
  await manager.close();
}

extension on Stream<List<int>> {
  Future<String> bytesToString() async {
    final bytes = <int>[];
    await for (final chunk in this) {
      bytes.addAll(chunk);
    }
    return String.fromCharCodes(bytes);
  }
}
