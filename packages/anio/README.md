# anio

A pure Dart I/O library with immutable byte strings, a segmented byte buffer,
separate synchronous and asynchronous sources and sinks, buffered reads and
writes, stream adapters, and incremental hashing.

## Features

- **`ByteString`** — immutable byte sequence with value equality, hex, Base64,
  UTF-8 and `Encoding` codecs, searching, slicing, hashing helpers, and
  `Iterable<int>` support.
- **`Buffer`** — mutable byte queue backed by a circular list of pooled 8 KiB
  segments, with zero-copy snapshots, shared-segment copies, and whole-segment
  moves between buffers.
- **Synchronous I/O** — `Source`, `Sink`, `BufferedSource`, `BufferedSink`,
  `RealBufferedSource`, and `RealBufferedSink` complete immediately.
- **Asynchronous I/O** — `AsyncSource`, `AsyncSink`, `AsyncBufferedSource`,
  `AsyncBufferedSink`, `RealAsyncBufferedSource`, and `RealAsyncBufferedSink`
  return `Future` values.
- **Buffered writes** — buffered sinks append to memory and automatically write
  complete 8 KiB segments to the underlying sink. Use `emit`, `emitCompleteSegments`,
  `flush`, or `close` to write any remaining partial segment.
- **String helpers** — `readString`/`writeString` accept an optional
  `Encoding` (UTF-8 by default); `readUtf8Line` and `readUtf8LineStrict` read
  UTF-8 lines; UTF-8 code point helpers remain available.
- **Adapters and wrappers** — `Stream<List<int>>` and `StreamSink<List<int>>`
  adapters, synchronous and asynchronous forwarding/hashing wrappers, and
  blackhole sinks.
- **Hashing** — incremental MD5, SHA-1, SHA-256, SHA-512, and HMAC wrappers for
  synchronous and asynchronous sources and sinks.
- **Prefix selection and bounded reads** — `Options` / `TypedOptions` with
  `select`/`selectTyped`, plus `Source.limit` / `AsyncSource.limit` wrappers.
- **Scope and memory adapters** — `Closeable` / `AsyncCloseable` with `.use()`,
  and `BufferAsyncSource` / `BufferAsyncSink` to connect a `Buffer` to async
  pipelines.
- **Streaming compression** — pure-Dart `GzipSource`/`AsyncGzipSource`,
  `GzipSink`/`AsyncGzipSink`, `InflaterSource`/`AsyncInflaterSource`, and
  `DeflaterSink`/`AsyncDeflaterSink` with zlib or raw DEFLATE framing and
  sync-flush support, running on VM and Web (`dart2js`/`dart2wasm`) without
  `dart:io`. Low-level engine interfaces are in `package:anio/compression.dart`.
- **Streaming encryption** — `CipherSource`/`AsyncCipherSource` and
  `CipherSink`/`AsyncCipherSink` over pluggable `CipherEngine` instances, with
  built-in AES-CTR, AES-CBC-PKCS7, ChaCha20 (RFC 7539), and AES-GCM engines on
  VM and Web via pure-Dart `pointycastle` primitives (no `dart:io`, PointyCastle
  types not exposed in `anio` signatures).
- **Errors** — `IOException` and its subtypes `EOFException` and
  `CipherException` for I/O boundary and cryptographic
  failures. Time limits can be applied at call sites with `Future.timeout`
  and `Stream.timeout`.

## Platform support

The library has no `dart:io` dependency and runs on:

- Dart VM and Flutter native platforms (Windows, Linux, macOS, Android, iOS)
- Web with `dart2js`
- WebAssembly with `dart2wasm`

## Installation

```yaml
dependencies:
  anio: ^3.0.0
```

## Quick start

### Synchronous in-memory I/O

```dart
import 'dart:typed_data';

import 'package:anio/anio.dart';

void main() {
  final buffer = Buffer()
    ..writeString('hello')
    ..writeInt(42)
    ..writeShort(7, endian: Endian.little);

  final text = buffer.readString(byteCount: 5);
  final number = buffer.readInt();
  final short = buffer.readShort(endian: Endian.little);

  final bytes = ByteString.encodeUtf8('anio');
  print(bytes.sha256().hex());
  print(bytes.base64());
  for (final byte in bytes) {
    print(byte);
  }
}
```

Integer read/write methods take an optional `Endian` argument and default to
big-endian (`Endian.big`). All `BufferedSink` write methods return `void` and
append to the buffer synchronously.

### Synchronous sources and sinks

```dart
class MySyncSource implements Source {
  final Buffer _data = Buffer()..writeString('first\nsecond');

  @override
  int read(Buffer sink, int byteCount) => _data.read(sink, byteCount);

  @override
  void close() {}
}

final source = MySyncSource().buffer();
while (true) {
  final line = source.readUtf8Line();
  if (line == null) break;
  print(line);
}
```

`Buffer` implements `BufferedSource` and `BufferedSink` (and therefore
`Source` and `Sink`) with synchronous in-memory operations.

### Asynchronous sources and sinks

```dart
class MyAsyncSource implements AsyncSource {
  final Buffer _data = Buffer()..writeString('first\nsecond');

  @override
  Future<int> read(Buffer sink, int byteCount) async =>
      _data.read(sink, byteCount);

  @override
  Future<void> close() async {}
}

final source = MyAsyncSource().buffer();
while (true) {
  final line = await source.readUtf8Line();
  if (line == null) break;
  print(line);
}
```

`AsyncSource` and `AsyncSink` return `Future` values. `AsyncBufferedSink`
write methods return `Future<void>` and automatically write complete 8 KiB
segments to the underlying sink when the buffer contains them.

### Buffered reads with encodings

```dart
final source = Stream<List<int>>.fromIterable([
  'first line\nsec'.codeUnits,
  'ond line\n'.codeUnits,
]).asSource().buffer();

while (true) {
  final line = await source.readUtf8Line();
  if (line == null) break;
  print(line);
}

// Explicit encoding and strict line limits.
final text = await source.readString(encoding: latin1, byteCount: 10);
final strictLine = await source.readUtf8LineStrict(limit: 80);
```

Omitting `encoding` uses anio's replacement UTF-8 semantics; passing a codec
explicitly (including `Utf8Codec(allowMalformed: false)`) uses that codec's
settings directly. `ByteString.string(codec)` and `ByteString.encodeString`
likewise use the requested codec directly.

### Writing to a stream

```dart
final sink = someStreamSink.asSink().buffer();
await sink.writeString('GET / HTTP/1.1\r\n');
await sink.writeString('Host: example.com\r\n\r\n');
await sink.flush();
await sink.close();
```

Small writes remain buffered until `emit`, `flush`, or `close`. Once the
buffer contains a complete 8 KiB segment, the buffered sink writes complete
segments to the underlying sink automatically. On the asynchronous interface,
the returned `Future<void>` completes after those required writes finish.

`RealAsyncBufferedSource` and `RealAsyncBufferedSink` run overlapping calls one
at a time, in the order they were made. If the delegate sink of a buffered sink
fails without consuming all bytes of a write, the buffered sink restores the
remaining bytes so the write can be retried. Closing a buffered source does not
wait for reads that are still running: they finish with the bytes read so far,
and the buffer is cleared once they complete.

`RealAsyncBufferedSource.source` and `RealAsyncBufferedSink.sink` expose the
underlying delegate for adapters (such as `anfs` file-handle streams). Do not
read from, write to, or close that delegate directly while the buffered wrapper
is active: doing so bypasses buffering, error recovery, and close bookkeeping.

### Time limits

Timeouts are handled by Dart's standard APIs at the call site:

```dart
final data = await source.readByte().timeout(const Duration(seconds: 5));
final stream = source.asStream().timeout(const Duration(seconds: 5));
```

`Future.timeout` does not cancel the underlying operation.

## API overview

| Type | Purpose |
| --- | --- |
| `ByteString` | Immutable byte sequence |
| `Buffer` | Mutable segmented byte queue; implements `BufferedSource` and `BufferedSink` |
| `Source`, `Sink` | Synchronous byte source/sink |
| `BufferedSource`, `BufferedSink` | Synchronous buffered reads and writes |
| `RealBufferedSource`, `RealBufferedSink` | Synchronous buffered implementations |
| `AsyncSource`, `AsyncSink` | Asynchronous byte source/sink |
| `AsyncBufferedSource`, `AsyncBufferedSink` | Asynchronous buffered reads and writes |
| `RealAsyncBufferedSource`, `RealAsyncBufferedSink` | Asynchronous buffered implementations |
| `ForwardingSource`, `ForwardingSink` | Synchronous delegating sources and sinks |
| `AsyncForwardingSource`, `AsyncForwardingSink` | Asynchronous delegating sources and sinks |
| `HashingSource`, `HashingSink` | Synchronous hashing wrappers |
| `AsyncHashingSource`, `AsyncHashingSink` | Asynchronous hashing wrappers |
| `HashFunction` | MD5, SHA-1, SHA-256, SHA-512, and HMAC functions |
| `GzipSource`, `AsyncGzipSource`, `GzipSink`, `AsyncGzipSink` | Single-member GZIP streams |
| `InflaterSource`, `AsyncInflaterSource`, `DeflaterSink`, `AsyncDeflaterSink` | zlib (default) or raw DEFLATE streams |
| `CipherSource`, `AsyncCipherSource`, `CipherSink`, `AsyncCipherSink` | Pluggable streaming cipher wrappers |
| `CipherEngine`, `CipherEngines`, `CipherException` | Streaming cipher engine contract, built-ins, and error |
| `Options`, `TypedOptions<T>` | Immutable option lists for prefix `select` |
| `BufferAsyncSource`, `BufferAsyncSink` | Async adapters backed by a shared `Buffer` |
| `Closeable`, `AsyncCloseable` | Close contracts for `.use()` scopes |
| `CloseGuard` | Mixin with close-state bookkeeping for custom sources, sinks, and adapters |
| `OperationQueue` | Runs asynchronous operations one at a time in schedule order |
| `IOException`, `EOFException` | I/O failure and unexpected end of input |

### Adapters and extensions

- `Stream<List<int>>.asSource()` — pull-based `AsyncSource` with backpressure.
- `StreamSink<List<int>>.asSink()` — `AsyncSink` backed by a stream sink.
- `Source.buffer()` / `Sink.buffer()` — wrap in `BufferedSource` /
  `BufferedSink`; returns the same object when already buffered.
- `AsyncSource.buffer()` / `AsyncSink.buffer()` — wrap in
  `AsyncBufferedSource` / `AsyncBufferedSink`.
- `Source.readAll(Sink)` / `AsyncSource.readAll(AsyncSink)` — stream all bytes
  to a sink.
- `Source.asStream({int chunkSize})` / `AsyncSource.asStream({int chunkSize})`
  — read into a byte stream.
- `blackholeSink()` / `asyncBlackholeSink()` — discard every byte written.

### Prefix selection with `Options`

`Options.of` wraps a list of non-empty, unique `ByteString` prefixes in caller
order. `select` consumes and returns the index of a matching prefix; among all
matching prefixes it picks the **smallest caller-supplied index** (neither the
shortest nor the longest match unless its caller index is smallest).
`TypedOptions.of` pairs original values with encoded prefixes and works with
`selectTyped`.

```dart
final methods = Options.of([
  ByteString.encodeUtf8('POST '),
  ByteString.encodeUtf8('GET '),
]);
final buffer = Buffer()..writeString('GET /index HTTP/1.1\r\n');
if (buffer.select(methods) == 1) {
  print(buffer.readString(byteCount: 6)); // /index
}
```

When nothing matches (`-1` or `null`), no bytes are consumed from the logical
source: bytes read ahead stay in the internal buffer. An empty `Options` list
returns `-1` without reading bytes (it still checks closed state). `TypedOptions`
rejects `null` values so a `null` result unambiguously means a miss. `Buffer`,
`RealBufferedSource`, and
`RealAsyncBufferedSource` implement `select`/`selectTyped` as atomic instance
methods (for `RealAsyncBufferedSource`, inside a single queued operation).
When called through an interface extension on a custom `BufferedSource` or
`AsyncBufferedSource` implementation, selection uses several `request`/`skip`
steps and must not overlap other operations on that source.

### Gzip and Deflate streams

Pure-Dart streaming wrappers run on the VM and on Web (`dart2js`/`dart2wasm`)
without `dart:io`:

- `GzipSink` / `AsyncGzipSink` and `GzipSource` / `AsyncGzipSource` write and
  read single-member RFC 1952 GZIP streams.
- `DeflaterSink` / `AsyncDeflaterSink` and `InflaterSource` /
  `AsyncInflaterSource` default to **zlib** framing (`nowrap: false`, RFC 1950
  2-byte header and Adler-32 trailer). Pass `nowrap: true` for raw DEFLATE
  (RFC 1951). zlib preset dictionaries (`FDICT`) are not supported and throw
  `IOException`. Compression `level` is `0..9` (default `6`).
- Extensions mirror the class names: `Source.gzip()` / `AsyncSource.gzip()`,
  `Sink.gzip({level})`, `Sink.deflate({level, nowrap})` (and `AsyncSink`),
  `Source.inflate({nowrap})` (and `AsyncSource`). Because `Buffer` implements
  both `Source` and `Sink`, calling `.gzip()` directly on a `Buffer` is
  ambiguous — use `GzipSource(buf)` / `GzipSink(buf)` or a `Source`/`Sink`
  typed reference (shown below).

```dart
// Synchronous roundtrip using .use() to guarantee close/flush.
final compressed = Buffer();
GzipSink(compressed).buffer().use((sink) {
  sink.writeString('hello gzip');
});

final input = Buffer()..writeBytes(compressed.readByteArray());
final text = GzipSource(input).buffer().use((s) => s.readString());
```

```dart
// Asynchronous streaming from an AsyncSource (such as an anfs file source).
final compressed = Buffer();
final sink = AsyncGzipSink(compressed.asAsyncSink()).buffer();
await sink.use((b) async {
  await b.writeString('hello async gzip');
});
final text = await AsyncGzipSource(compressed.asAsyncSource())
    .buffer()
    .use((s) => s.readString());
```

Semantics and boundaries:

- **Sync flush** — `flush()` on `DeflaterSink` / `GzipSink` (and async variants)
  emits all currently buffered input using a DEFLATE sync flush and flushes the
  downstream sink, so a streaming consumer can read written bytes immediately
  without closing the compressor. Frequent flushing reduces compression ratio.
- **Close** — `close()` finishes the deflate stream and writes the trailer
  (CRC-32 + ISIZE for GZIP; Adler-32 for zlib) before closing the downstream
  sink. Even if finishing or trailer writing fails, downstream `close()` and
  engine cleanup still run and the first error is rethrown. Close is idempotent
  and integrates with `.use()`.
- **Source `Buffer` consumption and failure state** — compression sinks consume
  source `Buffer` bytes per processed chunk once its compressed output is
  written and complete segments emitted downstream. If a downstream write or
  flush fails, the compressor is already advanced and enters a failed state:
  subsequent `write`/`flush` calls throw `StateError` (do not retry failed writes
  on the same compressor instance). Do not call methods concurrently on the
  same wrapper instance.
- **Verification and errors** — `GzipSource` validates magic and method, and
  verifies `FHCRC` (if flagged) and trailer CRC-32 and ISIZE before returning
  `-1` (reading to `-1` guarantees checksum verification). It is strictly
  **single-member**: trailing bytes after the trailer, including a second
  concatenated GZIP member, throw `IOException`. `InflaterSource` verifies zlib
  Adler-32 before `-1`. Truncated inputs throw `EOFException` (an `IOException`
  subtype); format, header, and checksum mismatches throw `IOException`. After
  any read error (decode/verification failure or upstream I/O error) the source
  enters a failed state and later `read`
  calls throw `StateError`. Early `close()` skips trailer verification and
  closes the upstream source.
- **Framing with trailing bytes** — `InflaterSource` and `AsyncInflaterSource`
  expose `takeRemainingCompressed()` (callable once `read` has returned `-1`;
  performs no I/O and clears its result on first call). If a raw
  `Source`/`AsyncSource` was passed, it returns all already-pulled trailing bytes
  (both engine leftover and unread bytes in its private buffered wrapper) so
  none are lost. If a `BufferedSource`/`AsyncBufferedSource` was passed, only
  engine leftover is returned and the caller's own buffer is left readable.
- **Low-level engines** — `package:anio/compression.dart` exports the pure-Dart
  `InflateEngine`/`DeflateEngine` interfaces, `DartInflateEngine` (with
  `takeRemainingInput()`), `DartDeflateEngine` (with `syncFlush()`), and
  bit/Huffman helpers. These are not re-exported from `package:anio/anio.dart`.

### Streaming encryption with `CipherSource` and `CipherSink`

`CipherSource`/`AsyncCipherSource` and `CipherSink`/`AsyncCipherSink` apply a
pluggable `CipherEngine` to any `Source`/`AsyncSource` or `Sink`/`AsyncSink`.
Convenience extensions are available as `.cipherSource(engine)` and
`.cipherSink(engine)` on `Source`/`AsyncSource` and `Sink`/`AsyncSink` (names are
distinct, so there is no `Buffer` extension ambiguity). Built-in engines come
from `CipherEngines`:

- `aesCtr(key, nonce, forEncryption)` — AES-128/192/256 in standard big-endian
  counter mode (`key` 16/24/32 bytes, `nonce` 16-byte initial counter block used
  first, then incremented big-endian). `finish()` returns no extra bytes.
- `aesCbcPkcs7(key, iv, forEncryption)` — AES-CBC with PKCS#7 padding (`key`
  16/24/32, `iv` 16 bytes). Decryption holds back the final block until
  `finish()` validates padding with a fixed-iteration check.
- `chacha20(key, nonce, forEncryption)` — ChaCha20 per RFC 7539 (20 rounds,
  `key` 32 bytes, `nonce` 12 bytes). The 32-bit block counter starts at **0**.
- `aesGcm(key, nonce, {aad = const [], forEncryption})` — AES-GCM with a fixed
  16-byte authentication tag and optional AAD (`key` 16/24/32, `nonce` non-empty
  — 12 bytes recommended and fastest, other lengths derive `J0` via GHASH).
  Encryption appends the tag in `finish()`; decryption holds tag bytes back and
  verifies before returning the final bytes. Implemented directly over the AES
  block primitive for NIST SP800-38D behavior independent of chunk sizes.

`CipherEngine` can also be implemented by your own class (`update`, `finish`,
`dispose`) and passed to the wrappers. All `CipherEngines` inputs validate byte
values `0..255` and lengths (`ArgumentError` / `RangeError`), and key/nonce/AAD
inputs are copied defensively. PointyCastle types do not appear in `anio`'s
public signatures.

```dart
final key = ByteString.decodeHex('00112233445566778899aabbccddeeff').toByteArray();
final nonce = Uint8List(12); // all-zero 12-byte nonce (demo only)

final encrypted = Buffer();
final encSink =
    CipherSink(encrypted, CipherEngines.aesGcm(key: key, nonce: nonce, forEncryption: true)).buffer();
encSink.use((b) => b.writeString('hello cipher'));

final plain = CipherSource(
  Buffer()..writeBytes(encrypted.readByteArray()),
  CipherEngines.aesGcm(key: key, nonce: nonce, forEncryption: false),
).buffer().use((s) => s.readString());
```

Behavior and **security boundaries**:

- **Authentication before trust (critical)** — stream decryption may emit
  earlier plaintext blocks from `read` **before** `finish()` verifies the final
  AES-GCM tag or PKCS#7 padding. If `read` throws (e.g. `CipherException`), you
  **must discard every plaintext byte already produced by this source**.
  Reading to `-1` guarantees final tag/padding verification passed.
- **Prefer AEAD** — `aesCbcPkcs7` padding validation does not provide message
  authentication (padding-oracle risk); `aesCtr` and `chacha20` are unauthenticated
  stream modes. Never reuse a key/nonce pair for AES-GCM encryption.
- **Sink lifecycle and flush** — `CipherSink.write` consumes source `Buffer`
  bytes per chunk after that chunk's output is written and complete segments
  emitted. `flush()` only flushes already-produced bytes downstream: it does
  **not** emit final padding or tags. `close()` runs `engine.finish()` (emitting
  tag/padding), closes downstream, and disposes the engine; downstream close and
  engine dispose still run if `finish()` fails, with first error propagated.
  Failed writes poison the sink (`StateError` on later `write`/`flush`).
- **Source lifecycle** — `read` consumes the upstream source until EOF and calls
  `finish()` once before returning `-1`. If ciphertext is embedded inside a
  larger stream, bound the source first with `source.limit(ciphertextLength)` so
  framing bytes after it are not consumed. Early `close()` closes upstream and
  disposes the engine without running `finish()` (no tag check on early close).
- **Errors and failure state** — authentication/padding/length failures throw
  `CipherException` (`IOException` subtype, optional `cause`). Any failure
  during `read` or `write` (including upstream/downstream errors) marks that
  wrapper failed and later calls throw `StateError`. Wrappers do not serialize
  overlapping calls: do not call methods concurrently or drive `engine` directly
  while the wrapper is active.
### Bounded sources with `limit`

`source.limit(byteCount, {bool throwIfSourceIsLonger = false})` (also on
`AsyncSource`) returns a `Source`/`AsyncSource` wrapper:

- It returns at most `byteCount` bytes and then reports end of input with `-1`
  without reading past the limit. Reading fewer bytes before underlying EOF
  throws `EOFException` (a subtype of `IOException`).
- With `throwIfSourceIsLonger: true`, reaching the limit probes one extra byte
  into an internal scratch buffer (never into your sink). Clean EOF returns
  `-1`; extra data throws `IOException`, puts the wrapper into a failed state
  (subsequent reads throw `StateError`), and leaves the rest of the delegate
  unread beyond that single probed byte. `.buffer().exhausted()` triggers this
  check once the limit is reached.
- A zero-byte `read` returns `0`; negative sizes throw `RangeError`. Closing
  the wrapper closes the underlying source once.

### Using a `Buffer` with asynchronous pipelines

`Buffer` itself implements only the synchronous `BufferedSource` and
`BufferedSink` interfaces. `BufferAsyncSource` / `BufferAsyncSink` (or
`buffer.asAsyncSource()` / `buffer.asAsyncSink()`) wrap a shared `Buffer` as an
`AsyncSource`/`AsyncSink`, so it can be passed to `AsyncBufferedSource.readAll`
or `AsyncBufferedSink.writeAll`:

```dart
final input = Buffer()..writeString('hello');
final output = Buffer();
final source = input.asAsyncSource();
final sink = output.asAsyncSink();
await source.buffer().readAll(sink);
await sink.close();
await source.close();
print(output.readString()); // hello
```

Closing an adapter closes only the adapter; the shared `Buffer` and its
remaining bytes stay untouched.

### Scoped resources with `use()`

`Source` and `Sink` extend `Closeable` (`void close()`), and `AsyncSource` and
`AsyncSink` extend `AsyncCloseable` (`Future<void> close()`). Custom classes
with matching `close()` signatures can implement either interface.

- `resource.use((r) => ...)` on `Closeable` runs synchronously and returns `R`
  directly (no `Future` wrapper).
- `await resource.use((r) async => ...)` on `AsyncCloseable` awaits both the
  action (`FutureOr<R>`) and `close()`, returning `Future<R>`. In `anfs`,
  `FileHandle` and `ZipFileSystem` also implement `AsyncCloseable`.

In both forms, `use` calls `close()` exactly once at scope exit. If the action
succeeds and `close()` throws, the close error is thrown. If the action throws
and `close()` also throws, the close error is discarded (Dart has no
`addSuppressed`) and the original action error and stack trace are rethrown.
Built-in close methods are idempotent, so closing early inside the action is
harmless, but the resource must not be used after `use` returns.

### Custom sources and sinks

`CloseGuard` provides the close-state bookkeeping used by the built-in
implementations. Mix it into a custom `Source`, `Sink`, `AsyncSource`, or
`AsyncSink`:

```dart
final class MemorySink with CloseGuard implements Sink {
  final Buffer _buffer = Buffer();

  @override
  void write(Buffer source, int byteCount) {
    checkOpen();
    _buffer.write(source, byteCount);
  }

  @override
  void flush() {
    checkOpen();
  }

  @override
  void close() {
    if (!beginClose()) return;
    // Release resources.
  }
}
```

For asynchronous implementations, return `closeOnce(() async { ... })` from
`close()` so repeated calls share one close future. Use `markClosed()` when
closing only changes the object's own state. `isClosed` reports the current
state. `checkOpen`, `beginClose`, `markClosed`, and `closeOnce` are annotated
`@protected`, so the analyzer warns when they are called on an instance from
outside the mixing class.

### Serializing asynchronous operations

`OperationQueue` runs asynchronous operations one at a time in the order they
are scheduled. The library uses it for `RealAsyncBufferedSource` and
`RealAsyncBufferedSink`:

```dart
final queue = OperationQueue();

Future<void> append(String entry) => queue.schedule(() async {
  // At most one append runs at a time.
});

Future<int> count() => queue.schedule(() async => 42);
```

`schedule` returns the result of its operation. An operation that fails
completes its own future with the error; operations scheduled after it still
run.

## Notes and limitations

- This package defines `Sink`, which shadows `dart:core`'s `Sink<T>` when
  `package:anio/anio.dart` is imported without a prefix. Use
  `import 'package:anio/anio.dart' as anio;` or
  `import 'package:anio/anio.dart' hide Sink;` when you also need the core
  `Sink` type.
- On the web (`dart2js`), `int` is limited to the safe integer range
  (±2^53 - 1). `readLong`/`writeLong` remain byte-order correct, but values
  outside that range lose precision on the web. VM and Wasm support the full
  64-bit range.
- `StreamSink` has no `flush()` operation, so `StreamSink.asSink()` implements
  `flush()` as a state check only.
- `HashingSource.hash` and `HashingSink.hash` return the hash of bytes processed
  so far and reset the hash state; they are not idempotent. Hashing sinks hash
  only the bytes their delegate accepts, so retrying a failed write does not
  hash the same bytes twice.
- `ByteString[i]` and `Buffer[i]` return unsigned bytes (`0..255`), matching
  `Iterable<int>` iteration and `toByteArray()`. `readByte()` returns a signed
  byte (`-128..127`).
- `readUtf8Line` and `readUtf8LineStrict` decode UTF-8 only; use `readString`
  for other encodings.
- Read from the raw `AsyncSource` returned by `Stream.asSource()` one call at
  a time. Use `.buffer()` when calls may overlap; the buffered source runs them
  in order.
- `Sink.write` and `AsyncSink.write` implementations consume bytes from the
  source only as they accept them, so a failed write leaves the unaccepted
  bytes in the source.
- File system access and sockets are not part of this release; streaming
  compression is provided by the Gzip/Deflate wrappers above.

## Development

Run from the package directory:

```bash
dart format lib test example
dart analyze --fatal-infos --fatal-warnings
dart test
```

Run the benchmark:

```bash
dart run benchmark/benchmark.dart
```

Cross-platform tests:

```bash
dart test -p chrome -c dart2js
dart test -p chrome -c dart2wasm
dart test -p node -c dart2js
dart test -p node -c dart2wasm
```
