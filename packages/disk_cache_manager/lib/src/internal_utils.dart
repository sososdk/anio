part of '../disk_cache_manager.dart';

const int _maxInt32 = 0x7fffffff;

Map<String, List<String>> _freezeHeaders(Map<String, List<String>> headers) {
  final result = <String, List<String>>{};
  for (final entry in headers.entries) {
    result[entry.key] = List<String>.unmodifiable(entry.value);
  }
  return Map<String, List<String>>.unmodifiable(result);
}

List<String> _headerValues(Map<String, List<String>> headers, String name) {
  final lower = name.toLowerCase();
  final values = <String>[];
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == lower) {
      values.addAll(entry.value);
    }
  }
  return values;
}

String? _headerValue(Map<String, List<String>> headers, String name) {
  final values = _headerValues(headers, name);
  return values.isEmpty ? null : values.last;
}

void _addHeaderValue(
  Map<String, List<String>> headers,
  String name,
  String value,
) {
  final lower = name.toLowerCase();
  String? existingKey;
  for (final key in headers.keys) {
    if (key.toLowerCase() == lower) {
      existingKey = key;
      break;
    }
  }
  if (existingKey != null) {
    headers[existingKey]!.add(value);
  } else {
    headers[name] = <String>[value];
  }
}

List<String> _varyFields(Map<String, List<String>> responseHeaders) {
  final fields = <String>[];
  for (final value in _headerValues(responseHeaders, 'Vary')) {
    for (final part in value.split(',')) {
      final field = part.trim().toLowerCase();
      if (field.isEmpty) continue;
      if (field == '*') return <String>['*'];
      if (!fields.contains(field)) fields.add(field);
    }
  }
  return fields;
}

bool _hasVaryAll(Map<String, List<String>> responseHeaders) =>
    _varyFields(responseHeaders).contains('*');

Map<String, List<String>> _varyRequestHeaders(
  Map<String, List<String>> responseHeaders,
  Map<String, List<String>> requestHeaders,
) {
  final fields = _varyFields(responseHeaders);
  if (fields.isEmpty || fields.contains('*')) {
    return const <String, List<String>>{};
  }
  final result = <String, List<String>>{};
  for (final field in fields) {
    result[field] = List<String>.unmodifiable(
      _headerValues(requestHeaders, field),
    );
  }
  return Map<String, List<String>>.unmodifiable(result);
}

bool _varyMatches({
  required Map<String, List<String>> responseHeaders,
  required Map<String, List<String>> cachedRequestHeaders,
  required Map<String, List<String>> requestHeaders,
}) {
  final fields = _varyFields(responseHeaders);
  if (fields.contains('*')) return false;
  for (final field in fields) {
    final cached = _headerValues(cachedRequestHeaders, field);
    final actual = _headerValues(requestHeaders, field);
    if (cached.length != actual.length) return false;
    for (var i = 0; i < cached.length; i++) {
      if (cached[i] != actual[i]) return false;
    }
  }
  return true;
}

bool _isEndToEndHeader(String name) {
  final lower = name.toLowerCase();
  return lower != 'connection' &&
      lower != 'keep-alive' &&
      lower != 'proxy-authenticate' &&
      lower != 'proxy-authorization' &&
      lower != 'te' &&
      lower != 'trailers' &&
      lower != 'transfer-encoding' &&
      lower != 'upgrade';
}

bool _isContentSpecificHeader(String name) {
  final lower = name.toLowerCase();
  return lower == 'content-length' ||
      lower == 'content-encoding' ||
      lower == 'content-type';
}

/// Combines cached headers with network headers for a `304 Not Modified`
/// response as defined by OkHttp (`CacheInterceptor.combine`).
Map<String, List<String>> _combineHeaders(
  Map<String, List<String>> cachedHeaders,
  Map<String, List<String>> networkHeaders,
) {
  final result = <String, List<String>>{};
  for (final entry in cachedHeaders.entries) {
    for (final value in entry.value) {
      if (entry.key.toLowerCase() == 'warning' && value.startsWith('1')) {
        continue;
      }
      final networkHas = _headerValues(networkHeaders, entry.key).isNotEmpty;
      if (_isContentSpecificHeader(entry.key) ||
          !_isEndToEndHeader(entry.key) ||
          !networkHas) {
        _addHeaderValue(result, entry.key, value);
      }
    }
  }
  for (final entry in networkHeaders.entries) {
    if (!_isContentSpecificHeader(entry.key) && _isEndToEndHeader(entry.key)) {
      for (final value in entry.value) {
        _addHeaderValue(result, entry.key, value);
      }
    }
  }
  return _freezeHeaders(result);
}

int _parseNonNegativeInt(String? value, int defaultValue) {
  if (value == null) return defaultValue;
  final parsed = int.tryParse(value.trim());
  if (parsed == null || parsed < 0) return defaultValue;
  return parsed > _maxInt32 ? _maxInt32 : parsed;
}

final RegExp _imfFixdate = RegExp(
  r'^[A-Za-z]{3}, (\d{1,2}) ([A-Za-z]{3}) (\d{4}) '
  r'(\d{2}):(\d{2}):(\d{2}) (?:GMT|UTC|UT|Z)$',
);
final RegExp _rfc850Date = RegExp(
  r'^[A-Za-z]+, (\d{1,2})-([A-Za-z]{3})-(\d{2}) '
  r'(\d{2}):(\d{2}):(\d{2}) (?:GMT|UTC|UT|Z)$',
);
final RegExp _asctimeDate = RegExp(
  r'^[A-Za-z]{3} ([A-Za-z]{3}) +(\d{1,2}) '
  r'(\d{2}):(\d{2}):(\d{2}) (\d{4})$',
);

const List<String> _monthNames = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

int? _monthNumber(String name) {
  final lower = name.toLowerCase();
  for (var i = 0; i < _monthNames.length; i++) {
    if (_monthNames[i].toLowerCase() == lower) return i + 1;
  }
  return null;
}

DateTime? _buildUtcDate(
  int year,
  int month,
  int day,
  int hour,
  int minute,
  int second,
) {
  if (month < 1 || month > 12) return null;
  if (day < 1 || day > 31) return null;
  if (hour < 0 || hour > 23) return null;
  if (minute < 0 || minute > 59) return null;
  if (second < 0 || second > 59) return null;
  final date = DateTime.utc(year, month, day, hour, minute, second);
  if (date.year != year ||
      date.month != month ||
      date.day != day ||
      date.hour != hour ||
      date.minute != minute ||
      date.second != second) {
    return null;
  }
  return date;
}

/// Parses an HTTP date in RFC 1123 (IMF-fixdate), RFC 850, or asctime format.
DateTime? _parseHttpDate(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  var match = _imfFixdate.firstMatch(trimmed);
  if (match != null) {
    final month = _monthNumber(match.group(2)!);
    if (month == null) return null;
    return _buildUtcDate(
      int.parse(match.group(3)!),
      month,
      int.parse(match.group(1)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.parse(match.group(6)!),
    );
  }
  match = _rfc850Date.firstMatch(trimmed);
  if (match != null) {
    final month = _monthNumber(match.group(2)!);
    if (month == null) return null;
    final twoDigitYear = int.parse(match.group(3)!);
    final year = twoDigitYear < 70 ? 2000 + twoDigitYear : 1900 + twoDigitYear;
    return _buildUtcDate(
      year,
      month,
      int.parse(match.group(1)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.parse(match.group(6)!),
    );
  }
  match = _asctimeDate.firstMatch(trimmed);
  if (match != null) {
    final month = _monthNumber(match.group(1)!);
    if (month == null) return null;
    return _buildUtcDate(
      int.parse(match.group(6)!),
      month,
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
    );
  }
  return null;
}
