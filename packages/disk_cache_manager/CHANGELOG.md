# Changelog

## 2.0.1

- Updated the `anfs` dependency constraint to `^0.10.0` for `anzip` 4.0.0 compatibility.

## 2.0.0

- Fixed `HttpFetcher` responses for bodies transparently decompressed by `HttpClient`: `content-encoding` and compressed `content-length` headers are now removed and `length` is `-1`, so cached responses no longer claim a decompressed body is gzip-encoded.
- Aborts underlying `HttpClientRequest` work when stream-body upload or response-header waits time out, and aborts late-arriving requests after connect timeout.
- Single-flight keys now include request body identity/content and timeout/redirect/connection settings, preventing concurrent GETs with different bodies from being coalesced.
- `GET` requests with a non-null body now bypass the persistent cache (and honor `cacheOnly`/`only-if-cached` as a miss), preventing responses from different request bodies from being mixed under the URL-only cache key.
- Made `CacheResponse.close`, `DiskCacheManager.close`, and response body wrapper close reentrancy-safe.
- Initial release of the OkHttp-style HTTP cache manager built on `disk_cache`
  2.x, `anfs`, and `anio`.
- Added `DiskCacheManager` with `fetch`, `cache`, `get<T>`, `exists`, `remove`,
  `clear`/`evictAll`, `flush`, `close`, `delete`, `urls`, size/capacity
  getters, and request/hit/network/write statistics.
- Added OkHttp-style `CacheControl` parsing, `CacheStrategy` evaluation, HTTP
  date parsing, `Vary` matching, conditional requests, and `304 Not Modified`
  response merging.
- Added `CachePolicy` with explicit TTL, absolute expiration time, never-expire
  entries, and request modes (`normal`, `cacheOnly`, `networkOnly`, `refresh`).
- Added injectable `Fetcher`, `Options`, `CacheResponse`, `Transformer`,
  progress callbacks, single-flight cacheable downloads, and concurrency
  limiting.
- Added VM-only `HttpFetcher` backed by `dart:io` `HttpClient`; the core library
  stays platform-independent.
- Uses `package:clock` for cache time calculations (`clock.now()`); tests can
  inject a virtual clock with `withClock` instead of passing a clock parameter.
- Stores one entry per URL (a `Vary` mismatch misses and is replaced by the
  newer cacheable response). A `304 Not Modified` update rewrites the entry and
  buffers the cached body in memory while updating metadata. Follows OkHttp's
  private-cache model: `s-maxage` and `immutable` are parsed but do not change
  freshness, and `Authorization` has no special caching rule.
