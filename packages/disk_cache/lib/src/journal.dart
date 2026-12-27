part of '../disk_cache.dart';

String _journalHeader(int appVersion, int valueCount) =>
    '$_journalMagic\n$_journalFormatVersion\n$appVersion\n$valueCount\n\n';

String _dirtyLine(String key) => 'DIRTY $key\n';

String _cleanLine(String key, List<int> lengths) =>
    'CLEAN $key ${lengths.join(' ')}\n';

String _removeLine(String key) => 'REMOVE $key\n';

String _readLine(String key) => 'READ $key\n';

/// Replayed in-memory state for one journal key.
final class _JournalReplayEntry {
  _JournalReplayEntry(this.key, this.valueCount)
    : lengths = List<int>.filled(valueCount, -1);

  final String key;
  final int valueCount;
  List<int> lengths;
  bool readable = false;
}

/// Result of parsing a journal file.
final class _JournalParseResult {
  const _JournalParseResult({
    required this.corrupt,
    required this.truncatedTail,
    required this.entries,
  });

  final bool corrupt;
  final bool truncatedTail;
  final List<_JournalReplayEntry> entries;

  static const _JournalParseResult corruptResult = _JournalParseResult(
    corrupt: true,
    truncatedTail: false,
    entries: <_JournalReplayEntry>[],
  );
}

int? _parseJournalLength(String value) {
  if (value.isEmpty) return null;
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    if (code < 0x30 || code > 0x39) return null;
  }
  final parsed = int.tryParse(value);
  if (parsed == null || parsed < 0) return null;
  return parsed;
}

_JournalParseResult _parseJournal(
  Uint8List bytes, {
  required int appVersion,
  required int valueCount,
}) {
  if (bytes.isEmpty) return _JournalParseResult.corruptResult;
  final text = utf8.decode(bytes, allowMalformed: true);
  final lastNewline = text.lastIndexOf('\n');
  if (lastNewline < 0) return _JournalParseResult.corruptResult;
  final complete = text.substring(0, lastNewline + 1);
  final tail = text.substring(lastNewline + 1);
  final truncatedTail = tail.isNotEmpty;

  final rawLines = complete.substring(0, complete.length - 1).split('\n');
  if (rawLines.length < 5) return _JournalParseResult.corruptResult;

  String trimCr(String line) =>
      line.endsWith('\r') ? line.substring(0, line.length - 1) : line;

  final magic = trimCr(rawLines[0]);
  final version = trimCr(rawLines[1]);
  final appVersionLine = trimCr(rawLines[2]);
  final valueCountLine = trimCr(rawLines[3]);
  final blank = trimCr(rawLines[4]);
  if (magic != _journalMagic ||
      version != '$_journalFormatVersion' ||
      appVersionLine != appVersion.toString() ||
      valueCountLine != valueCount.toString() ||
      blank.isNotEmpty) {
    return _JournalParseResult.corruptResult;
  }

  final entries = <String, _JournalReplayEntry>{};

  _JournalReplayEntry touch(String key) {
    final existing = entries.remove(key);
    final entry = existing ?? _JournalReplayEntry(key, valueCount);
    entries[key] = entry;
    return entry;
  }

  for (var i = 5; i < rawLines.length; i++) {
    final line = trimCr(rawLines[i]);
    if (line.isEmpty) return _JournalParseResult.corruptResult;
    final space = line.indexOf(' ');
    if (space <= 0) return _JournalParseResult.corruptResult;
    final operation = line.substring(0, space);
    final rest = line.substring(space + 1);
    switch (operation) {
      case 'CLEAN':
        final parts = rest.split(' ');
        if (parts.length != valueCount + 1) {
          return _JournalParseResult.corruptResult;
        }
        final key = parts[0];
        if (!_isValidKey(key)) return _JournalParseResult.corruptResult;
        final lengths = List<int>.filled(valueCount, 0);
        for (var index = 0; index < valueCount; index++) {
          final parsed = _parseJournalLength(parts[index + 1]);
          if (parsed == null) return _JournalParseResult.corruptResult;
          lengths[index] = parsed;
        }
        final entry = touch(key);
        entry.readable = true;
        entry.lengths = lengths;
        break;
      case 'DIRTY':
        if (rest.contains(' ') || !_isValidKey(rest)) {
          return _JournalParseResult.corruptResult;
        }
        final entry = touch(rest);
        entry.readable = false;
        entry.lengths = List<int>.filled(valueCount, -1);
        break;
      case 'REMOVE':
        if (rest.contains(' ') || !_isValidKey(rest)) {
          return _JournalParseResult.corruptResult;
        }
        entries.remove(rest);
        break;
      case 'READ':
        if (rest.contains(' ') || !_isValidKey(rest)) {
          return _JournalParseResult.corruptResult;
        }
        final entry = entries.remove(rest);
        if (entry != null) entries[rest] = entry;
        break;
      default:
        return _JournalParseResult.corruptResult;
    }
  }

  return _JournalParseResult(
    corrupt: false,
    truncatedTail: truncatedTail,
    entries: List<_JournalReplayEntry>.unmodifiable(entries.values),
  );
}
