import 'api.dart';

/// A platform placeholder for the VM-only `HttpFetcher`.
///
/// Constructing this class throws [UnsupportedError] on platforms without
/// `dart:io`. Provide a custom [Fetcher] on Web platforms.
final class HttpFetcher implements Fetcher {
  /// Throws [UnsupportedError] on non-`dart:io` platforms.
  HttpFetcher([Object? client]) {
    throw UnsupportedError(
      'HttpFetcher is only available on dart:io platforms; provide a custom Fetcher.',
    );
  }

  @override
  Future<CacheResponse> fetch(String url, {Options options = const Options()}) {
    throw UnsupportedError(
      'HttpFetcher is only available on dart:io platforms; provide a custom Fetcher.',
    );
  }

  @override
  Future<void> close() async {}
}
