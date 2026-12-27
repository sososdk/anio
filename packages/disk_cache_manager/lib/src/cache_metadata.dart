part of '../disk_cache_manager.dart';

/// Metadata stored alongside a cached response body.
///
/// The metadata is stored as JSON in value `0` of a two-value `disk_cache`
/// entry; the response body is stored in value `1`.
final class CacheMetadata {
  /// Creates cache metadata.
  CacheMetadata({
    required this.url,
    required this.method,
    required this.code,
    required Map<String, List<String>> headers,
    required Map<String, List<String>> varyRequestHeaders,
    required this.sentRequestMillis,
    required this.receivedResponseMillis,
    this.explicitTtlMillis,
    this.explicitExpiresAtMillis,
    this.neverExpires = false,
    this.contentLength = -1,
  }) : headers = _freezeHeaders(headers),
       varyRequestHeaders = _freezeHeaders(varyRequestHeaders);

  /// The requested resource URL.
  final String url;

  /// The HTTP method used to obtain the response (always `GET`).
  final String method;

  /// HTTP status code of the stored response.
  final int code;

  /// Response headers of the stored response.
  final Map<String, List<String>> headers;

  /// Request header values for the response `Vary` fields.
  final Map<String, List<String>> varyRequestHeaders;

  /// Milliseconds since epoch when the network request was sent.
  final int sentRequestMillis;

  /// Milliseconds since epoch when the network response was received.
  final int receivedResponseMillis;

  /// Explicit TTL override in milliseconds, when stored with
  /// [CachePolicy.ttl].
  final int? explicitTtlMillis;

  /// Explicit absolute expiration in milliseconds since epoch, when stored with
  /// [CachePolicy.expiresAt].
  final int? explicitExpiresAtMillis;

  /// Whether this entry was stored with [CachePolicy.neverExpires].
  final bool neverExpires;

  /// Declared `Content-Length` of the response, or `-1` when unknown.
  final int contentLength;

  /// Parsed `Cache-Control` of [headers].
  CacheControl get cacheControl => CacheControl.parse(headers);
}

const int _metadataVersion = 1;

Uint8List _encodeCacheMetadata(CacheMetadata metadata) {
  final json = <String, Object?>{
    'v': _metadataVersion,
    'url': metadata.url,
    'method': metadata.method,
    'code': metadata.code,
    'headers': metadata.headers,
    'varyRequestHeaders': metadata.varyRequestHeaders,
    'sentRequestMillis': metadata.sentRequestMillis,
    'receivedResponseMillis': metadata.receivedResponseMillis,
    'neverExpires': metadata.neverExpires,
    'contentLength': metadata.contentLength,
    if (metadata.explicitTtlMillis != null)
      'explicitTtlMillis': metadata.explicitTtlMillis,
    if (metadata.explicitExpiresAtMillis != null)
      'explicitExpiresAtMillis': metadata.explicitExpiresAtMillis,
  };
  return Uint8List.fromList(utf8.encode(jsonEncode(json)));
}

CacheMetadata _decodeCacheMetadata(Uint8List bytes) {
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(bytes));
  } catch (error) {
    throw FormatException('Invalid cache metadata JSON: $error');
  }
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('Cache metadata must be a JSON object');
  }
  final version = decoded['v'];
  if (version != _metadataVersion) {
    throw FormatException('Unsupported cache metadata version: $version');
  }
  final url = decoded['url'];
  final method = decoded['method'];
  final code = decoded['code'];
  final sentRequestMillis = decoded['sentRequestMillis'];
  final receivedResponseMillis = decoded['receivedResponseMillis'];
  final neverExpires = decoded['neverExpires'];
  final contentLength = decoded['contentLength'];
  final explicitTtlMillis = decoded['explicitTtlMillis'];
  final explicitExpiresAtMillis = decoded['explicitExpiresAtMillis'];
  if (url is! String ||
      method is! String ||
      code is! int ||
      sentRequestMillis is! int ||
      receivedResponseMillis is! int ||
      neverExpires is! bool ||
      contentLength is! int ||
      (explicitTtlMillis != null &&
          (explicitTtlMillis is! int || explicitTtlMillis < 0)) ||
      (explicitExpiresAtMillis != null && explicitExpiresAtMillis is! int)) {
    throw const FormatException('Invalid cache metadata fields');
  }
  return CacheMetadata(
    url: url,
    method: method,
    code: code,
    headers: _decodeHeaders(decoded['headers'], 'headers'),
    varyRequestHeaders: _decodeHeaders(
      decoded['varyRequestHeaders'],
      'varyRequestHeaders',
    ),
    sentRequestMillis: sentRequestMillis,
    receivedResponseMillis: receivedResponseMillis,
    explicitTtlMillis: explicitTtlMillis as int?,
    explicitExpiresAtMillis: explicitExpiresAtMillis as int?,
    neverExpires: neverExpires,
    contentLength: contentLength,
  );
}

Map<String, List<String>> _decodeHeaders(Object? raw, String name) {
  if (raw is! Map<String, dynamic>) {
    throw FormatException('Cache metadata $name must be an object');
  }
  final result = <String, List<String>>{};
  for (final entry in raw.entries) {
    final value = entry.value;
    if (value is! List) {
      throw FormatException('Cache metadata $name.${entry.key} must be a list');
    }
    final values = <String>[];
    for (final item in value) {
      if (item is! String) {
        throw FormatException(
          'Cache metadata $name.${entry.key} must contain strings',
        );
      }
      values.add(item);
    }
    result[entry.key] = values;
  }
  return result;
}
