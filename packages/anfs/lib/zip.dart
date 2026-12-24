/// ZIP archive integration for the `anfs` file system package.
///
/// Provides file-backed streaming readers through [openZipReader], a read-only
/// virtual file system through [openZip], multi-part archive reads through
/// [openZipReaderParts] and [openZipParts], safe archive replacement through
/// [updateZip], and validated extraction through [extractZip] and
/// [extractZipParts].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:fs_shim/fs_shim.dart' as fs;
import 'package:path/path.dart' as p;

import 'anfs.dart';

export 'package:anzip/anzip.dart'
    show
        ZipCompression,
        ZipEncryption,
        ZipEncryptionOptions,
        ZipEntry,
        ZipEntrySource,
        ZipException,
        ZipReader,
        ZipRewriter;

part 'src/zip/zip_random_access.dart';
part 'src/zip/zip_extract.dart';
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
/// See [openZipReaderParts] for part ordering and ownership. Pass [password]
/// when entries are encrypted; unencrypted entries ignore it. Close the
/// returned file system after all entry sources have been closed.
Future<ZipFileSystem> openZipParts(
  FileSystem fileSystem,
  List<Path> zipPaths, {
  String? password,
}) => _openZipParts(fileSystem, List<Path>.of(zipPaths), password: password);

/// Opens a single-disk ZIP archive stored in [fileSystem] at [zipPath] as a
/// read-only [ZipFileSystem]. Multi-disk archives use [openZipParts].
///
/// Pass [password] to read ZipCrypto or WinZip AES encrypted entries (UTF-8
/// encoded password); unencrypted entries ignore it. A missing or wrong
/// password causes [ZipReader.openRead] to throw a `ZipException` when a
/// `source` is opened.
///
/// The returned file system owns the underlying ZIP reader; close it with
/// [ZipFileSystem.close] after all entry sources have been closed.
Future<ZipFileSystem> openZip(
  FileSystem fileSystem,
  Path zipPath, {
  String? password,
}) => _openZip(fileSystem, zipPath, password: password);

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
  ///
  /// [password] is passed to encrypted entries; unencrypted entries ignore it.
  Future<ZipFileSystem> openZipParts(List<Path> zipPaths, {String? password}) =>
      _openZipParts(this, List<Path>.of(zipPaths), password: password);

  /// Opens the ZIP archive at [zipPath] as a read-only [ZipFileSystem].
  ///
  /// See [openZip] for ownership, password, and close requirements.
  Future<ZipFileSystem> openZip(Path zipPath, {String? password}) =>
      _openZip(this, zipPath, password: password);

  /// Extracts the ZIP archive at [zipPath] into [destinationDirectory].
  ///
  /// See [extractZip] for validation, symlink, overwrite, and atomicity rules.
  Future<void> extractZip(
    Path zipPath,
    Path destinationDirectory, {
    bool overwrite = false,
    bool allowSymlinks = false,
    String? password,
    int? maxEntries,
    int? maxTotalUncompressedBytes,
  }) => _extractZip(
    this,
    zipPath,
    destinationDirectory,
    overwrite: overwrite,
    allowSymlinks: allowSymlinks,
    password: password,
    maxEntries: maxEntries,
    maxTotalUncompressedBytes: maxTotalUncompressedBytes,
  );

  /// Extracts the multi-part ZIP archive at ordered [zipPaths] into
  /// [destinationDirectory].
  ///
  /// See [extractZipParts] for part ordering and validation, symlink,
  /// overwrite, and atomicity rules.
  Future<void> extractZipParts(
    List<Path> zipPaths,
    Path destinationDirectory, {
    bool overwrite = false,
    bool allowSymlinks = false,
    String? password,
    int? maxEntries,
    int? maxTotalUncompressedBytes,
  }) => _extractZipParts(
    this,
    List<Path>.of(zipPaths),
    destinationDirectory,
    overwrite: overwrite,
    allowSymlinks: allowSymlinks,
    password: password,
    maxEntries: maxEntries,
    maxTotalUncompressedBytes: maxTotalUncompressedBytes,
  );
}

/// Extracts the single-disk ZIP archive at [zipPath] into [destinationDirectory]
/// with path and symbolic-link safety checks.
///
/// All entry names and cross-entry conflicts are validated with
/// `ZipReader.safeEntryPaths()` before anything is written. Unsafe names,
/// duplicate non-directory paths, file/directory collisions, and
/// non-directory ancestors throw [ZipException] (with `entryName` set) and
/// leave the destination untouched.
///
/// By default (`allowSymlinks: false`), any symbolic-link entry throws
/// [ZipException] before any file is written. With `allowSymlinks: true`, links
/// are created only if [fileSystem] supports links (otherwise throws
/// [UnsupportedError]); every link target is read and validated up front as
/// non-empty UTF-8 text without NUL, relative (no leading `/`, `\`, or drive
/// prefix), and resolving lexically from the link's parent directory inside
/// [destinationDirectory] (lexical check only; pre-existing symlinks on the
/// target path itself are not resolved). Link targets are written as relative
/// link text via `FileSystem.createSymlink`.
///
/// [overwrite] defaults to `false`: an existing regular file or symlink at a
/// target path throws [ZipException] before writing; existing real directories
/// at directory entries are allowed. Type mismatches between an existing
/// directory and a file/link target (or an existing file/link at a directory
/// path) always throw and directories are never recursively deleted.
///
/// Symbolic links in the destination are never followed or written through:
/// an existing symlink [destinationDirectory] or any existing symlink ancestor
/// inside it is rejected, and replacing an existing symlink deletes the link
/// itself before replacement. Ancestors above [destinationDirectory] are
/// trusted from the caller. Files are written to a temporary sibling file
/// first, fully read to EOF (verifying CRC32/size and AES HMAC when applicable)
/// and closed before [FileSystem.atomicMove] replaces the target, so a failed
/// entry leaves any pre-existing target file unchanged and removes the
/// temporary file.
///
/// Whole-archive extraction is not transactional: entries completed before a
/// failure remain extracted. [FileSystem.atomicMove] deletes an existing target
/// before renaming and is not strongly transactional under concurrent
/// modification; callers must not concurrently modify the destination during
/// extraction. `mtime` and Unix permission attributes are not restored.
///
/// [password] decrypts ZipCrypto/WinZip AES entries (UTF-8; unencrypted entries
/// ignore it). [maxEntries] and [maxTotalUncompressedBytes] optionally bound
/// entry count and declared total uncompressed bytes (negative values throw
/// [ArgumentError]; `null` means unlimited). Symbolic link targets are capped
/// at 32 KiB during preflight. Only single-disk archives are supported; use
/// [extractZipParts] for multi-part archives. On
/// Windows-style path contexts, case-folded conflicts, `:` characters, reserved
/// device names, and trailing dots/spaces in path segments are also rejected;
/// Windows file symbolic links are generally unsupported by the host and may
/// fail when creating the link.
Future<void> extractZip(
  FileSystem fileSystem,
  Path zipPath,
  Path destinationDirectory, {
  bool overwrite = false,
  bool allowSymlinks = false,
  String? password,
  int? maxEntries,
  int? maxTotalUncompressedBytes,
}) => _extractZip(
  fileSystem,
  zipPath,
  destinationDirectory,
  overwrite: overwrite,
  allowSymlinks: allowSymlinks,
  password: password,
  maxEntries: maxEntries,
  maxTotalUncompressedBytes: maxTotalUncompressedBytes,
);

/// Extracts the multi-part ZIP archive whose ordered part paths are [zipPaths]
/// into [destinationDirectory] with path and symbolic-link safety checks.
///
/// [zipPaths] must be ordered by disk number starting with disk 0 (for example
/// `archive.z01`, ..., and the final `.zip` containing the end of central
/// directory; EOCD must be on the last part). [zipPaths] must not be empty
/// (throws [ArgumentError] without touching the filesystem) and each part file
/// must be non-empty. The list is copied before opening. Parts are read
/// read-only and closed by this function on completion or failure; part
/// opening or archive parsing failures close already opened parts and rethrow
/// the original error, and an extraction error takes precedence over a close
/// error.
///
/// Validation, [overwrite], [allowSymlinks], [password],
/// [maxEntries], [maxTotalUncompressedBytes], path and symbolic-link safety,
/// temporary-file replacement, atomicity, and platform restrictions are
/// identical to [extractZip]: all path, symlink-target, limit, and
/// pre-existing-target checks run before creating [destinationDirectory] or
/// writing files. Entry data and local headers may cross part boundaries
/// transparently via the multi-part [ZipReader].
Future<void> extractZipParts(
  FileSystem fileSystem,
  List<Path> zipPaths,
  Path destinationDirectory, {
  bool overwrite = false,
  bool allowSymlinks = false,
  String? password,
  int? maxEntries,
  int? maxTotalUncompressedBytes,
}) => _extractZipParts(
  fileSystem,
  List<Path>.of(zipPaths),
  destinationDirectory,
  overwrite: overwrite,
  allowSymlinks: allowSymlinks,
  password: password,
  maxEntries: maxEntries,
  maxTotalUncompressedBytes: maxTotalUncompressedBytes,
);

Future<ZipReader> _openZipReader(FileSystem fileSystem, Path zipPath) async {
  final input = await _openZipRandomAccess(fileSystem, zipPath);
  return ZipReader.open(input);
}

Future<ZipFileSystem> _openZip(
  FileSystem fileSystem,
  Path zipPath, {
  String? password,
}) async {
  final reader = await _openZipReader(fileSystem, zipPath);
  try {
    final root = _buildZipTree(reader);
    return ZipFileSystem._(reader, root, password: password);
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
  List<Path> zipPaths, {
  String? password,
}) async {
  final reader = await _openZipReaderParts(fileSystem, zipPaths);
  try {
    final root = _buildZipTree(reader);
    return ZipFileSystem._(reader, root, password: password);
  } catch (_) {
    try {
      await reader.close();
    } catch (_) {
      // Preserve the original error.
    }
    rethrow;
  }
}
