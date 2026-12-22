# anfs

A cross-platform asynchronous file system for Dart built on
[`fs_shim`](https://pub.dev/packages/fs_shim), providing an Okio-style
`FileSystem`, `Path`, `FileMetadata`, and `FileHandle` API integrated with
[`anio`](https://pub.dev/packages/anio) asynchronous sources and sinks.

## Features

- **`FileSystem`** — `FileSystem.system()` (the default fs_shim file system),
  `FileSystem.of(fsShimFileSystem)` (memory, browser, OPFS, sandboxed, or
  custom), and the `FsShimFileSystem` implementation.
- **File operations** — `exists`, `metadata` / `metadataOrNull`, `list` /
  `listRecursively`, `source` / `sink` / `appendingSink`,
  `createDirectory` / `createDirectories`, `atomicMove`, `copy`, `delete` /
  `deleteRecursively`, `canonicalize`, `createSymlink`, `openReadOnly` /
  `openReadWrite`.
- **`Path`** — immutable normalized path value with `/`, `resolve`, `parent`,
  `name`, `segments`, `root`, `relativeTo`, and value equality.
- **`FileMetadata`** — entity type, size, modification time, and symlink
  target.
- **`FileHandle`** — random access `read` / `write` / `resize` / `flush` /
  `length` / `close` over anio `Buffer` values, with serialized operations.
- **anio integration** — `source`, `sink`, and `appendingSink` return
  `AsyncSource` / `AsyncSink`; call `.buffer()` for the full buffered API
  (UTF-8 lines, strings, integers, hashing, `readAll` / `writeAll`, ...). The
  `read` and `write` scope helpers open, buffer, and close files for you.
- **All platforms** — the same code runs on the Dart VM, Flutter, the browser
  (IndexedDB or OPFS through fs_shim), and in-memory test file systems. The
  library never imports `dart:io`.

## Platform support

`anfs` is a pure Dart package (SDK `^3.12.0`, required by `fs_shim`). File
system backends come from `fs_shim`:

| Backend | Import | Links | Random access |
| --- | --- | --- | --- |
| `FileSystem.system()` / `FileSystem.of(fileSystemIo)` | `package:fs_shim/fs_shim.dart` | yes (no file links on Windows) | yes |
| `FileSystem.of(newFileSystemMemory())` | `package:fs_shim/fs_memory.dart` | yes | yes |
| `FileSystem.of(fileSystemWeb)` (IndexedDB) | `package:fs_shim/fs_browser.dart` | yes | yes |
| `FileSystem.of(fileSystemOpfsWeb)` (OPFS) | `package:fs_shim/fs_opfs_web.dart` | no | no |

Check `supportsLink`, `supportsFileLink`, and `supportsRandomAccess` at
runtime when a capability is optional.

## Installation

```yaml
dependencies:
  anfs: ^0.1.0
```

## Quick start

```dart
import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:fs_shim/fs_memory.dart' show newFileSystemMemory;

Future<void> main() async {
  // Use FileSystem.system() for the native (or browser default) file system.
  final fs = FileSystem.of(newFileSystemMemory());
  final file = Path.parse('/hello.txt', context: fs.path);

  await fs.write(file, (sink) async {
    await sink.writeString('Hello, anfs!\n');
  });

  final line = await fs.read(file, (source) => source.readUtf8Line());
  print(line); // Hello, anfs!

  final metadata = await fs.metadata(file);
  print('${metadata.size} bytes');

  final handle = await fs.openReadWrite(file);
  await handle.write(0, Buffer()..writeString('hello'), 5);
  await handle.flush();
  await handle.close();
}
```

## Reading and writing

`source`, `sink`, and `appendingSink` return anio's `AsyncSource` and
`AsyncSink`. Wrap them with `.buffer()` for the full buffered API:

```dart
// Read lines.
final source = (await fs.source(file)).buffer();
try {
  while (true) {
    final line = await source.readUtf8Line();
    if (line == null) break;
  }
} finally {
  await source.close();
}

// Or use the scope helper, which closes the source for you.
final bytes = await fs.read(file, (source) => source.readByteString());

// Write through a buffered sink; close emits the remaining bytes.
final sink = (await fs.sink(file)).buffer();
await sink.writeString('line 1\n');
await sink.writeString('line 2\n');
await sink.close();

// Append to an existing file.
final appender = (await fs.appendingSink(file)).buffer();
await appender.writeString('line 3\n');
await appender.close();

// Hash a file by layering anio hashing over a file source.
final digest = AsyncHashingSource.sha256(await fs.source(file));
await digest.readAll(asyncBlackholeSink());
await digest.close();
print(digest.hash.hex());
```

`write` creates or truncates the file; `appendingSink` keeps existing content.
Neither creates missing parent directories: call `createDirectories` first.

## Metadata and listing

```dart
final metadata = await fs.metadataOrNull(file);
if (metadata != null) {
  print('${metadata.type} ${metadata.size}');
}

final children = await fs.list(dir).toList();
for (final path in await fs.listRecursively(dir).toList()) {
  print(path);
}
```

## Paths

A `Path` is bound to a path context. Use `fs.path` (or `Path.parse(...,
context: fs.path)`) so separators, roots, and case rules match the file
system:

```dart
final fs = FileSystem.of(newFileSystemMemory()); // posix paths
final dir = Path.parse('/data', context: fs.path);
final file = dir / 'notes.txt';
final parent = file.parent; // /data
final relative = file.relativeTo(dir); // notes.txt
```

## Errors

Delegated failures and `anfs` checks (missing file or parent directory, already
exists, not a file, not a directory, `mustCreate` / `mustExist`, invalid move
target) throw fs_shim's `FileSystemException`, which is re-exported by
`package:anfs/anfs.dart`. Unsupported capabilities throw `UnsupportedError`;
invalid arguments throw `ArgumentError` / `RangeError`; using a closed source,
sink, or handle, or writing through a read-only handle, throws `StateError`.

## Notes and limitations

- `fs_shim` is asynchronous only, so `anfs` has no synchronous file API.
- `FileSystem.system()` uses fs_shim's default file system: the native file
  system on the Dart VM and Flutter, and IndexedDB in the browser. In
  environments without IndexedDB (such as Node.js), or to use memory or OPFS
  storage, wrap a backend explicitly with `FileSystem.of(...)`.
- `flush()` forwards to the underlying `FileStreamSink`. On some backends
  (in-memory or single-record IndexedDB storage) written data becomes visible
  when the sink is closed, not on `flush()`.
- `openReadWrite` opens the file without truncating it (use `resize(0)` to
  truncate). Handles from `openReadOnly` reject `write` and `resize` with a
  `StateError`. Random access is not available on every backend (for example
  OPFS).
- `source` reads are pull-based through a random access handle when the
  backend supports random access. Backends without random access fall back to
  the fs_shim read stream, which may buffer ahead.
- `metadata` with `followLinks: false` on a symbolic link reports the link
  itself: `isSymlink` is true, `symlinkTarget` is set, `size` is 0, and the
  time fields are `null`.
- `canonicalize` returns an absolute, normalized path. It does not resolve
  symbolic links and does not require the path to exist.
- `atomicMove` deletes an existing target before renaming the source. The two
  steps are not atomic together, moves across volumes fail, and moving a path
  into its own ancestor or into itself throws a `FileSystemException` without
  touching the target.
- `copy` copies file bytes only (no metadata) and is not atomic: a failure may
  leave the target incomplete. Copying a file onto itself or onto a symbolic
  link pointing to it is a no-op; hard links and aliases on case-insensitive
  file systems are not detected.
- `mustCreate` and `mustExist` are check-then-open checks, not atomic.
  `sink` and `appendingSink` verify that the parent directory exists before
  opening the file.
- `Path.relativeTo` resolves relative paths against the path context's current
  directory.
- `createdAtMillis` and `lastAccessedMillis` are always `null` because
  fs_shim only exposes modification times.
- `write` scope helpers close the sink even when the action throws, so already
  buffered bytes may still be written to the file.
- Symbolic links are not supported on every backend or platform (no links on
  OPFS, no file links on Windows).

## Development

Run from the package directory:

```bash
dart format lib test example
dart analyze --fatal-infos --fatal-warnings
dart test
```

Cross-platform tests (memory file system):

```bash
dart test -p node -c dart2js
dart test -p node -c dart2wasm
dart test -p chrome -c dart2js
dart test -p chrome -c dart2wasm
```

The `io_file_system_test.dart` suite is marked `@TestOn('vm')` and is skipped
on browser and Node.js platforms. On Node.js with dart2wasm, Dart SDK 3.14
needs a `globalThis.location` value for `Uri.base`, which `fs_shim`'s in-memory
backend reads through `package:path`; the tests install a minimal `file:`
location stub in `test/src` for that case.
