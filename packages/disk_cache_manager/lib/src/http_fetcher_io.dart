import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'api.dart';
import 'closeable_stream.dart';

/// The default VM-only [Fetcher] backed by `dart:io`'s [HttpClient].
///
/// Responses with any HTTP status code are returned as [CacheResponse]; status
/// handling and caching decisions are left to [DiskCacheManager]. Transport
/// failures and timeouts are wrapped in [FetchException].
final class HttpFetcher implements Fetcher {
  /// Creates an HTTP fetcher.
  ///
  /// When [client] is omitted, this fetcher creates and owns an [HttpClient]
  /// and closes it in [close]. When [client] is provided, the caller keeps
  /// ownership and [close] does not close it.
  HttpFetcher([HttpClient? client])
    : _client = client ?? HttpClient(),
      _ownsClient = client == null;

  final HttpClient _client;
  final bool _ownsClient;
  bool _closed = false;

  @override
  Future<CacheResponse> fetch(
    String url, {
    Options options = const Options(),
  }) async {
    if (_closed) throw StateError('HttpFetcher is closed');
    options.validate();
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      throw FetchException('Invalid URL', url: url);
    }
    final attempts = _isRetryable(options.method) ? options.retries + 1 : 1;
    var attempt = 0;
    while (true) {
      try {
        return await _fetchOnce(url, uri, options);
      } on ArgumentError {
        rethrow;
      } on FetchException catch (error, stackTrace) {
        attempt++;
        if (attempt >= attempts) {
          Error.throwWithStackTrace(error, stackTrace);
        }
      }
    }
  }

  Future<CacheResponse> _fetchOnce(String url, Uri uri, Options options) async {
    try {
      final rawRequestFuture = _client.openUrl(options.method, uri);
      HttpClientRequest request;
      if (options.connectTimeout == Duration.zero) {
        request = await rawRequestFuture;
      } else {
        try {
          request = await rawRequestFuture.timeout(options.connectTimeout);
        } on TimeoutException {
          unawaited(
            rawRequestFuture.then((lateRequest) {
              try {
                lateRequest.abort();
              } catch (_) {}
            }, onError: (_) {}),
          );
          rethrow;
        }
      }
      request.followRedirects = options.followRedirects;
      request.maxRedirects = options.maxRedirects;
      request.persistentConnection = options.persistentConnection;
      for (final entry in options.headers.entries) {
        for (final value in entry.value) {
          request.headers.add(entry.key, value);
        }
      }
      await _writeBody(request, options.body, options.writeTimeout);
      final closeFuture = request.close();
      final responseFuture = options.writeTimeout == Duration.zero
          ? closeFuture
          : closeFuture.timeout(options.writeTimeout);
      HttpClientResponse response;
      try {
        response = await responseFuture;
      } on TimeoutException catch (error, stackTrace) {
        closeFuture.ignore();
        try {
          request.abort(error, stackTrace);
        } catch (_) {}
        rethrow;
      }
      final headers = <String, List<String>>{};
      response.headers.forEach((name, values) {
        headers[name] = List<String>.from(values);
      });
      var contentLength = response.contentLength;
      if (response.compressionState ==
          HttpClientResponseCompressionState.decompressed) {
        headers.removeWhere(
          (name, _) =>
              name.toLowerCase() == 'content-encoding' ||
              name.toLowerCase() == 'content-length',
        );
        contentLength = -1;
      }
      Stream<List<int>> stream = response;
      if (options.readTimeout != Duration.zero) {
        stream = stream.timeout(options.readTimeout);
      }
      final closeable = CloseableStream(stream);
      return CacheResponse(
        url,
        options.method,
        headers,
        response.statusCode,
        contentLength,
        closeable.stream,
        onClose: closeable.close,
      );
    } on ArgumentError {
      rethrow;
    } on FetchException {
      rethrow;
    } on TimeoutException catch (error) {
      throw FetchException('Request timed out', url: url, cause: error);
    } on HandshakeException catch (error) {
      throw FetchException('TLS handshake failed', url: url, cause: error);
    } on SocketException catch (error) {
      throw FetchException(
        'Network error: ${error.message}',
        url: url,
        cause: error,
      );
    } on HttpException catch (error) {
      throw FetchException(
        'HTTP error: ${error.message}',
        url: url,
        cause: error,
      );
    } on IOException catch (error) {
      throw FetchException('I/O error: $error', url: url, cause: error);
    } catch (error) {
      throw FetchException('Request failed: $error', url: url, cause: error);
    }
  }

  Future<void> _writeBody(
    HttpClientRequest request,
    Object? body,
    Duration timeout,
  ) async {
    if (body == null) return;
    if (body is List<int>) {
      final bytes = body is Uint8List ? body : Uint8List.fromList(body);
      request.contentLength = bytes.length;
      request.add(bytes);
      return;
    }
    if (body is String) {
      final bytes = utf8.encode(body);
      request.contentLength = bytes.length;
      request.add(bytes);
      return;
    }
    if (body is Stream<List<int>>) {
      final uploadFuture = request.addStream(body);
      final write = timeout == Duration.zero
          ? uploadFuture
          : uploadFuture.timeout(timeout);
      try {
        await write;
      } on TimeoutException catch (error, stackTrace) {
        uploadFuture.ignore();
        try {
          request.abort(error, stackTrace);
        } catch (_) {}
        rethrow;
      }
      return;
    }
    throw ArgumentError.value(
      body,
      'options.body',
      'must be a List<int>, String, or Stream<List<int>>',
    );
  }

  bool _isRetryable(String method) {
    final upper = method.toUpperCase();
    return upper == 'GET' ||
        upper == 'HEAD' ||
        upper == 'OPTIONS' ||
        upper == 'TRACE';
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (_ownsClient) {
      _client.close(force: true);
    }
  }
}
