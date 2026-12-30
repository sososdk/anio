part of '../../anzip.dart';

/// Rewrites an existing ZIP archive into an [AsyncSink].
///
/// Entries can be copied from the source [ZipReader], filtered, or replaced by
/// new entries added through the writer methods. Copied entries are streamed
/// and recompressed, preserving names, comments, modification times, extra
/// fields, external attributes, symlink attributes, and compression method.
/// Encrypted source entries are decrypted with [sourcePassword] when copied.
/// Each copied or added entry can be encrypted with its own
/// [ZipEncryptionOptions]; omitting encryption writes plaintext.
///
/// The source reader remains owned by the caller and is not closed by
/// [close]. Entries are read from the reader while the rewrite is in progress,
/// so keep the reader open until [close] completes.
final class ZipRewriter {
  /// Creates a rewriter that reads from [reader] and writes to [sink].
  ///
  /// [sourcePassword] decrypts encrypted entries copied from [reader]. It is
  /// ignored for unencrypted entries. [zip64], [closeSink],
  /// [compressionLevel], and [comment] configure the underlying [ZipWriter].
  /// The archive comment is taken from [comment].
  ZipRewriter(
    ZipReader reader,
    AsyncSink sink, {
    String? sourcePassword,
    bool zip64 = false,
    bool closeSink = true,
    int compressionLevel = 6,
    String? comment,
  }) : _reader = reader,
       // ignore: prefer_initializing_formals
       _sourcePassword = sourcePassword,
       _writer = ZipWriter(
         sink,
         zip64: zip64,
         closeSink: closeSink,
         compressionLevel: compressionLevel,
         comment: comment,
       );

  final ZipReader _reader;
  final String? _sourcePassword;
  final ZipWriter _writer;

  /// Whether this rewriter has been closed.
  bool get isClosed => _writer.isClosed;

  /// Copies [entry] from the source reader into the rewritten archive.
  ///
  /// Directories are copied as directory entries and are never encrypted.
  /// Files and symbolic links are streamed from [ZipReader.openRead] using
  /// [sourcePassword] for encrypted source entries and written with
  /// [ZipWriter.addSource]; the source is closed before this method returns.
  /// The entry's comment, modification time, user extra fields (ZIP64 and AES
  /// `0x9901` records are stripped and regenerated as needed), external
  /// attributes, and compression method are preserved. [name] overrides the
  /// stored name, [compression] overrides the compression method for file and
  /// symlink entries, and [encryption] encrypts this entry when provided.
  ///
  /// Directory entries are written as Store entries. A directory whose stored
  /// name ends with `/` uses [ZipWriter.addDirectory]; a directory identified
  /// only by attributes (name without `/`) is written as an empty Store file
  /// so its name and attributes are preserved. Overriding [name] on a
  /// directory can change how readers classify it.
  ///
  /// Throws [ZipException] for missing/wrong source passwords or unsupported
  /// compression methods, and [ArgumentError] when [entry] belongs to a
  /// different reader.
  Future<void> copyEntry(
    ZipEntry entry, {
    String? name,
    ZipCompression? compression,
    ZipEncryptionOptions? encryption,
  }) async {
    _checkOpen();
    _reader._checkEntryOwner(entry);
    final originalCompression = entry.compression;
    if (originalCompression == null) {
      throw ZipException(
        'Unsupported compression method ${entry.compressionMethod}',
        entryName: entry.name,
        offset: entry.localHeaderOffset,
      );
    }
    final targetName = name ?? entry.name;
    final userExtra = _stripManagedExtra(entry.extra);
    if (entry.isDirectory) {
      if (targetName.endsWith('/')) {
        await _writer.addDirectory(
          targetName,
          lastModified: entry.lastModified,
          comment: entry.comment,
          extra: userExtra,
          externalAttributes: entry.externalAttributes,
        );
      } else {
        await _writer.addBytes(
          targetName,
          const <int>[],
          compression: ZipCompression.store,
          lastModified: entry.lastModified,
          comment: entry.comment,
          extra: userExtra,
          externalAttributes: entry.externalAttributes,
        );
      }
      return;
    }
    final effectiveCompression = compression ?? originalCompression;
    final source = await _reader.openRead(entry, password: _sourcePassword);
    Object? error;
    StackTrace? stackTrace;
    try {
      await _writer.addSource(
        targetName,
        source,
        compression: effectiveCompression,
        lastModified: entry.lastModified,
        comment: entry.comment,
        extra: userExtra,
        externalAttributes: entry.externalAttributes,
        encryption: encryption,
      );
    } catch (caught, caughtStack) {
      error = caught;
      stackTrace = caughtStack;
    }
    try {
      await source.close();
    } catch (caught, caughtStack) {
      if (error == null) {
        error = caught;
        stackTrace = caughtStack;
      }
    }
    if (error != null) {
      Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
    }
  }

  /// Copies entries from the source reader in central-directory order.
  ///
  /// When [where] is provided, only entries for which it returns `true` are
  /// copied. When [encryption] is provided, copied file and symlink entries
  /// are encrypted with it; directories are never encrypted. Duplicate entry
  /// names in the source archive keep the first matching entry and skip later
  /// duplicates.
  Future<void> copyAll({
    bool Function(ZipEntry entry)? where,
    ZipEncryptionOptions? encryption,
  }) async {
    _checkOpen();
    final copiedNames = <String>{};
    for (final entry in await _reader.readEntries()) {
      if (where != null && !where(entry)) continue;
      if (!copiedNames.add(entry.name)) continue;
      await copyEntry(entry, encryption: encryption);
    }
  }

  /// Adds an in-memory file entry to the rewritten archive.
  ///
  /// See [ZipWriter.addBytes] for parameter semantics.
  Future<void> addBytes(
    String name,
    List<int> bytes, {
    ZipCompression compression = ZipCompression.deflate,
    int? compressionLevel,
    DateTime? lastModified,
    String? comment,
    List<int>? extra,
    int? externalAttributes,
    ZipEncryptionOptions? encryption,
  }) => _writer.addBytes(
    name,
    bytes,
    compression: compression,
    compressionLevel: compressionLevel,
    lastModified: lastModified,
    comment: comment,
    extra: extra,
    externalAttributes: externalAttributes,
    encryption: encryption,
  );

  /// Adds a file entry read from [source] to the rewritten archive.
  ///
  /// The writer does not close [source]. See [ZipWriter.addSource] for
  /// parameter semantics.
  Future<void> addSource(
    String name,
    AsyncSource source, {
    ZipCompression compression = ZipCompression.deflate,
    int? compressionLevel,
    DateTime? lastModified,
    String? comment,
    List<int>? extra,
    int? externalAttributes,
    ZipEncryptionOptions? encryption,
  }) => _writer.addSource(
    name,
    source,
    compression: compression,
    compressionLevel: compressionLevel,
    lastModified: lastModified,
    comment: comment,
    extra: extra,
    externalAttributes: externalAttributes,
    encryption: encryption,
  );

  /// Adds an empty directory entry to the rewritten archive.
  ///
  /// See [ZipWriter.addDirectory] for parameter semantics.
  Future<void> addDirectory(
    String name, {
    DateTime? lastModified,
    String? comment,
    List<int>? extra,
    int? externalAttributes,
  }) => _writer.addDirectory(
    name,
    lastModified: lastModified,
    comment: comment,
    extra: extra,
    externalAttributes: externalAttributes,
  );

  /// Adds a symbolic-link entry whose content is the UTF-8 [target].
  ///
  /// See [ZipWriter.addSymlink] for parameter semantics.
  Future<void> addSymlink(
    String name,
    String target, {
    ZipCompression compression = ZipCompression.store,
    int? compressionLevel,
    DateTime? lastModified,
    String? comment,
    List<int>? extra,
    int? externalAttributes,
    ZipEncryptionOptions? encryption,
  }) => _writer.addSymlink(
    name,
    target,
    compression: compression,
    compressionLevel: compressionLevel,
    lastModified: lastModified,
    comment: comment,
    extra: extra,
    externalAttributes: externalAttributes,
    encryption: encryption,
  );

  /// Finalizes the rewritten archive.
  ///
  /// Repeated calls return the same future. This closes the underlying writer
  /// (and its sink when configured), but does not close the source reader.
  Future<void> close() => _writer.close();

  void _checkOpen() {
    if (_writer.isClosed) throw StateError('ZipRewriter is closed');
    if (_reader.isClosed) throw StateError('reader is closed');
  }
}

Uint8List _stripManagedExtra(Uint8List extra) {
  if (extra.isEmpty) return Uint8List(0);
  final output = BytesBuilder(copy: false);
  var offset = 0;
  while (offset < extra.length) {
    if (offset + 4 > extra.length) {
      throw ZipException('Truncated extra field');
    }
    final id = _readUint16(extra, offset);
    final size = _readUint16(extra, offset + 2);
    final end = offset + 4 + size;
    if (end > extra.length) {
      throw ZipException('Extra field exceeds the extra buffer');
    }
    if (id != _zip64ExtraId && id != _zipAesExtraId) {
      output.add(Uint8List.fromList(Uint8List.sublistView(extra, offset, end)));
    }
    offset = end;
  }
  return output.takeBytes();
}
