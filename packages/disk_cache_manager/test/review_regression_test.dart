import 'dart:async';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:disk_cache_manager/disk_cache_manager.dart';
import 'package:fs_shim/fs_memory.dart' show newFileSystemMemory;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';

final class _HookFetcher implements Fetcher {
  _HookFetcher(this.onClose, {this.onFetch});

  final Future<void> Function() onClose;
  final Future<CacheResponse> Function(String url, Options options)? onFetch;

  @override
  Future<CacheResponse> fetch(
    String url, {
    Options options = const Options(),
  }) => onFetch!.call(url, options);

  @override
  Future<void> close() => onClose();
}

void main() {
  ensureLocationStub();

  test('CacheResponse.close is reentrancy-safe and idempotent', () async {
    late Future<void> reentered;
    late CacheResponse response;
    var calls = 0;
    response = CacheResponse(
      'https://example.com',
      'GET',
      const {},
      200,
      0,
      const Stream<List<int>>.empty(),
      onClose: () async {
        calls++;
        reentered = response.close();
        await Future<void>.delayed(Duration.zero);
      },
    );
    final first = response.close();
    expect(identical(first, reentered), isTrue);
    await Future.wait([first, reentered, response.close()]);
    expect(calls, 1);
  });

  test('DiskCacheManager.close is reentrancy-safe', () async {
    final fs = FileSystem.of(newFileSystemMemory());
    late Future<void> reentrant;
    late DiskCacheManager manager;
    final fetcher = _HookFetcher(() {
      reentrant = manager.close();
      return Future<void>.value();
    });
    manager = await DiskCacheManager.open(
      fs,
      directory: '/close-cache',
      maxSize: 1024,
      fetcher: fetcher,
    );
    final first = manager.close();
    expect(identical(first, reentrant), isTrue);
    await first;
    expect(manager.isClosed, isTrue);
  });

  test('concurrent GETs with different bodies are not coalesced', () async {
    final fs = FileSystem.of(newFileSystemMemory());
    var calls = 0;
    final gate = Completer<void>();
    final fetcher = _HookFetcher(
      () => Future<void>.value(),
      onFetch: (url, options) async {
        calls++;
        await gate.future;
        return CacheResponse(
          url,
          options.method,
          const {
            'Cache-Control': ['max-age=3600'],
          },
          200,
          4,
          Stream<List<int>>.value(Uint8List.fromList('body'.codeUnits)),
        );
      },
    );
    final manager = await DiskCacheManager.open(
      fs,
      directory: '/body-cache',
      maxSize: 4096,
      fetcher: fetcher,
    );
    addTearDown(manager.close);

    const transformer = TransparentTransformer();
    final one = manager.get<void>(
      'https://example.com/resource',
      options: const Options(body: 'one'),
      transformer: transformer,
    );
    final two = manager.get<void>(
      'https://example.com/resource',
      options: const Options(body: 'two'),
      transformer: transformer,
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(calls, 2);
    gate.complete();
    await Future.wait([one, two]);
  });
}
