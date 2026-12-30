@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anfs/anfs.dart';
import 'package:disk_cache_manager/disk_cache_manager.dart';
import 'package:fs_shim/fs_memory.dart' show newFileSystemMemory;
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
  test('fetches GET responses with headers and body', () async {
    final server = await _serve((request) async {
      expect(request.method, 'GET');
      expect(request.headers.value('x-request'), 'value');
      request.response.statusCode = 200;
      request.response.headers.add('x-multi', 'a');
      request.response.headers.add('x-multi', 'b');
      request.response.headers.contentLength = 3;
      request.response.add([1, 2, 3]);
      await request.response.close();
    });
    addTearDown(() async => server.close(force: true));
    final fetcher = HttpFetcher();
    addTearDown(fetcher.close);
    final url = 'http://127.0.0.1:${server.port}/ok';
    final response = await fetcher.fetch(
      url,
      options: const Options(
        headers: {
          'X-Request': ['value'],
        },
      ),
    );
    expect(response.code, 200);
    expect(response.fromCache, isFalse);
    expect(
      response.headers['x-multi']!.join(','),
      allOf(contains('a'), contains('b')),
    );
    expect(response.length, 3);
    expect(await _readAll(response.body), [1, 2, 3]);
    await response.close();
    await fetcher.close();
    await expectLater(fetcher.fetch(url), throwsStateError);
  });

  test('returns non-2xx responses without throwing', () async {
    final server = await _serve((request) async {
      request.response.statusCode = 404;
      request.response.write('missing');
      await request.response.close();
    });
    addTearDown(() async => server.close(force: true));
    final fetcher = HttpFetcher();
    addTearDown(fetcher.close);
    final response = await fetcher.fetch(
      'http://127.0.0.1:${server.port}/missing',
    );
    expect(response.code, 404);
    expect(utf8.decode(await _readAll(response.body)), 'missing');
    await response.close();
  });

  test('sends POST string, bytes, and stream bodies', () async {
    final server = await _serve((request) async {
      final body = await request.fold<List<int>>(
        <int>[],
        (all, chunk) => all..addAll(chunk),
      );
      request.response.statusCode = 201;
      request.response.write('${request.method}:${utf8.decode(body)}');
      await request.response.close();
    });
    addTearDown(() async => server.close(force: true));
    final fetcher = HttpFetcher();
    addTearDown(fetcher.close);
    final url = 'http://127.0.0.1:${server.port}/echo';

    final stringResponse = await fetcher.fetch(
      url,
      options: const Options(method: 'POST', body: 'hello'),
    );
    expect(stringResponse.code, 201);
    expect(utf8.decode(await _readAll(stringResponse.body)), 'POST:hello');
    await stringResponse.close();

    final bytesResponse = await fetcher.fetch(
      url,
      options: const Options(method: 'POST', body: [104, 105]),
    );
    expect(utf8.decode(await _readAll(bytesResponse.body)), 'POST:hi');
    await bytesResponse.close();

    final streamResponse = await fetcher.fetch(
      url,
      options: Options(
        method: 'POST',
        body: Stream<List<int>>.value([111, 107]),
      ),
    );
    expect(utf8.decode(await _readAll(streamResponse.body)), 'POST:ok');
    await streamResponse.close();

    await expectLater(
      fetcher.fetch(url, options: const Options(method: 'POST', body: 123)),
      throwsArgumentError,
    );
  });

  test('follows redirects unless disabled', () async {
    final server = await _serve((request) async {
      if (request.uri.path == '/redirect') {
        request.response.statusCode = 302;
        request.response.headers.set('location', '/target');
      } else {
        request.response.statusCode = 200;
        request.response.write('target');
      }
      await request.response.close();
    });
    addTearDown(() async => server.close(force: true));
    final fetcher = HttpFetcher();
    addTearDown(fetcher.close);
    final url = 'http://127.0.0.1:${server.port}/redirect';

    final followed = await fetcher.fetch(url);
    expect(followed.code, 200);
    expect(followed.url, url);
    expect(utf8.decode(await _readAll(followed.body)), 'target');
    await followed.close();

    final notFollowed = await fetcher.fetch(
      url,
      options: const Options(followRedirects: false),
    );
    expect(notFollowed.code, 302);
    await _readAll(notFollowed.body);
    await notFollowed.close();
  });

  test('wraps response-header timeouts in FetchException', () async {
    final server = await _serve((request) async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      request.response.write('late');
      await request.response.close();
    });
    addTearDown(() async => server.close(force: true));
    final fetcher = HttpFetcher();
    addTearDown(fetcher.close);
    await expectLater(
      fetcher.fetch(
        'http://127.0.0.1:${server.port}/slow',
        options: const Options(writeTimeout: Duration(milliseconds: 30)),
      ),
      throwsA(
        isA<FetchException>().having(
          (error) => error.message,
          'message',
          contains('timed out'),
        ),
      ),
    );
  });

  test('applies read timeout to the response body stream', () async {
    final server = await _serve((request) async {
      request.response.headers.contentLength = 3;
      request.response.add([1]);
      await request.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      request.response.add([2, 3]);
      await request.response.close();
    });
    addTearDown(() async => server.close(force: true));
    final fetcher = HttpFetcher();
    addTearDown(fetcher.close);
    final response = await fetcher.fetch(
      'http://127.0.0.1:${server.port}/slow-body',
      options: const Options(readTimeout: Duration(milliseconds: 30)),
    );
    await expectLater(
      _readAll(response.body),
      throwsA(isA<TimeoutException>()),
    );
    await response.close();
  });

  test(
    'wraps invalid URLs and connection failures in FetchException',
    () async {
      final fetcher = HttpFetcher();
      addTearDown(fetcher.close);
      await expectLater(
        fetcher.fetch('not-a-url'),
        throwsA(isA<FetchException>()),
      );
      await expectLater(
        fetcher.fetch(
          'http://127.0.0.1:1/',
          options: const Options(retries: 0),
        ),
        throwsA(isA<FetchException>()),
      );
    },
  );

  test('does not close a caller-owned HttpClient', () async {
    final server = await _serve((request) async {
      request.response.write('ok');
      await request.response.close();
    });
    addTearDown(() async => server.close(force: true));
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final fetcher = HttpFetcher(client);
    final url = 'http://127.0.0.1:${server.port}/ok';
    final response = await fetcher.fetch(url);
    expect(utf8.decode(await _readAll(response.body)), 'ok');
    await response.close();
    await fetcher.close();

    final request = await client.getUrl(Uri.parse(url));
    final direct = await request.close();
    expect(utf8.decode(await _readAll(direct)), 'ok');
  });

  test('closing a response without listening cancels the body', () async {
    var requests = 0;
    final server = await _serve((request) async {
      requests++;
      request.response.headers.contentLength = 2;
      request.response.add([1, 2]);
      await request.response.close();
    });
    addTearDown(() async => server.close(force: true));
    final fetcher = HttpFetcher();
    addTearDown(fetcher.close);
    final url = 'http://127.0.0.1:${server.port}/ok';
    final first = await fetcher.fetch(url);
    await first.close();
    final second = await fetcher.fetch(url);
    expect(await _readAll(second.body), [1, 2]);
    await second.close();
    expect(requests, 2);
  });

  test('times out a stalled stream request body', () async {
    final server = await _serve((request) async {
      await request.drain<void>();
      await request.response.close();
    });
    addTearDown(() async => server.close(force: true));
    final fetcher = HttpFetcher();
    addTearDown(fetcher.close);
    final controller = StreamController<List<int>>();
    addTearDown(controller.close);
    await expectLater(
      fetcher.fetch(
        'http://127.0.0.1:${server.port}/stalled',
        options: Options(
          method: 'POST',
          body: controller.stream,
          writeTimeout: const Duration(milliseconds: 30),
        ),
      ),
      throwsA(
        isA<FetchException>().having(
          (error) => error.message,
          'message',
          contains('timed out'),
        ),
      ),
    );
  });

  test('decompressed gzip responses drop encoded headers and length', () async {
    final plain = utf8.encode('hello compressed world');
    final compressed = gzip.encode(plain);
    final server = await _serve((request) async {
      request.response.headers.set('content-encoding', 'gzip');
      request.response.headers.contentLength = compressed.length;
      request.response.add(compressed);
      await request.response.close();
    });
    addTearDown(() async => server.close(force: true));
    final fetcher = HttpFetcher();
    addTearDown(fetcher.close);

    final response = await fetcher.fetch(
      'http://127.0.0.1:${server.port}/gzip',
    );
    expect(response.headers.keys, isNot(contains('content-encoding')));
    expect(response.headers.keys, isNot(contains('content-length')));
    expect(response.length, -1);
    expect(await _readAll(response.body), plain);
    await response.close();
  });

  test(
    'cached gzip response served by default fetcher matches plaintext',
    () async {
      final plain = utf8.encode('hello compressed world');
      final compressed = gzip.encode(plain);
      var calls = 0;
      final server = await _serve((request) async {
        calls++;
        request.response.headers.set('content-encoding', 'gzip');
        request.response.headers.contentLength = compressed.length;
        request.response.headers.set('cache-control', 'max-age=3600');
        request.response.headers.set(
          'date',
          HttpDate.format(DateTime.now().toUtc()),
        );
        request.response.add(compressed);
        await request.response.close();
      });
      addTearDown(() async => server.close(force: true));
      final fs = FileSystem.of(newFileSystemMemory());
      final manager = await DiskCacheManager.open(
        fs,
        directory: '/gzip-cache',
        maxSize: 1024 * 1024,
      );
      addTearDown(manager.close);
      const policy = CachePolicy.neverExpires();
      const options = Options(cachePolicy: policy);
      final url = 'http://127.0.0.1:${server.port}/gzip';

      final first = await manager.fetch(url, options: options);
      expect(await _readAll(first.body), plain);
      await first.close();
      final second = await manager.fetch(url, options: options);
      expect(second.fromCache, isTrue);
      expect(second.headers.keys, isNot(contains('content-encoding')));
      expect(second.headers.keys, isNot(contains('content-length')));
      expect(second.length, plain.length);
      expect(await _readAll(second.body), plain);
      await second.close();
      expect(calls, 1);
      expect(manager.hitCount, 1);
    },
  );
}
