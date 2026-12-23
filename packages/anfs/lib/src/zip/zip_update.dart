part of '../../zip.dart';

/// Rewrites the ZIP archive stored at [zipPath] and replaces it safely.
///
/// The existing archive is opened as a streaming [ZipReader] and the result is
/// written to a temporary sibling file through [ZipRewriter]. [build] can copy
/// or filter existing entries and add new entries. After [build] completes and
/// the writer is closed, the source reader is closed and the temporary file is
/// moved over [zipPath] with [FileSystem.atomicMove].
///
/// When [comment] is `null`, the source archive comment is preserved; pass an
/// empty string to clear it.
///
/// If opening, building, finalizing, or closing the reader fails, the original
/// archive is left untouched and the original error is rethrown. Cleanup
/// (closing handles and deleting the temporary file) is best-effort and never
/// replaces the original error. [FileSystem.atomicMove] deletes an existing
/// target before renaming, so a rename failure after that delete is not
/// transactional, and replacing a file does not preserve its permissions or
/// other host attributes. Do not run concurrent updates against the same
/// archive path: temporary files use a random suffix with a check-then-open
/// `mustCreate` check rather than an exclusive-create primitive.
///
/// [zipPath] is resolved against the file system's current directory and must
/// not be a root path. Multi-disk/split archives are not supported.
///
/// [sourcePassword] is used to decrypt encrypted source entries copied by
/// [build]. It does not encrypt output: pass [ZipEncryptionOptions] to
/// [ZipRewriter.copyEntry], [ZipRewriter.copyAll], or the `add*` methods inside
/// [build] to encrypt individual output entries. When no output encryption is
/// specified, encrypted source entries are written back as plaintext.
Future<void> updateZip(
  FileSystem fileSystem,
  Path zipPath,
  Future<void> Function(ZipRewriter rewriter) build, {
  bool zip64 = false,
  int compressionLevel = 6,
  String? comment,
  String? sourcePassword,
}) async {
  final target = await fileSystem.canonicalize(zipPath);
  final parent = target.parent;
  if (parent == null) {
    throw ArgumentError.value(zipPath, 'zipPath', 'must not be a root path');
  }
  final reader = await openZipReader(fileSystem, target);
  Path? tempPath;
  AsyncSink? sink;
  ZipRewriter? rewriter;
  try {
    final created = await _createTempZipSink(fileSystem, parent, target.name);
    tempPath = created.$1;
    sink = created.$2;
    rewriter = ZipRewriter(
      reader,
      sink,
      sourcePassword: sourcePassword,
      zip64: zip64,
      compressionLevel: compressionLevel,
      comment: comment ?? reader.comment,
    );
    await build(rewriter);
    await rewriter.close();
    rewriter = null;
    sink = null;
    await reader.close();
    await fileSystem.atomicMove(tempPath, target);
  } catch (error, stackTrace) {
    if (rewriter != null) {
      try {
        await rewriter.close();
      } catch (_) {
        // Preserve the original error.
      }
    } else if (sink != null) {
      try {
        await sink.close();
      } catch (_) {
        // Preserve the original error.
      }
    }
    try {
      await reader.close();
    } catch (_) {
      // Preserve the original error.
    }
    if (tempPath != null) {
      try {
        await fileSystem.delete(tempPath);
      } catch (_) {
        // Preserve the original error.
      }
    }
    Error.throwWithStackTrace(error, stackTrace);
  }
}

Future<(Path, AsyncSink)> _createTempZipSink(
  FileSystem fileSystem,
  Path parent,
  String baseName,
) async {
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final random = Random();
  for (var attempt = 0; attempt < 100; attempt++) {
    final suffix =
        '${random.nextInt(0x7fffffff).toRadixString(36)}'
        '-${random.nextInt(0x7fffffff).toRadixString(36)}';
    final candidate = parent / '.$baseName.tmp-$stamp-$suffix-$attempt';
    try {
      final sink = await fileSystem.sink(candidate, mustCreate: true);
      return (candidate, sink);
    } on FileSystemException catch (error) {
      if (error.status != fs.FileSystemException.statusAlreadyExists) rethrow;
    }
  }
  throw StateError('Unable to create a temporary ZIP file');
}
