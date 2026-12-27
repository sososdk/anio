# disk_cache

An OkHttp-style asynchronous disk LRU cache for Dart built on
[`anfs`](https://pub.dev/packages/anfs) and
[`anio`](https://pub.dev/packages/anio).

Entries are stored in a dedicated directory with a journal file that makes
updates crash-safe: edits write temporary files and `DIRTY`/`CLEAN`/`REMOVE`
records, unfinished edits are discarded on reopen, and journal compaction keeps
the log bounded. Each entry has a validated key and a fixed number of byte
values (`valueCount`).

## Features

- **Multi-value entries** — each key stores `valueCount` independent byte
  values (`<key>.0`, `<key>.1`, ...). Editing an existing entry may update only
  a subset of its values.
- **Atomic-style edits** — `DiskCacheEditor` writes temporary files and
  commits by replacing committed files and flushing a `CLEAN` record. Aborting
  an edit of an existing entry keeps its previous value; aborting a new entry
  removes it.
- **Snapshots and deferred deletion** — `DiskCacheSnapshot` opens all value
  sources when created. Removing, evicting, or clearing an entry with open
  sources marks it as a zombie and deletes its files after the last source
  closes.
- **Bounded size** — `maxSize` limits the total bytes of committed values and
  `maxEntries` optionally limits the number of entries; least-recently-used
  entries are evicted after commits and on `flush()`.
- **Read persistence switch** — `persistReads` (default `true`) controls
  whether successful reads append buffered `READ` journal records that persist
  LRU order. Existing `READ` records are always replayed.
- **Crash recovery** — a truncated final journal line is discarded while
  earlier records survive; missing or wrong-length entry files are dropped;
  stale temporary and orphan cache files are cleaned; `journal.bkp` recovers
  interrupted journal rebuilds; corrupt journals (or changed `appVersion` /
  `valueCount`) reset the cache directory.
- **No `dart:io` dependency** — all file operations go through `anfs`, so the
  cache works with native, in-memory, and browser-backed file systems supported
  by `anfs`.
- **Strict keys** — keys must match `[a-z0-9_-]{1,120}` and are used directly
  as file names.

## Platform support and requirements

- Dart SDK `^3.12.0` (required by `anfs`/`fs_shim`).
- Works anywhere `anfs.FileSystem` works: Dart VM and Flutter native platforms,
  in-memory file systems for tests, and browser backends supported by `anfs`
  (behavior of append/flush/rename depends on the backend).
- The cache uses only asynchronous APIs; it does not import `dart:io`.

## Installation

```yaml
dependencies:
  disk_cache: ^2.0.0
```

## Quick start

```dart
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:disk_cache/disk_cache.dart';

Future<void> main() async {
  final cache = await DiskCache.open(
    FileSystem.system(),
    directory: 'my_app_cache', // use a platform cache directory in real apps
    maxSize: 16 * 1024 * 1024,
    maxEntries: 1000,
  );

  // Single-value convenience API (valueCount == 1).
  await cache.putBytes('avatar_42', Uint8List.fromList(<int>[1, 2, 3]));
  final bytes = await cache.getBytes('avatar_42');
  print(bytes);

  // Explicit snapshots and editors work for any valueCount.
  final snapshot = await cache.get('avatar_42');
  if (snapshot != null) {
    try {
      final value = await snapshot.readBytes(0);
      print(value.length);
    } finally {
      await snapshot.close();
    }
  }

  await cache.close();
}
```

### Multi-value entries and partial updates

```dart
final cache = await DiskCache.open(
  FileSystem.system(),
  directory: '/tmp/my_app_cache',
  maxSize: 16 * 1024 * 1024,
  valueCount: 2,
);

final editor = await cache.edit('profile_1');
if (editor != null) {
  try {
    await editor.writeBytes(0, <int>[1, 2, 3]); // metadata value
    final sink = await editor.openSink(1);       // large payload value
    await sink.write(Buffer()..writeString('payload'), 7);
    await sink.close();
    await editor.commit();
  } catch (_) {
    await editor.close(); // aborts if not committed
    rethrow;
  }
}

// Later, update only value 1; value 0 keeps its previous bytes.
final update = await cache.edit('profile_1');
if (update != null) {
  final old = await update.openSource(1);
  // Read the previous value if needed, then close the source.
  await old?.close();
  await update.writeBytes(1, <int>[9, 9]);
  await update.commit();
}
await cache.close();
```

### Streaming writes

```dart
await cache.putStream(
  'stream_key',
  Stream<List<int>>.fromIterable(<List<int>>[
    <int>[1, 2],
    <int>[3, 4, 5],
  ]),
);
```

### Editing with `.use()`

`DiskCache`, `DiskCacheEditor`, and `DiskCacheSnapshot` implement
`AsyncCloseable`, so they work with `anio`'s `.use()` helper. Closing an
uncommitted editor aborts it.

```dart
final editor = await cache.edit('key');
if (editor != null) {
  await editor.use((e) async {
    await e.writeBytes(0, <int>[1, 2, 3]);
    await e.commit();
  });
}
```

## Semantics

### Editing and committing

- `edit(key)` returns `null` while another edit is active for `key`, while a
  snapshot source for `key` is still open, or while `key` is a zombie.
- While an entry is being edited, `get(key)` returns `null`.
- A new entry must write every value index before `commit()`. Calling
  `commit()` with an open sink, or without writing every index of a new entry,
  aborts the editor and throws `StateError`.
- When editing an existing entry, values that are not written keep their
  previous contents and lengths.
- `putBytes` and `writeBytes` validate and copy the input bytes before yielding
  (including `Uint8List` inputs), and `writeStream` copies each chunk when it
  is received, so later caller mutations do not affect the stored value. If
  `writeBytes` or `writeStream` fails, the index is treated as not written: an
  existing entry keeps its previous value, and a new entry cannot be committed
  until that index is written successfully. Unwritten temporary files are
  cleaned up by `commit()` and `abort()`.
- `commit()` replaces committed files, writes a flushed `CLEAN` record, and
  trims the cache. If replacing files fails, the entry is removed (files are
  deleted and a `REMOVE` record is written when possible) and the original
  error is rethrown.
- `abort()` discards temporary files. For an existing entry it writes `CLEAN`
  with the previous lengths and keeps the old value readable; for a new entry
  it writes `REMOVE` and removes it.
- `DiskCacheEditor.openSource(index)` returns a source for the previously
  committed value (or `null` for a new entry). The caller owns it, but any
  source still open when the editor terminates is closed before files are
  replaced or removed.
- `remove(key)` detaches an active editor and removes the entry. `close()` and
  `clear()` detach active editors as well.
- Successful `edit()`, `commit()`, and `abort()` operations move an existing
  entry to the most-recently-used position, matching journal replay order.
  With `persistReads: false`, read access order is only kept in memory and is
  not restored after reopening.

### Snapshots and zombies

- `get(key)` validates that all committed files exist with the recorded
  lengths, opens all value sources, and returns a `DiskCacheSnapshot`. A
  missing or wrong-length file removes the invalid entry and returns `null`.
- `snapshot.source(index)` returns the same `AsyncSource` for repeated calls.
  Closing a source releases its hold on the entry; `snapshot.close()` closes
  all sources that are still open. `snapshot.readBytes(index)` reads the value
  and closes its source.
- Removing or evicting an entry with open snapshot sources marks it as a
  zombie: `size` and `entryCount` drop immediately, a `DIRTY` record is
  flushed, and the files are deleted (with a `REMOVE` record) after the last
  source closes.
- `clear()` removes all entries while keeping the cache usable. Entries with
  open snapshot sources become zombies and keep their files until the last
  source closes. `clear()` deletes files belonging to tracked entries only;
  unknown or untracked files in the directory are preserved (a corrupt journal
  reset deletes the whole directory).
- Already returned snapshots remain readable after `cache.close()` until they
  and their sources are closed. While a closed cache still has open snapshot
  sources, its directory registration stays claimed; opening the same
  directory again throws `StateError` until the last source is closed. Close
  snapshots before reopening a cache directory.

### Journal format and recovery

The journal is a UTF-8 line-oriented file named `journal` in the cache
directory:

```
disk_cache
1
<appVersion>
<valueCount>

DIRTY <key>
CLEAN <key> <len0> [<len1> ...]
REMOVE <key>
READ <key>
```

The first line is the format marker, followed by the format version (`1`), the
configured `appVersion`, the configured `valueCount`, and a blank line. Entry
files are `<key>.<index>` and temporary files are `<key>.<index>.tmp`.

- Journal records are written to a buffered writer. `DIRTY`, `CLEAN`, and
  `REMOVE` records are flushed immediately; `READ` records are written only
  when `persistReads` is `true` and are flushed by later mutations, `flush()`,
  or `close()`.
- On `open`, a missing `journal` is restored from `journal.bkp` when present.
  A stale `journal.tmp` is deleted.
- A journal with a truncated final line (no trailing newline) is rebuilt from
  its complete records. A corrupt header or complete line, or a mismatch in
  `appVersion` or `valueCount`, clears the cache directory (including unknown
  files) and rebuilds an empty cache.
- Unfinished `DIRTY` entries are discarded together with their committed and
  temporary files. Committed entries whose files are missing, are not regular
  files, or have the wrong length are removed.
- Normal cleanup removes orphaned `<key>.<index>` and `<key>.<index>.tmp`
  files, but preserves unknown files and directories. The cache directory
  should still be dedicated to the cache.
- Every `open` writes a compact journal. At runtime the journal is rebuilt
  after 2000 redundant operations (when the count is at least the number of
  entries). Rebuilding writes `journal.tmp`, moves the old `journal` to
  `journal.bkp`, moves the temporary file to `journal`, and deletes
  `journal.bkp`.

### Concurrency and limits

- Operations on one `DiskCache` instance are serialized. Within one process,
  only one cache may be open for the same canonical directory on the same
  underlying `anfs.FileSystem`; opening it again throws `StateError`. This also
  applies while a closed cache still has open snapshot sources.
- Sharing a cache directory between multiple processes or isolates is **not**
  supported. `anfs`/`fs_shim` do not expose cross-process file locking.
- Single-instance detection uses `canonicalize`, which does not resolve
  symbolic links. Do not open the same cache through a symbolic link alias;
  symbolic link directory paths are not supported.
- The cache directory must be dedicated to the cache. `clear()` deletes files
  of tracked entries and preserves unknown files; corrupt journal resets delete
  all files in the directory; normal cleanup preserves unrecognized files.
- Eviction skips entries that are being edited and entries that are already
  zombies. Limits are therefore soft while such entries exist; trimming runs
  again after commits and on `flush()`.
- `maxSize` is the logical size of committed values; it does not include the
  journal or file system overhead. `maxSize == 0` keeps only empty values.

### Errors and failure state

- Invalid keys throw `ArgumentError`; numeric range errors throw `RangeError`;
  lifecycle violations (closed cache, inactive editor, conflicting operation)
  throw `StateError`; file system failures propagate as `FileSystemException`.
- A journal write, flush, or rebuild failure marks the cache as failed:
  subsequent operations throw `StateError` until the cache is closed and
  reopened. `close()` still releases resources; the directory registration is
  released once no snapshot sources remain open. Reopening recovers according
  to the journal on disk.

### Backend notes

- On in-memory and some single-record IndexedDB backends, writes may not be
  visible to external readers until the sink is closed; tests that inspect the
  journal should close the cache first.
- On Windows, files that are still open cannot always be deleted or renamed.
  The zombie mechanism defers deletion until snapshot sources are closed, and
  `commit()` closes editor old-value sources before replacing files. Close
  snapshots promptly when finished.
- A directory occupying an entry file path makes that entry invalid; the
  directory itself is preserved as an unknown file.

## Development

Run from the package directory:

```bash
dart format lib test example
dart analyze --fatal-infos --fatal-warnings
dart test
dart test -p chrome -c dart2js
dart test -p chrome -c dart2wasm
dart test -p node -c dart2js
dart test -p node -c dart2wasm
```

Browser tests must run with this package directory as the working directory
(see the workspace README). VM-only tests use `@TestOn('vm')` and are skipped on
web platforms.
