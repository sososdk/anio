/// An OkHttp-style asynchronous disk LRU cache built on `anfs` and `anio`.
///
/// Each entry has a validated key matching `[a-z0-9_-]{1,120}` and a fixed
/// number of byte values (`valueCount`). Entries are stored in a dedicated
/// directory together with a journal file that makes updates crash-safe:
///
/// - [DiskCache.edit] writes a `DIRTY` journal record before creating temporary
///   files, and [DiskCacheEditor.commit] replaces the committed files and
///   writes a `CLEAN` record. Unfinished edits are discarded when the cache is
///   reopened.
/// - [DiskCacheEditor.abort] discards temporary files. Aborting an edit of an
///   existing entry preserves its previous value; aborting a new entry removes
///   it.
/// - [DiskCache.get] returns a [DiskCacheSnapshot] that holds open value
///   sources. Removing or evicting an entry with open snapshot sources marks it
///   as a zombie and deletes its files once the last source is closed.
///
/// The cache uses `anfs.FileSystem` for all file operations and never imports
/// `dart:io`, so it can run on the Dart VM, Flutter, and any `anfs` backend
/// (including in-memory file systems). The cache directory must be dedicated to
/// the cache. Within one process, opening the same canonical directory on the
/// same underlying file system twice throws [StateError]; sharing a cache
/// directory between multiple processes or isolates is not supported.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';

part 'src/constants.dart';
part 'src/entry.dart';
part 'src/executor.dart';
part 'src/journal.dart';
part 'src/registry.dart';
part 'src/snapshot.dart';
part 'src/editor.dart';
part 'src/disk_cache.dart';
