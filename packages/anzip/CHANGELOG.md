## 3.6.0

- Added read-only decryption for ZipCrypto and WinZip AES (AE-1/AE-2 with AES-128/192/256) Store/Deflate entries through optional `password` on `ZipReader.openRead` and `ZipReader.readBytes`. Passwords are encoded as UTF-8.
- Added AES `0x9901` metadata parsing: for WinZip AES entries `compression` now reports the effective compression method while `compressionMethod` remains `99` and `isEncrypted` remains `true`.
- Added streaming decryption and WinZip AES password-verifier and 10-byte HMAC-SHA1 authentication checks; AE-2 skips CRC32 per specification while AE-1 and ZipCrypto verify CRC32.
- Added `pointycastle: ^4.0.0` for pure Dart AES, PBKDF2-HMAC-SHA1, and HMAC-SHA1 so decryption works on VM and Web without native bindings.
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
