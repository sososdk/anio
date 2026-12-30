part of '../disk_cache_manager.dart';

/// OkHttp-style HTTP cache manager backed by `disk_cache`, `anfs`, and `anio`.
///
/// Each cached URL is stored as a two-value `disk_cache` entry: metadata JSON
/// in value `0` and the response body in value `1`. Cache keys are the SHA-256
/// hex digest of the requested URL. A single entry per URL is kept; `Vary`
/// mismatches are treated as cache misses and replaced by newer responses.
/// `GET` requests with a non-null body bypass the persistent cache because the
/// URL-only cache key cannot distinguish request bodies.
final class DiskCacheManager implements AsyncCloseable {
  DiskCacheManager._(
    this._fileSystem,
    this._directory,
    this._cache,
    this._fetcher,
    this._limiter,
  );

  /// Opens or creates a cache manager in [directory] on [fileSystem].
  ///
  /// [maxSize] is the maximum total size in bytes of stored metadata and
  /// bodies. [maxEntries] optionally limits the number of cached URLs.
  /// [maxConcurrent] limits concurrent [Fetcher.fetch] calls (default `10`).
  /// [fetcher] defaults to the VM-only `HttpFetcher`; on Web platforms a custom
  /// [Fetcher] must be supplied. The manager owns [fetcher] and closes it in
  /// [close].
  ///
  /// Cache time logic uses `package:clock`'s `clock.now()`, which defaults to
  /// system time; tests can inject a virtual clock with `withClock`.
  ///
  /// Throws [RangeError] for invalid numeric arguments, [ArgumentError] for an
  /// invalid directory or options, [StateError] when the directory is already
  /// open, [UnsupportedError] on Web when no [fetcher] is provided, and
  /// [FileSystemException] for file system failures.
  static Future<DiskCacheManager> open(
    FileSystem fileSystem, {
    required String directory,
    required int maxSize,
    int? maxEntries,
    int maxConcurrent = 10,
    Fetcher? fetcher,
  }) async {
    if (maxConcurrent < 1) {
      throw RangeError.range(maxConcurrent, 1, null, 'maxConcurrent');
    }
    final cache = await DiskCache.open(
      fileSystem,
      directory: directory,
      maxSize: maxSize,
      maxEntries: maxEntries,
      valueCount: 2,
    );
    final Fetcher effectiveFetcher;
    try {
      effectiveFetcher = fetcher ?? HttpFetcher();
    } catch (_) {
      await cache.close();
      rethrow;
    }
    return DiskCacheManager._(
      fileSystem,
      cache.directory,
      cache,
      effectiveFetcher,
      _Semaphore(maxConcurrent),
    );
  }

  final FileSystem _fileSystem;
  final Path _directory;
  final DiskCache _cache;
  final Fetcher _fetcher;
  final _Semaphore _limiter;
  final _SingleFlight _singleFlight = _SingleFlight();

  bool _closed = false;
  Future<void>? _closeFuture;
  int _requestCount = 0;
  int _hitCount = 0;
  int _networkCount = 0;
  int _writeCount = 0;
  int _writeAbortCount = 0;

  /// The underlying file system.
  FileSystem get fileSystem => _fileSystem;

  /// The canonical cache directory.
  Path get directory => _directory;

  /// Maximum total size of cached metadata and bodies in bytes.
  int get maxSize => _cache.maxSize;

  /// Current logical size of committed cache entries in bytes.
  int get size => _cache.size;

  /// Current number of committed cache entries.
  int get entryCount => _cache.entryCount;

  /// Whether this manager has been closed.
  bool get isClosed => _closed;

  /// Number of top-level `fetch`, `get`, and `cache` calls.
  int get requestCount => _requestCount;

  /// Number of calls served from a fresh cache entry without a network fetch.
  ///
  /// A `304 Not Modified` response counts as a network request, not a hit.
  int get hitCount => _hitCount;

  /// Number of actual [Fetcher.fetch] network requests, including conditional
  /// requests and coalesced single-flight downloads.
  int get networkCount => _networkCount;

  /// Number of cache entry writes committed successfully.
  int get writeCount => _writeCount;

  /// Number of cache entry writes aborted after an editor was opened.
  int get writeAbortCount => _writeAbortCount;

  /// Fetches [url] according to [options] and returns the response.
  ///
  /// A cache hit returns a response with `fromCache: true`. A cacheable network
  /// response is written to the cache as its body stream is consumed; consuming
  /// the body to completion commits the entry, while cancelling the stream or
  /// calling [CacheResponse.close] aborts it. The caller owns the response and
  /// must drain or close its body.
  ///
  /// [downloadProgress] receives progress for network bodies that are written
  /// through a cache writer or wrapped as a plain network response.
  Future<CacheResponse> fetch(
    String url, {
    Options options = const Options(),
    ProgressCallback? downloadProgress,
  }) async {
    _checkOpen();
    options.validate();
    _requestCount++;
    final outcome = await _fetchInternal(
      url,
      options,
      onProgress: downloadProgress,
    );
    if (outcome.hit) _hitCount++;
    return outcome.cacheable
        ? outcome.response
        : _wrapResponseProgress(outcome.response, downloadProgress);
  }

  /// Preloads [url] into the cache and discards its body.
  ///
  /// Equivalent to [get] with [TransparentTransformer].
  Future<void> cache(
    String url, {
    Options options = const Options(),
    ProgressCallback? downloadProgress,
  }) => get<void>(
    url,
    options: options,
    downloadProgress: downloadProgress,
    transformer: const TransparentTransformer(),
  );

  /// Fetches [url], transforms the response with [transformer], and returns
  /// the transformed value.
  ///
  /// Concurrent `GET` calls with the same URL and request/cache policy are
  /// coalesced into one cacheable download. Waiters receive independent cached
  /// response bodies; non-cacheable responses are not coalesced. The
  /// [transformer] owns the response body and must consume or close it (use
  /// [TransparentTransformer] to discard the body).
  Future<T> get<T>(
    String url, {
    Options options = const Options(),
    ProgressCallback? downloadProgress,
    required Transformer<T> transformer,
  }) async {
    _checkOpen();
    options.validate();
    _requestCount++;
    if (options.method != 'GET') {
      final outcome = await _fetchInternal(
        url,
        options,
        onProgress: downloadProgress,
      );
      if (outcome.hit) _hitCount++;
      final response = outcome.cacheable
          ? outcome.response
          : _wrapResponseProgress(outcome.response, downloadProgress);
      return transformer.transform(response);
    }
    final key = _flightKey(url, options);
    final join = _singleFlight.join(
      key,
      (flight) => _runFlight(url, options, flight),
    );
    final flight = join.flight;
    if (downloadProgress != null) flight.addListener(downloadProgress);
    final _FlightResult result;
    try {
      result = await flight.future;
    } finally {
      if (downloadProgress != null) flight.removeListener(downloadProgress);
    }
    if (result.cached) {
      final response = await _openCachedResponse(
        url,
        fromCache: result.fromCache,
      );
      if (response != null) {
        if (result.fromCache) _hitCount++;
        return transformer.transform(response);
      }
    }
    if (join.isInitiator && result.directResponse != null) {
      final response = _wrapResponseProgress(
        result.directResponse!,
        downloadProgress,
      );
      return transformer.transform(response);
    }
    final outcome = await _fetchInternal(
      url,
      options,
      onProgress: downloadProgress,
    );
    if (outcome.hit) _hitCount++;
    final response = outcome.cacheable
        ? outcome.response
        : _wrapResponseProgress(outcome.response, downloadProgress);
    return transformer.transform(response);
  }

  /// Returns whether a committed, readable cache entry exists for [url].
  ///
  /// Expiration and `Vary` matching are not evaluated. Corrupt metadata returns
  /// `false`. This does not update the LRU order or write a `READ` record.
  Future<bool> exists(String url) async {
    _checkOpen();
    final key = _cacheKey(url);
    var found = false;
    for (final entry in _cache.entries) {
      if (entry.key == key &&
          entry.lengths.length == 2 &&
          entry.lengths[0] > 0) {
        found = true;
        break;
      }
    }
    if (!found) return false;
    try {
      final source = await _fileSystem.source(_directory / '$key.0');
      final bytes = await source.buffer().use(
        (buffered) => buffered.readByteArray(),
      );
      _decodeCacheMetadata(bytes);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Removes the cache entry for [url].
  ///
  /// Returns whether an entry was removed. If the entry is a zombie (has open
  /// snapshot sources), this returns `false`.
  Future<bool> remove(String url) async {
    _checkOpen();
    return _cache.remove(_cacheKey(url));
  }

  /// Removes all entries while keeping this manager open and usable.
  Future<void> clear() async {
    _checkOpen();
    await _cache.clear();
  }

  /// Alias for [clear], matching OkHttp's `Cache.evictAll`.
  Future<void> evictAll() => clear();

  /// Trims the cache to its limits and flushes buffered journal records.
  Future<void> flush() async {
    _checkOpen();
    await _cache.flush();
  }

  /// Returns the URLs of committed cache entries.
  ///
  /// This scans the stored metadata of every entry (O(entries)) without
  /// changing the LRU order or writing `READ` records. Corrupt entries are
  /// skipped.
  Future<List<String>> urls() async {
    _checkOpen();
    final result = <String>[];
    for (final entry in _cache.entries) {
      try {
        final path = _directory / '${entry.key}.0';
        final source = await _fileSystem.source(path);
        final bytes = await source.buffer().use(
          (buffered) => buffered.readByteArray(),
        );
        result.add(_decodeCacheMetadata(bytes).url);
      } catch (_) {
        // Skip unreadable or corrupt entries.
      }
    }
    return result;
  }

  /// Closes this manager, its [Fetcher], and the underlying cache.
  ///
  /// Closing is idempotent and cancels in-flight network work; active cache
  /// writers are aborted and subsequent calls throw [StateError]. If both the
  /// fetcher and cache close fail, the first error is rethrown after both are
  /// attempted.
  @override
  Future<void> close() {
    final existing = _closeFuture;
    if (existing != null) return existing;
    final completer = Completer<void>();
    _closeFuture = completer.future;
    _closed = true;
    _closeImpl().then(
      (_) => completer.complete(),
      onError: (Object error, StackTrace stackTrace) {
        completer.completeError(error, stackTrace);
      },
    );
    return completer.future;
  }

  Future<void> _closeImpl() async {
    Object? firstError;
    StackTrace? firstStack;
    try {
      await _fetcher.close();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStack ??= stackTrace;
    }
    try {
      await _cache.close();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStack ??= stackTrace;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }

  /// Closes this manager and deletes the cache directory recursively.
  ///
  /// This is destructive and removes the directory even if it contains unknown
  /// files.
  Future<void> delete() async {
    await close();
    await _fileSystem.deleteRecursively(_directory);
  }

  void _checkOpen() {
    if (_closed) throw StateError('DiskCacheManager is closed');
  }

  int _nowMillis() => clock.now().millisecondsSinceEpoch;

  String _cacheKey(String url) =>
      crypto.sha256.convert(utf8.encode(url)).toString();

  String _flightKey(String url, Options options) {
    final headerEntries = options.headers.entries.toList()
      ..sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase()));
    final headers = <String>[
      for (final entry in headerEntries)
        '${entry.key.toLowerCase()}=${entry.value.join('\u0001')}',
    ];
    final policy = options.cachePolicy;
    return jsonEncode(<Object?>[
      url,
      options.method,
      headers,
      policy.mode.name,
      policy.ttl?.inMilliseconds,
      policy.expiresAt?.toUtc().millisecondsSinceEpoch,
      policy.neverExpires,
      policy.maxStale?.inMilliseconds,
      policy.minFresh?.inMilliseconds,
      _bodyFlightKey(options.body),
      options.connectTimeout.inMilliseconds,
      options.writeTimeout.inMilliseconds,
      options.readTimeout.inMilliseconds,
      options.followRedirects,
      options.maxRedirects,
      options.retries,
      options.persistentConnection,
      _extraFlightKey(options.extra),
    ]);
  }

  Future<CacheResponse> _networkFetch(String url, Options options) async {
    await _limiter.acquire();
    try {
      _networkCount++;
      return await _fetcher.fetch(url, options: options);
    } finally {
      _limiter.release();
    }
  }

  Future<_FlightResult> _runFlight(
    String url,
    Options options,
    _Flight flight,
  ) async {
    final outcome = await _fetchInternal(
      url,
      options,
      onProgress: flight.notify,
    );
    if (outcome.hit) {
      await _closeResponseQuietly(outcome.response);
      return const _FlightResult(cached: true, fromCache: true);
    }
    final tee = outcome.tee;
    if (outcome.cacheable && tee != null) {
      try {
        await outcome.response.body.drain<void>();
      } catch (_) {
        await _closeResponseQuietly(outcome.response);
        rethrow;
      }
      await _closeResponseQuietly(outcome.response);
      return _FlightResult(cached: tee.committed, fromCache: false);
    }
    return _FlightResult(
      cached: false,
      fromCache: false,
      directResponse: outcome.response,
    );
  }

  Future<_FetchOutcome> _fetchInternal(
    String url,
    Options options, {
    ProgressCallback? onProgress,
  }) async {
    final key = _cacheKey(url);
    final method = options.method;
    if (method != 'GET') {
      final response = await _networkFetch(url, options);
      if (_invalidatesCache(method)) {
        try {
          await _cache.remove(key);
        } catch (_) {
          // Best-effort invalidation.
        }
      }
      return _FetchOutcome(
        response: _ensureCloseableResponse(response),
        hit: false,
        cacheable: false,
      );
    }

    final hasBody = options.body != null;
    if (hasBody) {
      final policy = options.cachePolicy;
      final cacheOnly =
          policy.mode == CacheMode.cacheOnly ||
          CacheControl.parse(options.headers).onlyIfCached;
      if (cacheOnly) throw CacheMissException(url);
      final response = await _networkFetch(url, options);
      return _FetchOutcome(
        response: _ensureCloseableResponse(response),
        hit: false,
        cacheable: false,
      );
    }

    final now = _nowMillis();
    DiskCacheSnapshot? snapshot;
    CacheMetadata? cachedMetadata;
    final skipCacheRead = options.cachePolicy.mode == CacheMode.networkOnly;
    if (!skipCacheRead) {
      try {
        snapshot = await _cache.get(key);
      } catch (_) {
        snapshot = null;
      }
      if (snapshot != null) {
        try {
          final metadataBytes = await snapshot.readBytes(0);
          cachedMetadata = _decodeCacheMetadata(metadataBytes);
        } catch (_) {
          await _closeSnapshotQuietly(snapshot);
          snapshot = null;
          cachedMetadata = null;
          try {
            await _cache.remove(key);
          } catch (_) {
            // Best-effort removal of a corrupt entry.
          }
        }
      }
    }

    final strategy = CacheStrategy.evaluate(
      method: method,
      requestHeaders: options.headers,
      cachedMetadata: cachedMetadata,
      policy: options.cachePolicy,
      nowMillis: now,
    );
    if (snapshot != null && strategy.cachedMetadata == null) {
      await _closeSnapshotQuietly(snapshot);
      snapshot = null;
      cachedMetadata = null;
    }

    if (strategy.useCache) {
      final metadata = cachedMetadata!;
      final snapshotToUse = snapshot!;
      final body = _SnapshotBody(snapshotToUse);
      final headers = _addWarnings(metadata.headers, strategy.warnings);
      return _FetchOutcome(
        response: CacheResponse(
          metadata.url,
          metadata.method,
          headers,
          metadata.code,
          snapshotToUse.length(1),
          body.stream,
          fromCache: true,
          expiresAt: CacheStrategy.expiresAtFor(metadata),
          neverExpires: metadata.neverExpires,
          onClose: body.close,
        ),
        hit: true,
        cacheable: true,
      );
    }
    if (strategy.cacheMiss) {
      if (snapshot != null) await _closeSnapshotQuietly(snapshot);
      throw CacheMissException(url);
    }

    final conditional =
        strategy.cachedMetadata != null &&
        strategy.conditionalHeaders.isNotEmpty;
    if (!conditional && snapshot != null) {
      await _closeSnapshotQuietly(snapshot);
      snapshot = null;
      cachedMetadata = null;
    }
    final networkOptions = conditional
        ? _copyOptionsWithHeaders(options, strategy.networkRequestHeaders)
        : options;
    final sent = _nowMillis();
    final CacheResponse networkResponse;
    try {
      networkResponse = await _networkFetch(url, networkOptions);
    } catch (_) {
      if (snapshot != null) await _closeSnapshotQuietly(snapshot);
      rethrow;
    }
    final received = _nowMillis();

    if (conditional && networkResponse.code == 304) {
      final cached = cachedMetadata!;
      final cachedSnapshot = snapshot!;
      Uint8List bodyBytes;
      try {
        bodyBytes = await cachedSnapshot.readBytes(1);
        await cachedSnapshot.close();
      } catch (_) {
        await _closeSnapshotQuietly(cachedSnapshot);
        return _FetchOutcome(
          response: _ensureCloseableResponse(networkResponse),
          hit: false,
          cacheable: false,
        );
      }
      await _discardResponse(networkResponse);
      final combinedHeaders = _combineHeaders(
        cached.headers,
        networkResponse.headers,
      );
      final explicit = _explicitPolicyForUpdate(cached, options.cachePolicy);
      final merged = CacheMetadata(
        url: cached.url,
        method: 'GET',
        code: cached.code,
        headers: combinedHeaders,
        varyRequestHeaders: _varyRequestHeaders(
          combinedHeaders,
          options.headers,
        ),
        sentRequestMillis: sent,
        receivedResponseMillis: received,
        explicitTtlMillis: explicit.ttlMillis,
        explicitExpiresAtMillis: explicit.expiresAtMillis,
        neverExpires: explicit.neverExpires,
        contentLength: cached.contentLength,
      );
      final editor = await _tryEdit(key);
      if (editor != null) {
        try {
          await editor.writeBytes(0, _encodeCacheMetadata(merged));
          await editor.writeBytes(1, bodyBytes);
          await editor.commit();
          _writeCount++;
        } catch (_) {
          try {
            await editor.close();
          } catch (_) {}
          _writeAbortCount++;
        }
      }
      return _FetchOutcome(
        response: CacheResponse(
          cached.url,
          'GET',
          combinedHeaders,
          cached.code,
          bodyBytes.length,
          Stream<List<int>>.value(bodyBytes),
          fromCache: true,
          expiresAt: CacheStrategy.expiresAtFor(merged),
          neverExpires: merged.neverExpires,
        ),
        hit: false,
        cacheable: false,
      );
    }

    if (snapshot != null) {
      await _closeSnapshotQuietly(snapshot);
      snapshot = null;
      cachedMetadata = null;
    }

    if (networkResponse.code == 304) {
      return _FetchOutcome(
        response: _ensureCloseableResponse(networkResponse),
        hit: false,
        cacheable: false,
      );
    }

    final canStore =
        CacheStrategy.isCacheable(
          method: method,
          code: networkResponse.code,
          requestHeaders: options.headers,
          responseHeaders: networkResponse.headers,
        ) &&
        !_hasVaryAll(networkResponse.headers) &&
        _promisesBody(method, networkResponse.code);
    if (canStore) {
      final policy = options.cachePolicy;
      final metadata = CacheMetadata(
        url: url,
        method: method,
        code: networkResponse.code,
        headers: networkResponse.headers,
        varyRequestHeaders: _varyRequestHeaders(
          networkResponse.headers,
          options.headers,
        ),
        sentRequestMillis: sent,
        receivedResponseMillis: received,
        explicitTtlMillis: policy.ttl?.inMilliseconds,
        explicitExpiresAtMillis: policy.expiresAt
            ?.toUtc()
            .millisecondsSinceEpoch,
        neverExpires: policy.neverExpires,
        contentLength: networkResponse.length,
      );
      final editor = await _tryEdit(key);
      if (editor != null) {
        try {
          await editor.writeBytes(0, _encodeCacheMetadata(metadata));
        } catch (_) {
          try {
            await editor.close();
          } catch (_) {}
          _writeAbortCount++;
          return _FetchOutcome(
            response: _ensureCloseableResponse(networkResponse),
            hit: false,
            cacheable: false,
          );
        }
        AsyncSink bodySink;
        try {
          bodySink = await editor.openSink(1);
        } catch (_) {
          try {
            await editor.close();
          } catch (_) {}
          _writeAbortCount++;
          return _FetchOutcome(
            response: _ensureCloseableResponse(networkResponse),
            hit: false,
            cacheable: false,
          );
        }
        final tee = _TeeCacheBody(
          networkResponse.body,
          editor,
          bodySink,
          networkResponse.length,
          onProgress,
          () => _writeCount++,
          () => _writeAbortCount++,
        );
        return _FetchOutcome(
          response: CacheResponse(
            networkResponse.url,
            networkResponse.method,
            networkResponse.headers,
            networkResponse.code,
            networkResponse.length,
            tee.stream,
            fromCache: false,
            expiresAt: CacheStrategy.expiresAtFor(metadata),
            neverExpires: policy.neverExpires,
            onClose: tee.close,
          ),
          hit: false,
          cacheable: true,
          tee: tee,
        );
      }
    }
    return _FetchOutcome(
      response: _ensureCloseableResponse(networkResponse),
      hit: false,
      cacheable: false,
    );
  }

  CacheResponse _ensureCloseableResponse(CacheResponse response) {
    if (response.onClose != null) return response;
    final closeable = CloseableStream(response.body);
    return CacheResponse(
      response.url,
      response.method,
      response.headers,
      response.code,
      response.length,
      closeable.stream,
      fromCache: response.fromCache,
      expiresAt: response.expiresAt,
      neverExpires: response.neverExpires,
      onClose: closeable.close,
    );
  }

  Future<DiskCacheEditor?> _tryEdit(String key) async {
    try {
      return await _cache.edit(key);
    } catch (_) {
      return null;
    }
  }

  Future<CacheResponse?> _openCachedResponse(
    String url, {
    required bool fromCache,
  }) async {
    final key = _cacheKey(url);
    DiskCacheSnapshot? snapshot;
    try {
      snapshot = await _cache.get(key);
    } catch (_) {
      return null;
    }
    if (snapshot == null) return null;
    final CacheMetadata metadata;
    try {
      metadata = _decodeCacheMetadata(await snapshot.readBytes(0));
    } catch (_) {
      await _closeSnapshotQuietly(snapshot);
      try {
        await _cache.remove(key);
      } catch (_) {}
      return null;
    }
    final body = _SnapshotBody(snapshot);
    return CacheResponse(
      metadata.url,
      metadata.method,
      metadata.headers,
      metadata.code,
      snapshot.length(1),
      body.stream,
      fromCache: fromCache,
      expiresAt: CacheStrategy.expiresAtFor(metadata),
      neverExpires: metadata.neverExpires,
      onClose: body.close,
    );
  }

  Future<void> _closeSnapshotQuietly(DiskCacheSnapshot snapshot) async {
    try {
      await snapshot.close();
    } catch (_) {}
  }

  Future<void> _closeResponseQuietly(CacheResponse response) async {
    try {
      await response.close();
    } catch (_) {}
  }

  Future<void> _discardResponse(CacheResponse response) async {
    try {
      final subscription = response.body.listen(null, cancelOnError: true);
      await subscription.cancel();
    } catch (_) {}
    await _closeResponseQuietly(response);
  }

  bool _invalidatesCache(String method) {
    final upper = method.toUpperCase();
    return upper == 'POST' ||
        upper == 'PUT' ||
        upper == 'DELETE' ||
        upper == 'PATCH' ||
        upper == 'PURGE';
  }

  bool _promisesBody(String method, int code) =>
      method != 'HEAD' &&
      code >= 200 &&
      code != 204 &&
      code != 205 &&
      code != 304;

  Options _copyOptionsWithHeaders(
    Options options,
    Map<String, List<String>> headers,
  ) => Options(
    method: options.method,
    headers: headers,
    body: options.body,
    connectTimeout: options.connectTimeout,
    writeTimeout: options.writeTimeout,
    readTimeout: options.readTimeout,
    followRedirects: options.followRedirects,
    maxRedirects: options.maxRedirects,
    retries: options.retries,
    persistentConnection: options.persistentConnection,
    extra: options.extra,
    cachePolicy: options.cachePolicy,
  );

  Map<String, List<String>> _addWarnings(
    Map<String, List<String>> headers,
    List<String> warnings,
  ) {
    if (warnings.isEmpty) return headers;
    final result = <String, List<String>>{};
    for (final entry in headers.entries) {
      result[entry.key] = List<String>.from(entry.value);
    }
    for (final warning in warnings) {
      _addHeaderValue(result, 'Warning', warning);
    }
    return _freezeHeaders(result);
  }

  CacheResponse _wrapResponseProgress(
    CacheResponse response,
    ProgressCallback? onProgress,
  ) {
    if (onProgress == null || response.fromCache) return response;
    var received = 0;
    final total = response.length;
    final stream = response.body.map((chunk) {
      received += chunk.length;
      try {
        onProgress(received, total);
      } catch (_) {}
      return chunk;
    });
    return CacheResponse(
      response.url,
      response.method,
      response.headers,
      response.code,
      response.length,
      stream,
      fromCache: response.fromCache,
      expiresAt: response.expiresAt,
      neverExpires: response.neverExpires,
      onClose: response.close,
    );
  }
}

({int? ttlMillis, int? expiresAtMillis, bool neverExpires})
_explicitPolicyForUpdate(CacheMetadata cached, CachePolicy policy) {
  if (policy.neverExpires) {
    return (ttlMillis: null, expiresAtMillis: null, neverExpires: true);
  }
  if (policy.ttl != null || policy.expiresAt != null) {
    return (
      ttlMillis: policy.ttl?.inMilliseconds,
      expiresAtMillis: policy.expiresAt?.toUtc().millisecondsSinceEpoch,
      neverExpires: false,
    );
  }
  return (
    ttlMillis: cached.explicitTtlMillis,
    expiresAtMillis: cached.explicitExpiresAtMillis,
    neverExpires: cached.neverExpires,
  );
}

final class _FetchOutcome {
  const _FetchOutcome({
    required this.response,
    required this.hit,
    required this.cacheable,
    this.tee,
  });

  final CacheResponse response;
  final bool hit;
  final bool cacheable;
  final _TeeCacheBody? tee;
}

final class _FlightResult {
  const _FlightResult({
    required this.cached,
    required this.fromCache,
    this.directResponse,
  });

  final bool cached;
  final bool fromCache;
  final CacheResponse? directResponse;
}

final class _FlightJoin {
  const _FlightJoin(this.flight, this.isInitiator);

  final _Flight flight;
  final bool isInitiator;
}

final class _Flight {
  late Future<_FlightResult> future;
  final List<ProgressCallback> _listeners = <ProgressCallback>[];
  bool _completed = false;
  bool _hasProgress = false;
  int _lastReceived = 0;
  int _lastTotal = -1;

  void addListener(ProgressCallback listener) {
    if (_completed) return;
    _listeners.add(listener);
    if (_hasProgress) {
      try {
        listener(_lastReceived, _lastTotal);
      } catch (_) {}
    }
  }

  void removeListener(ProgressCallback listener) {
    _listeners.remove(listener);
  }

  void notify(int received, int total) {
    if (_completed) return;
    _hasProgress = true;
    _lastReceived = received;
    _lastTotal = total;
    for (final listener in List<ProgressCallback>.of(_listeners)) {
      try {
        listener(received, total);
      } catch (_) {}
    }
  }

  void markCompleted() {
    _completed = true;
    _listeners.clear();
  }
}

final class _SingleFlight {
  final Map<String, _Flight> _flights = <String, _Flight>{};

  _FlightJoin join(
    String key,
    Future<_FlightResult> Function(_Flight flight) task,
  ) {
    final existing = _flights[key];
    if (existing != null) return _FlightJoin(existing, false);
    final flight = _Flight();
    _flights[key] = flight;
    flight.future = Future<_FlightResult>.sync(() => task(flight)).whenComplete(
      () {
        flight.markCompleted();
        if (identical(_flights[key], flight)) _flights.remove(key);
      },
    );
    return _FlightJoin(flight, true);
  }
}

final class _Semaphore {
  _Semaphore(this._available);

  int _available;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  Future<void> acquire() {
    if (_available > 0) {
      _available--;
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _waiters.add(completer);
    return completer.future;
  }

  void release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete();
    } else {
      _available++;
    }
  }
}

final class _SnapshotBody {
  _SnapshotBody(this._snapshot);

  final DiskCacheSnapshot _snapshot;
  Stream<List<int>>? _stream;

  Stream<List<int>> get stream => _stream ??= _createStream();

  Stream<List<int>> _createStream() async* {
    try {
      final source = _snapshot.source(1);
      await for (final chunk in source.asStream()) {
        yield chunk;
      }
    } finally {
      try {
        await _snapshot.close();
      } catch (_) {}
    }
  }

  Future<void> close() => _snapshot.close();
}

Object? _bodyFlightKey(Object? body) {
  if (body == null || body is String) return body;
  if (body is List<int>) {
    try {
      return crypto.sha256.convert(body).toString();
    } catch (_) {
      return 'list:${body.join(',')}';
    }
  }
  return 'identity:${body.runtimeType}:${identityHashCode(body)}';
}

Object? _extraFlightKey(Map<String, dynamic>? extra) {
  if (extra == null) return null;
  try {
    return jsonEncode(extra);
  } catch (_) {
    return 'identity:${identityHashCode(extra)}';
  }
}

final class _TeeCacheBody {
  _TeeCacheBody(
    this._inner,
    this._editor,
    this._bodySink,
    this._totalBytes,
    this._onProgress,
    this._onCommit,
    this._onAbort,
  ) {
    _controller = StreamController<List<int>>(
      onListen: _start,
      onPause: _onPause,
      onResume: _onResume,
      onCancel: _stop,
    );
    stream = _controller.stream;
  }

  final Stream<List<int>> _inner;
  final DiskCacheEditor _editor;
  final AsyncSink _bodySink;
  final int _totalBytes;
  final ProgressCallback? _onProgress;
  final void Function() _onCommit;
  final void Function() _onAbort;

  late final StreamController<List<int>> _controller;
  late final Stream<List<int>> stream;
  StreamSubscription<List<int>>? _innerSub;
  bool _started = false;
  bool _cancelled = false;
  bool _finished = false;
  bool _cacheActive = true;
  bool _committed = false;
  bool _consumerPaused = false;
  bool _cachePaused = false;
  bool _innerIsPaused = false;
  int _received = 0;

  bool get committed => _committed;

  void _start() {
    if (_started) return;
    _started = true;
    _innerSub = _inner.listen(_onData, onError: _onError, onDone: _onDone);
    _innerIsPaused = false;
    _syncInnerPause();
  }

  void _onPause() {
    _consumerPaused = true;
    _syncInnerPause();
  }

  void _onResume() {
    _consumerPaused = false;
    _syncInnerPause();
  }

  void _syncInnerPause() {
    final sub = _innerSub;
    if (sub == null || _cancelled) return;
    final shouldPause = _consumerPaused || _cachePaused;
    if (shouldPause && !_innerIsPaused) {
      sub.pause();
      _innerIsPaused = true;
    } else if (!shouldPause && _innerIsPaused) {
      sub.resume();
      _innerIsPaused = false;
    }
  }

  void _onData(List<int> chunk) {
    if (_cancelled || _finished || _controller.isClosed) return;
    if (chunk.isEmpty) return;
    _received += chunk.length;
    _notifyProgress();
    _controller.add(chunk);
    if (_cacheActive && !_cancelled) {
      _cachePaused = true;
      _syncInnerPause();
      _writeChunk(chunk);
    }
  }

  Future<void> _writeChunk(List<int> chunk) async {
    try {
      final bytes = Uint8List.fromList(chunk);
      await _bodySink.write(Buffer()..writeBytes(bytes), bytes.length);
    } catch (_) {
      await _failCache();
    } finally {
      _cachePaused = false;
      _syncInnerPause();
    }
  }

  void _onDone() {
    if (_finished || _cancelled) return;
    _finished = true;
    _finishCache().whenComplete(() {
      if (!_controller.isClosed) _controller.close();
    });
  }

  void _onError(Object error, StackTrace stackTrace) {
    if (_finished || _cancelled) return;
    _finished = true;
    _failCache().whenComplete(() {
      if (!_controller.isClosed) {
        _controller.addError(error, stackTrace);
        _controller.close();
      }
    });
  }

  Future<void> _finishCache() async {
    if (!_cacheActive) return;
    _cacheActive = false;
    try {
      await _bodySink.close();
      await _editor.commit();
      _committed = true;
      _onCommit();
    } catch (_) {
      try {
        await _editor.close();
      } catch (_) {}
      _onAbort();
    }
  }

  Future<void> _failCache() async {
    if (!_cacheActive) return;
    _cacheActive = false;
    try {
      await _bodySink.close();
    } catch (_) {}
    try {
      await _editor.close();
    } catch (_) {}
    _onAbort();
  }

  void _notifyProgress() {
    final callback = _onProgress;
    if (callback == null || _finished || _cancelled) return;
    try {
      callback(_received, _totalBytes);
    } catch (_) {}
  }

  Future<void> _stop() async {
    _cancelled = true;
    final sub = _innerSub;
    _innerSub = null;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    } else if (!_started) {
      _started = true;
      try {
        final cancelSubscription = _inner.listen(null, cancelOnError: true);
        await cancelSubscription.cancel();
      } catch (_) {}
    }
    await _failCache();
    _finished = true;
  }

  Future<void> close() async {
    await _stop();
    if (!_controller.isClosed) {
      _controller.close();
    }
  }
}
