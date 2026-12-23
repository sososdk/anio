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
