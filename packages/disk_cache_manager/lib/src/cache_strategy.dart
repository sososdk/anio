part of '../disk_cache_manager.dart';

/// The result of evaluating cache freshness and validation rules.
final class CacheStrategy {
  const CacheStrategy._({
    required this.useCache,
    required this.needsNetwork,
    required this.cacheMiss,
    required this.cachedMetadata,
    required this.conditionalHeaders,
    required this.networkRequestHeaders,
    required this.warnings,
    required this.ageMillis,
    required this.freshnessLifetimeMillis,
    required this.isFresh,
  });

  /// Whether the cached response can be served without a network request.
  final bool useCache;

  /// Whether a network request is required.
  final bool needsNetwork;

  /// Whether a cache-only request cannot be satisfied.
  ///
  /// When true, [useCache] and [needsNetwork] are both false.
  final bool cacheMiss;

  /// The cached metadata selected for direct use or conditional validation, or
  /// `null` when no cached candidate should be used.
  final CacheMetadata? cachedMetadata;

  /// Conditional request headers (`If-None-Match` or `If-Modified-Since`) to
  /// add to the network request.
  final Map<String, List<String>> conditionalHeaders;

  /// Request headers to send to the network, including [conditionalHeaders].
  final Map<String, List<String>> networkRequestHeaders;

  /// `Warning` header values to add when serving a stale or heuristic cached
  /// response.
  final List<String> warnings;

  /// Age of the cached response in milliseconds.
  final int ageMillis;

  /// Freshness lifetime of the cached response in milliseconds.
  final int freshnessLifetimeMillis;

  /// Raw freshness (`ageMillis < freshnessLifetimeMillis`) before applying
  /// request directives. Entries stored with `neverExpires` are fresh.
  final bool isFresh;

  /// Evaluates caching rules for [method] and [requestHeaders].
  ///
  /// [cachedMetadata] is the stored candidate, if any. [nowMillis] defaults to
  /// `package:clock`'s `clock.now()` and can be injected for deterministic
  /// tests.
  static CacheStrategy evaluate({
    required String method,
    required Map<String, List<String>> requestHeaders,
    CacheMetadata? cachedMetadata,
    CachePolicy policy = const CachePolicy(),
    int? nowMillis,
  }) {
    policy.validate();
    final now = nowMillis ?? clock.now().millisecondsSinceEpoch;
    final requestCacheControl = CacheControl.parse(requestHeaders);
    final hasRequestConditions =
        _headerValue(requestHeaders, 'If-None-Match') != null ||
        _headerValue(requestHeaders, 'If-Modified-Since') != null;
    final isGet = method == 'GET';
    final isCacheOnly =
        policy.mode == CacheMode.cacheOnly || requestCacheControl.onlyIfCached;
    final isPolicyCacheOnly = policy.mode == CacheMode.cacheOnly;
    final isNetworkOnly = policy.mode == CacheMode.networkOnly;
    final isRefresh = policy.mode == CacheMode.refresh;
    final plainHeaders = _freezeHeaders(requestHeaders);

    CacheMetadata? candidate;
    if (isGet &&
        !isNetworkOnly &&
        !requestCacheControl.noStore &&
        !hasRequestConditions &&
        cachedMetadata != null) {
      final varyOk = _varyMatches(
        responseHeaders: cachedMetadata.headers,
        cachedRequestHeaders: cachedMetadata.varyRequestHeaders,
        requestHeaders: requestHeaders,
      );
      final cacheable = isCacheable(
        method: method,
        code: cachedMetadata.code,
        requestHeaders: requestHeaders,
        responseHeaders: cachedMetadata.headers,
      );
      if (varyOk && cacheable) {
        candidate = cachedMetadata;
      }
    }
    if (candidate != null && !isRefresh && requestCacheControl.noCache) {
      candidate = null;
    }

    if (candidate == null) {
      if (isCacheOnly) {
        return CacheStrategy._(
          useCache: false,
          needsNetwork: false,
          cacheMiss: true,
          cachedMetadata: null,
          conditionalHeaders: const <String, List<String>>{},
          networkRequestHeaders: plainHeaders,
          warnings: const <String>[],
          ageMillis: 0,
          freshnessLifetimeMillis: 0,
          isFresh: false,
        );
      }
      return CacheStrategy._(
        useCache: false,
        needsNetwork: true,
        cacheMiss: false,
        cachedMetadata: null,
        conditionalHeaders: const <String, List<String>>{},
        networkRequestHeaders: plainHeaders,
        warnings: const <String>[],
        ageMillis: 0,
        freshnessLifetimeMillis: 0,
        isFresh: false,
      );
    }

    final responseCacheControl = CacheControl.parse(candidate.headers);
    final ageMillis = _cacheResponseAge(candidate, now);
    final freshnessLifetimeMillis = _freshnessLifetimeMillis(candidate);
    final isFresh =
        candidate.neverExpires || ageMillis < freshnessLifetimeMillis;

    if (!isRefresh) {
      var freshMillis = freshnessLifetimeMillis;
      if (requestCacheControl.maxAgeSeconds != -1) {
        final requestMaxAge = requestCacheControl.maxAgeSeconds * 1000;
        if (requestMaxAge < freshMillis) freshMillis = requestMaxAge;
      }
      final minFreshSeconds = isPolicyCacheOnly
          ? -1
          : (policy.minFresh != null
                ? policy.minFresh!.inSeconds
                : requestCacheControl.minFreshSeconds);
      final minFreshMillis = minFreshSeconds == -1 ? 0 : minFreshSeconds * 1000;
      var maxStaleMillis = 0;
      if (!responseCacheControl.mustRevalidate) {
        final int maxStaleSeconds;
        if (isPolicyCacheOnly) {
          maxStaleSeconds = _maxInt32;
        } else if (policy.maxStale != null) {
          maxStaleSeconds = policy.maxStale!.inSeconds;
        } else {
          maxStaleSeconds = requestCacheControl.maxStaleSeconds;
        }
        if (maxStaleSeconds != -1) {
          maxStaleMillis = maxStaleSeconds * 1000;
        }
      }
      if (!responseCacheControl.noCache &&
          ageMillis + minFreshMillis < freshMillis + maxStaleMillis) {
        final warnings = <String>[];
        if (ageMillis + minFreshMillis >= freshMillis) {
          warnings.add('110 HttpURLConnection "Response is stale"');
        }
        const oneDayMillis = 24 * 60 * 60 * 1000;
        if (ageMillis > oneDayMillis &&
            _isFreshnessLifetimeHeuristic(candidate)) {
          warnings.add('113 HttpURLConnection "Heuristic expiration"');
        }
        return CacheStrategy._(
          useCache: true,
          needsNetwork: false,
          cacheMiss: false,
          cachedMetadata: candidate,
          conditionalHeaders: const <String, List<String>>{},
          networkRequestHeaders: plainHeaders,
          warnings: List<String>.unmodifiable(warnings),
          ageMillis: ageMillis,
          freshnessLifetimeMillis: freshnessLifetimeMillis,
          isFresh: isFresh,
        );
      }
      if (isCacheOnly) {
        return CacheStrategy._(
          useCache: false,
          needsNetwork: false,
          cacheMiss: true,
          cachedMetadata: null,
          conditionalHeaders: const <String, List<String>>{},
          networkRequestHeaders: plainHeaders,
          warnings: const <String>[],
          ageMillis: ageMillis,
          freshnessLifetimeMillis: freshnessLifetimeMillis,
          isFresh: isFresh,
        );
      }
    } else if (isCacheOnly) {
      return CacheStrategy._(
        useCache: false,
        needsNetwork: false,
        cacheMiss: true,
        cachedMetadata: null,
        conditionalHeaders: const <String, List<String>>{},
        networkRequestHeaders: plainHeaders,
        warnings: const <String>[],
        ageMillis: ageMillis,
        freshnessLifetimeMillis: freshnessLifetimeMillis,
        isFresh: isFresh,
      );
    }

    final etag = _headerValue(candidate.headers, 'ETag');
    final lastModified = _headerValue(candidate.headers, 'Last-Modified');
    final servedDate = _headerValue(candidate.headers, 'Date');
    String? conditionName;
    String? conditionValue;
    if (etag != null) {
      conditionName = 'If-None-Match';
      conditionValue = etag;
    } else if (lastModified != null) {
      conditionName = 'If-Modified-Since';
      conditionValue = lastModified;
    } else if (servedDate != null) {
      conditionName = 'If-Modified-Since';
      conditionValue = servedDate;
    }
    if (conditionName == null) {
      return CacheStrategy._(
        useCache: false,
        needsNetwork: true,
        cacheMiss: false,
        cachedMetadata: null,
        conditionalHeaders: const <String, List<String>>{},
        networkRequestHeaders: plainHeaders,
        warnings: const <String>[],
        ageMillis: ageMillis,
        freshnessLifetimeMillis: freshnessLifetimeMillis,
        isFresh: isFresh,
      );
    }
    final conditional = <String, List<String>>{};
    if (_headerValues(requestHeaders, conditionName).isEmpty) {
      conditional[conditionName] = <String>[conditionValue!];
    }
    final conditionalFrozen = _freezeHeaders(conditional);
    final networkHeaders = <String, List<String>>{};
    for (final entry in requestHeaders.entries) {
      networkHeaders[entry.key] = List<String>.from(entry.value);
    }
    for (final entry in conditional.entries) {
      for (final value in entry.value) {
        _addHeaderValue(networkHeaders, entry.key, value);
      }
    }
    return CacheStrategy._(
      useCache: false,
      needsNetwork: true,
      cacheMiss: false,
      cachedMetadata: candidate,
      conditionalHeaders: conditionalFrozen,
      networkRequestHeaders: _freezeHeaders(networkHeaders),
      warnings: const <String>[],
      ageMillis: ageMillis,
      freshnessLifetimeMillis: freshnessLifetimeMillis,
      isFresh: isFresh,
    );
  }

  /// Returns whether a response can be stored for [method], [code], and headers.
  ///
  /// Follows OkHttp's `CacheStrategy.isCacheable`: only `GET` responses are
  /// cacheable, `302`/`307` require `Expires`, `max-age`, `public`, or
  /// `private`, and `no-store` on either request or response forbids storage.
  /// Callers must also reject `Vary: *` and bodyless responses when storing.
  static bool isCacheable({
    required String method,
    required int code,
    required Map<String, List<String>> requestHeaders,
    required Map<String, List<String>> responseHeaders,
  }) {
    if (method != 'GET') return false;
    final responseCacheControl = CacheControl.parse(responseHeaders);
    final requestCacheControl = CacheControl.parse(requestHeaders);
    switch (code) {
      case 200:
      case 203:
      case 204:
      case 300:
      case 301:
      case 404:
      case 405:
      case 410:
      case 414:
      case 501:
      case 308:
        break;
      case 302:
      case 307:
        if (_headerValue(responseHeaders, 'Expires') == null &&
            responseCacheControl.maxAgeSeconds == -1 &&
            !responseCacheControl.isPublic &&
            !responseCacheControl.isPrivate) {
          return false;
        }
      default:
        return false;
    }
    return !responseCacheControl.noStore && !requestCacheControl.noStore;
  }

  /// Returns whether request headers satisfy the response's `Vary` fields.
  static bool varyMatches({
    required Map<String, List<String>> responseHeaders,
    required Map<String, List<String>> cachedRequestHeaders,
    required Map<String, List<String>> requestHeaders,
  }) => _varyMatches(
    responseHeaders: responseHeaders,
    cachedRequestHeaders: cachedRequestHeaders,
    requestHeaders: requestHeaders,
  );

  /// Returns the effective expiration time for [metadata], or `null` when the
  /// entry never expires.
  static DateTime? expiresAtFor(CacheMetadata metadata) {
    if (metadata.neverExpires) return null;
    if (metadata.explicitExpiresAtMillis != null) {
      return DateTime.fromMillisecondsSinceEpoch(
        metadata.explicitExpiresAtMillis!,
        isUtc: true,
      );
    }
    if (metadata.explicitTtlMillis != null) {
      return DateTime.fromMillisecondsSinceEpoch(
        metadata.receivedResponseMillis + metadata.explicitTtlMillis!,
        isUtc: true,
      );
    }
    final served =
        _servedDateMillis(metadata) ?? metadata.receivedResponseMillis;
    return DateTime.fromMillisecondsSinceEpoch(
      served + _freshnessLifetimeMillis(metadata),
      isUtc: true,
    );
  }
}

// 2^52, written in decimal so dart2js does not truncate a bitwise shift.
const int _infiniteMillis = 4503599627370496;

int _cacheResponseAge(CacheMetadata metadata, int nowMillis) {
  final servedDate = _servedDateMillis(metadata);
  final apparentReceivedAge = servedDate != null
      ? math.max(0, metadata.receivedResponseMillis - servedDate)
      : 0;
  final ageSeconds = _parseNonNegativeInt(
    _headerValue(metadata.headers, 'Age'),
    -1,
  );
  final receivedAge = ageSeconds != -1
      ? math.max(apparentReceivedAge, ageSeconds * 1000)
      : apparentReceivedAge;
  final responseDuration = math.max(
    0,
    metadata.receivedResponseMillis - metadata.sentRequestMillis,
  );
  final residentDuration = math.max(
    0,
    nowMillis - metadata.receivedResponseMillis,
  );
  return receivedAge + responseDuration + residentDuration;
}

int _freshnessLifetimeMillis(CacheMetadata metadata) {
  if (metadata.neverExpires) return _infiniteMillis;
  if (metadata.explicitTtlMillis != null) return metadata.explicitTtlMillis!;
  final responseCacheControl = CacheControl.parse(metadata.headers);
  if (metadata.explicitExpiresAtMillis != null) {
    final served =
        _servedDateMillis(metadata) ?? metadata.receivedResponseMillis;
    final delta = metadata.explicitExpiresAtMillis! - served;
    return delta > 0 ? delta : 0;
  }
  if (responseCacheControl.maxAgeSeconds != -1) {
    return responseCacheControl.maxAgeSeconds * 1000;
  }
  final expires = _parseHttpDate(_headerValue(metadata.headers, 'Expires'));
  if (expires != null) {
    final served =
        _servedDateMillis(metadata) ?? metadata.receivedResponseMillis;
    final delta = expires.millisecondsSinceEpoch - served;
    return delta > 0 ? delta : 0;
  }
  final lastModified = _parseHttpDate(
    _headerValue(metadata.headers, 'Last-Modified'),
  );
  if (lastModified != null && !_urlHasQuery(metadata.url)) {
    final served = _servedDateMillis(metadata) ?? metadata.sentRequestMillis;
    final delta = served - lastModified.millisecondsSinceEpoch;
    return delta > 0 ? delta ~/ 10 : 0;
  }
  return 0;
}

bool _isFreshnessLifetimeHeuristic(CacheMetadata metadata) {
  if (metadata.neverExpires ||
      metadata.explicitTtlMillis != null ||
      metadata.explicitExpiresAtMillis != null) {
    return false;
  }
  final responseCacheControl = CacheControl.parse(metadata.headers);
  final expires = _parseHttpDate(_headerValue(metadata.headers, 'Expires'));
  return responseCacheControl.maxAgeSeconds == -1 && expires == null;
}

int? _servedDateMillis(CacheMetadata metadata) => _parseHttpDate(
  _headerValue(metadata.headers, 'Date'),
)?.millisecondsSinceEpoch;

bool _urlHasQuery(String url) {
  final uri = Uri.tryParse(url);
  return uri != null && uri.hasQuery;
}
