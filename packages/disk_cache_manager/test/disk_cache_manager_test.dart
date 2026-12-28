import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart' hide Options;
import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:disk_cache_manager/disk_cache_manager.dart';
import 'package:test/test.dart';

import 'src/fake_fetcher.dart';
import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';
import 'src/test_helpers.dart';

const String _url = 'https://example.com/resource';
const int _second = 1000;

String _httpDate(int millis) {
  final d = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  String two(int v) => v.toString().padLeft(2, '0');
  return '${weekdays[d.weekday - 1]}, ${two(d.day)} ${months[d.month - 1]} '
      '${d.year} ${two(d.hour)}:${two(d.minute)}:${two(d.second)} GMT';
}

Future<List<int>> _readBytes(Stream<List<int>> stream) async {
  final out = <int>[];
  await for (final chunk in stream) {
    out.addAll(chunk);
  }
  return out;
}

Future<void> _closeQuietly(DiskCacheManager manager) async {
  if (manager.isClosed) return;
  try {
    await manager.close();
  } catch (_) {}
}

void main() {
  ensureLocationStub();

  late FileSystem fs;
  late int now;

  DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now, isUtc: true);

  setUp(() {
    fs = newMemoryFileSystem();
    now = DateTime.utc(2026, 1, 15, 12).millisecondsSinceEpoch;
  });

  void testClock(String description, Future<void> Function() body) {
    test(description, () => withClock(Clock(clock), body));
  }

  Future<DiskCacheManager> open(
    FakeFetcher fetcher, {
    String directory = '/cache',
    int maxSize = 1 << 20,
    int? maxEntries,
    int maxConcurrent = 10,
  }) => openManager(
    fs,
    fetcher: fetcher,
    directory: directory,
    maxSize: maxSize,
    maxEntries: maxEntries,
    maxConcurrent: maxConcurrent,
  );

  group('open and lifecycle', () {
    testClock('validates arguments and exposes getters', () async {
      await expectLater(
        openManager(fs, fetcher: FakeFetcher.simple(), maxConcurrent: 0),
        throwsRangeError,
      );
      await expectLater(
        openManager(fs, fetcher: FakeFetcher.simple(), maxSize: -1),
        throwsRangeError,
      );
      final fetcher = FakeFetcher.simple(body: 'hi');
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      expect(manager.fileSystem, same(fs));
      expect(manager.directory.name, 'cache');
      expect(manager.maxSize, 1 << 20);
      expect(manager.size, 0);
      expect(manager.entryCount, 0);
      expect(manager.isClosed, isFalse);
      expect(manager.requestCount, 0);
      expect(manager.hitCount, 0);
      expect(manager.networkCount, 0);
      expect(manager.writeCount, 0);
      expect(manager.writeAbortCount, 0);
      await manager.close();
      expect(manager.isClosed, isTrue);
      expect(fetcher.closed, isTrue);
      expect(fetcher.closeCount, 1);
      await manager.close();
      expect(fetcher.closeCount, 1);
    });

    testClock('rejects calls after close', () async {
      final manager = await open(FakeFetcher.simple(body: 'hi'));
      await manager.close();
      await expectLater(manager.fetch(_url), throwsStateError);
      await expectLater(
        manager.get<String>(_url, transformer: const TextTransformer()),
        throwsStateError,
      );
      await expectLater(manager.cache(_url), throwsStateError);
      await expectLater(manager.exists(_url), throwsStateError);
      await expectLater(manager.remove(_url), throwsStateError);
      await expectLater(manager.clear(), throwsStateError);
      await expectLater(manager.evictAll(), throwsStateError);
      await expectLater(manager.flush(), throwsStateError);
      await expectLater(manager.urls(), throwsStateError);
    });

    testClock('use() closes the manager', () async {
      final manager = await open(FakeFetcher.simple(body: 'hi'));
      final result = await manager.use((opened) async {
        final response = await opened.fetch(_url);
        final bytes = await _readBytes(response.body);
        await response.close();
        return bytes;
      });
      expect(result, 'hi'.codeUnits);
      expect(manager.isClosed, isTrue);
    });

    testClock('validates options before network or counting', () async {
      final fetcher = FakeFetcher.simple(body: 'hi');
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      await expectLater(
        manager.fetch(_url, options: const Options(method: ' ')),
        throwsArgumentError,
      );
      await expectLater(
        manager.fetch(
          _url,
          options: const Options(
            cachePolicy: CachePolicy(ttl: Duration(seconds: -1)),
          ),
        ),
        throwsArgumentError,
      );
      expect(manager.requestCount, 0);
      expect(manager.networkCount, 0);
      expect(fetcher.callCount, 0);
    });
  });

  group('fetch, cache and get', () {
    testClock('fetch caches and hits with headers, code, and bytes', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        return fakeResponse(
          url,
          headers: {
            'Content-Type': ['text/plain'],
            'X-Multi': ['a', 'b'],
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: [1, 2, 3],
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));

      final first = await manager.fetch(_url);
      expect(first.fromCache, isFalse);
      expect(first.code, 200);
      expect(first.headers['Content-Type'], ['text/plain']);
      expect(first.headers['X-Multi'], ['a', 'b']);
      expect(first.length, 3);
      expect(await _readBytes(first.body), [1, 2, 3]);
      await first.close();
      expect(await manager.exists(_url), isTrue);
      expect(manager.entryCount, 1);
      expect(manager.size, greaterThan(0));
      expect(manager.requestCount, 1);
      expect(manager.networkCount, 1);
      expect(manager.hitCount, 0);
      expect(manager.writeCount, 1);
      expect(manager.writeAbortCount, 0);

      final second = await manager.fetch(_url);
      expect(second.fromCache, isTrue);
      expect(second.headers['Content-Type'], ['text/plain']);
      expect(second.headers['X-Multi'], ['a', 'b']);
      expect(second.length, 3);
      expect(await _readBytes(second.body), [1, 2, 3]);
      await second.close();
      expect(fetcher.callCount, 1);
      expect(manager.requestCount, 2);
      expect(manager.hitCount, 1);
      expect(manager.networkCount, 1);
      expect(manager.writeCount, 1);
    });

    testClock('get transformer and cache() share the cached entry', () async {
      final fetcher = FakeFetcher.simple(
        body: 'hello',
        headers: {
          'Cache-Control': ['max-age=3600'],
          'Date': [_httpDate(now)],
        },
      );
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));

      expect(
        await manager.get<String>(_url, transformer: const TextTransformer()),
        'hello',
      );
      expect(manager.writeCount, 1);
      expect(manager.networkCount, 1);
      expect(
        await manager.get<String>(_url, transformer: const TextTransformer()),
        'hello',
      );
      expect(manager.hitCount, 1);
      expect(manager.requestCount, 2);

      await manager.cache('https://example.com/other');
      expect(await manager.exists('https://example.com/other'), isTrue);
      expect(manager.requestCount, 3);
      expect(manager.networkCount, 2);
    });

    testClock(
      'preserves unknown length and returns actual cached length',
      () async {
        final fetcher = FakeFetcher((url, options, index) async {
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
            bytes: [1, 2, 3, 4, 5],
            length: -1,
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));

        final first = await manager.fetch(_url);
        expect(first.length, -1);
        expect(await _readBytes(first.body), [1, 2, 3, 4, 5]);
        await first.close();
        final second = await manager.fetch(_url);
        expect(second.fromCache, isTrue);
        expect(second.length, 5);
        expect(await _readBytes(second.body), [1, 2, 3, 4, 5]);
        await second.close();
      },
    );

    testClock(
      'freezes CacheResponse headers and makes close idempotent',
      () async {
        final input = <String, List<String>>{
          'X-A': ['1'],
        };
        var closes = 0;
        final response = CacheResponse(
          _url,
          'GET',
          input,
          200,
          0,
          const Stream<List<int>>.empty(),
          onClose: () async {
            closes++;
          },
        );
        input['X-A']!.add('2');
        input['X-B'] = ['3'];
        expect(response.headers['X-A'], ['1']);
        expect(response.headers.containsKey('X-B'), isFalse);
        expect(() => response.headers['X-C'] = ['4'], throwsUnsupportedError);
        await response.close();
        await response.close();
        expect(closes, 1);
      },
    );

    testClock('caches cacheable status codes but not 500 or 204', () async {
      final notFound = FakeFetcher(
        (url, options, index) async => fakeResponse(
          url,
          code: 404,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: [1],
        ),
      );
      final m404 = await open(notFound, directory: '/c404');
      addTearDown(() => _closeQuietly(m404));
      final r404 = await m404.fetch(_url);
      await _readBytes(r404.body);
      await r404.close();
      expect(await m404.exists(_url), isTrue);
      final r404Hit = await m404.fetch(_url);
      expect(r404Hit.fromCache, isTrue);
      await _readBytes(r404Hit.body);
      await r404Hit.close();
      expect(notFound.callCount, 1);

      final serverError = FakeFetcher(
        (url, options, index) async => fakeResponse(
          url,
          code: 500,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: [1],
        ),
      );
      final m500 = await open(serverError, directory: '/c500');
      addTearDown(() => _closeQuietly(m500));
      final r500 = await m500.fetch(_url);
      await _readBytes(r500.body);
      await r500.close();
      expect(await m500.exists(_url), isFalse);
      final r500b = await m500.fetch(_url);
      await _readBytes(r500b.body);
      await r500b.close();
      expect(serverError.callCount, 2);

      final noContent = FakeFetcher(
        (url, options, index) async => fakeResponse(
          url,
          code: 204,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
        ),
      );
      final m204 = await open(noContent, directory: '/c204');
      addTearDown(() => _closeQuietly(m204));
      final r204 = await m204.fetch(_url);
      await _readBytes(r204.body);
      await r204.close();
      expect(await m204.exists(_url), isFalse);
      final r204b = await m204.fetch(_url);
      await _readBytes(r204b.body);
      await r204b.close();
      expect(noContent.callCount, 2);
    });

    testClock(
      'non-GET is not cached and invalidating methods remove entries',
      () async {
        final fetcher = FakeFetcher((url, options, index) async {
          return fakeResponse(
            url,
            method: options.method,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
            bytes: [1, 2],
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));

        final getResponse = await manager.fetch(_url);
        await _readBytes(getResponse.body);
        await getResponse.close();
        expect(await manager.exists(_url), isTrue);

        final post = await manager.fetch(
          _url,
          options: const Options(method: 'POST'),
        );
        expect(post.method, 'POST');
        await _readBytes(post.body);
        await post.close();
        expect(await manager.exists(_url), isFalse);
        expect(manager.networkCount, 2);
        expect(manager.writeCount, 1);

        final head = await manager.fetch(
          _url,
          options: const Options(method: 'HEAD'),
        );
        await _readBytes(head.body);
        await head.close();
        expect(await manager.exists(_url), isFalse);
        expect(manager.networkCount, 3);
      },
    );

    testClock(
      'reports progress for cached network bodies and plain responses',
      () async {
        final fetcher = FakeFetcher((url, options, index) async {
          if (url.endsWith('/plain')) {
            return fakeResponse(
              url,
              code: 500,
              chunks: [
                [1, 2],
                [3],
              ],
              length: 3,
            );
          }
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
            chunks: [
              [1, 2],
              [3, 4],
              [5, 6],
            ],
            length: 6,
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));

        final events = <(int, int)>[];
        final response = await manager.fetch(
          _url,
          downloadProgress: (received, total) => events.add((received, total)),
        );
        expect(events, isEmpty);
        expect(await _readBytes(response.body), [1, 2, 3, 4, 5, 6]);
        await response.close();
        expect(events, [(2, 6), (4, 6), (6, 6)]);

        final hitEvents = <(int, int)>[];
        final hit = await manager.fetch(
          _url,
          downloadProgress: (received, total) =>
              hitEvents.add((received, total)),
        );
        expect(await _readBytes(hit.body), [1, 2, 3, 4, 5, 6]);
        await hit.close();
        expect(hitEvents, isEmpty);

        final plainEvents = <(int, int)>[];
        final plain = await manager.fetch(
          'https://example.com/plain',
          downloadProgress: (received, total) =>
              plainEvents.add((received, total)),
        );
        expect(await _readBytes(plain.body), [1, 2, 3]);
        await plain.close();
        expect(plainEvents, [(2, 3), (3, 3)]);
      },
    );

    testClock('reports progress with unknown total length', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        return fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          chunks: [
            [1, 2],
            [3],
          ],
          length: -1,
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      final events = <(int, int)>[];
      final response = await manager.fetch(
        _url,
        downloadProgress: (received, total) => events.add((received, total)),
      );
      expect(await _readBytes(response.body), [1, 2, 3]);
      await response.close();
      expect(events, [(2, -1), (3, -1)]);
    });
  });

  group('Vary and cache directives', () {
    testClock('Vary mismatch misses and replaces the entry', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        final lang = options.headers['Accept-Language']?.first ?? 'none';
        return fakeResponse(
          url,
          headers: {
            'Vary': ['Accept-Language'],
            'Content-Language': [lang],
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: lang.codeUnits,
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      const en = Options(
        headers: {
          'Accept-Language': ['en'],
        },
      );
      const fr = Options(
        headers: {
          'Accept-Language': ['fr'],
        },
      );

      await manager.cache(_url, options: en);
      expect(
        await manager.get<String>(
          _url,
          options: en,
          transformer: const TextTransformer(),
        ),
        'en',
      );
      expect(fetcher.callCount, 1);
      expect(
        await manager.get<String>(
          _url,
          options: fr,
          transformer: const TextTransformer(),
        ),
        'fr',
      );
      expect(fetcher.callCount, 2);
      expect(
        await manager.get<String>(
          _url,
          options: fr,
          transformer: const TextTransformer(),
        ),
        'fr',
      );
      expect(fetcher.callCount, 2);
      expect(
        await manager.get<String>(
          _url,
          options: en,
          transformer: const TextTransformer(),
        ),
        'en',
      );
      expect(fetcher.callCount, 3);
      expect(manager.entryCount, 1);
    });

    testClock('Vary star is never cached', () async {
      final fetcher = FakeFetcher(
        (url, options, index) async => fakeResponse(
          url,
          headers: {
            'Vary': ['*'],
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: [1],
        ),
      );
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      final first = await manager.fetch(_url);
      await _readBytes(first.body);
      await first.close();
      expect(await manager.exists(_url), isFalse);
      final second = await manager.fetch(_url);
      await _readBytes(second.body);
      await second.close();
      expect(fetcher.callCount, 2);
    });

    testClock('response and request no-store prevent caching', () async {
      final responseNoStore = FakeFetcher(
        (url, options, index) async => fakeResponse(
          url,
          headers: {
            'Cache-Control': ['no-store'],
          },
          bytes: [1],
        ),
      );
      final m1 = await open(responseNoStore, directory: '/c1');
      addTearDown(() => _closeQuietly(m1));
      final r1 = await m1.fetch(_url);
      await _readBytes(r1.body);
      await r1.close();
      expect(await m1.exists(_url), isFalse);
      final r1b = await m1.fetch(_url);
      await _readBytes(r1b.body);
      await r1b.close();
      expect(responseNoStore.callCount, 2);
      expect(m1.writeCount, 0);

      final requestNoStore = FakeFetcher(
        (url, options, index) async => fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: [1],
        ),
      );
      final m2 = await open(requestNoStore, directory: '/c2');
      addTearDown(() => _closeQuietly(m2));
      const noStore = Options(
        headers: {
          'Cache-Control': ['no-store'],
        },
      );
      final r2 = await m2.fetch(_url, options: noStore);
      await _readBytes(r2.body);
      await r2.close();
      expect(await m2.exists(_url), isFalse);
      final r2b = await m2.fetch(_url, options: noStore);
      await _readBytes(r2b.body);
      await r2b.close();
      expect(requestNoStore.callCount, 2);
      expect(m2.writeCount, 0);
    });

    testClock('no-store is not overridden by neverExpires', () async {
      final fetcher = FakeFetcher(
        (url, options, index) async => fakeResponse(
          url,
          headers: {
            'Cache-Control': ['no-store'],
          },
          bytes: [1],
        ),
      );
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      const options = Options(cachePolicy: CachePolicy.neverExpires());
      final first = await manager.fetch(_url, options: options);
      await _readBytes(first.body);
      await first.close();
      expect(await manager.exists(_url), isFalse);
      final second = await manager.fetch(_url, options: options);
      await _readBytes(second.body);
      await second.close();
      expect(fetcher.callCount, 2);
      expect(manager.writeCount, 0);
    });
  });

  group('HTTP freshness, 304 merging and modes', () {
    testClock(
      'fresh hit, conditional 304 merge, and updated cache metadata',
      () async {
        final requests = <Options>[];
        final fetcher = FakeFetcher((url, options, index) async {
          requests.add(options);
          if (index == 0) {
            return fakeResponse(
              url,
              headers: {
                'Cache-Control': ['max-age=60'],
                'Date': [_httpDate(now)],
                'ETag': ['"v1"'],
                'Content-Type': ['text/old'],
                'Warning': ['110 stale'],
              },
              bytes: [1, 2, 3],
            );
          }
          if (options.headers['If-None-Match']?.contains('"v1"') ?? false) {
            return fakeResponse(
              url,
              code: 304,
              headers: {
                'X-Updated': ['yes'],
                'Content-Type': ['text/new'],
                'Cache-Control': ['max-age=120'],
                'Date': [_httpDate(now)],
              },
            );
          }
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=60'],
              'Date': [_httpDate(now)],
            },
            bytes: [9],
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));

        final first = await manager.fetch(_url);
        expect(await _readBytes(first.body), [1, 2, 3]);
        await first.close();
        expect(manager.writeCount, 1);

        now += 30 * _second;
        final second = await manager.fetch(_url);
        expect(second.fromCache, isTrue);
        expect(second.headers['Content-Type'], ['text/old']);
        expect(await _readBytes(second.body), [1, 2, 3]);
        await second.close();
        expect(fetcher.callCount, 1);
        expect(manager.hitCount, 1);

        now += 31 * _second;
        final third = await manager.fetch(_url);
        expect(requests.length, 2);
        expect(requests[1].headers['If-None-Match'], ['"v1"']);
        expect(third.code, 200);
        expect(third.fromCache, isTrue);
        expect(third.headers['Content-Type'], ['text/old']);
        expect(third.headers['X-Updated'], ['yes']);
        expect(third.headers['Cache-Control'], ['max-age=120']);
        expect(third.headers.containsKey('Warning'), isFalse);
        expect(third.length, 3);
        expect(await _readBytes(third.body), [1, 2, 3]);
        expect(
          third.expiresAt,
          DateTime.fromMillisecondsSinceEpoch(now + 120 * _second, isUtc: true),
        );
        await third.close();
        expect(manager.networkCount, 2);
        expect(manager.hitCount, 1);
        expect(manager.writeCount, 2);

        now += 60 * _second;
        final fourth = await manager.fetch(_url);
        expect(fourth.fromCache, isTrue);
        expect(await _readBytes(fourth.body), [1, 2, 3]);
        await fourth.close();
        expect(fetcher.callCount, 2);
        expect(manager.hitCount, 2);
      },
    );

    testClock(
      'stale response without validators replaces the cache entry',
      () async {
        final requests = <Options>[];
        final fetcher = FakeFetcher((url, options, index) async {
          requests.add(options);
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=0'],
            },
            bytes: index == 0 ? [1] : [2],
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        final first = await manager.fetch(_url);
        expect(await _readBytes(first.body), [1]);
        await first.close();
        final second = await manager.fetch(_url);
        expect(second.fromCache, isFalse);
        expect(requests[1].headers.containsKey('If-None-Match'), isFalse);
        expect(requests[1].headers.containsKey('If-Modified-Since'), isFalse);
        expect(await _readBytes(second.body), [2]);
        await second.close();
        expect(manager.writeCount, 2);
      },
    );

    testClock(
      'max-stale serves stale cached entries with Warning 110',
      () async {
        final fetcher = FakeFetcher(
          (url, options, index) async => fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=60'],
              'Date': [_httpDate(now - 70 * _second)],
            },
            bytes: [1],
          ),
        );
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        await manager.cache(_url);
        final response = await manager.fetch(
          _url,
          options: const Options(
            headers: {
              'Cache-Control': ['max-stale=20'],
            },
          ),
        );
        expect(response.fromCache, isTrue);
        expect(response.headers['Warning'], [
          '110 HttpURLConnection "Response is stale"',
        ]);
        expect(await _readBytes(response.body), [1]);
        await response.close();
        expect(fetcher.callCount, 1);
        expect(manager.hitCount, 1);
      },
    );

    testClock(
      'CacheMode.networkOnly bypasses cache and stores response',
      () async {
        final fetcher = FakeFetcher((url, options, index) async {
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
            bytes: index == 0 ? [1] : [2],
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        final first = await manager.fetch(_url);
        expect(await _readBytes(first.body), [1]);
        await first.close();
        final second = await manager.fetch(
          _url,
          options: const Options(cachePolicy: CachePolicy.networkOnly()),
        );
        expect(second.fromCache, isFalse);
        expect(await _readBytes(second.body), [2]);
        await second.close();
        expect(fetcher.callCount, 2);
        expect(manager.writeCount, 2);
        final third = await manager.fetch(_url);
        expect(third.fromCache, isTrue);
        expect(await _readBytes(third.body), [2]);
        await third.close();
        expect(fetcher.callCount, 2);
      },
    );

    testClock('CacheMode.refresh forces conditional validation', () async {
      final requests = <Options>[];
      final fetcher = FakeFetcher((url, options, index) async {
        requests.add(options);
        if (index == 0) {
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
              'ETag': ['"v1"'],
            },
            bytes: [1, 2],
          );
        }
        return fakeResponse(
          url,
          code: 304,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
            'ETag': ['"v1"'],
          },
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      await manager.cache(_url);
      final refreshed = await manager.fetch(
        _url,
        options: const Options(cachePolicy: CachePolicy.refresh()),
      );
      expect(requests[1].headers['If-None-Match'], ['"v1"']);
      expect(refreshed.fromCache, isTrue);
      expect(await _readBytes(refreshed.body), [1, 2]);
      await refreshed.close();
      expect(manager.networkCount, 2);
      expect(manager.writeCount, 2);
      final hit = await manager.fetch(_url);
      expect(hit.fromCache, isTrue);
      await _readBytes(hit.body);
      await hit.close();
      expect(fetcher.callCount, 2);
    });

    testClock(
      '304 merge keeps cached non-1xx Warning unless network has one',
      () async {
        final counts = <String, int>{};
        final fetcher = FakeFetcher((url, options, index) async {
          final n = counts[url] = (counts[url] ?? 0) + 1;
          if (n == 1) {
            return fakeResponse(
              url,
              headers: {
                'Cache-Control': ['max-age=0'],
                'Date': [_httpDate(now)],
                'ETag': ['"w"'],
                'Warning': ['299 cached'],
              },
              bytes: [1],
            );
          }
          if (url.endsWith('/replace')) {
            return fakeResponse(
              url,
              code: 304,
              headers: {
                'Cache-Control': ['max-age=3600'],
                'Date': [_httpDate(now)],
                'Warning': ['298 network'],
              },
            );
          }
          return fakeResponse(
            url,
            code: 304,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        const keepUrl = 'https://example.com/keep';
        const replaceUrl = 'https://example.com/replace';
        await manager.cache(keepUrl);
        await manager.cache(replaceUrl);

        final keep = await manager.fetch(keepUrl);
        expect(keep.fromCache, isTrue);
        expect(keep.headers['Warning'], ['299 cached']);
        await _readBytes(keep.body);
        await keep.close();

        final replace = await manager.fetch(replaceUrl);
        expect(replace.fromCache, isTrue);
        expect(replace.headers['Warning'], ['298 network']);
        await _readBytes(replace.body);
        await replace.close();
      },
    );

    testClock(
      'CacheMode.cacheOnly serves stale entries and throws on miss',
      () async {
        final fetcher = FakeFetcher(
          (url, options, index) async => fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=0'],
            },
            bytes: [1],
          ),
        );
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        await manager.cache(_url);
        final stale = await manager.fetch(
          _url,
          options: const Options(cachePolicy: CachePolicy.cacheOnly()),
        );
        expect(stale.fromCache, isTrue);
        expect(stale.headers['Warning'], [
          '110 HttpURLConnection "Response is stale"',
        ]);
        expect(await _readBytes(stale.body), [1]);
        await stale.close();
        expect(fetcher.callCount, 1);
        expect(manager.hitCount, 1);
        await expectLater(
          manager.fetch(
            'https://example.com/missing',
            options: const Options(cachePolicy: CachePolicy.cacheOnly()),
          ),
          throwsA(isA<CacheMissException>()),
        );
        expect(fetcher.callCount, 1);
      },
    );
  });

  group('explicit expiration policies through the manager', () {
    testClock(
      'ttl overrides response headers and expires deterministically',
      () async {
        final fetcher = FakeFetcher((url, options, index) async {
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
            bytes: index == 0 ? [97] : [98],
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        const options = Options(
          cachePolicy: CachePolicy.ttl(Duration(seconds: 10)),
        );
        await manager.cache(_url, options: options);
        now += 5 * _second;
        expect(
          await manager.get<String>(
            _url,
            options: options,
            transformer: const TextTransformer(),
          ),
          'a',
        );
        expect(fetcher.callCount, 1);
        now += 6 * _second;
        expect(
          await manager.get<String>(
            _url,
            options: options,
            transformer: const TextTransformer(),
          ),
          'b',
        );
        expect(fetcher.callCount, 2);
        now += 5 * _second;
        expect(
          await manager.get<String>(
            _url,
            options: options,
            transformer: const TextTransformer(),
          ),
          'b',
        );
        expect(fetcher.callCount, 2);
        expect(manager.hitCount, 2);
        expect(manager.networkCount, 2);
      },
    );

    testClock('ttl zero stores an immediately stale entry', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        return fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: index == 0 ? [1] : [2],
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      const options = Options(cachePolicy: CachePolicy.ttl(Duration.zero));
      await manager.cache(_url, options: options);
      expect(await manager.exists(_url), isTrue);
      final second = await manager.fetch(_url);
      expect(second.fromCache, isFalse);
      expect(await _readBytes(second.body), [2]);
      await second.close();
      expect(fetcher.callCount, 2);
      expect(manager.hitCount, 0);
    });

    testClock(
      'expiresAt overrides headers and past expiresAt is stale',
      () async {
        final fetcher = FakeFetcher((url, options, index) async {
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
            bytes: index == 0 ? [1] : [2],
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        final expiry = clock().add(const Duration(seconds: 30));
        final options = Options(cachePolicy: CachePolicy.expiresAt(expiry));
        final first = await manager.fetch(_url, options: options);
        expect(first.expiresAt, expiry.toUtc());
        await _readBytes(first.body);
        await first.close();
        now += 29 * _second;
        final hit = await manager.fetch(_url);
        expect(hit.fromCache, isTrue);
        expect(await _readBytes(hit.body), [1]);
        await hit.close();
        expect(fetcher.callCount, 1);
        now += 2 * _second;
        final stale = await manager.fetch(_url);
        expect(stale.fromCache, isFalse);
        expect(await _readBytes(stale.body), [2]);
        await stale.close();
        expect(fetcher.callCount, 2);

        final pastManager = await open(fetcher, directory: '/past');
        addTearDown(() => _closeQuietly(pastManager));
        final past = clock().subtract(const Duration(seconds: 1));
        final pastOptions = Options(cachePolicy: CachePolicy.expiresAt(past));
        await pastManager.cache(_url, options: pastOptions);
        expect(await pastManager.exists(_url), isTrue);
        final refreshed = await pastManager.fetch(_url);
        expect(refreshed.fromCache, isFalse);
        await _readBytes(refreshed.body);
        await refreshed.close();
        expect(pastManager.hitCount, 0);
      },
    );

    testClock(
      'neverExpires survives large clock advances and can be refreshed',
      () async {
        final fetcher = FakeFetcher((url, options, index) async {
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=0'],
            },
            bytes: index == 0 ? 'forever'.codeUnits : 'refreshed'.codeUnits,
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        const policy = Options(cachePolicy: CachePolicy.neverExpires());
        await manager.cache(_url, options: policy);
        now += 1000 * 24 * 60 * 60 * _second;
        final hit = await manager.fetch(_url);
        expect(hit.fromCache, isTrue);
        expect(hit.neverExpires, isTrue);
        expect(hit.expiresAt, isNull);
        expect(await _readBytes(hit.body), 'forever'.codeUnits);
        await hit.close();
        expect(fetcher.callCount, 1);
        expect(manager.hitCount, 1);

        now += 1000 * 24 * 60 * 60 * _second;
        await manager.cache(
          _url,
          options: const Options(
            headers: {
              'Cache-Control': ['no-cache'],
            },
            cachePolicy: CachePolicy.neverExpires(),
          ),
        );
        expect(fetcher.callCount, 2);
        final refreshed = await manager.fetch(_url);
        expect(refreshed.fromCache, isTrue);
        expect(await _readBytes(refreshed.body), 'refreshed'.codeUnits);
        await refreshed.close();
        expect(fetcher.callCount, 2);
      },
    );
  });

  group('single-flight and concurrency', () {
    testClock('coalesces concurrent cacheable get downloads', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        final bytes = 'shared'.codeUnits;
        final controller = StreamController<List<int>>();
        Future<void>(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          controller.add(bytes.sublist(0, 3));
          await Future<void>.delayed(const Duration(milliseconds: 10));
          controller.add(bytes.sublist(3));
          await controller.close();
        });
        return CacheResponse(
          url,
          options.method,
          {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          200,
          bytes.length,
          controller.stream,
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      final progress = <int>[];
      final results = await Future.wait([
        manager.get<String>(
          _url,
          downloadProgress: (received, total) => progress.add(received),
          transformer: const TextTransformer(),
        ),
        manager.get<String>(_url, transformer: const TextTransformer()),
        manager.get<String>(_url, transformer: const TextTransformer()),
      ]);
      expect(results, ['shared', 'shared', 'shared']);
      expect(fetcher.callCount, 1);
      expect(manager.requestCount, 3);
      expect(manager.networkCount, 1);
      expect(manager.hitCount, 0);
      expect(manager.writeCount, 1);
      expect(progress, [3, 6]);

      expect(
        await manager.get<String>(_url, transformer: const TextTransformer()),
        'shared',
      );
      expect(fetcher.callCount, 1);
      expect(manager.requestCount, 4);
      expect(manager.hitCount, 1);
    });

    testClock('coalesces concurrent cache hits', () async {
      final fetcher = FakeFetcher.simple(
        body: 'cached',
        headers: {
          'Cache-Control': ['max-age=3600'],
          'Date': [_httpDate(now)],
        },
      );
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      await manager.cache(_url);
      expect(fetcher.callCount, 1);
      final results = await Future.wait([
        for (var i = 0; i < 3; i++)
          manager.get<String>(_url, transformer: const TextTransformer()),
      ]);
      expect(results, ['cached', 'cached', 'cached']);
      expect(fetcher.callCount, 1);
      expect(manager.requestCount, 4);
      expect(manager.networkCount, 1);
      expect(manager.hitCount, 3);
    });

    testClock('does not coalesce non-cacheable responses', () async {
      var calls = 0;
      final fetcher = FakeFetcher((url, options, index) async {
        final n = ++calls;
        return fakeResponse(
          url,
          code: 500,
          headers: {
            'X-Call': ['$n'],
          },
          bytes: 'err$n'.codeUnits,
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      final results = await Future.wait([
        manager.get<String>(_url, transformer: const TextTransformer()),
        manager.get<String>(_url, transformer: const TextTransformer()),
      ]);
      expect(calls, 2);
      expect(results, unorderedEquals(['err1', 'err2']));
      expect(manager.networkCount, 2);
      expect(manager.hitCount, 0);
      expect(manager.writeCount, 0);
    });

    testClock('different request headers are not coalesced', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        final header = options.headers['X-Variant']?.first ?? 'none';
        return fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: header.codeUnits,
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      final results = await Future.wait([
        manager.get<String>(
          _url,
          options: const Options(
            headers: {
              'X-Variant': ['a'],
            },
          ),
          transformer: const TextTransformer(),
        ),
        manager.get<String>(
          _url,
          options: const Options(
            headers: {
              'X-Variant': ['b'],
            },
          ),
          transformer: const TextTransformer(),
        ),
      ]);
      expect(fetcher.callCount, 2);
      expect(results, unorderedEquals(['a', 'b']));
    });

    testClock('enforces maxConcurrent on network fetches', () async {
      var active = 0;
      var maxActive = 0;
      final fetcher = FakeFetcher((url, options, index) async {
        active++;
        if (active > maxActive) maxActive = active;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        active--;
        return fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: [1],
        );
      });
      final manager = await open(fetcher, maxConcurrent: 2);
      addTearDown(() => _closeQuietly(manager));
      final responses = await Future.wait([
        for (var i = 0; i < 5; i++) manager.fetch('https://example.com/$i'),
      ]);
      for (final response in responses) {
        await _readBytes(response.body);
        await response.close();
      }
      expect(fetcher.callCount, 5);
      expect(maxActive, 2);
    });

    testClock(
      'shares errors across single-flight waiters and allows retry',
      () async {
        var calls = 0;
        final fetcher = FakeFetcher((url, options, index) async {
          calls++;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          throw FetchException('boom', url: url);
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        final first = manager.get<String>(
          _url,
          transformer: const TextTransformer(),
        );
        final second = manager.get<String>(
          _url,
          transformer: const TextTransformer(),
        );
        await Future.wait([
          expectLater(first, throwsA(isA<FetchException>())),
          expectLater(second, throwsA(isA<FetchException>())),
        ]);
        expect(calls, 1);
        await expectLater(
          manager.get<String>(_url, transformer: const TextTransformer()),
          throwsA(isA<FetchException>()),
        );
        expect(calls, 2);
        expect(manager.networkCount, 2);
      },
    );

    testClock('non-GET get is not coalesced', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return fakeResponse(url, method: options.method, bytes: [1]);
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      final results = await Future.wait([
        manager.get<String>(
          _url,
          options: const Options(method: 'POST'),
          transformer: const TextTransformer(),
        ),
        manager.get<String>(
          _url,
          options: const Options(method: 'POST'),
          transformer: const TextTransformer(),
        ),
      ]);
      expect(fetcher.callCount, 2);
      expect(results.length, 2);
    });
  });

  group('body lifecycle and abort', () {
    testClock('cancelling a body stream aborts the cache write', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        if (index == 0) {
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
            chunks: [
              [1, 2],
              [3, 4],
              [5, 6],
            ],
            length: 6,
            delay: const Duration(milliseconds: 50),
          );
        }
        return fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: [1, 2, 3, 4, 5, 6],
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      final response = await manager.fetch(_url);
      final firstChunk = Completer<void>();
      final received = <int>[];
      final subscription = response.body.listen((chunk) {
        received.addAll(chunk);
        if (!firstChunk.isCompleted) firstChunk.complete();
      });
      await firstChunk.future;
      await subscription.cancel();
      await response.close();
      expect(received, [1, 2]);
      expect(manager.writeAbortCount, 1);
      expect(manager.writeCount, 0);
      expect(await manager.exists(_url), isFalse);
      expect(manager.entryCount, 0);

      final second = await manager.fetch(_url);
      expect(await _readBytes(second.body), [1, 2, 3, 4, 5, 6]);
      await second.close();
      expect(fetcher.callCount, 2);
      expect(manager.writeCount, 1);
    });

    testClock(
      'closing a response without listening aborts the cache write',
      () async {
        final fetcher = FakeFetcher(
          (url, options, index) async => fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
            bytes: [1, 2],
          ),
        );
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        final response = await manager.fetch(_url);
        await response.close();
        expect(manager.writeAbortCount, 1);
        expect(manager.writeCount, 0);
        expect(await manager.exists(_url), isFalse);
        final retry = await manager.fetch(_url);
        expect(await _readBytes(retry.body), [1, 2]);
        await retry.close();
        expect(manager.writeCount, 1);
      },
    );

    testClock('stream error mid-body aborts and propagates', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        if (index == 0) {
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
            chunks: [
              [1, 2],
              [3, 4],
            ],
            length: 4,
            streamError: StateError('network broken'),
            errorAfterChunks: 1,
          );
        }
        return fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: [1, 2, 3, 4],
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      final response = await manager.fetch(_url);
      await expectLater(_readBytes(response.body), throwsStateError);
      await response.close();
      expect(manager.writeAbortCount, 1);
      expect(manager.writeCount, 0);
      expect(await manager.exists(_url), isFalse);

      final retry = await manager.fetch(_url);
      expect(await _readBytes(retry.body), [1, 2, 3, 4]);
      await retry.close();
      expect(fetcher.callCount, 2);
      expect(manager.writeCount, 1);
    });

    testClock('corrupt metadata is discarded and refetched', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        return fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: index == 0 ? [1] : [2],
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      await manager.cache(_url);
      final key = crypto.sha256.convert(utf8.encode(_url)).toString();
      final original = await readFileBytes(fs, '/cache/$key.0');
      final corrupt = Uint8List(original.length)
        ..fillRange(0, original.length, 0x78);
      await writeFileBytes(fs, '/cache/$key.0', corrupt);

      final response = await manager.fetch(_url);
      expect(response.fromCache, isFalse);
      expect(await _readBytes(response.body), [2]);
      await response.close();
      expect(fetcher.callCount, 2);
      expect(manager.writeCount, 2);
      final hit = await manager.fetch(_url);
      expect(hit.fromCache, isTrue);
      expect(await _readBytes(hit.body), [2]);
      await hit.close();
    });

    testClock(
      'fetch propagates network errors and keeps cache usable',
      () async {
        var fail = true;
        final fetcher = FakeFetcher((url, options, index) async {
          if (fail) throw const FetchException('offline', url: _url);
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
            bytes: [1],
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        await expectLater(manager.fetch(_url), throwsA(isA<FetchException>()));
        expect(manager.networkCount, 1);
        expect(manager.requestCount, 1);
        fail = false;
        final response = await manager.fetch(_url);
        expect(await _readBytes(response.body), [1]);
        await response.close();
        expect(await manager.exists(_url), isTrue);
      },
    );
  });

  group('management API and eviction', () {
    testClock(
      'exists, remove, clear, evictAll, flush, urls and delete',
      () async {
        final fetcher = FakeFetcher((url, options, index) async {
          final suffix = url.substring(url.lastIndexOf('/') + 1);
          return fakeResponse(
            url,
            headers: {
              'Cache-Control': ['max-age=3600'],
              'Date': [_httpDate(now)],
            },
            bytes: suffix.codeUnits,
          );
        });
        final manager = await open(fetcher);
        addTearDown(() => _closeQuietly(manager));
        await manager.cache('https://example.com/a');
        await manager.cache('https://example.com/b');
        expect(await manager.exists('https://example.com/a'), isTrue);
        expect(await manager.exists('https://example.com/missing'), isFalse);
        expect(manager.entryCount, 2);
        expect(manager.size, greaterThan(0));
        expect((await manager.urls())..sort(), [
          'https://example.com/a',
          'https://example.com/b',
        ]);
        expect(await manager.remove('https://example.com/a'), isTrue);
        expect(await manager.remove('https://example.com/a'), isFalse);
        expect(await manager.exists('https://example.com/a'), isFalse);
        expect(manager.entryCount, 1);
        await manager.flush();
        await manager.evictAll();
        expect(manager.entryCount, 0);
        expect(await manager.urls(), isEmpty);

        await manager.cache('https://example.com/c');
        await manager.clear();
        expect(manager.entryCount, 0);

        await manager.cache('https://example.com/d');
        await writeFileString(fs, '/cache/unknown.txt', 'keep');
        await manager.delete();
        expect(manager.isClosed, isTrue);
        expect(await fileExists(fs, '/cache'), isFalse);
        expect(await fileExists(fs, '/cache/unknown.txt'), isFalse);
      },
    );

    testClock('exists ignores expiry and urls skips corrupt entries', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        return fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=0'],
          },
          bytes: [1],
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      await manager.cache(_url);
      expect(await manager.exists(_url), isTrue);
      now += 1000 * 24 * 60 * 60 * _second;
      expect(await manager.exists(_url), isTrue);

      await manager.cache('https://example.com/good');
      final corruptKey = crypto.sha256.convert(utf8.encode(_url)).toString();
      final original = await readFileBytes(fs, '/cache/$corruptKey.0');
      await writeFileBytes(
        fs,
        '/cache/$corruptKey.0',
        Uint8List(original.length)..fillRange(0, original.length, 0x78),
      );
      expect(await manager.exists(_url), isFalse);
      expect(await manager.urls(), ['https://example.com/good']);
    });

    testClock('evicts least recently used entries with maxEntries', () async {
      final fetcher = FakeFetcher((url, options, index) async {
        return fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: [1],
        );
      });
      final manager = await open(fetcher, maxEntries: 2);
      addTearDown(() => _closeQuietly(manager));
      await manager.cache('https://example.com/a');
      await manager.cache('https://example.com/b');
      await manager.cache('https://example.com/c');
      expect(manager.entryCount, 2);
      expect(await manager.exists('https://example.com/a'), isFalse);
      expect(await manager.exists('https://example.com/b'), isTrue);
      expect(await manager.exists('https://example.com/c'), isTrue);

      await manager.get<String>(
        'https://example.com/b',
        transformer: const TextTransformer(),
      );
      await manager.cache('https://example.com/d');
      expect(await manager.exists('https://example.com/b'), isTrue);
      expect(await manager.exists('https://example.com/c'), isFalse);
      expect(await manager.exists('https://example.com/d'), isTrue);
    });

    testClock('evicts entries larger than maxSize after commit', () async {
      final fetcher = FakeFetcher(
        (url, options, index) async => fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: [1],
        ),
      );
      final manager = await open(fetcher, maxSize: 10);
      addTearDown(() => _closeQuietly(manager));
      final first = await manager.fetch(_url);
      expect(await _readBytes(first.body), [1]);
      await first.close();
      expect(await manager.exists(_url), isFalse);
      expect(manager.entryCount, 0);
      final second = await manager.fetch(_url);
      expect(second.fromCache, isFalse);
      await _readBytes(second.body);
      await second.close();
      expect(fetcher.callCount, 2);
    });
  });

  group('edit contention', () {
    testClock('concurrent fetch passes through when edit is locked', () async {
      var calls = 0;
      final fetcher = FakeFetcher((url, options, index) async {
        final n = ++calls;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
          },
          bytes: [n],
        );
      });
      final manager = await open(fetcher);
      addTearDown(() => _closeQuietly(manager));
      final responses = await Future.wait([
        manager.fetch(_url),
        manager.fetch(_url),
      ]);
      final bodies = <int>[];
      for (final response in responses) {
        bodies.addAll(await _readBytes(response.body));
        await response.close();
      }
      bodies.sort();
      expect(calls, 2);
      expect(bodies, [1, 2]);
      expect(manager.networkCount, 2);
      expect(manager.writeCount, 1);
      expect(manager.writeAbortCount, 0);
    });
  });
}
