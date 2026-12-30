## Unreleased

- Fixed `readUtf8LineStrict` with a `limit` to accept short lines from fresh or live sources without requiring `limit + 1` bytes, and fixed `rangeEquals`/`readUtf8LineStrict` integer-overflow boundaries.
- Fixed malformed UTF-8 code points such as `E2 61` to be replaced immediately instead of being reported as truncated, and made explicit `Utf8Codec` settings honored by string codecs and buffered string methods while keeping omitted-encoding defaults unchanged.
- Fixed raw DEFLATE frame completion when fewer than the maximum Huffman code width remain, avoiding an unnecessary upstream read or stall.
- Failed `CipherSink`/`DeflaterSink`/`GzipSink` close (including failures while writing close-time tail/trailer bytes) no longer re-emits rejected output left in internal buffered sinks; finish-stage format errors still preserve previously accepted buffered output.
- Made `ByteQueue.restore` length accounting consistent after appending, made `BitReader.ensureBits` non-mutating on failure, and avoided quadratic list shifting in `DartDeflateEngine`.
- Made `HashingSource`/`AsyncHashingSource` close idempotently and reject post-close reads, made `CloseGuard.closeOnce` reentrancy-safe, fixed empty-range `indexOfBytes` and empty-`Options` closed checks, and rejected `null` values in `TypedOptions`.

## 3.1.0

- Added `RealAsyncBufferedSource.source` and `RealAsyncBufferedSink.sink` getters exposing the underlying delegate for adapters. Direct use of the delegate while the buffered wrapper is active bypasses buffering and close bookkeeping.
- Added `Options` and `TypedOptions<T>`, plus `select`/`selectTyped` on `BufferedSource` and `AsyncBufferedSource` (and instance methods on `Buffer`, `RealBufferedSource`, and `RealAsyncBufferedSource`). Selection picks the smallest caller-supplied index among matching prefixes, consumes only on a match, and runs atomically for built-in buffered sources.
- Added `Source.limit(byteCount, {throwIfSourceIsLonger = false})` and `AsyncSource.limit` for bounded reading. Added `IOException` as the base class of `EOFException`; `EOFException` constructors and messages are unchanged.
- Added `BufferAsyncSource` and `BufferAsyncSink` (and `Buffer.asAsyncSource()`/`asAsyncSink()`) to adapt a shared `Buffer` to `AsyncSource`/`AsyncSink`. Closing an adapter closes only the adapter, leaving the buffer contents intact.
- Added `Closeable` and `AsyncCloseable` interfaces and `.use(...)` scope methods. `Source`/`Sink` extend `Closeable` and `AsyncSource`/`AsyncSink` extend `AsyncCloseable` (compatible with all existing implementations). `use` always closes the resource and preserves an original callback error if closing also fails.
- Added pure-Dart cross-platform streaming compression/decompression wrappers: `GzipSource`/`AsyncGzipSource`, `GzipSink`/`AsyncGzipSink`, `InflaterSource`/`AsyncInflaterSource`, and `DeflaterSink`/`AsyncDeflaterSink`, plus `gzip`/`inflate`/`deflate` extension methods on `Source`/`AsyncSource` and `Sink`/`AsyncSink`. `DeflaterSink`/`InflaterSource` default to the zlib wrapper (`nowrap: false`) and support raw DEFLATE with `nowrap: true`; `level` is `0..9` (default `6`). Sink `flush()` performs a DEFLATE sync flush. `GzipSource` is strict single-member and verifies CRC32, ISIZE, and optional header checksums before returning `-1`. `InflaterSource.takeRemainingCompressed()` returns already-pulled trailing bytes after completion without I/O.
- Added `package:anio/compression.dart` low-level entrypoint exporting the pure-Dart incremental DEFLATE engines and bit/Huffman primitives (now also used by `anzip`); `DartDeflateEngine` gained `syncFlush()`. These engine symbols are not re-exported from `package:anio/anio.dart`.
- Added streaming cipher sources and sinks: `CipherSource`/`AsyncCipherSource`, `CipherSink`/`AsyncCipherSink`, `cipherSource`/`cipherSink` extensions, and the pluggable `CipherEngine` interface. Added `CipherEngines` factories for AES-CTR (16-byte big-endian counter nonce), AES-CBC-PKCS7 (last-block holdback and constant-time-style padding validation on decryption), ChaCha20 (RFC 7539, 32-byte key, 12-byte nonce, initial block counter `0`), and AES-GCM (16-byte tag, AAD support; implemented directly over the AES block primitive for NIST SP800-38D chunk-size invariance). Added `CipherException` (an `IOException` subtype with optional `cause`). Added direct dependency `pointycastle: ^4.0.0` for pure-Dart cross-platform AES block, CBC, SIC, and ChaCha20 primitives (public `anio` API does not expose PointyCastle types).

## 3.0.0

- Initial release of the rewritten `anio` package.
- Added immutable `ByteString` values with hex, Base64, UTF-8, and string codecs; implements `Iterable<int>`.
- Added segment-based `Buffer` with pooled 8 KiB segments, zero-copy snapshots, shared-segment copies, and whole-segment moves.
- Split I/O into synchronous and asynchronous interfaces:
  - Synchronous: `Source`, `Sink`, `BufferedSource`, `BufferedSink`, `RealBufferedSource`, `RealBufferedSink`.
  - Asynchronous: `AsyncSource`, `AsyncSink`, `AsyncBufferedSource`, `AsyncBufferedSink`, `RealAsyncBufferedSource`, `RealAsyncBufferedSink`.
- `Buffer` implements `BufferedSource` and `BufferedSink` (and transitively `Source`/`Sink`) with synchronous in-memory operations. `Buffer.length` and `ByteString.length` report the number of bytes, matching `List.length`.
- Buffered sinks automatically write complete 8 KiB segments to the underlying sink; partial segments remain buffered until `emit`, `emitCompleteSegments`, `flush`, or `close`.
- Added `readString`/`writeString` with optional `Encoding` (UTF-8 by default), `readUtf8Line`/`readUtf8LineStrict` for UTF-8 lines with optional `limit`, and retained UTF-8 code point helpers.
- Integer read/write methods accept an optional `Endian` argument (big-endian by default) and use signed byte semantics.
- Added `Stream<List<int>>` and `StreamSink<List<int>>` adapters, synchronous and asynchronous forwarding/hashing wrappers, and `blackholeSink()` / `asyncBlackholeSink()`.
- Added the `CloseGuard` mixin with `isClosed`, `checkOpen`, `beginClose`, `markClosed`, and `closeOnce` for sharing close-state bookkeeping in custom sources, sinks, and adapters; the state-changing helpers are annotated `@protected`.
- Added `OperationQueue`, whose `schedule` method runs asynchronous operations one at a time in the order they are scheduled and completes with each operation's result.
- Added incremental MD5, SHA-1, SHA-256, SHA-512, and HMAC hashing, plus convenience hash helpers on `ByteString` and `Buffer`.
- Added `readFully`/`readFullyInto`, `ByteString.copyInto`, constant-time equality, lenient Base64/hex decoding, and debug `toString` formatting.
- `rangeEquals` returns `false` for out-of-range arguments on `ByteString`, `Buffer`, and buffered sources, including empty ranges that start past the end.
- `RealAsyncBufferedSource` and `RealAsyncBufferedSink` serialize overlapping calls; closing a buffered source does not wait for reads in progress.
- `Sink.write` and `AsyncSink.write` leave every byte they do not accept in the source, so buffered sinks can retry failed writes.
- Hashing sinks hash only bytes accepted by their delegate sink, so retrying a failed write produces the correct digest.
- `ByteString[i]` and `Buffer[i]` return unsigned bytes (`0..255`) consistent with `Iterable<int>`; `readByte()` keeps signed byte semantics.
- `OperationQueue.schedule` supports reentrant scheduling: operations scheduled from inside a running operation wait for it to finish.
- `rangeEquals` with an empty range on buffered sources checks the offset against the source instead of only the buffered bytes.
- Closing a buffered source keeps the buffer intact for in-flight reads and clears it once they finish.
- Added buffered substring and byte-array helpers, `readAll`/`writeAll`/`writeFrom` segment batching, and `peek` support.
- Time limits are handled with Dart's standard `Future.timeout` and `Stream.timeout` APIs; `EOFException` is provided for unexpected end of input.
