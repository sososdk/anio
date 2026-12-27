import 'dart:convert';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:disk_cache/disk_cache.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;

/// Creates a fresh in-memory `anfs` file system.
FileSystem newMemoryFileSystem() =>
    FileSystem.of(fs_memory.newFileSystemMemory());

/// Parses [value] with [fs]'s path context.
Path fsPath(FileSystem fs, String value) => Path.parse(value, context: fs.path);

/// Opens a cache in [directory] on [fs] with test-friendly defaults.
Future<DiskCache> openCache(
  FileSystem fs, {
  String directory = '/cache',
  int maxSize = 1 << 20,
  int? maxEntries,
  int valueCount = 1,
  int appVersion = 1,
  bool persistReads = true,
}) => DiskCache.open(
  fs,
  directory: directory,
  maxSize: maxSize,
  maxEntries: maxEntries,
  valueCount: valueCount,
  appVersion: appVersion,
  persistReads: persistReads,
);

/// Reads all bytes of the file at [path].
Future<Uint8List> readFileBytes(FileSystem fs, String path) async {
  final source = await fs.source(fsPath(fs, path));
  return source.buffer().use((buffered) => buffered.readByteArray());
}

/// Reads the UTF-8 contents of the file at [path].
Future<String> readFileString(FileSystem fs, String path) async =>
    utf8.decode(await readFileBytes(fs, path));

/// Writes [bytes] to [path], creating or truncating it.
Future<void> writeFileBytes(FileSystem fs, String path, List<int> bytes) async {
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final sink = await fs.sink(fsPath(fs, path));
  if (data.isNotEmpty) {
    await sink.write(Buffer()..writeBytes(data), data.length);
  }
  await sink.close();
}

/// Writes [text] to [path] as UTF-8.
Future<void> writeFileString(FileSystem fs, String path, String text) =>
    writeFileBytes(fs, path, utf8.encode(text));

/// Returns whether [path] exists.
Future<bool> fileExists(FileSystem fs, String path) =>
    fs.exists(fsPath(fs, path));

/// Reads the cache journal text for the cache directory [directory].
Future<String> readJournal(FileSystem fs, [String directory = '/cache']) =>
    readFileString(fs, '$directory/journal');

/// Writes the cache journal text for [directory].
Future<void> writeJournal(
  FileSystem fs,
  String content, [
  String directory = '/cache',
]) => writeFileString(fs, '$directory/journal', content);

/// Lists sorted direct child names of [directory].
Future<List<String>> listChildNames(
  FileSystem fs, [
  String directory = '/cache',
]) async {
  final names = <String>[];
  await for (final child in fs.list(fsPath(fs, directory))) {
    names.add(child.name);
  }
  names.sort();
  return names;
}

/// Builds a valid journal header for [appVersion] and [valueCount].
String journalHeader({int appVersion = 1, int valueCount = 1}) =>
    'disk_cache\n1\n$appVersion\n$valueCount\n\n';

/// A simple [FileSystemException] implementation for fault injection tests.
final class TestFsException implements FileSystemException {
  TestFsException(this.message, {this.status, this.path});

  @override
  final String message;

  @override
  final int? status;

  @override
  final String? path;

  @override
  OSError? get osError => null;

  @override
  String toString() => 'TestFsException: $message (path: $path)';
}
