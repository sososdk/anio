import 'dart:async';

import 'package:disk_cache_manager/disk_cache_manager.dart';

/// A test [Fetcher] driven by a callback.
final class FakeFetcher implements Fetcher {
  FakeFetcher(this.handler);

  /// Creates a fetcher that returns the same response for every URL.
  FakeFetcher.simple({
    String body = '',
    int code = 200,
    Map<String, List<String>> headers = const <String, List<String>>{},
    int? length,
    Duration? delay,
  }) : handler = ((url, options, _) async {
         if (delay != null) await Future<void>.delayed(delay);
         final bytes = body.codeUnits;
         return CacheResponse(
           url,
           options.method,
           headers,
           code,
           length ?? bytes.length,
           Stream<List<int>>.value(bytes),
         );
       });

  final Future<CacheResponse> Function(
    String url,
    Options options,
    int callIndex,
  )
  handler;

  int callCount = 0;
  int closeCount = 0;
  bool closed = false;
  final List<Options> receivedOptions = <Options>[];
  final List<String> receivedUrls = <String>[];

  @override
  Future<CacheResponse> fetch(String url, {Options options = const Options()}) {
    receivedUrls.add(url);
    receivedOptions.add(options);
    return handler(url, options, callCount++);
  }

  @override
  Future<void> close() async {
    closed = true;
    closeCount++;
  }
}

/// Builds a fake [CacheResponse] from bytes or chunks.
CacheResponse fakeResponse(
  String url, {
  String method = 'GET',
  int code = 200,
  Map<String, List<String>> headers = const <String, List<String>>{},
  List<int> bytes = const <int>[],
  List<List<int>>? chunks,
  int? length,
  Duration? delay,
  Object? streamError,
  int? errorAfterChunks,
}) {
  final parts = chunks ?? <List<int>>[if (bytes.isNotEmpty) bytes];
  final totalLength =
      length ?? parts.fold<int>(0, (sum, chunk) => sum + chunk.length);
  Stream<List<int>> stream;
  if (delay == null && streamError == null) {
    stream = Stream<List<int>>.fromIterable(parts);
  } else {
    stream = () async* {
      for (var i = 0; i < parts.length; i++) {
        if (errorAfterChunks != null && i >= errorAfterChunks) {
          throw streamError!;
        }
        if (delay != null) await Future<void>.delayed(delay);
        yield parts[i];
      }
      if (streamError != null &&
          (errorAfterChunks == null || errorAfterChunks >= parts.length)) {
        throw streamError;
      }
    }();
  }
  return CacheResponse(url, method, headers, code, totalLength, stream);
}

/// A simple transformer that decodes the response body as UTF-8 text.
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
