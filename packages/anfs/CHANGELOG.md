## 0.10.0

- Updated ZIP integration for `anzip` 4.0.0's windowed lazy `ZipReader` API (`readEntries`, `findEntry`, async `safeEntryPaths`); ZIP open helpers now accept `ZipReaderOptions`, and `ZipFileSystem`/extraction load entries asynchronously.
- **Breaking (transitive):** `openZipReader`/`openZip` return the `anzip` 4.0.0 `ZipReader`, whose synchronous `entries`/`entry`/`decodeBytes` API was replaced by `entryCount`, `readEntries`, `findEntry`, `openBytes`, and async `safeEntryPaths`.

## 0.9.0

- Fixed `atomicMove` guards so moves through symbolic-link parent directories cannot bypass same-path and ancestor checks (which could previously delete the target directory or source before a failed rename). Moving a path through a symlink directory alias now operates on the resolved path. Symlink target `..` segments are resolved after preceding symlink components (POSIX semantics), missing or non-directory intermediate components fail instead of being lexically folded, and link loops fail instead of falling back to an unresolved path.
- Improved `copy` same-file detection for source symlinks and symlink-directory aliases, and hardened ZIP random-access range checks against integer overflow.
- Added Okio-style streaming APIs to `FileHandle`: `source({int fileOffset = 0})`, `sink({int fileOffset = 0})`, `appendingSink()`, `position(Object stream)`, and `reposition(Object stream, int position)`. Streams have independent positions and share the handle's serialized operation queue; sinks write without truncating, and `appendingSink` captures the file length at creation.
- `FileHandle` now uses reference-counted deferred closing: `close()` marks the handle closed immediately (new handle operations and streams fail with `StateError`), while existing streams may continue reading and writing and the underlying file is released when the last stream closes. Closing a stream does not close the handle; close errors are observed by the handle when no streams are open or by the last stream closed otherwise.
- `position`/`reposition` support raw streams and direct `.buffer()` wrappers (`RealAsyncBufferedSource` / `RealAsyncBufferedSink`), adjusting for buffered bytes and rejecting `peek()`, nested/custom wrappers, and foreign streams. Requires `anio ^3.1.0` for the buffered delegate getters.
- Unified source-buffer consumption for random `FileHandle.write` and streaming `sink.write`: remaining length is validated inside the queued handle task, bytes are snapshotted and consumed only after a successful write, and queued writes sharing one `Buffer` consume it in write call order. Random `write` keeps its explicit `position`; closed/read-only/negative arguments and zero-byte writes do not consume bytes.
- `extractZipStream` now accepts unsigned Store data descriptors and encrypted ZipCrypto/WinZip AES Store data descriptors (signed or unsigned, including ZIP64) through the updated `anzip ^3.9.0` stream reader, verifying CRC/HMAC and sizes when reading to EOF while preserving existing targets on failure. At a leading `0x08074B50` word, size-matching signed descriptors take priority and unsigned-only size matches throw `ZipException`.
- Added `FileSystem.listOrNull` as an extension method (sorted child paths, or `null` on `FileSystemException` without changing the `FileSystem` interface) and `ForwardingFileSystem` with `onPathParameter`/`onPathResult` hooks for path mapping, logging, and fault injection.
- `FileHandle` and `ZipFileSystem` now implement `AsyncCloseable` from `anio ^3.1.0`, so they can be used with `.use(...)`.

## 0.8.0

- Added `extractZipStream` (top-level and `FileSystem` extension) for safe sequential extraction directly from a non-seekable `AsyncSource` (such as an HTTP response or pipe) using `anzip`'s `ZipStreamReader`. It supports incremental path/conflict validation (including Windows-style name and case-folded checks), per-entry existing-target checks, `overwrite`, `password`, `maxEntries`/`maxTotalUncompressedBytes` (declared sizes before writing and chunk-by-chunk enforcement for data-descriptor entries), temporary-file replacement with CRC/size/authentication verification, existing-symlink protection, and `closeInput` ownership with primary-error preservation. Streaming limitations are documented: extraction is non-transactional and cannot preflight the whole archive or validate the central directory; local headers do not expose symlink metadata, so symlink entries are written as regular files containing the link target text and no symbolic links are created; directories are recognized only by a trailing `/` in the local-header name; and a rename failure after `atomicMove` deletes an existing target can lose that target. Requires `anzip ^3.9.0`.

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
