## 0.7.0

- Added `extractZip` (top-level and `FileSystem` extension) for safe, streaming extraction through `FileSystem`, plus `extractZipParts` for ordered multi-part archives: upfront path/conflict validation via `ZipReader.safeEntryPaths()`, symlink policy and link-target containment checks (`allowSymlinks`), `overwrite` control, Windows-specific name/case checks, optional `maxEntries`/`maxTotalUncompressedBytes` limits, and temporary-file replacement so failed entries do not corrupt existing files. Requires `anzip ^3.8.0`.

## 0.6.0

- Added optional `sourcePassword` to `updateZip` to decrypt encrypted source entries copied by the build callback. Per-entry output encryption is controlled by passing `ZipEncryptionOptions` to `ZipRewriter.copyEntry`, `copyAll`, or the `add*` methods inside the callback; omitting it writes plaintext.
- Re-exported `ZipCompression`, `ZipEncryption`, and `ZipEncryptionOptions` from `package:anfs/zip.dart`.
- Requires `anzip ^3.7.0`; added encrypted `updateZip` coverage for re-encryption, removing encryption, mixed per-entry output, and failure cleanup.

## 0.5.0

- Added optional `password` to `openZip`, `fs.openZip`, `openZipParts`, and `fs.openZipParts` for reading ZipCrypto and WinZip AES encrypted entries through `ZipFileSystem.source` and `read`.
- Requires `anzip ^3.6.0`; unencrypted entries ignore `password`. Wrong/missing passwords and failed authentication throw `ZipException` on source opening.
- Added memory, multi-part, and real-file encryption tests.

## 0.4.0

- Added `openZipReaderParts`, `openZipParts`, and corresponding `FileSystem` extensions to `package:anfs/zip.dart` for read-only multi-part ZIP archives.
- Reuses `ZipReader.openParts` from `anzip ^3.5.0`, per-part random access or memory fallback, and closes all opened inputs on failure or close. `updateZip` remains single-file only.
- Added cross-platform memory/non-random-access tests and VM real-file multi-part tests.

## 0.3.0

- Added `updateZip` in `package:anfs/zip.dart` to rewrite a ZIP archive through a temporary sibling file and replace it with `atomicMove`, cleaning up on failure.
- Requires `anzip ^3.3.0` for `ZipRewriter`; exported `ZipRewriter` from `package:anfs/zip.dart`.
- Added cross-platform `zip_update_test.dart` and VM real-file update coverage in `io_zip_test.dart`.

## 0.2.0

- Added `package:anfs/zip.dart` with file-backed `openZipReader` and read-only `ZipFileSystem` / `openZip`, built on `anzip ^3.0.0`.
- Added POSIX directory synthesis, metadata/listing, streaming entry sources, read-only errors, random-access `FileHandle` adaptation, and non-random-access byte fallback for ZIP archives.
- Added `zip_file_system_test.dart` and VM-only `io_zip_test.dart`.

## 0.1.0

- Initial release.
- Added `FileSystem` (`FileSystem.system()`, `FileSystem.of()`, and `FsShimFileSystem`) backed by `fs_shim`, with `exists`, `metadata`/`metadataOrNull`, `list`/`listRecursively`, `source`/`sink`/`appendingSink`, `createDirectory`/`createDirectories`, `atomicMove`, `copy`, `delete`/`deleteRecursively`, `canonicalize`, `createSymlink`, `openReadOnly`, and `openReadWrite`.
- Added `Path`, `FileMetadata`, and `FileHandle` (serialized random access over `anio` `Buffer` values).
- Added `read`/`write` scope helpers and re-exported `FileSystemException`, `OSError`, `FileSystemEntityType`, `Context`, and `Style`.
