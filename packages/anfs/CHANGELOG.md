## 0.1.0

- Initial release.
- Added `FileSystem` (`FileSystem.system()`, `FileSystem.of()`, and `FsShimFileSystem`) backed by `fs_shim`, with `exists`, `metadata`/`metadataOrNull`, `list`/`listRecursively`, `source`/`sink`/`appendingSink`, `createDirectory`/`createDirectories`, `atomicMove`, `copy`, `delete`/`deleteRecursively`, `canonicalize`, `createSymlink`, `openReadOnly`, and `openReadWrite`.
- Added `Path`, `FileMetadata`, and `FileHandle` (serialized random access over `anio` `Buffer` values).
- Added `read`/`write` scope helpers and re-exported `FileSystemException`, `OSError`, `FileSystemEntityType`, `Context`, and `Style`.
