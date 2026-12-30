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
  `listRecursively`, `listOrNull`, `source` / `sink` / `appendingSink`,
  `createDirectory` / `createDirectories`, `atomicMove`, `copy`, `delete` /
  `deleteRecursively`, `canonicalize`, `createSymlink`, `openReadOnly` /
  `openReadWrite`.
- **FileSystem decorators** — `ForwardingFileSystem` forwards all interface
  calls to a delegate through `onPathParameter` / `onPathResult` hooks for
  logging, path mapping, or fault injection.
- **`Path`** — immutable normalized path value with `/`, `resolve`, `parent`,
  `name`, `segments`, `root`, `relativeTo`, and value equality.
- **`FileMetadata`** — entity type, size, modification time, and symlink
  target.
- **`FileHandle`** — random access `read` / `write` / `resize` / `flush` /
  `length` / `close` plus Okio-style streaming `source` / `sink` /
  `appendingSink`, `position` / `reposition`, over anio `Buffer` values, with
  serialized operations and reference-counted deferred closing.
- **anio integration** — `source`, `sink`, and `appendingSink` return
  `AsyncSource` / `AsyncSink`; call `.buffer()` for the full buffered API
  (UTF-8 lines, strings, integers, hashing, `readAll` / `writeAll`, ...). The
  `read` and `write` scope helpers open, buffer, and close files for you.
- **ZIP archives** — `package:anfs/zip.dart` provides file-backed streaming
  `ZipReader` access (`openZipReader` and multi-part `openZipReaderParts`), a
  read-only `ZipFileSystem` (`openZip` / `fs.openZip` and `openZipParts`), safe
  archive replacement (`updateZip`), and validated extraction (`extractZip`,
  `extractZipParts`, and sequential `extractZipStream`) backed by `anzip`.
  Entry contents are streamed and verified; no `dart:io` import is needed.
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
  anfs: ^0.9.0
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

### Listing safely and wrapping a file system

- `await fs.listOrNull(dir)` (an extension on `FileSystem`, so it does not
  require implementers of the `FileSystem` interface to add a method) collects
  `list` into a list sorted by path string, returning `[]` for an empty
  directory and `null` on a `FileSystemException` (missing path, not a
  directory, or unreadable directory). Non-I/O state errors, such as `StateError`
  from a closed `ZipFileSystem`, are propagated rather than turned into `null`.
- `ForwardingFileSystem(delegate)` forwards every `FileSystem` method to
  `delegate`. Subclasses can override `onPathParameter(path, functionName,
  parameterName)` and `onPathResult(path, functionName)` to remap paths, log
  accesses, or inject errors. Result hooks also cover `currentDirectory`,
  `canonicalize`, `createSymlink`, `list`/`listRecursively` elements, and
  `symlinkTarget` in metadata. `ForwardingFileSystem` also has an instance
  `listOrNull` based on its mapped `list`. Calling `forwarding.close()` closes
  `delegate` if it is an `AsyncCloseable` (for example a `ZipFileSystem`),
  otherwise it is a no-op.
- When remapping paths in the hooks, construct mapped `Path` values with a path
  `context` matching `delegate.path` (or the caller's expected context for
  `onPathResult`). `FileHandle` and `ZipFileSystem` implement `AsyncCloseable`,
  so `await handle.use((h) async { ... })` closes them automatically.

### FileHandle streams

`FileHandle` also supports sequential streams with independent positions:

```dart
final handle = await fs.openReadWrite(file);

// Read from offset 0 through a buffered source.
final source = handle.source(fileOffset: 0).buffer();
final first = await source.readByteArray(byteCount: 5);
await source.close();

// Write from offset 0 without truncating, or append at the current end.
final sink = handle.sink(fileOffset: 0).buffer();
await sink.writeString('hello');
final bufferedPosition = handle.position(sink); // 5: includes buffered bytes
await sink.flush();
await handle.reposition(sink, 0);
final position = handle.position(sink); // 0
await sink.close();

final appending = (await handle.appendingSink()).buffer();
await appending.writeString(' world');
await appending.close();
await handle.close();
```

- `source({fileOffset = 0})` reads sequentially to EOF; `sink({fileOffset = 0})`
  writes sequentially without truncating the file (use `resize(0)` to truncate).
  Each stream has its own cursor, and operations are serialized with the
  handle's random-access operations on one queue.
- `appendingSink()` queries `length()` when called and starts writing at that
  captured offset.
- Random `handle.write(position, source, byteCount)` and `sink.write(...)` use
  the same source-buffer rule: remaining length is checked when the queued
  task executes, and bytes are consumed only after the write succeeds. Queued
  writes sharing the same `Buffer` consume it in write call order; random
  `write` still writes at its explicit `position` and never changes stream
  cursors. Do not modify or reuse a source `Buffer` before its write future
  completes. Negative `byteCount`/`position` or closed/read-only handles fail
  without consuming; a zero-byte write completes without scheduling or
  consuming.
- `position(stream)` returns a synchronous snapshot; `reposition(stream, position)`
  is asynchronous and orders the cursor change with accepted operations.
  Both accept raw sources/sinks and direct `.buffer()` wrappers
  (`RealAsyncBufferedSource` / `RealAsyncBufferedSink`), adjusting for buffered
  bytes. Repositioning a buffered source waits for previously accepted wrapper
  operations; repositioning a buffered sink emits its pending bytes first.
  `peek()`, nested/custom wrappers, and streams from another handle are
  rejected. Do not start concurrent operations on a buffered wrapper while
  `reposition` is running.
- Closing a stream does not close the handle. Closing the handle marks it closed
  immediately (new handle operations and new streams fail with `StateError`),
  but already-created streams may continue reading and writing; the underlying
  file is released when the handle and all created streams are closed. With
  open streams, `await handle.close()` only waits for operations already queued
  on the handle and does not wait for streams to close; the last stream's
  `close()` observes the physical close error. On Windows, close every stream
  and the handle before deleting or moving the file.

## ZIP archives

The separate entrypoint `package:anfs/zip.dart` adds ZIP reading, archive
updating, and validated extraction on top of
[`anzip`](https://pub.dev/packages/anzip). It works with any `anfs` backend.
Import both the main library and the ZIP entrypoint:

```dart
import 'package:anfs/anfs.dart';
import 'package:anfs/zip.dart';

Future<void> main() async {
  final fs = FileSystem.system();
  final zipPath = Path.parse('/data/archive.zip', context: fs.path);

  // Stream entries directly from a ZIP file without loading the whole archive.
  final reader = await fs.openZipReader(zipPath);
  final entry = (await reader.findEntry('docs/readme.txt'))!;
  final source = (await reader.openRead(entry)).buffer();
  final text = await source.readString();
  await source.close();
  await reader.close();

  // Or browse/read it as a read-only FileSystem with POSIX paths.
  final zipFs = await fs.openZip(zipPath);
  final path = Path.parse('/docs/readme.txt', context: zipFs.path);
  final metadata = await zipFs.metadata(path);
  print('${metadata.size} bytes: $text');
  await zipFs.close();

  // Multi-disk / split archive (ordered from disk 0, ending with .zip).
  final splitPaths = [
    Path.parse('/data/archive.z01', context: fs.path),
    Path.parse('/data/archive.zip', context: fs.path),
  ];
  final splitReader = await fs.openZipReaderParts(splitPaths);
  await splitReader.close();
  final splitFs = await fs.openZipParts(splitPaths);
  await splitFs.close();
}
```

- `openZipReader` / `fs.openZipReader` streams entries and verifies CRC32 and
  declared size when an entry is read to the end. Encrypted entries can be read
  through the returned reader by passing `password` to `reader.openRead` or
  `reader.readBytes`.
- Pass `password` to `openZip` / `fs.openZip` (or `openZipParts` /
  `fs.openZipParts`) to read ZipCrypto or WinZip AES encrypted entries through
  `source` / `read`. Passwords are UTF-8 encoded; unencrypted entries ignore the
  password. Missing/wrong passwords and failed authentication throw
  `ZipException` when opening a source.
- `openZipReaderParts` / `fs.openZipReaderParts` and `openZipParts` /
  `fs.openZipParts` open ordered multi-part ZIP files for read-only access.
  They own all opened part inputs and close them on close or failure. The
  path list must not be empty and each part must be non-empty.
- `openZip` / `fs.openZip` returns a `ZipFileSystem` implementing
  `FileSystem`; it supports `exists`, `metadata` / `metadataOrNull`, `list` /
  `listRecursively`, `source`, `read`, and `canonicalize`.
- `ZipFileSystem` uses a POSIX path context rooted at `/`. Nested entries
  create implicit parent directories; explicit directory entries keep their
  modification time. Duplicate file entries keep the first entry; conflicting
  file/directory paths throw `ZipException`. Symbolic link entries are exposed
  as regular files.
- Write operations (`sink`, `appendingSink`, `createDirectory(ies)`,
  `atomicMove`, `copy`, `delete(Recursively)`, `createSymlink`, `openReadWrite`)
  throw `FileSystemException` with a read-only message; `openReadOnly` throws
  `UnsupportedError`.
- The file system and reader own their underlying handles. Close all `source`s
  before calling `reader.close()` / `zipFs.close()`. Closing invalidates
  subsequent operations with `StateError`.
- When the host backend supports random access (VM, memory, IndexedDB), reads
  use a `FileHandle` and only the central directory is held in memory. When
  `supportsRandomAccess` is false (for example OPFS), each ZIP part is read into
  memory as a fallback (for multi-part archives this uses memory proportional
  to the whole archive).
- Writing ZIP files uses `ZipWriter` from `anzip` with an `anfs` sink;
  pass `encryption: ZipEncryptionOptions(...)` to individual `addBytes` /
  `addSource` / `addSymlink` calls to encrypt those entries:

```dart
import 'package:anfs/anfs.dart';
import 'package:anzip/anzip.dart';

final sourcePath = Path.parse('/data/source.bin', context: fs.path);
final sink = await fs.sink(zipPath);
final writer = ZipWriter(sink);
final source = await fs.source(sourcePath);
try {
  await writer.addSource('copy.bin', source);
} finally {
  await source.close();
}
await writer.close(); // writes the central directory and closes the sink.
```

For native VM files without `anfs`, `anzip` also provides a VM-only
`package:anzip/io.dart` entrypoint with `openZipReader`,
`openZipReaderParts`, and `openZipRandomAccess`.

### Updating an archive

`updateZip` rewrites an existing ZIP archive through a temporary sibling file
and replaces it with `atomicMove`:

```dart
await updateZip(fs, zipPath, (rewriter) async {
  await rewriter.copyAll(where: (entry) => entry.name != 'old.txt');
  await rewriter.addBytes('new.txt', utf8.encode('new content'));
  await rewriter.addSymlink('link.txt', 'new.txt');
}, comment: 'updated');
```

To update an encrypted archive, pass `sourcePassword` to decrypt copied source
entries and pass `ZipEncryptionOptions` per entry to encrypt output:

```dart
const target = ZipEncryptionOptions(
  password: 'new-password',
  encryption: ZipEncryption.winZipAes256,
);

await updateZip(
  fs,
  zipPath,
  (rewriter) async {
    await rewriter.copyAll(encryption: target);
    await rewriter.addBytes(
      'secret.txt',
      utf8.encode('secret'),
      encryption: target,
    );
    await rewriter.addBytes('public.txt', utf8.encode('public'));
  },
  sourcePassword: 'old-password',
);
```

- `ZipRewriter` streams entries from the source archive and recompresses them;
  copied entries keep comments, modification times, user extra fields (ZIP64
  and AES `0x9901` records are stripped and regenerated), external attributes,
  symlink attributes, and compression methods.
- `sourcePassword` is used only to decrypt encrypted source entries. Whether an
  output entry is encrypted is controlled by the `encryption` argument on
  `copyEntry`, `copyAll`, or the `add*` methods; omitting it writes plaintext.
  Directories are never encrypted.
- `comment` replaces the archive comment; omit it to preserve the original
  comment, or pass an empty string to clear it.
- If opening, building, finalizing, or closing the reader fails, the original
  archive is left untouched, the temporary file is removed best-effort, and
  the original error is rethrown. Reader and sink handles are closed before
  `atomicMove`, which is required on Windows.
- `atomicMove` deletes an existing target before renaming the temporary file;
  a rename failure after the delete is not transactional, and replacing a file
  does not preserve its permissions or other host attributes (existing `anfs`
  behavior). `zipPath` must already name a valid archive. Do not run concurrent
  updates against the same archive path.
- On backends without random access (such as OPFS), the existing fallback
  loads the original archive bytes into memory before rewriting.

### Extracting an archive safely

`extractZip` (or `fs.extractZip`) validates all entry names and conflicts with
`await ZipReader.safeEntryPaths()` before writing anything, then streams entries into
`destinationDirectory`:

```dart
await extractZip(
  fs,
  zipPath,
  Path.parse('/tmp/unpacked', context: fs.path),
  password: 'archive-password', // optional; for ZipCrypto / WinZip AES
  overwrite: false, // default: refuse existing files/symlinks
  allowSymlinks: false, // default: refuse symlink entries up front
  maxTotalUncompressedBytes: 256 * 1024 * 1024, // optional bomb guard
);
```

- Unsafe paths, cross-entry conflicts, or policy rejections throw `ZipException`
  before creating `destinationDirectory` (or writing into an existing one).
- `allowSymlinks: true` requires a backend with `supportsLink` (otherwise
  `UnsupportedError`). Every link target is read and checked up front: valid
  UTF-8, non-empty, no NUL, relative (no leading `/`, `\`, or drive prefix), and
  lexically resolved from the link's parent directory it must stay inside
  `destinationDirectory`. Links are created with relative link text.
- Symbolic links already present on the destination filesystem are never
  followed or written through: a symlink `destinationDirectory` or any symlink
  ancestor inside it is rejected, and replacing an existing symlink (with
  `overwrite: true`) deletes the link itself. Never uses recursive delete to
  clear directories. Ancestors above `destinationDirectory` are trusted from
  the caller.
- Files are streamed to a temporary sibling file first, verified to EOF (CRC32,
  size, and AES HMAC), closed, and then moved over the target with `atomicMove`.
  If an entry fails before replacement, its temporary file is removed and an
  existing target file is left unchanged. `atomicMove` deletes an existing
  target before renaming, so a rename failure after that deletion can lose the
  old target while the temporary file is removed. Extraction of the whole
  archive is **not** transactional: entries completed before a failure remain.
  Do not concurrently modify the destination during extraction.
- `overwrite: false` also allows existing real directories at directory
  entries. Type mismatches (existing directory vs file/link target, or existing
  file/link at a directory target) are rejected even with `overwrite: true`.
- `extractZip` supports single-disk archives. For multi-part archives ordered
  from disk 0 (`.z01`, ..., final `.zip` containing EOCD), call
  `extractZipParts(fs, partPaths, destinationDirectory, ...)` or
  `fs.extractZipParts(partPaths, destinationDirectory, ...)` with the same
  options and preflight guarantees as `extractZip`: `partPaths` must be a
  non-empty list (else `ArgumentError`) of non-empty part files, parts are
  closed automatically on completion, failure, or open/parse error, and entry
  data or local headers may cross parts transparently. Multi-part views can
  also be opened with `openZipParts` / `ZipReader.openParts`. On Windows-style path contexts,
  case-folded path conflicts, `:` characters, reserved device names, and
  trailing dots/spaces are also rejected. `mtime` and Unix permission bits are
  not restored. On backends without random access, the ZIP bytes are buffered
  in memory.

### Extracting a ZIP stream

For non-seekable input such as an HTTP response body, pipe, or any `anio`
`AsyncSource`, `extractZipStream` (or `fs.extractZipStream`) parses local
headers sequentially with `anzip`'s `ZipStreamReader` and extracts directly
into `FileSystem` without requiring random access or a central directory:

```dart
final source = await fs.source(zipPath); // or any AsyncSource / HTTP body
await extractZipStream(
  fs,
  source, // closed by default after extraction or failure (closeInput: true)
  Path.parse('/tmp/unpacked', context: fs.path),
  overwrite: false,
  password: 'archive-password', // optional; for ZipCrypto / WinZip AES
  maxEntries: 1000,
  maxTotalUncompressedBytes: 64 * 1024 * 1024,
);
```

- Entry names are normalized with `anzip`'s `normalizeZipEntryPath`, and
  duplicate non-directory paths, file/directory collisions, and non-directory
  ancestors are rejected against previously seen entries. Windows-style path
  contexts additionally reject case-folded conflicts, `:`, reserved device
  names, and trailing dots/spaces. Existing-target checks, `overwrite`, and
  existing-symlink protection match `extractZip` (symlinks in the destination
  are never followed or written through; type mismatches are always rejected;
  directories are never recursively deleted).
- Files are written to temporary sibling files, read to EOF (verifying CRC32,
  size, data-descriptor sizes, and AES HMAC when applicable), closed, and moved
  over the target with `atomicMove`. A failure before replacement removes the
  temporary file and leaves any existing target unchanged. `atomicMove` deletes
  an existing target before renaming; if the rename fails after that deletion
  (including after an existing symlink was deleted), the old target may be lost
  while the temporary file is removed.
- Streaming extraction is **not transactional and cannot preflight the whole
  archive**: validation happens per entry, so a later unsafe name, conflict,
  limit, or existing-target failure can occur after earlier entries were
  already written. Unsafe/conflicting/over-limit entries are rejected before
  that entry writes its final target (a data-descriptor file may create and
  then remove a temporary sibling before exceeding the budget), and the
  destination root is created lazily after the first accepted entry (or after
  an empty stream). Use `extractZip` or `extractZipParts` when random access
  and zero-write preflight are required.
- Local headers do not contain external attributes or symbolic-link metadata.
  Symlink entries therefore cannot be identified and are extracted as regular
  files containing the link target text; `extractZipStream` never creates
  symbolic links and has no `allowSymlinks` option. Directory entries are
  recognized only when the local-header name ends with `/`; an entry marked as
  a directory only by external attributes is treated as a regular file.
- `maxEntries` is enforced as entries arrive. `maxTotalUncompressedBytes`
  checks declared sizes before writing known-size entries and meters actual
  bytes chunk-by-chunk for data-descriptor entries, aborting as soon as the
  budget is exceeded. Directory entries with payload data (a data descriptor,
  or non-zero declared/compressed size) are read and discarded so they are
  metered and verified too. The limit does not bound compressed input bytes or
  CPU time.
- Only Store and Deflate entries supported by `ZipStreamReader` are accepted.
  Store data descriptors (32-bit/ZIP64, signed or unsigned, non-encrypted or
  ZipCrypto/WinZip AES encrypted) are supported and verified when read to EOF;
  for a leading `0x08074B50` word, size-matching signed interpretation takes
  priority and an unsigned-only matching layout throws `ZipException`.
  Unsupported compression and malformed headers also throw `ZipException`. The central
  directory is not read or validated: a clean EOF or central-directory
  signature ends extraction, an empty source is treated as an empty archive
  (the destination directory is created), and trailing truncation after
  complete entries is not detected.
- When `closeInput` is `true` (default), after argument validation the function
  owns the source and closes it on completion and on all failures, including
  destination preflight failures; a close failure after success is thrown,
  while a close failure after extraction failure does not replace the primary
  error. With `closeInput: false`, the caller must close the source on every
  path. Negative limit arguments throw `ArgumentError` before taking ownership
  of or closing the source.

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
  truncate). Handles from `openReadOnly` reject `write`, `resize`, `sink`, and
  `appendingSink` with a `StateError`. Random access is not available on every
  backend (for example OPFS).
- `FileHandle.close()` is logically immediate but physically deferred while
  streams created by the handle remain open; unclosed streams keep the file
  handle alive (blocking deletion or replacement on Windows). Stream positions
  are independent; `position` is a synchronous snapshot of completed
  operations, and buffered sinks may temporarily report a position before an
  in-flight emit finishes.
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
  touching the target. Parent-directory symbolic links are resolved for these
  guards, so moves through symlink directory aliases are also covered.
- `copy` copies file bytes only (no metadata) and is not atomic: a failure may
  leave the target incomplete. Copying a file onto itself (including via a
  source symlink or symbolic-link directory alias) or onto a symbolic link
  pointing to it is a no-op; hard links and aliases on case-insensitive file
  systems are not detected.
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
- `ZipFileSystem` is read-only; mutating methods throw
  `FileSystemException`, and `openReadOnly` / `openReadWrite` are not
  available. Multi-part readers and views are read-only; `updateZip` and
  `extractZip` only support single-disk archive files, while `extractZipParts`
  supports multi-part input and `extractZipStream` supports sequential
  non-seekable input. `extractZip`/`extractZipParts` refuse symlink entries
  unless `allowSymlinks: true` is passed (and never overwrite directories);
  `extractZipStream` cannot detect symlink entries from local headers and
  writes them as regular files. Encryption writing is not supported, and ZIP
  writing uses `ZipWriter` directly over an `AsyncSink`.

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

The `io_*.dart` suites are marked `@TestOn('vm')` and are skipped on browser
and Node.js platforms. On Node.js with dart2wasm, Dart SDK 3.14 needs a
`globalThis.location` value for `Uri.base`, which `fs_shim`'s in-memory backend
reads through `package:path`; the tests install a minimal `file:` location stub
in `test/src` for that case.
