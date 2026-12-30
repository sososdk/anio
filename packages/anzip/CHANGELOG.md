## 4.0.0

- **Breaking:** `ZipReader.open`/`openParts` now read only the end-of-central-directory records up front and load central-directory entries on demand through bounded windows. The synchronous `entries` and `entry(name)` API and synchronous `decodeBytes` were replaced by `entryCount`, `readEntries({startIndex, count})`, `findEntry(name)`, async `safeEntryPaths()`, and async `openBytes(bytes)`.
- Added `ZipReaderOptions` (`readChunkSize`, `centralDirectoryWindowSize`, `centralDirectoryCacheWindows`, `wholeEntryReadThreshold`), `ZipEntryReadOptions` (`chunkSize`, `mode`, `wholeEntryReadThreshold`), and `ZipEntryReadMode` (`auto`, `chunked`, `whole`), plus `openReadByName`/`readBytesByName` convenience methods.
- Opening a no-comment archive now reads only the final 22 bytes instead of up to 64 KiB; archives with comments expand the EOCD search window on demand.
- `readBytes` defaults to automatic whole-entry reads for small compressed entries; `openRead` stays chunked by default and supports explicit `whole` mode. CRC, size, and WinZip AES authentication checks still run for whole-entry reads.
- Added byte-range efficiency tests covering EOCD tail reads, central-directory windows, window-spanning records, configurable chunks, whole-entry reads, and option validation.
- Made `ZipRandomAccess` range checks robust against integer overflow on `offset + length`.
- Released inflater and decryptor resources immediately when closing an entry with known local-header sizes (remaining stream bytes are still skipped without verification when advancing to the next entry).

## 3.9.0

- `ZipStreamReader` now streams Store entries with data descriptors (32-bit and ZIP64, signed `PK\x07\x08` or unsigned): non-encrypted Store descriptors verify CRC32 and sizes, and ZipCrypto / WinZip AES (AE-1/AE-2, AES-128/192/256) Store descriptors verify AES HMAC tags where present plus CRC32 for ZipCrypto/AE-1 and descriptor sizes (AE-2 uses HMAC per spec). Skipping such entries is supported without CRC/HMAC verification. When the first descriptor word equals `0x08074B50`, size-matching signed interpretations take priority; otherwise a size-matching unsigned layout throws `ZipException` for the unsigned CRC/signature collision (if both size layouts match it is read/skipped as signed).

- Added `ZipStreamReader.fromParts(List<AsyncSource> parts, {bool closeInput = true, String? password})` for sequential streaming over multiple ordered part sources (byte-split or multi-volume output) as one continuous stream: local headers, data, and descriptors can cross part boundaries, optional leading `PK\x07\x08` spanning markers are skipped once, empty parts are skipped, and `closeInput` closes or leaves open all parts per the existing reader contract.

- Added 7-Zip 26.06 interop fixture coverage for streamed signed data-descriptor archives (`7zz a -tzip -an -so -mm=Deflate`): `ZipStreamReader` reads the archive sequentially and `ZipStreamReader.fromParts` reads it as split byte parts, including cuts inside descriptors.
- Pure-Dart incremental DEFLATE engine files now live in `anio` and are imported from `package:anio/compression.dart` (now requires `anio: ^3.1.0` for `package:anio/compression.dart`); VM `RawZLibFilter` codec selection, public APIs, and ZIP compression behavior are unchanged.

## 3.8.0

- Added multi-volume/split ZIP writing to `ZipWriter` via `partSize`, `openPartSink`, and optional `spanningMarker`, supporting all entry types, descriptors, ZIP64 end records, and per-entry encryption. Local headers, central directory records, and end records stay within one part while data payloads may cross parts; `closeSink` controls part sink closing.
- Added `normalizeZipEntryPath(String)` for validating and normalizing safe relative entry paths (rejecting NUL, absolute/UNC/drive paths, any `..` segment, and empty results) and `ZipReader.safeEntryPaths()` for detecting duplicate non-directory, file/directory, and non-directory ancestor conflicts.
- Added internal format encoder unit tests and a 65,536-entry multi-part writer/reader roundtrip covering ZIP64 disk-number and local-header-offset sentinel encoding and extra-length boundaries without changing public API.

## 3.7.0

- Added per-entry encryption writing for ZipCrypto and WinZip AES (AE-2, AES-128/192/256) through `ZipEncryption`, `ZipEncryptionOptions`, `ZipWriter` (`addBytes`/`addSource`/`addSymlink`), and `ZipEntryData`/`ZipEncoder`. Directories remain unencrypted.
- Added `ZipRewriter` support for decrypting encrypted source entries with `sourcePassword` and encrypting copied or newly added entries per call via `encryption`; managed ZIP64 and AES `0x9901` extras are stripped and regenerated. Added `sourcePassword` to `anfs.updateZip`.
- Added `ZipStreamReader` decryption for ZipCrypto and WinZip AES (AE-1/AE-2, Store/Deflate, including encrypted Deflate data descriptors) with `password` and `ZipStreamEntry.isEncrypted`. Missing passwords, malformed encryption metadata, and passwords that fail the early check byte/verifier fail in `nextEntry`; because those checks are short, wrong passwords can fail later during decompression, CRC32, or HMAC verification. AES HMAC tags are verified at the end of the stream, AE-1/ZipCrypto verify CRC32, and AE-2 skips CRC32. Store entries with data descriptors remain unsupported.
- Added writer/rewriter/stream encryption tests, empty and UTF-8 password coverage, ZIP64 encrypted writing, and mixed plaintext/encrypted archive coverage. Writing uses `Random.secure()` for salts and encryption headers.

## 3.6.0

- Added read-only decryption for ZipCrypto and WinZip AES (AE-1/AE-2 with AES-128/192/256) Store/Deflate entries through optional `password` on `ZipReader.openRead` and `ZipReader.readBytes`. Passwords are encoded as UTF-8.
- Added AES `0x9901` metadata parsing: for WinZip AES entries `compression` now reports the effective compression method while `compressionMethod` remains `99` and `isEncrypted` remains `true`.
- Added streaming decryption and WinZip AES password-verifier and 10-byte HMAC-SHA1 authentication checks; AE-2 skips CRC32 per specification while AE-1 and ZipCrypto verify CRC32.
- Added `pointycastle: ^4.0.0` for pure Dart AES, PBKDF2-HMAC-SHA1, and HMAC-SHA1 so decryption works on VM and Web without native bindings.
- Added fixtures generated by 7-Zip 26.06 plus coverage for surrounding extra fields, UTF-8 passwords and names, ZIP64 encrypted entries, multi-disk splits inside encryption headers/salts/verifiers/tags, malformed or duplicate AES extras, truncated encrypted data, and verifier-collision HMAC failures.
- Encrypted entries remain unsupported in `ZipRewriter` and `ZipStreamReader`; encryption writing is not supported. Added external-tool-verified fixtures, multi-part encryption tests, and anfs integration tests.

## 3.5.0

- Added `ZipReader.openParts(List<ZipRandomAccess> parts)` for read-only access to ordered multi-disk/split ZIP parts (each part must be non-empty), including cross-part entry data and central directories, central-directory ZIP64 disk-number fields, ZIP64 EOCD/locator disk offsets, and optional first-part spanning signatures.
- `ZipReader.open` and `ZipReader.decodeBytes` continue to reject multi-disk archives; `openParts` maps entry local-header offsets into the concatenated logical byte stream and closes all parts on close or failure.
- Added VM-only `openZipReaderParts(List<String> paths)` to `package:anzip/io.dart` with handle cleanup when opening or parsing fails.
- Added multi-disk ZIP64 entry/EOCD validation and cross-platform split fixture, ZIP64, marker, ownership, rewriter, and real-file tests.

## 3.4.0

- Added `ZipStreamReader` and `ZipStreamEntry` for sequential parsing of ZIP data from a non-seekable `AsyncSource`, without requiring a central directory.
- Streamed entries decompress incrementally and verify CRC32 and sizes; Deflate entries support optional data descriptors (with and without the optional signature), including ZIP64 descriptors.
- Store entries with data descriptors, encrypted entries, and unsupported compression methods are rejected with `ZipException`.
- Added remaining-input extraction to the pure Dart inflater so descriptor entries can locate the bytes after the DEFLATE stream; descriptor parsing always uses the pure Dart inflater.
- Added cross-platform `zip_stream_reader_test.dart`, internal inflater remaining-input tests, and Python `zipfile` sequential interop coverage.

## 3.3.0

- Added `ZipRewriter` for streaming archive rewrites: `copyAll` / `copyEntry` copy entries while preserving comments, modification times, extra fields, external attributes, symlink attributes, and compression methods, and `addBytes` / `addSource` / `addDirectory` / `addSymlink` add new entries (duplicate names throw `ArgumentError`).
- Copied entries are decompressed and recompressed in chunks; old central-directory ZIP64 extra records are stripped and regenerated as needed, and duplicate source names keep the first matching entry.
- Added `ZipReader` ownership validation helper and reader-closed checks for rewriters.
- Added `zip_rewriter_test.dart` covering metadata preservation, overrides, ZIP64 stripping, duplicates, encryption/unsupported compression rejection, failure propagation, and close semantics.

## 3.2.0

- Added dynamic Huffman block encoding to the pure Dart DEFLATE compressor, choosing the smallest of stored, fixed, and dynamic blocks per block.
- Added a lookup-table fast path to pure Dart Huffman decoding while preserving streaming and error semantics.
- Added optional `extra` and `externalAttributes` parameters to `ZipWriter.addBytes`, `addSource`, and `addDirectory`, plus `ZipEntryData` external attributes.
- Added symbolic-link writing through `ZipWriter.addSymlink` and `ZipEntryData.symlink`, using Store compression and Unix symlink attributes by default.
- Added tests for dynamic blocks, length-limited Huffman code generation, long-code decoding, extra/attribute roundtrips, symlink writing, and argument validation.

## 3.1.0

- Added the VM-only `package:anzip/io.dart` entrypoint with `openZipRandomAccess` and `openZipReader` for reading ZIP archives from native files via `dart:io` `RandomAccessFile`.
- Added `io_test.dart` covering random-access reads, concurrent reads, truncation, closing, ZIP64, and parse-failure cleanup.

## 3.0.0

- Initial release.
- Added `ZipReader` with `open(ZipRandomAccess)` and `decodeBytes`, streaming entry reads through `ZipEntrySource`, and full-entry CRC32 and size verification.
- Added `ZipWriter` for streaming writes over `anio` `AsyncSink` and `ZipEncoder` for synchronous in-memory encoding.
- Added `ZipEntry`, `ZipEntryData`, `ZipCompression`, `ZipRandomAccess`, and `ZipException`.
- Supports Store and Deflate compression, ZIP64 archives, UTF-8 and CP437 entry names, data descriptors, comments, and extra fields.
- Uses pure Dart Inflate/Deflate on the web and `dart:io` `RawZLibFilter` acceleration on the VM.
