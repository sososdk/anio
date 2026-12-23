/// ZIP archive integration for the `anfs` file system package.
///
/// Provides file-backed streaming readers through [openZipReader], a read-only
/// virtual file system through [openZip], multi-part archive reads through
/// [openZipReaderParts] and [openZipParts], and safe archive replacement through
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

/// Opens a single-disk ZIP archive stored in [fileSystem] at [zipPath].
///
/// Multi-disk archives are rejected; use [openZipReaderParts] for them. When
/// [fileSystem] supports random access the returned reader streams entry data
/// from a file handle without loading the whole archive into memory. Otherwise
/// the archive bytes are read into memory first. The returned reader owns the
/// underlying input; close it when finished.
Future<ZipReader> openZipReader(FileSystem fileSystem, Path zipPath) async {
  final input = await _openZipRandomAccess(fileSystem, zipPath);
  return ZipReader.open(input);
}

/// Opens and parses a multi-disk ZIP archive from ordered [zipPaths].
///
/// [zipPaths] are ordered by disk number, starting with disk 0; the last path
/// is normally the `.zip` file containing the end of central directory. Each
/// part uses random access when supported and otherwise falls back to reading
/// that whole part into memory. The returned reader owns all opened inputs and
/// closes them on [ZipReader.close] or parsing failure. If opening any part
/// fails, already opened inputs are closed and the original error is rethrown.
/// [zipPaths] must not be empty and each part must be non-empty.
/// Multi-part updates are not supported; this reader is read-only.
Future<ZipReader> openZipReaderParts(
  FileSystem fileSystem,
  List<Path> zipPaths,
) => _openZipReaderParts(fileSystem, List<Path>.of(zipPaths));

/// Opens a multi-disk ZIP archive as a read-only [ZipFileSystem].
///
/// See [openZipReaderParts] for part ordering and ownership. Close the
/// returned file system after all entry sources have been closed.
Future<ZipFileSystem> openZipParts(
  FileSystem fileSystem,
  List<Path> zipPaths,
) => _openZipParts(fileSystem, List<Path>.of(zipPaths));

/// Opens a single-disk ZIP archive stored in [fileSystem] at [zipPath] as a
/// read-only [ZipFileSystem]. Multi-disk archives use [openZipParts].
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

  /// Opens and parses multi-disk [zipPaths] in disk-number order.
  Future<ZipReader> openZipReaderParts(List<Path> zipPaths) =>
      _openZipReaderParts(this, List<Path>.of(zipPaths));

  /// Opens multi-disk [zipPaths] as a read-only [ZipFileSystem].
  Future<ZipFileSystem> openZipParts(List<Path> zipPaths) =>
      _openZipParts(this, List<Path>.of(zipPaths));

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

Future<ZipReader> _openZipReaderParts(
  FileSystem fileSystem,
  List<Path> zipPaths,
) async {
  final inputs = <ZipRandomAccess>[];
  try {
    for (final path in zipPaths) {
      inputs.add(await _openZipRandomAccess(fileSystem, path));
    }
  } catch (_) {
    for (final input in inputs) {
      try {
        await input.close();
      } catch (_) {
        // Preserve the original error while closing already opened inputs.
      }
    }
    rethrow;
  }
  return ZipReader.openParts(inputs);
}

Future<ZipFileSystem> _openZipParts(
  FileSystem fileSystem,
  List<Path> zipPaths,
) async {
  final reader = await _openZipReaderParts(fileSystem, zipPaths);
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
