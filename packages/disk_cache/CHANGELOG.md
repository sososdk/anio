## 2.0.1

- Updated the `anfs` dependency constraint to `^0.10.0` for `anzip` 4.0.0 compatibility.

## 2.0.0

- Initial release: an OkHttp-style asynchronous disk LRU cache built on
  `anfs` (`FileSystem`, `Path`) and `anio` (`AsyncSource`, `AsyncSink`,
  `Buffer`, `AsyncCloseable`, `CloseGuard`).
- `DiskCache` supports multi-value entries (`valueCount`), size and entry-count
  limits (`maxSize`, `maxEntries`), `persistReads` to control whether `READ`
  journal lines are persisted, and strict `[a-z0-9_-]{1,120}` cache keys.
- Atomic-style entry updates through `DiskCacheEditor`: temporary files plus
  `DIRTY`/`CLEAN`/`REMOVE` journal records, partial edits that preserve
  untouched values, abort that preserves an existing value, and crash recovery
  that discards unfinished edits.
- `DiskCacheSnapshot` and its `AsyncSource` values track open readers; removal,
  eviction, and `clear` defer physical deletion until the last reader closes.
- Journal compaction rebuilds (`journal.tmp`/`journal.bkp`) keep the journal
  compact and recover from truncated or corrupt journals; invalid or mismatched
  journals reset the cache directory and rebuild an empty cache.
- Single-instance enforcement per underlying file system and canonical cache
  directory within one process; multiple processes or isolates sharing one
  directory are not supported.
