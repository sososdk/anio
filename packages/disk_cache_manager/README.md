# disk_cache_manager

OkHttp-style HTTP cache manager for Dart, built on
[`disk_cache`](../disk_cache), [`anfs`](../anfs), and [`anio`](../anio).

It stores HTTP responses by URL, evaluates OkHttp-style freshness and
validation rules (`Cache-Control`, `Expires`, `ETag`, `Last-Modified`, `304`,
`Vary`), and supports explicit TTLs or never-expiring entries through
`CachePolicy`. Network access is provided by an injectable `Fetcher`; a
VM-only `HttpFetcher` backed by `dart:io` is included, while the core library
stays platform-independent.

## Features

- **OkHttp-style cache policy** — `CacheControl` parsing, `CacheStrategy`
  evaluation, request directives (`no-cache`, `no-store`, `max-age`,
  `max-stale`, `min-fresh`, `only-if-cached`), response freshness
  (`max-age`, `Expires`, `Date`/`Age`, 10% `Last-Modified` heuristic),
  `Warning` headers, conditional requests, `304 Not Modified` header merging,
  and `Vary` matching.
- **Explicit expiration control** — `CachePolicy.ttl(Duration)`,
  `CachePolicy.expiresAt(DateTime)`, and `CachePolicy.neverExpires()` override
  header-derived freshness for stored entries. They never override `no-store`,
  non-`GET` methods, uncacheable status codes, or `Vary: *`.
- **Request-body GETs** — `GET` requests with a non-null body bypass the
  persistent URL-keyed cache (and miss under `cacheOnly`/`only-if-cached`) so
  responses for different bodies are never mixed.
- **Request modes** — `normal`, `cacheOnly` (cache-only with stale allowed),
  `networkOnly` (skip cache reads), and `refresh` (force conditional
  revalidation).
- **Fetcher abstraction** — `Fetcher` + `Options` + `CacheResponse`; VM-only
  `HttpFetcher` using `dart:io` `HttpClient`, plus a Web stub that throws
  `UnsupportedError` so custom fetchers can be supplied.
- **Streaming cache writes** — a cacheable network body is teed into the cache
  while being delivered to the caller. Draining the body to completion commits
  the entry; cancelling the stream or calling `CacheResponse.close()` aborts
  it. A `cache()` helper drains and discards the body.
- **Single-flight cacheable downloads** — concurrent `get()`/`cache()` calls
  for the same URL and request/cache policy share one cacheable network
  download; waiters open independent cached bodies. Non-cacheable responses are
  not coalesced.
- **Concurrency limit** — `maxConcurrent` bounds active `Fetcher.fetch` calls;
  waiting single-flight callers do not hold a permit.
- **Management API** — `fetch`, `cache`, `get<T>`, `exists`, `remove`, `clear`,
  `evictAll`, `flush`, `urls`, `close`, `delete`, `size`, `maxSize`,
  `entryCount`, `isClosed`, and request/hit/network/write statistics.

## Platform support

- The core library (`DiskCacheManager`, `CacheControl`, `CacheStrategy`,
  `CachePolicy`, `Options`, `CacheResponse`, `Fetcher`, etc.) is pure Dart and
  works on VM, Node.js, and Chrome (dart2js and dart2wasm).
- `HttpFetcher` is available only on `dart:io` platforms (VM/Flutter). On Web,
  constructing `HttpFetcher` throws `UnsupportedError`; pass a custom `Fetcher`
  to `DiskCacheManager.open`.

## Installation

```yaml
dependencies:
  disk_cache_manager: ^2.0.0
```

## Quick start

With a custom fetcher (works on every platform):

```dart
import 'package:anfs/anfs.dart';
import 'package:disk_cache_manager/disk_cache_manager.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;

final class MyFetcher implements Fetcher {
  @override
  Future<CacheResponse> fetch(
    String url, {
    Options options = const Options(),
  }) async {
    final body = 'hello'.codeUnits;
    return CacheResponse(
      url,
      options.method,
      {'Content-Type': ['text/plain'], 'Cache-Control': ['max-age=60']},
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
  final manager = await DiskCacheManager.open(
    fileSystem,
    directory: 'my_app_cache',
    maxSize: 8 << 20,
    fetcher: MyFetcher(),
  );

  const url = 'https://example.com/data';
  final response = await manager.fetch(url);
  final bytes = await response.body.fold<List<int>>(
    <int>[],
    (all, chunk) => all..addAll(chunk),
  );
  await response.close();
  print('fromCache=${response.fromCache}, bytes=$bytes');

  await manager.close();
}
```

On the VM, omit `fetcher` to use `HttpFetcher`:

```dart
final class TextTransformer implements Transformer<String> {
  const TextTransformer();

  @override
  Future<String> transform(CacheResponse value) async {
    final bytes = await value.body.fold<List<int>>(
      <int>[],
      (all, chunk) => all..addAll(chunk),
    );
    await value.close();
    return String.fromCharCodes(bytes);
  }
}

final manager = await DiskCacheManager.open(
  FileSystem.system(),
  directory: '/path/to/cache',
  maxSize: 64 << 20,
);
final text = await manager.get<String>(
  'https://example.com/data',
  transformer: const TextTransformer(),
);
await manager.close();
```

## Cache policy

### Header-based rules

`CacheStrategy.evaluate` follows OkHttp's `CacheStrategy` behavior:

- Only `GET` responses are cached. `POST`, `PUT`, `DELETE`, `PATCH`, and
  `PURGE` invalidate the URL entry.
- Cacheable status codes: `200, 203, 204, 300, 301, 404, 405, 410, 414, 501,
  308`; `302`/`307` only with `Expires`, `max-age`, `public`, or `private`.
  Responses that do not promise a body (`204`, `205`, `304`, `HEAD`) are not
  stored.
- `no-store` on the request or response prevents storing; a request
  `no-store` also ignores cached entries.
- Freshness lifetime: response `max-age`; otherwise `Expires - Date`;
  otherwise the 10% `Last-Modified` heuristic for URLs without a query.
  `s-maxage` is parsed but ignored because this is a private cache.
- `Age` and `Date` contribute to response age.
- Request directives: `no-cache` (full network), `max-age` (cap freshness),
  `min-fresh`, `max-stale` (unless response `must-revalidate`), and
  `only-if-cached` (throws `CacheMissException` on a miss).
- `Pragma: no-cache` is parsed like `Cache-Control` directives, matching
  OkHttp.
- Stale cached entries with `ETag`, `Last-Modified`, or `Date` trigger a
  conditional request (`If-None-Match` takes priority over
  `If-Modified-Since`). `304 Not Modified` merges headers using OkHttp's
  rules, refreshes metadata, and returns the cached body.
- `Vary` matching compares stored request-header values case-insensitively by
  field name and exactly by value/order. `Vary: *` is never cached or matched.
- Following OkHttp, `Authorization` has no special caching rule; add
  `Cache-Control: no-store` if authorization-dependent responses must not be
  cached.
- `immutable` is parsed for completeness; like OkHttp's cache strategy it
  does not change freshness or validation decisions.

### Explicit `CachePolicy`

Attach `CachePolicy` to `Options.cachePolicy`:

```dart
// Store with a 5-minute TTL, overriding response headers.
await manager.fetch(
  url,
  options: const Options(
    cachePolicy: CachePolicy.ttl(Duration(minutes: 5)),
  ),
);

// Store with an absolute expiration time.
await manager.fetch(
  url,
  options: Options(
    cachePolicy: CachePolicy.expiresAt(DateTime.now().add(const Duration(hours: 1))),
  ),
);

// Store an entry that never expires by time.
await manager.fetch(
  url,
  options: const Options(cachePolicy: CachePolicy.neverExpires()),
);
```

Rules:

- `ttl`, `expiresAt`, and `neverExpires` are mutually exclusive and are
  validated by `CachePolicy.validate()` / `Options.validate()`.
- `ttl` and `expiresAt` apply to entries written by that request. `ttl == 0`
  or an `expiresAt` in the past stores an immediately stale entry (it is still
  stored and will revalidate/replace on the next request).
- `neverExpires` makes the stored entry fresh regardless of age, but request
  directives such as `Cache-Control: no-cache` or `max-age` can still force
  network validation, and explicit policy overrides never bypass `no-store`,
  non-GET methods, uncacheable status codes, or `Vary: *`.
- Modes: `CacheMode.normal`, `CacheMode.cacheOnly` (cache only; stale entries
  allowed unless forbidden by `must-revalidate`/`no-cache`), `CacheMode.networkOnly`
  (skip cache reads; responses may still be stored), and `CacheMode.refresh`
  (force conditional revalidation when a cached validator exists).
- `maxStale` / `minFresh` override request directives for `normal`/`refresh`;
  `cacheOnly` allows stale entries by default and ignores them.

`CacheControl.parse(headers)`, `CacheControlBuilder`, `CacheControl.forceNetwork`,
`CacheControl.forceCache`, and `CacheStrategy.evaluate` / `isCacheable` /
`varyMatches` / `expiresAtFor` are public for reuse and deterministic tests.

### Time and testing

Cache time calculations (`max-age`, `Expires`, `Age`, `ttl`, `expiresAt`,
`neverExpires`, conditional revalidation, and `Warning` heuristics) use
`package:clock`'s `clock.now()`. In production this is system time; tests can
inject a virtual clock with `withClock(Clock(() => ...), () async { ... })`
without adding parameters to the public API. `CacheStrategy.evaluate` also
accepts an explicit `nowMillis` for pure unit tests.

## Fetching, single-flight, and progress

- `fetch(url, {options, downloadProgress})` returns a `CacheResponse` following
  the cache strategy.
- `get<T>(url, {options, downloadProgress, transformer})` fetches and applies a
  `Transformer<T>`. Concurrent `GET` calls with the same URL, headers, and
  cache policy are coalesced when the response is cacheable: one network
  download is performed, committed to the cache, and every caller opens its own
  cached response body. Non-cacheable responses are not coalesced (each caller
  fetches independently).
- `cache(url, {options, downloadProgress})` is `get<void>` with
  `TransparentTransformer`, which drains and closes the body.
- The `transformer` receives the response and owns its body; consume it (and
  call `response.close()`) or use `TransparentTransformer`.
- `downloadProgress(receivedBytes, totalBytes)` reports progress while a
  cacheable body is written or a plain network body is wrapped; `totalBytes` is
  `-1` when the content length is unknown. Cache hits do not report progress.
- `CacheResponse` implements `AsyncCloseable`; `close()` is idempotent. A
  response's `body` is single-subscription. Draining it to completion commits a
  cache write; cancelling the subscription or calling `close()` early aborts
  it. If a response is never listened to and never closed, its cache editor
  remains open until `DiskCacheManager.close()` aborts it, so always drain or
  close responses.
- `options.method != 'GET'` bypasses caching and single-flight; invalidating
  methods remove any cached entry for the URL.

## Management API and statistics

- `exists(url)` checks whether a committed entry exists without evaluating
  expiry/`Vary` and without updating LRU order or writing `READ` records.
- `remove(url)` removes the entry (returns `false` for missing or zombie
  entries). `clear()` / `evictAll()` remove all entries; `flush()` trims and
  flushes buffered journal records; `urls()` scans stored metadata (O(entries))
  and skips corrupt entries.
- `size`, `maxSize`, and `entryCount` expose the underlying `disk_cache`
  capacity state. `close()` is idempotent, cancels in-flight network work,
  aborts active cache writers, and closes the fetcher and cache. `delete()`
  closes the manager and recursively removes the cache directory (including
  unknown files).
- Statistics: `requestCount` counts top-level `fetch`/`get`/`cache` calls;
  `hitCount` counts calls served from a fresh cache without a network fetch
  (`304` counts as network, not a hit); `networkCount` counts actual
  `Fetcher.fetch` calls (coalesced downloads count once); `writeCount` counts
  committed cache entries; `writeAbortCount` counts aborted writes after an
  editor was opened (`edit() == null` skips are not counted).

## Storage and limitations

- Each URL is stored as a two-value `disk_cache` entry: metadata JSON in value
  `0` and the body in value `1`. The cache key is the SHA-256 hex digest of the
  requested URL.
- One entry per URL is kept (OkHttp style): a `Vary` mismatch misses and the
  newer cacheable response replaces the entry.
- A `304 Not Modified` update rewrites the cache entry; the cached body is
  buffered in memory while metadata is updated because `disk_cache` 2.x does
  not expose metadata-only edits while a snapshot is open.
- The cache directory follows `disk_cache`'s single-instance rules: one
  manager/cache per canonical directory per process and underlying
  `FileSystem`. Multi-process or multi-isolate sharing and symbolic-link
  aliases are not supported.
- The manager owns the `Fetcher` passed to `open` and closes it in `close()`.
  `HttpFetcher` closes its `HttpClient` only when it created the client; a
  caller-supplied `HttpClient` remains caller-owned.
- When `HttpClient` transparently decompresses a response body, `HttpFetcher`
  removes `content-encoding` and compressed `content-length` headers and reports
  `length` as `-1` (decoded length unknown). Cached entries store the plaintext
  bytes and their actual cached length.
- `HttpFetcher` returns responses with any HTTP status code (caching decisions
  are made by the manager), follows redirects according to `Options`, retries
  safe methods (`GET`, `HEAD`, `OPTIONS`, `TRACE`) up to `Options.retries`
  times on transport failures, and wraps connection/header exchange errors and
  timeouts in `FetchException`. `Options.writeTimeout` bounds stream
  request-body upload and request completion/response-header wait; a read
  timeout while consuming the body stream surfaces as `TimeoutException` from
  that stream.

## Errors

- Invalid keys/arguments and invalid policies throw `ArgumentError`/
  `RangeError`; lifecycle misuse throws `StateError`.
- `Fetcher` transport failures propagate (for `HttpFetcher`, as
  `FetchException`); `CacheMissException` is thrown for unsatisfied
  `cacheOnly`/`only-if-cached` requests.
- File system failures propagate from `disk_cache` as `FileSystemException`.
  A failed underlying cache can cause cache reads/writes to be skipped or
  throw; `fetch`/`get` still return network responses when possible.

## Development

Run from the package directory:

```bash
dart format lib test example
dart analyze --fatal-infos --fatal-warnings
dart test -p vm
dart test -p node -c dart2js test/cache_control_test.dart test/cache_strategy_test.dart test/disk_cache_manager_test.dart
dart test -p node -c dart2wasm test/cache_control_test.dart test/cache_strategy_test.dart test/disk_cache_manager_test.dart
dart test -p chrome -c dart2js test/cache_control_test.dart test/cache_strategy_test.dart test/disk_cache_manager_test.dart --suite-load-timeout=8m
dart test -p chrome -c dart2wasm test/cache_control_test.dart test/cache_strategy_test.dart test/disk_cache_manager_test.dart --suite-load-timeout=8m
```

## License

MIT — see [LICENSE](LICENSE).
