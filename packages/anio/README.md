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
- **Errors** — `EOFException` for unexpected end of input. Time limits can be
  applied at call sites with `Future.timeout` and `Stream.timeout`.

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
| `CloseGuard` | Mixin with close-state bookkeeping for custom sources, sinks, and adapters |
| `OperationQueue` | Runs asynchronous operations one at a time in schedule order |
| `EOFException` | Unexpected end of input |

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
- File system access, sockets, and compression are not part of this release.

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
