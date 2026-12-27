import 'package:disk_cache_manager/disk_cache_manager.dart';
import 'package:test/test.dart';

void main() {
  group('CacheControl.parse', () {
    test('parses standard directives case-insensitively', () {
      const raw =
          'Public, Max-Age=60, s-maxage=120, must-revalidate, '
          'immutable, no-transform, private, no-cache, no-store, '
          'only-if-cached, min-fresh=5, max-stale=10';
      final control = CacheControl.parse({
        'cAcHe-CoNtRoL': [raw],
      });
      expect(control.isPublic, isTrue);
      expect(control.isPrivate, isTrue);
      expect(control.maxAgeSeconds, 60);
      expect(control.sMaxAgeSeconds, 120);
      expect(control.mustRevalidate, isTrue);
      expect(control.immutable, isTrue);
      expect(control.noTransform, isTrue);
      expect(control.noCache, isTrue);
      expect(control.noStore, isTrue);
      expect(control.onlyIfCached, isTrue);
      expect(control.minFreshSeconds, 5);
      expect(control.maxStaleSeconds, 10);
      expect(control.toString(), raw);
    });

    test('parses quoted values and semicolon separators', () {
      final control = CacheControl.parse({
        'Cache-Control': ['no-cache="Set-Cookie", max-age="42"'],
      });
      expect(control.noCache, isTrue);
      expect(control.maxAgeSeconds, 42);
      final semicolon = CacheControl.parse({
        'Cache-Control': ['max-age=5; min-fresh=2'],
      });
      expect(semicolon.maxAgeSeconds, 5);
      expect(semicolon.minFreshSeconds, 2);
    });

    test('handles missing and invalid numeric values', () {
      final control = CacheControl.parse({
        'Cache-Control': [
          'max-stale, max-age=abc, min-fresh=-3, s-maxage=999999999999',
        ],
      });
      expect(control.maxStaleSeconds, 2147483647);
      expect(control.maxAgeSeconds, -1);
      expect(control.minFreshSeconds, -1);
      expect(control.sMaxAgeSeconds, 2147483647);
      final invalidStale = CacheControl.parse({
        'Cache-Control': ['max-stale=abc'],
      });
      expect(invalidStale.maxStaleSeconds, 2147483647);
      final missingMinFresh = CacheControl.parse({
        'Cache-Control': ['min-fresh'],
      });
      expect(missingMinFresh.minFreshSeconds, -1);
    });

    test('parses Pragma directives and invalidates raw header value', () {
      final pragmaOnly = CacheControl.parse({
        'Pragma': ['no-cache'],
      });
      expect(pragmaOnly.noCache, isTrue);
      expect(pragmaOnly.toString(), 'no-cache');
      final both = CacheControl.parse({
        'Cache-Control': ['max-age=5'],
        'Pragma': ['no-cache'],
      });
      expect(both.maxAgeSeconds, 5);
      expect(both.noCache, isTrue);
      expect(both.toString(), 'no-cache, max-age=5');
    });

    test('builds a string for multiple Cache-Control headers', () {
      final control = CacheControl.parse({
        'Cache-Control': ['max-age=5', 'no-store'],
      });
      expect(control.maxAgeSeconds, 5);
      expect(control.noStore, isTrue);
      expect(control.toString(), 'no-store, max-age=5');
    });

    test('returns empty defaults for empty headers', () {
      final control = CacheControl.parse(const {});
      expect(control.noCache, isFalse);
      expect(control.noStore, isFalse);
      expect(control.maxAgeSeconds, -1);
      expect(control.maxStaleSeconds, -1);
      expect(control.toString(), '');
    });
  });

  group('CacheControlBuilder', () {
    test('builds directives and duration values', () {
      final control = CacheControlBuilder()
          .noCache()
          .noStore()
          .onlyIfCached()
          .noTransform()
          .immutable()
          .maxAge(const Duration(seconds: 30))
          .maxStale(const Duration(seconds: 5))
          .minFresh(const Duration(seconds: 2))
          .build();
      expect(control.noCache, isTrue);
      expect(control.noStore, isTrue);
      expect(control.onlyIfCached, isTrue);
      expect(control.noTransform, isTrue);
      expect(control.immutable, isTrue);
      expect(control.maxAgeSeconds, 30);
      expect(control.maxStaleSeconds, 5);
      expect(control.minFreshSeconds, 2);
      expect(control.sMaxAgeSeconds, -1);
      expect(control.toString(), contains('max-age=30'));
      expect(control.toString(), contains('max-stale=5'));
    });

    test('maxStale without a duration means unlimited', () {
      final control = CacheControlBuilder().maxStale().build();
      expect(control.maxStaleSeconds, 2147483647);
    });

    test('rejects negative durations', () {
      expect(
        () => CacheControlBuilder().maxAge(const Duration(seconds: -1)),
        throwsArgumentError,
      );
      expect(
        () => CacheControlBuilder().maxStale(const Duration(seconds: -1)),
        throwsArgumentError,
      );
      expect(
        () => CacheControlBuilder().minFresh(const Duration(seconds: -1)),
        throwsArgumentError,
      );
    });

    test('forceNetwork and forceCache constants', () {
      expect(CacheControl.forceNetwork.noCache, isTrue);
      expect(CacheControl.forceNetwork.toString(), 'no-cache');
      expect(CacheControl.forceCache.onlyIfCached, isTrue);
      expect(CacheControl.forceCache.maxStaleSeconds, 2147483647);
      expect(
        CacheControl.forceCache.toString(),
        'max-stale=2147483647, only-if-cached',
      );
    });
  });
}
