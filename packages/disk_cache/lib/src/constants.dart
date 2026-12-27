part of '../disk_cache.dart';

const String _journalMagic = 'disk_cache';
const int _journalFormatVersion = 1;
const String _journalFileName = 'journal';
const String _journalTmpFileName = 'journal.tmp';
const String _journalBkpFileName = 'journal.bkp';
const int _journalRebuildThreshold = 2000;

/// Validates [key] against `[a-z0-9_-]{1,120}`.
void _checkKey(String key) {
  if (!_isValidKey(key)) {
    throw ArgumentError.value(key, 'key', 'must match [a-z0-9_-]{1,120}');
  }
}

bool _isValidKey(String key) {
  if (key.isEmpty || key.length > 120) return false;
  for (var i = 0; i < key.length; i++) {
    final code = key.codeUnitAt(i);
    final isLower = code >= 0x61 && code <= 0x7a;
    final isDigit = code >= 0x30 && code <= 0x39;
    final isSymbol = code == 0x5f || code == 0x2d; // _ or -
    if (!isLower && !isDigit && !isSymbol) return false;
  }
  return true;
}

void _checkIndex(int index, int valueCount) {
  RangeError.checkValueInInterval(index, 0, valueCount - 1, 'index');
}

/// Resolves the per-cache file paths for [directory].
final class _CachePaths {
  _CachePaths(this.directory)
    : journal = directory / _journalFileName,
      journalTmp = directory / _journalTmpFileName,
      journalBkp = directory / _journalBkpFileName;

  final Path directory;
  final Path journal;
  final Path journalTmp;
  final Path journalBkp;

  Path clean(String key, int index) => directory / '$key.$index';

  Path dirty(String key, int index) => directory / '$key.$index.tmp';
}

/// Copies [values] into a new byte list, rejecting values outside `0..255`.
Uint8List _copyBytes(List<int> values, String name) {
  if (values is Uint8List) return Uint8List.fromList(values);
  final bytes = Uint8List(values.length);
  for (var i = 0; i < values.length; i++) {
    final value = values[i];
    if (value < 0 || value > 255) {
      throw RangeError.range(value, 0, 255, '$name[$i]');
    }
    bytes[i] = value;
  }
  return bytes;
}

/// Parses a cache file name `<key>.<index>` or `<key>.<index>.tmp`.
///
/// Returns `null` for names that do not match the canonical cache file naming
/// rules (including unknown files, keys with invalid characters, indices with
/// leading zeros or out of range, and directories are filtered by callers).
(String, int, bool)? _parseCacheFileName(String name, int valueCount) {
  final dot = name.indexOf('.');
  if (dot <= 0) return null;
  final key = name.substring(0, dot);
  if (!_isValidKey(key)) return null;
  var rest = name.substring(dot + 1);
  var isTemp = false;
  if (rest.endsWith('.tmp')) {
    isTemp = true;
    rest = rest.substring(0, rest.length - 4);
  }
  if (rest.isEmpty) return null;
  if (rest.length > 1 && rest.codeUnitAt(0) == 0x30) return null;
  for (var i = 0; i < rest.length; i++) {
    final code = rest.codeUnitAt(i);
    if (code < 0x30 || code > 0x39) return null;
  }
  final index = int.tryParse(rest);
  if (index == null || index < 0 || index >= valueCount) return null;
  return (key, index, isTemp);
}
