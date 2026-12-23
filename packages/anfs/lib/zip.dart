/// ZIP archive integration for the `anfs` file system package.
///
/// Provides file-backed streaming readers through [openZipReader], a read-only
/// virtual file system through [openZip], and safe archive replacement through
/// [updateZip].
library;

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:fs_shim/fs_shim.dart' as fs;
import 'package:path/path.dart' as p;

import 'anfs.dart';

export 'package:anzip/anzip.dart'
    show ZipEntry, ZipEntrySource, ZipException, ZipReader, ZipRewriter;

part 'src/zip/zip_random_access.dart';
part 'src/zip/zip_file_system.dart';
part 'src/zip/zip_update.dart';

/// Opens and parses a ZIP archive stored in [fileSystem] at [zipPath].
///
/// When [fileSystem] supports random access the returned reader streams entry
/// data from a file handle without loading the whole archive into memory.
/// Otherwise the archive bytes are read into memory first. The returned
/// reader owns the underlying input; close it when finished.
Future<ZipReader> openZipReader(FileSystem fileSystem, Path zipPath) async {
  final input = await _openZipRandomAccess(fileSystem, zipPath);
  return ZipReader.open(input);
}

/// Opens the ZIP archive stored in [fileSystem] at [zipPath] as a read-only
/// [ZipFileSystem].
///
/// The returned file system owns the underlying ZIP reader; close it with
/// [ZipFileSystem.close] after all entry sources have been closed.
Future<ZipFileSystem> openZip(FileSystem fileSystem, Path zipPath) async {
  final reader = await openZipReader(fileSystem, zipPath);
  try {
    final root = _buildZipTree(reader);
    return ZipFileSystem._(reader, root);
  } catch (_) {
    try {
      await reader.close();
    } catch (_) {
      // Preserve the original error.
    }
    rethrow;
  }
}

/// File system extensions for opening ZIP archives stored in files.
extension FileSystemZipExtensions on FileSystem {
  /// Opens and parses the ZIP archive at [zipPath].
  ///
  /// See [openZipReader] for ownership and memory behavior.
  Future<ZipReader> openZipReader(Path zipPath) =>
      _openZipReader(this, zipPath);

  /// Opens the ZIP archive at [zipPath] as a read-only [ZipFileSystem].
  ///
  /// See [openZip] for ownership and close requirements.
  Future<ZipFileSystem> openZip(Path zipPath) => _openZip(this, zipPath);
}

Future<ZipReader> _openZipReader(FileSystem fileSystem, Path zipPath) async {
  final input = await _openZipRandomAccess(fileSystem, zipPath);
  return ZipReader.open(input);
}

Future<ZipFileSystem> _openZip(FileSystem fileSystem, Path zipPath) async {
  final reader = await _openZipReader(fileSystem, zipPath);
  try {
    final root = _buildZipTree(reader);
    return ZipFileSystem._(reader, root);
  } catch (_) {
    try {
      await reader.close();
    } catch (_) {
      // Preserve the original error.
    }
    rethrow;
  }
}
