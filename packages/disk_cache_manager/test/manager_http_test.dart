@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:anfs/anfs.dart';
import 'package:disk_cache_manager/disk_cache_manager.dart';
import 'package:test/test.dart';

Future<List<int>> _readAll(Stream<List<int>> stream) async {
  final out = <int>[];
  await for (final chunk in stream) {
    out.addAll(chunk);
  }
  return out;
}

Future<HttpServer> _serve(
  FutureOr<void> Function(HttpRequest request) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) {
    Future<void>.sync(() => handler(request)).catchError((_) {});
  });
  return server;
}

void main() {
  late Directory tempDir;
  late String cachePath;
  late HttpServer server;
  late String baseUrl;
  var requestCount = 0;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('dcm_http_test_');
    cachePath = '${tempDir.path}${Platform.pathSeparator}cache';
    requestCount = 0;
    server = await _serve((request) async {
      requestCount++;
      if (request.uri.path == '/cacheable') {
        final body = 'cached'.codeUnits;
        request.response.statusCode = 200;
        request.response.headers.set('cache-control', 'max-age=3600');
        request.response.headers.contentLength = body.length;
        request.response.add(body);
      } else {
        final body = 'error'.codeUnits;
        request.response.statusCode = 500;
        request.response.headers.contentLength = body.length;
        request.response.add(body);
      }
      await request.response.close();
    });
    baseUrl = 'http://127.0.0.1:${server.port}';
  });

  tearDown(() async {
    await server.close(force: true);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<DiskCacheManager> openManager() => DiskCacheManager.open(
    FileSystem.system(),
    directory: cachePath,
    maxSize: 1 << 20,
    fetcher: HttpFetcher(),
  );

  test(
    'closing a cacheable response without listening cancels the body',
    () async {
      final manager = await openManager();
      addTearDown(() async {
        if (!manager.isClosed) await manager.close();
      });
      final url = '$baseUrl/cacheable';
      final first = await manager.fetch(url);
      await first.close();
      expect(manager.writeAbortCount, 1);
      expect(await manager.exists(url), isFalse);

      final second = await manager.fetch(url);
      expect(await _readAll(second.body), 'cached'.codeUnits);
      await second.close();
      expect(await manager.exists(url), isTrue);
      expect(manager.writeCount, 1);

      final third = await manager.fetch(url);
      expect(third.fromCache, isTrue);
      expect(await _readAll(third.body), 'cached'.codeUnits);
      await third.close();
      expect(requestCount, 2);
    },
  );

  test('closing a non-cacheable response without listening is safe', () async {
    final manager = await openManager();
    addTearDown(() async {
      if (!manager.isClosed) await manager.close();
    });
    final url = '$baseUrl/plain';
    final first = await manager.fetch(url);
    await first.close();
    final second = await manager.fetch(url);
    expect(second.code, 500);
    expect(await _readAll(second.body), 'error'.codeUnits);
    await second.close();
    expect(manager.networkCount, 2);
    expect(manager.writeCount, 0);
    expect(requestCount, 2);
  });
}
