part of '../disk_cache_manager.dart';

/// Parsed HTTP `Cache-Control` / `Pragma` directives.
///
/// Follows OkHttp's `CacheControl` parser: directive names are
/// case-insensitive, quoted values are supported, multiple headers are parsed
/// in order, and `s-maxage` is exposed but ignored by this private cache's
/// freshness calculation.
final class CacheControl {
  const CacheControl._(
    this._headerValue, {
    this.noCache = false,
    this.noStore = false,
    this.maxAgeSeconds = -1,
    this.sMaxAgeSeconds = -1,
    this.isPrivate = false,
    this.isPublic = false,
    this.mustRevalidate = false,
    this.maxStaleSeconds = -1,
    this.minFreshSeconds = -1,
    this.onlyIfCached = false,
    this.noTransform = false,
    this.immutable = false,
  });

  /// Request directives that force network validation (`no-cache`).
  static const CacheControl forceNetwork = CacheControl._(null, noCache: true);

  /// Request directives that use only the cache and allow stale entries.
  static const CacheControl forceCache = CacheControl._(
    null,
    onlyIfCached: true,
    maxStaleSeconds: _maxInt32,
  );

  /// Whether `no-cache` is present.
  final bool noCache;

  /// Whether `no-store` is present.
  final bool noStore;

  /// `max-age` in seconds, or `-1` when absent.
  final int maxAgeSeconds;

  /// `s-maxage` in seconds, or `-1` when absent. Ignored by this private cache.
  final int sMaxAgeSeconds;

  /// Whether `private` is present.
  final bool isPrivate;

  /// Whether `public` is present.
  final bool isPublic;

  /// Whether `must-revalidate` is present.
  final bool mustRevalidate;

  /// `max-stale` in seconds, or `-1` when absent. An absent value in a header
  /// is represented as [int] max value.
  final int maxStaleSeconds;

  /// `min-fresh` in seconds, or `-1` when absent.
  final int minFreshSeconds;

  /// Whether `only-if-cached` is present.
  final bool onlyIfCached;

  /// Whether `no-transform` is present.
  final bool noTransform;

  /// Whether `immutable` is present. Parsed for completeness; OkHttp's cache
  /// strategy does not alter freshness or validation for it.
  final bool immutable;

  final String? _headerValue;

  /// Parses `Cache-Control` and `Pragma` headers.
  ///
  /// Header names are matched case-insensitively.
  static CacheControl parse(Map<String, List<String>> headers) {
    final accumulator = _CacheControlAccumulator();
    var headerValueCount = 0;
    String? headerValue;
    var canUseHeaderValue = true;
    for (final entry in headers.entries) {
      final lower = entry.key.toLowerCase();
      if (lower == 'cache-control') {
        for (final value in entry.value) {
          headerValueCount++;
          if (headerValueCount > 1) canUseHeaderValue = false;
          headerValue ??= value;
          accumulator.parseValue(value);
        }
      } else if (lower == 'pragma') {
        canUseHeaderValue = false;
        for (final value in entry.value) {
          accumulator.parseValue(value);
        }
      }
    }
    return CacheControl._(
      canUseHeaderValue ? headerValue : null,
      noCache: accumulator.noCache,
      noStore: accumulator.noStore,
      maxAgeSeconds: accumulator.maxAgeSeconds,
      sMaxAgeSeconds: accumulator.sMaxAgeSeconds,
      isPrivate: accumulator.isPrivate,
      isPublic: accumulator.isPublic,
      mustRevalidate: accumulator.mustRevalidate,
      maxStaleSeconds: accumulator.maxStaleSeconds,
      minFreshSeconds: accumulator.minFreshSeconds,
      onlyIfCached: accumulator.onlyIfCached,
      noTransform: accumulator.noTransform,
      immutable: accumulator.immutable,
    );
  }

  @override
  String toString() {
    final cached = _headerValue;
    if (cached != null) return cached;
    final parts = <String>[];
    if (noCache) parts.add('no-cache');
    if (noStore) parts.add('no-store');
    if (maxAgeSeconds != -1) parts.add('max-age=$maxAgeSeconds');
    if (sMaxAgeSeconds != -1) parts.add('s-maxage=$sMaxAgeSeconds');
    if (isPrivate) parts.add('private');
    if (isPublic) parts.add('public');
    if (mustRevalidate) parts.add('must-revalidate');
    if (maxStaleSeconds != -1) parts.add('max-stale=$maxStaleSeconds');
    if (minFreshSeconds != -1) parts.add('min-fresh=$minFreshSeconds');
    if (onlyIfCached) parts.add('only-if-cached');
    if (noTransform) parts.add('no-transform');
    if (immutable) parts.add('immutable');
    return parts.join(', ');
  }
}

/// Builds [CacheControl] values for requests.
final class CacheControlBuilder {
  bool _noCache = false;
  bool _noStore = false;
  int _maxAgeSeconds = -1;
  int _maxStaleSeconds = -1;
  int _minFreshSeconds = -1;
  bool _onlyIfCached = false;
  bool _noTransform = false;
  bool _immutable = false;

  /// Adds `no-cache`.
  CacheControlBuilder noCache() {
    _noCache = true;
    return this;
  }

  /// Adds `no-store`.
  CacheControlBuilder noStore() {
    _noStore = true;
    return this;
  }

  /// Adds `only-if-cached`.
  CacheControlBuilder onlyIfCached() {
    _onlyIfCached = true;
    return this;
  }

  /// Adds `no-transform`.
  CacheControlBuilder noTransform() {
    _noTransform = true;
    return this;
  }

  /// Adds `immutable`.
  CacheControlBuilder immutable() {
    _immutable = true;
    return this;
  }

  /// Adds `max-age` in seconds.
  CacheControlBuilder maxAge(Duration maxAge) {
    _maxAgeSeconds = _durationSeconds(maxAge, 'maxAge');
    return this;
  }

  /// Adds `max-stale` in seconds; when omitted, stale responses are accepted
  /// without a limit.
  CacheControlBuilder maxStale([Duration? maxStale]) {
    _maxStaleSeconds = maxStale == null
        ? _maxInt32
        : _durationSeconds(maxStale, 'maxStale');
    return this;
  }

  /// Adds `min-fresh` in seconds.
  CacheControlBuilder minFresh(Duration minFresh) {
    _minFreshSeconds = _durationSeconds(minFresh, 'minFresh');
    return this;
  }

  /// Builds the [CacheControl].
  CacheControl build() => CacheControl._(
    null,
    noCache: _noCache,
    noStore: _noStore,
    maxAgeSeconds: _maxAgeSeconds,
    maxStaleSeconds: _maxStaleSeconds,
    minFreshSeconds: _minFreshSeconds,
    onlyIfCached: _onlyIfCached,
    noTransform: _noTransform,
    immutable: _immutable,
  );
}

int _durationSeconds(Duration duration, String name) {
  if (duration.isNegative) {
    throw ArgumentError.value(duration, name, 'must not be negative');
  }
  final seconds = duration.inSeconds;
  return seconds > _maxInt32 ? _maxInt32 : seconds;
}

final class _CacheControlAccumulator {
  bool noCache = false;
  bool noStore = false;
  int maxAgeSeconds = -1;
  int sMaxAgeSeconds = -1;
  bool isPrivate = false;
  bool isPublic = false;
  bool mustRevalidate = false;
  int maxStaleSeconds = -1;
  int minFreshSeconds = -1;
  bool onlyIfCached = false;
  bool noTransform = false;
  bool immutable = false;

  void parseValue(String value) {
    var pos = 0;
    while (pos < value.length) {
      final tokenStart = pos;
      while (pos < value.length && !'=,;'.contains(value[pos])) {
        pos++;
      }
      final directive = value.substring(tokenStart, pos).trim();
      String? parameter;
      if (pos == value.length || value[pos] == ',' || value[pos] == ';') {
        if (pos < value.length) pos++;
        parameter = null;
      } else {
        // Consume '='.
        pos++;
        while (pos < value.length && _isHttpWhitespace(value.codeUnitAt(pos))) {
          pos++;
        }
        if (pos < value.length && value[pos] == '"') {
          pos++;
          final parameterStart = pos;
          while (pos < value.length && value[pos] != '"') {
            pos++;
          }
          parameter = value.substring(parameterStart, pos);
          if (pos < value.length) pos++;
        } else {
          final parameterStart = pos;
          while (pos < value.length && value[pos] != ',' && value[pos] != ';') {
            pos++;
          }
          parameter = value.substring(parameterStart, pos).trim();
        }
      }
      switch (directive.toLowerCase()) {
        case 'no-cache':
          noCache = true;
        case 'no-store':
          noStore = true;
        case 'max-age':
          maxAgeSeconds = _parseNonNegativeInt(parameter, -1);
        case 's-maxage':
          sMaxAgeSeconds = _parseNonNegativeInt(parameter, -1);
        case 'private':
          isPrivate = true;
        case 'public':
          isPublic = true;
        case 'must-revalidate':
          mustRevalidate = true;
        case 'max-stale':
          maxStaleSeconds = _parseNonNegativeInt(parameter, _maxInt32);
        case 'min-fresh':
          minFreshSeconds = _parseNonNegativeInt(parameter, -1);
        case 'only-if-cached':
          onlyIfCached = true;
        case 'no-transform':
          noTransform = true;
        case 'immutable':
          immutable = true;
      }
    }
  }
}

bool _isHttpWhitespace(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x0a ||
    codeUnit == 0x0d;
