import 'package:disk_cache_manager/disk_cache_manager.dart';
import 'package:test/test.dart';

const String _url = 'https://example.com/data';
const int _now = 1770000000000; // 2026-02-02T02:40:00Z
const int _second = 1000;
const int _day = 24 * 60 * 60 * 1000;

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

CacheMetadata _meta({
  Map<String, List<String>> headers = const {},
  String url = _url,
  String method = 'GET',
  int code = 200,
  int? sent,
  int? received,
  Map<String, List<String>> vary = const {},
  int? ttl,
  int? expiresAt,
  bool neverExpires = false,
}) {
  final actualReceived = received ?? _now;
  return CacheMetadata(
    url: url,
    method: method,
    code: code,
    headers: headers,
    varyRequestHeaders: vary,
    sentRequestMillis: sent ?? actualReceived,
    receivedResponseMillis: actualReceived,
    explicitTtlMillis: ttl,
    explicitExpiresAtMillis: expiresAt,
    neverExpires: neverExpires,
    contentLength: 10,
  );
}

CacheStrategy _eval(
  CacheMetadata? metadata, {
  Map<String, List<String>> requestHeaders = const {},
  CachePolicy policy = const CachePolicy(),
  String method = 'GET',
}) => CacheStrategy.evaluate(
  method: method,
  requestHeaders: requestHeaders,
  cachedMetadata: metadata,
  policy: policy,
  nowMillis: _now,
);

Map<String, List<String>> _maxAge(int seconds, {int ageSeconds = 0}) => {
  'Cache-Control': ['max-age=$seconds'],
  'Date': [_httpDate(_now - ageSeconds * _second)],
};

void main() {
  group('freshness and age', () {
    test('fresh max-age response is served from cache', () {
      final strategy = _eval(_meta(headers: _maxAge(60, ageSeconds: 10)));
      expect(strategy.useCache, isTrue);
      expect(strategy.needsNetwork, isFalse);
      expect(strategy.cacheMiss, isFalse);
      expect(strategy.isFresh, isTrue);
      expect(strategy.ageMillis, 10 * _second);
      expect(strategy.freshnessLifetimeMillis, 60 * _second);
      expect(strategy.cachedMetadata, isNotNull);
      expect(strategy.conditionalHeaders, isEmpty);
    });

    test('expired max-age response with ETag becomes conditional', () {
      final strategy = _eval(
        _meta(
          headers: {
            ..._maxAge(10, ageSeconds: 20),
            'ETag': ['"v1"'],
          },
        ),
      );
      expect(strategy.useCache, isFalse);
      expect(strategy.needsNetwork, isTrue);
      expect(strategy.isFresh, isFalse);
      expect(strategy.cachedMetadata, isNotNull);
      expect(strategy.conditionalHeaders, {
        'If-None-Match': ['"v1"'],
      });
      expect(strategy.networkRequestHeaders['If-None-Match'], ['"v1"']);
    });

    test(
      'conditional validator priority is ETag, Last-Modified, then Date',
      () {
        final lastModified = _httpDate(_now - 2 * _day);
        final date = _httpDate(_now - 10 * _second);
        final withEtag = _eval(
          _meta(
            headers: {
              ..._maxAge(0),
              'ETag': ['"e"'],
              'Last-Modified': [lastModified],
              'Date': [date],
            },
          ),
        );
        expect(withEtag.conditionalHeaders.keys, ['If-None-Match']);
        final withLastModified = _eval(
          _meta(
            headers: {
              ..._maxAge(0),
              'Last-Modified': [lastModified],
              'Date': [date],
            },
          ),
        );
        expect(withLastModified.conditionalHeaders, {
          'If-Modified-Since': [lastModified],
        });
        final withDateOnly = _eval(
          _meta(
            headers: {
              'Cache-Control': ['max-age=0'],
              'Date': [date],
            },
          ),
        );
        expect(withDateOnly.conditionalHeaders, {
          'If-Modified-Since': [date],
        });
      },
    );

    test('stale response without validators requires full network', () {
      final strategy = _eval(
        _meta(
          headers: {
            'Cache-Control': ['max-age=0'],
          },
        ),
      );
      expect(strategy.needsNetwork, isTrue);
      expect(strategy.cachedMetadata, isNull);
      expect(strategy.conditionalHeaders, isEmpty);
    });

    test('Age header increases response age', () {
      final strategy = _eval(
        _meta(
          headers: {
            ..._maxAge(60, ageSeconds: 10),
            'Age': ['100'],
          },
        ),
      );
      expect(strategy.ageMillis, 100 * _second);
      expect(strategy.isFresh, isFalse);
    });

    test('s-maxage is ignored for private cache freshness', () {
      final strategy = _eval(
        _meta(
          headers: {
            'Cache-Control': ['s-maxage=3600'],
            'Date': [_httpDate(_now - 10 * _second)],
          },
        ),
      );
      expect(strategy.freshnessLifetimeMillis, 0);
      expect(strategy.useCache, isFalse);
      expect(strategy.needsNetwork, isTrue);
    });

    test('Expires header is used when max-age is absent', () {
      final fresh = _eval(
        _meta(
          headers: {
            'Date': [_httpDate(_now - 10 * _second)],
            'Expires': [_httpDate(_now + 50 * _second)],
          },
        ),
      );
      expect(fresh.freshnessLifetimeMillis, 60 * _second);
      expect(fresh.useCache, isTrue);
      final expired = _eval(
        _meta(
          headers: {
            'Date': [_httpDate(_now - 10 * _second)],
            'Expires': [_httpDate(_now - 20 * _second)],
          },
        ),
      );
      expect(expired.freshnessLifetimeMillis, 0);
      expect(expired.useCache, isFalse);
    });

    test('Last-Modified heuristic uses 10 percent for queryless URLs', () {
      final fresh = _eval(
        _meta(
          headers: {
            'Date': [_httpDate(_now - 10 * _second)],
            'Last-Modified': [_httpDate(_now - 1000 * _second)],
          },
        ),
      );
      expect(fresh.freshnessLifetimeMillis, 99 * _second);
      expect(fresh.useCache, isTrue);
      final withQuery = _eval(
        _meta(
          url: '$_url?x=1',
          headers: {
            'Date': [_httpDate(_now - 10 * _second)],
            'Last-Modified': [_httpDate(_now - 1000 * _second)],
          },
        ),
      );
      expect(withQuery.freshnessLifetimeMillis, 0);
      expect(withQuery.useCache, isFalse);
    });

    test('parses RFC 850 and asctime Date headers', () {
      final rfc850 = _eval(
        _meta(
          headers: {
            'Cache-Control': ['max-age=30'],
            'Date': ['Thursday, 01-Jan-26 00:00:00 GMT'],
          },
        ),
      );
      expect(rfc850.isFresh, isFalse);
      final asctime = _eval(
        _meta(
          headers: {
            'Cache-Control': ['max-age=30'],
            'Date': ['Thu Jan  1 00:00:00 2026'],
          },
        ),
      );
      expect(asctime.isFresh, isFalse);
    });
  });

  group('request directives and modes', () {
    test('request no-cache forces network without cache candidate', () {
      final strategy = _eval(
        _meta(
          headers: {
            ..._maxAge(60),
            'ETag': ['"v1"'],
          },
        ),
        requestHeaders: {
          'Cache-Control': ['no-cache'],
        },
      );
      expect(strategy.useCache, isFalse);
      expect(strategy.needsNetwork, isTrue);
      expect(strategy.cachedMetadata, isNull);
      expect(strategy.conditionalHeaders, isEmpty);
    });

    test('caller-provided conditions bypass the cache', () {
      final strategy = _eval(
        _meta(headers: _maxAge(60)),
        requestHeaders: {
          'If-None-Match': ['"x"'],
        },
      );
      expect(strategy.needsNetwork, isTrue);
      expect(strategy.cachedMetadata, isNull);
    });

    test('request max-age caps freshness lifetime', () {
      final strategy = _eval(
        _meta(
          headers: {
            ..._maxAge(60, ageSeconds: 10),
            'ETag': ['"v1"'],
          },
        ),
        requestHeaders: {
          'Cache-Control': ['max-age=5'],
        },
      );
      expect(strategy.useCache, isFalse);
      expect(strategy.conditionalHeaders, {
        'If-None-Match': ['"v1"'],
      });
    });

    test('request min-fresh requires remaining freshness', () {
      final headers = {
        ..._maxAge(60, ageSeconds: 10),
        'ETag': ['"v1"'],
      };
      expect(
        _eval(
          _meta(headers: headers),
          requestHeaders: {
            'Cache-Control': ['min-fresh=55'],
          },
        ).useCache,
        isFalse,
      );
      expect(
        _eval(
          _meta(headers: headers),
          requestHeaders: {
            'Cache-Control': ['min-fresh=49'],
          },
        ).useCache,
        isTrue,
      );
    });

    test('request max-stale allows stale responses with Warning 110', () {
      final strategy = _eval(
        _meta(
          headers: {
            ..._maxAge(60, ageSeconds: 70),
            'ETag': ['"v1"'],
          },
        ),
        requestHeaders: {
          'Cache-Control': ['max-stale=20'],
        },
      );
      expect(strategy.useCache, isTrue);
      expect(strategy.warnings, ['110 HttpURLConnection "Response is stale"']);
    });

    test('must-revalidate and response no-cache prevent stale serving', () {
      final mustRevalidate = _eval(
        _meta(
          headers: {
            ..._maxAge(60, ageSeconds: 70),
            'Cache-Control': ['max-age=60, must-revalidate'],
            'ETag': ['"v1"'],
          },
        ),
        requestHeaders: {
          'Cache-Control': ['max-stale=20'],
        },
      );
      expect(mustRevalidate.useCache, isFalse);
      expect(mustRevalidate.conditionalHeaders, {
        'If-None-Match': ['"v1"'],
      });
      final noCache = _eval(
        _meta(
          headers: {
            ..._maxAge(60, ageSeconds: 70),
            'Cache-Control': ['max-age=60, no-cache'],
            'ETag': ['"v1"'],
          },
        ),
        requestHeaders: {
          'Cache-Control': ['max-stale=20'],
        },
      );
      expect(noCache.useCache, isFalse);
      expect(noCache.conditionalHeaders, {
        'If-None-Match': ['"v1"'],
      });
    });

    test('only-if-cached returns cache miss when unusable', () {
      final miss = _eval(
        null,
        requestHeaders: {
          'Cache-Control': ['only-if-cached'],
        },
      );
      expect(miss.cacheMiss, isTrue);
      expect(miss.useCache, isFalse);
      expect(miss.needsNetwork, isFalse);
      final stale = _eval(
        _meta(headers: _maxAge(60, ageSeconds: 70)),
        requestHeaders: {
          'Cache-Control': ['only-if-cached'],
        },
      );
      expect(stale.cacheMiss, isTrue);
      final allowed = _eval(
        _meta(headers: _maxAge(60, ageSeconds: 70)),
        requestHeaders: {
          'Cache-Control': ['only-if-cached, max-stale=20'],
        },
      );
      expect(allowed.useCache, isTrue);
      final fresh = _eval(
        _meta(headers: _maxAge(60, ageSeconds: 10)),
        requestHeaders: {
          'Cache-Control': ['only-if-cached'],
        },
      );
      expect(fresh.useCache, isTrue);
    });

    test('CacheMode.cacheOnly serves fresh and stale unless forbidden', () {
      final fresh = _eval(
        _meta(headers: _maxAge(60, ageSeconds: 10)),
        policy: const CachePolicy.cacheOnly(),
      );
      expect(fresh.useCache, isTrue);
      final stale = _eval(
        _meta(headers: _maxAge(60, ageSeconds: 70)),
        policy: const CachePolicy.cacheOnly(),
      );
      expect(stale.useCache, isTrue);
      expect(
        stale.warnings,
        contains('110 HttpURLConnection "Response is stale"'),
      );
      final mustRevalidate = _eval(
        _meta(
          headers: {
            ..._maxAge(60, ageSeconds: 70),
            'Cache-Control': ['max-age=60, must-revalidate'],
          },
        ),
        policy: const CachePolicy.cacheOnly(),
      );
      expect(mustRevalidate.cacheMiss, isTrue);
      final noCache = _eval(
        _meta(
          headers: {
            ..._maxAge(60, ageSeconds: 10),
            'Cache-Control': ['max-age=60, no-cache'],
          },
        ),
        policy: const CachePolicy.cacheOnly(),
      );
      expect(noCache.cacheMiss, isTrue);
      final miss = _eval(null, policy: const CachePolicy.cacheOnly());
      expect(miss.cacheMiss, isTrue);
    });

    test('CacheMode.cacheOnly ignores minFresh and maxStale policy values', () {
      final strategy = _eval(
        _meta(headers: _maxAge(60, ageSeconds: 70)),
        policy: const CachePolicy(
          mode: CacheMode.cacheOnly,
          minFresh: Duration(hours: 1),
          maxStale: Duration(seconds: 1),
        ),
      );
      expect(strategy.useCache, isTrue);
      expect(
        strategy.warnings,
        contains('110 HttpURLConnection "Response is stale"'),
      );
    });

    test('CacheMode.networkOnly ignores cache candidates', () {
      final strategy = _eval(
        _meta(
          headers: {
            ..._maxAge(60),
            'ETag': ['"v1"'],
          },
        ),
        policy: const CachePolicy.networkOnly(),
      );
      expect(strategy.useCache, isFalse);
      expect(strategy.needsNetwork, isTrue);
      expect(strategy.cachedMetadata, isNull);
      expect(strategy.conditionalHeaders, isEmpty);
    });

    test('CacheMode.refresh forces conditional validation even when fresh', () {
      final conditional = _eval(
        _meta(
          headers: {
            ..._maxAge(60),
            'ETag': ['"v1"'],
          },
        ),
        policy: const CachePolicy.refresh(),
      );
      expect(conditional.useCache, isFalse);
      expect(conditional.needsNetwork, isTrue);
      expect(conditional.cachedMetadata, isNotNull);
      expect(conditional.conditionalHeaders, {
        'If-None-Match': ['"v1"'],
      });
      final noValidators = _eval(
        _meta(
          headers: {
            'Cache-Control': ['max-age=60'],
          },
        ),
        policy: const CachePolicy.refresh(),
      );
      expect(noValidators.needsNetwork, isTrue);
      expect(noValidators.cachedMetadata, isNull);
      expect(noValidators.conditionalHeaders, isEmpty);
      final withNoCacheHeader = _eval(
        _meta(
          headers: {
            ..._maxAge(60),
            'ETag': ['"v1"'],
          },
        ),
        requestHeaders: {
          'Cache-Control': ['no-cache'],
        },
        policy: const CachePolicy.refresh(),
      );
      expect(withNoCacheHeader.conditionalHeaders, {
        'If-None-Match': ['"v1"'],
      });
      final cacheOnlyConflict = _eval(
        _meta(
          headers: {
            ..._maxAge(60),
            'ETag': ['"v1"'],
          },
        ),
        requestHeaders: {
          'Cache-Control': ['only-if-cached'],
        },
        policy: const CachePolicy.refresh(),
      );
      expect(cacheOnlyConflict.cacheMiss, isTrue);
    });

    test('policy maxStale and minFresh override request directives', () {
      final maxStale = _eval(
        _meta(headers: _maxAge(60, ageSeconds: 70)),
        policy: const CachePolicy(maxStale: Duration(seconds: 20)),
      );
      expect(maxStale.useCache, isTrue);
      final minFresh = _eval(
        _meta(headers: _maxAge(60, ageSeconds: 10)),
        policy: const CachePolicy(minFresh: Duration(seconds: 55)),
      );
      expect(minFresh.useCache, isFalse);
    });
  });

  group('explicit expiration policies', () {
    test('ttl overrides response freshness', () {
      final fresh = _eval(
        _meta(headers: _maxAge(1, ageSeconds: 10), ttl: 30 * _second),
      );
      expect(fresh.freshnessLifetimeMillis, 30 * _second);
      expect(fresh.useCache, isTrue);
      final stale = _eval(
        _meta(headers: _maxAge(3600, ageSeconds: 10), ttl: 5 * _second),
      );
      expect(stale.useCache, isFalse);
      final zero = _eval(_meta(headers: _maxAge(3600), ttl: 0));
      expect(zero.isFresh, isFalse);
      expect(zero.useCache, isFalse);
    });

    test('expiresAt overrides response freshness', () {
      final fresh = _eval(
        _meta(
          headers: _maxAge(1, ageSeconds: 10),
          expiresAt: _now + 5 * _second,
        ),
      );
      expect(fresh.freshnessLifetimeMillis, 15 * _second);
      expect(fresh.useCache, isTrue);
      final stale = _eval(
        _meta(
          headers: _maxAge(3600, ageSeconds: 10),
          expiresAt: _now - 1 * _second,
        ),
      );
      expect(stale.freshnessLifetimeMillis, 9 * _second);
      expect(stale.useCache, isFalse);
    });

    test('neverExpires entries stay fresh across large ages', () {
      final metadata = _meta(
        headers: {
          'Cache-Control': ['max-age=0'],
          'Date': [_httpDate(_now - 3650 * _day)],
        },
        received: _now - 3650 * _day,
        neverExpires: true,
      );
      final strategy = _eval(metadata);
      expect(strategy.useCache, isTrue);
      expect(strategy.isFresh, isTrue);
      expect(strategy.freshnessLifetimeMillis, greaterThan(1000000000000000));
      expect(CacheStrategy.expiresAtFor(metadata), isNull);
      final capped = _eval(
        metadata,
        requestHeaders: {
          'Cache-Control': ['max-age=5'],
        },
      );
      expect(capped.useCache, isFalse);
      final conditional = _eval(
        CacheMetadata(
          url: metadata.url,
          method: 'GET',
          code: 200,
          headers: {
            ...metadata.headers,
            'ETag': ['"v1"'],
          },
          varyRequestHeaders: const {},
          sentRequestMillis: metadata.sentRequestMillis,
          receivedResponseMillis: metadata.receivedResponseMillis,
          neverExpires: true,
          contentLength: 10,
        ),
        requestHeaders: {
          'Cache-Control': ['max-age=5'],
        },
      );
      expect(conditional.conditionalHeaders, {
        'If-None-Match': ['"v1"'],
      });
    });

    test('expiresAtFor computes effective expiration', () {
      final maxAge = _meta(headers: _maxAge(60, ageSeconds: 10));
      expect(
        CacheStrategy.expiresAtFor(maxAge),
        DateTime.fromMillisecondsSinceEpoch(
          _now - 10 * _second + 60 * _second,
          isUtc: true,
        ),
      );
      final ttl = _meta(headers: _maxAge(60), ttl: 30 * _second);
      expect(
        CacheStrategy.expiresAtFor(ttl),
        DateTime.fromMillisecondsSinceEpoch(_now + 30 * _second, isUtc: true),
      );
      final explicit = _meta(
        headers: _maxAge(60),
        expiresAt: _now + 99 * _second,
      );
      expect(
        CacheStrategy.expiresAtFor(explicit),
        DateTime.fromMillisecondsSinceEpoch(_now + 99 * _second, isUtc: true),
      );
    });
  });

  group('heuristic warnings and Vary', () {
    test('long heuristic age adds Warning 113', () {
      final strategy = _eval(
        _meta(
          headers: {
            'Date': [_httpDate(_now - 2 * _day)],
            'Last-Modified': [_httpDate(_now - 3 * _day)],
          },
        ),
        requestHeaders: {
          'Cache-Control': ['max-stale=172800'],
        },
      );
      expect(strategy.useCache, isTrue);
      expect(
        strategy.warnings,
        contains('110 HttpURLConnection "Response is stale"'),
      );
      expect(
        strategy.warnings,
        contains('113 HttpURLConnection "Heuristic expiration"'),
      );
    });

    test('Vary matches request headers case-insensitively', () {
      final metadata = _meta(
        headers: {
          ..._maxAge(60),
          'Vary': ['Accept-Language, Accept-Encoding'],
        },
        vary: {
          'accept-language': ['en'],
          'accept-encoding': ['gzip'],
        },
      );
      expect(
        _eval(
          metadata,
          requestHeaders: {
            'ACCEPT-LANGUAGE': ['en'],
            'accept-encoding': ['gzip'],
          },
        ).useCache,
        isTrue,
      );
      final mismatch = _eval(
        metadata,
        requestHeaders: {
          'Accept-Language': ['fr'],
          'Accept-Encoding': ['gzip'],
        },
      );
      expect(mismatch.useCache, isFalse);
      expect(mismatch.needsNetwork, isTrue);
      expect(mismatch.cachedMetadata, isNull);
    });

    test('Vary star never matches', () {
      final metadata = _meta(
        headers: {
          ..._maxAge(60),
          'Vary': ['*'],
        },
      );
      expect(_eval(metadata).cachedMetadata, isNull);
      expect(
        CacheStrategy.varyMatches(
          responseHeaders: metadata.headers,
          cachedRequestHeaders: const {},
          requestHeaders: const {},
        ),
        isFalse,
      );
    });

    test('varyMatches with multiple values requires equal order', () {
      final headers = {
        'Vary': ['Accept'],
      };
      expect(
        CacheStrategy.varyMatches(
          responseHeaders: headers,
          cachedRequestHeaders: {
            'Accept': ['a', 'b'],
          },
          requestHeaders: {
            'accept': ['a', 'b'],
          },
        ),
        isTrue,
      );
      expect(
        CacheStrategy.varyMatches(
          responseHeaders: headers,
          cachedRequestHeaders: {
            'Accept': ['a', 'b'],
          },
          requestHeaders: {
            'accept': ['b', 'a'],
          },
        ),
        isFalse,
      );
    });
  });

  group('isCacheable', () {
    test('follows OkHttp status code and method rules', () {
      bool cacheable(
        int code, {
        String method = 'GET',
        Map<String, List<String>> responseHeaders = const {},
        Map<String, List<String>> requestHeaders = const {},
      }) => CacheStrategy.isCacheable(
        method: method,
        code: code,
        requestHeaders: requestHeaders,
        responseHeaders: responseHeaders,
      );

      for (final code in [
        200,
        203,
        204,
        300,
        301,
        404,
        405,
        410,
        414,
        501,
        308,
      ]) {
        expect(cacheable(code), isTrue, reason: 'status $code');
      }
      for (final code in [201, 206, 304, 400, 401, 403, 500, 503]) {
        expect(cacheable(code), isFalse, reason: 'status $code');
      }
      expect(cacheable(302), isFalse);
      expect(cacheable(307), isFalse);
      expect(
        cacheable(
          302,
          responseHeaders: {
            'Cache-Control': ['max-age=60'],
          },
        ),
        isTrue,
      );
      expect(
        cacheable(
          307,
          responseHeaders: {
            'Cache-Control': ['public'],
          },
        ),
        isTrue,
      );
      expect(
        cacheable(
          307,
          responseHeaders: {
            'Expires': [_httpDate(_now + _day)],
          },
        ),
        isTrue,
      );
      expect(cacheable(200, method: 'POST'), isFalse);
      expect(cacheable(200, method: 'HEAD'), isFalse);
      expect(
        cacheable(
          200,
          responseHeaders: {
            'Cache-Control': ['no-store'],
          },
        ),
        isFalse,
      );
      expect(
        cacheable(
          200,
          requestHeaders: {
            'Cache-Control': ['no-store'],
          },
        ),
        isFalse,
      );
    });
  });

  group('policy and options validation', () {
    test('CachePolicy rejects invalid combinations', () {
      expect(
        () => const CachePolicy(ttl: Duration(seconds: -1)).validate(),
        throwsArgumentError,
      );
      expect(
        () => const CachePolicy(
          ttl: Duration(seconds: 1),
          expiresAt: null,
          neverExpires: true,
        ).validate(),
        throwsArgumentError,
      );
      expect(
        () => const CachePolicy(maxStale: Duration(seconds: -1)).validate(),
        throwsArgumentError,
      );
      expect(
        () => const CachePolicy(minFresh: Duration(seconds: -1)).validate(),
        throwsArgumentError,
      );
      const CachePolicy.ttl(Duration(seconds: 1)).validate();
      const CachePolicy.neverExpires().validate();
    });

    test('Options rejects invalid values', () {
      expect(() => const Options(method: '  ').validate(), throwsArgumentError);
      expect(
        () => const Options(connectTimeout: Duration(seconds: -1)).validate(),
        throwsArgumentError,
      );
      expect(() => const Options(retries: -1).validate(), throwsRangeError);
      expect(
        () => const Options(maxRedirects: -1).validate(),
        throwsRangeError,
      );
    });
  });
}
