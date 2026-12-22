part of '../../anfs.dart';

/// Metadata describing a file system entity.
final class FileMetadata {
  /// Creates metadata with the given values.
  const FileMetadata({
    required this.type,
    required this.size,
    this.createdAtMillis,
    this.lastModifiedAtMillis,
    this.lastAccessedMillis,
    this.symlinkTarget,
  });

  /// The type of the entity.
  final fs.FileSystemEntityType type;

  /// The size of the entity in bytes, as reported by the file system.
  ///
  /// `0` for a symbolic link described with `followLinks: false`, because the
  /// underlying file system does not report the link's own size.
  final int size;

  /// Creation time in milliseconds since epoch, or `null` when unavailable.
  ///
  /// Always `null` with the current `fs_shim` backends, which do not expose a
  /// creation time.
  final int? createdAtMillis;

  /// Last modification time in milliseconds since epoch, or `null` when
  /// unavailable.
  ///
  /// `null` for a symbolic link described with `followLinks: false`.
  final int? lastModifiedAtMillis;

  /// Last access time in milliseconds since epoch, or `null` when unavailable.
  ///
  /// Always `null` with the current `fs_shim` backends, which do not expose an
  /// access time.
  final int? lastAccessedMillis;

  /// The target of the symbolic link when this entity is a link, otherwise
  /// `null`.
  final Path? symlinkTarget;

  /// Whether this entity is a regular file.
  bool get isRegularFile => type == fs.FileSystemEntityType.file;

  /// Whether this entity is a directory.
  bool get isDirectory => type == fs.FileSystemEntityType.directory;

  /// Whether this entity is a symbolic link.
  bool get isSymlink => type == fs.FileSystemEntityType.link;

  @override
  bool operator ==(Object other) =>
      other is FileMetadata &&
      other.type == type &&
      other.size == size &&
      other.createdAtMillis == createdAtMillis &&
      other.lastModifiedAtMillis == lastModifiedAtMillis &&
      other.lastAccessedMillis == lastAccessedMillis &&
      other.symlinkTarget == symlinkTarget;

  @override
  int get hashCode => Object.hash(
    type,
    size,
    createdAtMillis,
    lastModifiedAtMillis,
    lastAccessedMillis,
    symlinkTarget,
  );

  @override
  String toString() => 'FileMetadata($type, size: $size)';
}
