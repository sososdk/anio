## 3.0.0

- Initial release.
- Added `ZipReader` with `open(ZipRandomAccess)` and `decodeBytes`, streaming entry reads through `ZipEntrySource`, and full-entry CRC32 and size verification.
- Added `ZipWriter` for streaming writes over `anio` `AsyncSink` and `ZipEncoder` for synchronous in-memory encoding.
- Added `ZipEntry`, `ZipEntryData`, `ZipCompression`, `ZipRandomAccess`, and `ZipException`.
- Supports Store and Deflate compression, ZIP64 archives, UTF-8 and CP437 entry names, data descriptors, comments, and extra fields.
- Uses pure Dart Inflate/Deflate on the web and `dart:io` `RawZLibFilter` acceleration on the VM.
