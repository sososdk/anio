/// Core public types shared by `DiskCacheManager` and `HttpFetcher`.
///
/// This library is not imported directly; use `package:disk_cache_manager/disk_cache_manager.dart`.
library;

import 'dart:async';

import 'package:anio/anio.dart';

/// Cache read/write modes for a request.
enum CacheMode {
  /// Use the cache according to OkHttp-style freshness and validation rules.
  normal,

  /// Only use the cache; never perform a network request. Stale entries are
  /// allowed unless forbidden by response directives such as `must-revalidate`
  /// or `no-cache`. A miss throws `CacheMissException`.
  cacheOnly,

  /// Skip reading the cache and always perform a full network request.
  /// Responses may still be stored unless caching is forbidden by headers or
  /// policy.
  networkOnly,

  /// Read any matching cache candidate and force revalidation with a
  /// conditional request when a validator (`ETag`, `Last-Modified`, or `Date`)
  /// exists, even if the cached entry is still fresh. A `304 Not Modified`
  /// response updates and returns the cached body; any other response replaces
  /// it when cacheable.
  refresh,
}

/// Expiration and request policy for a cache operation.
///
/// [ttl], [expiresAt], and [neverExpires] are mutually exclusive write
/// policies. They override the freshness lifetime computed from response
/// headers for entries stored by this request. They do not override
/// `no-store`, non-GET methods, uncacheable status codes, or `Vary: *`.
final class CachePolicy {
  /// Creates a policy with the given [mode] and optional expiration overrides.
  const CachePolicy({
    this.mode = CacheMode.normal,
    this.ttl,
    this.expiresAt,
    this.neverExpires = false,
    this.maxStale,
    this.minFresh,
  });

  /// Stores responses with a relative freshness lifetime of [ttl].
  const CachePolicy.ttl(Duration ttl) : this(ttl: ttl);

  /// Stores responses that expire at the absolute time [expiresAt].
  const CachePolicy.expiresAt(DateTime expiresAt) : this(expiresAt: expiresAt);

  /// Stores responses that never expire by time.
  const CachePolicy.neverExpires() : this(neverExpires: true);

  /// Reads only from the cache, allowing stale entries.
  const CachePolicy.cacheOnly() : this(mode: CacheMode.cacheOnly);

  /// Skips reading the cache and always uses the network.
  const CachePolicy.networkOnly() : this(mode: CacheMode.networkOnly);

  /// Forces conditional revalidation of a matching cached entry.
  const CachePolicy.refresh() : this(mode: CacheMode.refresh);

  /// Request behavior mode.
  final CacheMode mode;

  /// Relative freshness lifetime for stored responses, overriding response
  /// headers. `Duration.zero` stores an immediately stale entry.
  final Duration? ttl;

  /// Absolute expiration time for stored responses, overriding response
  /// headers. A time in the past stores an immediately stale entry.
  final DateTime? expiresAt;

  /// When true, stored responses never expire by time.
  final bool neverExpires;

  /// Overrides the request `max-stale` allowance for [CacheMode.normal] and
  /// [CacheMode.refresh]. Ignored by [CacheMode.cacheOnly] and
  /// [CacheMode.networkOnly].
  final Duration? maxStale;

  /// Overrides the request `min-fresh` requirement for [CacheMode.normal] and
  /// [CacheMode.refresh]. Ignored by [CacheMode.cacheOnly] and
  /// [CacheMode.networkOnly].
  final Duration? minFresh;

  /// Validates this policy and throws [ArgumentError] when invalid.
  void validate() {
    if (ttl != null && ttl!.isNegative) {
      throw ArgumentError.value(ttl, 'ttl', 'must not be negative');
    }
    final explicitCount =
        (ttl != null ? 1 : 0) +
        (expiresAt != null ? 1 : 0) +
        (neverExpires ? 1 : 0);
    if (explicitCount > 1) {
      throw ArgumentError(
        'CachePolicy.ttl, expiresAt, and neverExpires are mutually exclusive',
      );
    }
    if (maxStale != null && maxStale!.isNegative) {
      throw ArgumentError.value(maxStale, 'maxStale', 'must not be negative');
    }
    if (minFresh != null && minFresh!.isNegative) {
      throw ArgumentError.value(minFresh, 'minFresh', 'must not be negative');
    }
  }
}

/// Options controlling a fetch or cache request.
final class Options {
  /// Creates request options.
  const Options({
    this.method = 'GET',
    this.headers = const <String, List<String>>{},
    this.body,
    this.connectTimeout = const Duration(seconds: 10),
    this.writeTimeout = const Duration(seconds: 10),
    this.readTimeout = const Duration(seconds: 10),
    this.followRedirects = true,
    this.maxRedirects = 5,
    this.retries = 3,
    this.persistentConnection = true,
    this.extra,
    this.cachePolicy = const CachePolicy(),
  });

  /// HTTP method. Only `GET` responses are cached.
  final String method;

  /// Request headers. Header names are treated case-insensitively.
  final Map<String, List<String>> headers;

  /// Optional request body for [HttpFetcher]: a `List<int>`, `String`, or
  /// `Stream<List<int>>`.
  final Object? body;

  /// Connection timeout. `Duration.zero` disables this timeout.
  final Duration connectTimeout;

  /// Timeout for uploading a stream request body and for completing the
  /// request/waiting for response headers. `Duration.zero` disables this
  /// timeout.
  final Duration writeTimeout;

  /// Timeout for reading the response. `Duration.zero` disables this timeout.
  final Duration readTimeout;

  /// Whether [HttpFetcher] follows redirects.
  final bool followRedirects;

  /// Maximum redirects followed by [HttpFetcher].
  final int maxRedirects;

  /// Number of retries after a failed safe transport attempt (`GET`, `HEAD`,
  /// `OPTIONS`, `TRACE`).
  final int retries;

  /// Whether [HttpFetcher] keeps persistent connections.
  final bool persistentConnection;

  /// Free-form data for custom [Fetcher] implementations.
  final Map<String, dynamic>? extra;

  /// Cache expiration and request policy.
  final CachePolicy cachePolicy;

  /// Validates these options and throws [ArgumentError] when invalid.
  void validate() {
    if (method.trim().isEmpty) {
      throw ArgumentError.value(method, 'method', 'must not be empty');
    }
    if (connectTimeout.isNegative) {
      throw ArgumentError.value(
        connectTimeout,
        'connectTimeout',
        'must not be negative',
      );
    }
    if (writeTimeout.isNegative) {
      throw ArgumentError.value(
        writeTimeout,
        'writeTimeout',
        'must not be negative',
      );
    }
    if (readTimeout.isNegative) {
      throw ArgumentError.value(
        readTimeout,
        'readTimeout',
        'must not be negative',
      );
    }
    if (retries < 0) {
      throw RangeError.range(retries, 0, null, 'retries');
    }
    if (maxRedirects < 0) {
      throw RangeError.range(maxRedirects, 0, null, 'maxRedirects');
    }
    cachePolicy.validate();
  }
}

/// A response returned by a [Fetcher] or by the cache.
///
/// The [body] stream is single-subscription and owned by the caller. Consuming
/// the stream to completion commits a cache write (when applicable); calling
/// [close] or cancelling the subscription early aborts it. Either drain the
/// body or call [close] so cache editors and snapshots are released.
final class CacheResponse implements AsyncCloseable {
  /// Creates a cache response.
  ///
  /// [onClose], when provided, is invoked by [close] to release resources owned
  /// by the response body (for example a cache snapshot or cache writer).
  CacheResponse(
    this.url,
    this.method,
    Map<String, List<String>> headers,
    this.code,
    this.length,
    this.body, {
    this.fromCache = false,
    this.expiresAt,
    this.neverExpires = false,
    this.onClose,
  }) : headers = _freezeHeaders(headers);

  /// The requested resource URL.
  final String url;

  /// The HTTP method.
  final String method;

  /// Response headers with case-insensitive names.
  final Map<String, List<String>> headers;

  /// HTTP status code.
  final int code;

  /// Declared content length, or `-1` when unknown. For cached responses this
  /// is the actual cached body length.
  final int length;

  /// Response body stream. It is single-subscription; the caller owns the
  /// subscription and must either drain it or cancel it.
  final Stream<List<int>> body;

  /// Whether this response was served from the cache.
  final bool fromCache;

  /// Effective expiration time for a cached response, or `null` when unknown or
  /// never expiring.
  final DateTime? expiresAt;

  /// Whether this response is cached with [CachePolicy.neverExpires].
  final bool neverExpires;

  /// Optional cleanup callback invoked once by [close].
  final Future<void> Function()? onClose;

  Future<void>? _closeFuture;

  /// Releases resources associated with this response and aborts an incomplete
  /// cache write. Closing is idempotent.
  @override
  Future<void> close() {
    final existing = _closeFuture;
    if (existing != null) return existing;
    final completer = Completer<void>();
    _closeFuture = completer.future;
    Future<void>.sync(() async {
      final callback = onClose;
      if (callback != null) await callback();
    }).then(
      (_) => completer.complete(),
      onError: (Object error, StackTrace stackTrace) {
        completer.completeError(error, stackTrace);
      },
    );
    return completer.future;
  }
}

/// Transforms a [CacheResponse] into a value.
abstract class Transformer<T> {
  /// Transforms [value].
  FutureOr<T> transform(CacheResponse value);
}

/// A [Transformer] that consumes and closes the response body without keeping
/// it.
final class TransparentTransformer implements Transformer<void> {
  /// Creates a transparent transformer.
  const TransparentTransformer();

  @override
  Future<void> transform(CacheResponse value) async {
    try {
      await value.body.drain<void>();
    } finally {
      await value.close();
    }
  }
}

/// Reports download progress in bytes.
///
/// [totalBytes] is the declared content length, or `-1` when unknown.
typedef ProgressCallback = void Function(int receivedBytes, int totalBytes);

/// Defines how resources are fetched from the network or another backend.
abstract interface class Fetcher {
  /// Fetches [url] using [options] and returns its response.
  Future<CacheResponse> fetch(String url, {Options options = const Options()});

  /// Releases resources owned by this fetcher. Closing is idempotent.
  Future<void> close();
}

/// An exception thrown when a [Fetcher] cannot complete a request.
final class FetchException implements Exception {
  /// Creates a fetch exception.
  const FetchException(this.message, {this.url, this.statusCode, this.cause});

  /// Human-readable error message.
  final String message;

  /// Request URL, when available.
  final String? url;

  /// HTTP status code, when the failure is associated with a status.
  final int? statusCode;

  /// Underlying error, when available.
  final Object? cause;

  @override
  String toString() {
    final buffer = StringBuffer('FetchException: $message');
    if (url != null) buffer.write(' ($url)');
    if (statusCode != null) buffer.write(' [status: $statusCode]');
    if (cause != null) buffer.write(': $cause');
    return buffer.toString();
  }
}

/// An exception thrown when a cache-only request cannot be satisfied.
final class CacheMissException implements Exception {
  /// Creates a cache miss exception for [url].
  const CacheMissException(this.url);

  /// The URL that was not found in the cache.
  final String url;

  @override
  String toString() => 'CacheMissException: no usable cached response for $url';
}

Map<String, List<String>> _freezeHeaders(Map<String, List<String>> headers) {
  final result = <String, List<String>>{};
  for (final entry in headers.entries) {
    result[entry.key] = List<String>.unmodifiable(entry.value);
  }
  return Map<String, List<String>>.unmodifiable(result);
}
