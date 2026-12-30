# anzip

A pure Dart ZIP archive reader and writer integrated with
[`anio`](https://pub.dev/packages/anio). It implements the ZIP container,
CRC32, and raw DEFLATE compression without depending on `archive` or other
archive libraries.

## Features

- **`ZipReader`** — parse a single-disk archive from a `ZipRandomAccess` input
  or from an in-memory byte buffer with `ZipReader.openBytes`; open ordered
  multi-disk parts with `ZipReader.openParts`; read central-directory entries
  on demand through bounded windows; decrypt ZipCrypto and WinZip AES entries
  on read with `password`.
- **Byte-range efficiency** — opening reads only the final 22-byte EOCD for
  archives without comments, central-directory windows are configurable and
  LRU-cached, entry payload chunks are configurable, and small entries can be
  read whole in one range.
- **`ZipStreamReader`** — sequentially parse a ZIP stream without random
  access, streaming each entry while it is read. `ZipStreamReader.fromParts`
  reads ordered part streams as one continuous byte stream.
- **`ZipEntrySource`** — stream decompressed bytes for one entry without
  loading the whole entry into memory. The source verifies the CRC32 checksum
  and declared uncompressed size once the entry is fully read.
- **`ZipWriter`** — write entries to an `anio` `AsyncSink` in streaming
  fashion. Known-size entries use a normal header; `addSource` entries use a
  data descriptor (general purpose bit 3). Supports custom extra fields,
  external attributes, and symbolic links.
- **`ZipEncoder`** — create a ZIP archive synchronously from in-memory
  `ZipEntryData` values.
- **`ZipRewriter`** — rewrite an existing archive into a new sink, copying or
  filtering entries and adding new ones while streaming entry data.
- **Compression** — Store (method 0) and Deflate (method 8), with stored,
  fixed-Huffman, and dynamic-Huffman blocks in the pure Dart compressor.
- **ZIP64** — read and write ZIP64 end-of-central-directory records, locators,
  and ZIP64 extra fields.
- **Names and metadata** — UTF-8 names (bit 11), CP437 decoding for archives
  without the UTF-8 flag, DOS date/time, entry comments, archive comments,
  directory entries, extra fields, custom external attributes, and Unix
  symlink/directory attributes.
- **Platforms** — Dart VM, Flutter, and the web (dart2js and dart2wasm). On the
  VM, Deflate/Inflate use `dart:io`'s `RawZLibFilter` via conditional imports;
  on the web they use the pure Dart implementation included in this package.

## Installation

```yaml
dependencies:
  anzip: ^4.0.0
```

## Quick start

```dart
import 'dart:convert';

import 'package:anzip/anzip.dart';

Future<void> main() async {
  // Create a ZIP in memory.
  final bytes = ZipEncoder(comment: 'example').encodeBytes([
    ZipEntryData.bytes('hello.txt', utf8.encode('Hello, anzip!\n')),
    ZipEntryData.directory('empty/'),
  ]);

  // Parse and read it.
  final reader = await ZipReader.openBytes(bytes);
  for (final entry in await reader.readEntries()) {
    if (entry.isDirectory) {
      print('${entry.name} (directory)');
      continue;
    }
    final content = await reader.readBytes(entry);
    print('${entry.name}: ${content.length} bytes, '
        '${entry.compression?.name}, crc=0x${entry.crc32.toRadixString(16)}');
  }
  await reader.close();
}
```

## Streaming reads

```dart
final reader = await ZipReader.open(ZipRandomAccess.fromBytes(archiveBytes));
final entry = (await reader.findEntry('large.bin'))!;
final source = (await reader.openRead(entry)).buffer();
try {
  final bytes = await source.readByteArray();
  print('read ${bytes.length} bytes');
} finally {
  await source.close();
}
await reader.close();
```

`ZipReader.open` requires random access because the ZIP central directory is
located at the end of the archive. Opening reads only the EOCD/ZIP64 records;
central-directory entries are loaded on demand in windows. `ZipEntrySource`
streams decompressed data of a single entry; the rest of the archive stays on
disk or in the backing input.

### Byte-range options

```dart
final reader = await ZipReader.open(
  input,
  options: const ZipReaderOptions(
    readChunkSize: 16 * 1024,
    centralDirectoryWindowSize: 64 * 1024,
    centralDirectoryCacheWindows: 4,
    wholeEntryReadThreshold: 64 * 1024,
  ),
);
final entry = await reader.findEntry('large.bin');
final source = await reader.openRead(
  entry!,
  options: const ZipEntryReadOptions(
    mode: ZipEntryReadMode.chunked,
    chunkSize: 32 * 1024,
  ),
);
// readBytes defaults to ZipEntryReadMode.auto and reads small entries whole.
final small = await reader.readBytes(entry!);
```

### Native VM files

On the Dart VM you can read directly from a native file with the separate
VM-only entrypoint `package:anzip/io.dart`:

```dart
import 'package:anzip/io.dart';

final reader = await openZipReader('/path/to/archive.zip');
final entry = (await reader.findEntry('large.bin'))!;
final source = (await reader.openRead(entry)).buffer();
try {
  final bytes = await source.readByteArray();
  print('read ${bytes.length} bytes');
} finally {
  await source.close();
}
await reader.close();

// Or only obtain the random-access input.
final input = await openZipRandomAccess('/path/to/archive.zip');

// Multi-disk / split archive: order parts by disk number, ending with .zip.
final splitReader = await openZipReaderParts([
  '/path/to/archive.z01',
  '/path/to/archive.z02',
  '/path/to/archive.zip',
]);
await splitReader.close();
```

`openZipRandomAccess` captures the file length when opened and serializes
positioned reads on the `RandomAccessFile`; the returned input owns the file
handle and closes it when `close()` is called. `package:anzip/io.dart` imports
`dart:io` and must not be imported from web code. For cross-platform file
access, use `package:anfs/zip.dart` instead.

### Multi-disk / split archives (read-only)

`ZipReader.openParts(List<ZipRandomAccess> parts)` reads a split/multi-disk ZIP
from ordered parts, with disk 0 first and the `.zip` end-of-central-directory
part last:

```dart
final reader = await ZipReader.openParts([
  ZipRandomAccess.fromBytes(z01Bytes),
  ZipRandomAccess.fromBytes(zipBytes),
]);
try {
  final entry = (await reader.findEntry('large.bin'))!;
  final content = await reader.readBytes(entry);
  print('${content.length} bytes');
} finally {
  await reader.close();
}
```

- On a non-empty `parts` list, `openParts` takes ownership of every non-empty
  part and closes all of them on `close()` or parsing failure. An empty list or
  an empty part is rejected. The reader captures part lengths when opened;
  later file growth or truncation is not supported.
- Multi-disk archives are read-only for input (`openParts`); write split
  archives with `ZipWriter` (`partSize` and `openPartSink`) into separate output
  sinks/files, and keep `updateZip` limited to single-disk archives.
- Entry local-header offsets, EOCD central-directory offsets, and ZIP64 locator
  offsets are interpreted relative to their specified disks per the ZIP
  specification, then mapped into the concatenated logical byte stream.
- Entries and compressed payloads may cross part boundaries on read; central
  directory records may span parts. A leading `PK\x07\x08` spanning signature
  on disk 0 is part of that disk's offsets and needs no special handling by the
  caller.
- `openParts` expects PKZIP multi-disk semantics (`.z01` … `.zip`, with
  per-disk offsets and disk numbers). Byte-split segments such as `.zip.001`,
  `.zip.002` (produced by `7za -v`) are arbitrary byte ranges of one ordinary
  single-disk archive whose EOCD uses disk `0` and whole-file offsets; read
  those by concatenating the segments (or exposing them as one contiguous
  `ZipRandomAccess`) and calling `ZipReader.open` instead of `openParts`.
- ZIP64 end records, ZIP64 locators, and central-directory ZIP64 disk-number
  extra fields are supported; EOCD and its locator must be on the same (last)
  disk.
  For multi-disk readers, `ZipEntry.localHeaderOffset` and error `offset` values
  refer to the concatenated logical stream.

#### Writing multi-volume ZIP archives

Pass `partSize` and `openPartSink` to `ZipWriter` to write a split/multi-volume
archive. The positional `sink` is the sink for disk `0`; `openPartSink` is called
lazily with 0-based disk numbers (`1`, `2`, ...) for additional parts:

```dart
final parts = <AsyncSink>[]; // or write each to a file-backed sink
final disk0 = await createPartSink(0);
parts.add(disk0);
final writer = ZipWriter(
  disk0,
  partSize: 10 * 1024 * 1024,
  comment: 'split archive',
  openPartSink: (diskNumber) async {
    final sink = await createPartSink(diskNumber);
    parts.add(sink);
    return sink;
  },
);
await writer.addBytes('large.bin', bytes);
await writer.close();
```

- `partSize` is the maximum bytes per part and must be between
  `98 + utf8.encode(comment ?? '').length` and `2^53 - 1`. `partSize` and
  `openPartSink` must be supplied together; passing only one throws
  `ArgumentError`. `spanningMarker` requires multi-volume mode.
- Local headers, central directory records, and end records never cross part
  boundaries (a part with a record larger than `partSize` is rejected with
  `ZipException`). Compressed data, encryption headers/tags, and data
  descriptors may cross parts.
- EOCD (or ZIP64 EOCD + locator + EOCD) and its locator are written contiguously
  at the end of the last part. ZIP64 end records are used when forced with
  `zip64: true` or when disk/count/offset/size fields need them; disk numbers and
  local-header offsets in central records are per-disk relative values.
- `openPartSink` receives 0-based disk numbers (`1` for the second part). `anzip`
  is file-name agnostic: callers map disks to `.z01`, `.z02`, ..., `.zip` files
  (or `archive.zip.001`... names expected by their tools), and read the result
  with `ZipReader.openParts` (or sequentially with `ZipStreamReader.fromParts`).
  Use `ZipStreamReader.fromParts` rather than passing a spanning-marked or
  concatenated multi-part stream to the single-source `ZipStreamReader`.
- `closeSink: true` (default) flushes/closes each part sink on rotation and
  `close()`; with `closeSink: false`, writer flushes but never closes part sinks.
  Each opened sink is closed at most once. Failure closes/flushes remaining
  sinks best-effort and rethrows the original error.
- Pass `spanningMarker: true` to write a four-byte `0x08074B50` signature at the
  start of disk `0`; the marker is included in part size and disk offsets.

### Sequential non-seekable streams

`ZipStreamReader` parses local file headers in order and streams each entry
without locating the central directory. It works with HTTP responses, pipes,
and any `AsyncSource`:

```dart
final reader = ZipStreamReader(source); // closeInput defaults to true
try {
  while (true) {
    final entry = await reader.nextEntry();
    if (entry == null) break;
    final data = await entry.buffer().readByteArray();
    print('${entry.name}: ${data.length}');
  }
} finally {
  await reader.close();
}
```

To read split parts sequentially without random access, pass ordered `AsyncSource`
part streams (disk 0 first) to `ZipStreamReader.fromParts`:

```dart
final reader = ZipStreamReader.fromParts(partSources, password: 'optional-pw');
try {
  while (true) {
    final entry = await reader.nextEntry();
    if (entry == null) break;
    await entry.readAll(sink); // read to EOF to verify CRC/descriptor
  }
} finally {
  await reader.close();
}
```

`fromParts` concatenates the raw byte streams in order: local headers, compressed
data, and data descriptors can cross part boundaries, and an optional leading
`PK\x07\x08` spanning marker is skipped once at the start of the global stream
(never at later part starts, so a data descriptor signature at a part start is
kept). Empty parts are skipped. Passing an empty `parts` list throws
`ArgumentError` without closing any part. `closeInput` and `password` follow the
same rules as the single-source constructor: `closeInput: true` closes every part
on `reader.close()` (attempting all closes and rethrowing the first close error),
while `closeInput: false` leaves every part open. Reaching central records or EOF
does not close parts on its own.

Pass `password` to `ZipStreamReader` to decrypt ZipCrypto and WinZip AES
entries; unencrypted entries ignore it. Missing passwords, malformed encryption
metadata, and passwords that fail the early ZipCrypto check byte or WinZip AES
password verifier fail in `nextEntry()`. Those early checks are short, so a
wrong password can pass them and fail later during decompression, CRC32, or AES
HMAC verification while reading the entry. `ZipStreamEntry.isEncrypted` reports
whether an entry is encrypted; for AES entries `compressionMethod` remains `99`
and `compression` returns the effective Store/Deflate method from `0x9901`.

- `nextEntry()` returns `null` at a clean EOF, a central-directory header, or
  an end-of-central-directory record. It skips an incompletely read entry;
  skipping does not verify CRC32 or sizes, but structural errors still fail.
- `ZipStreamEntry` implements `AsyncSource`. Reading to the end verifies the
  entry's CRC32 and uncompressed size. For data descriptor entries, if a read
  consumes all currently available output and that completes the DEFLATE
  stream, the trailing descriptor is verified before the read returns; this
  may read additional source bytes and a failed check may leave already written
  bytes in the sink. Encrypted entries also verify AES HMAC tags at the end;
  AE-1 and ZipCrypto verify CRC32, while AE-2 skips CRC32 and relies on HMAC.
  Closing an entry early or skipping it skips final HMAC/CRC verification.
- Local headers do not contain entry comments, external attributes, or
  symbolic-link metadata; these are not exposed. Use `ZipReader` when random
  access is available.
- Store entries may include sizes in the local header or use a data descriptor
  (bit 3), signed (`PK\x07\x08`) or unsigned, non-encrypted or encrypted
  (ZipCrypto / WinZip AES AE-1 and AE-2 with AES-128/192/256). Non-encrypted Store
  entries ignore `password`; encrypted entries follow the `password` rules above.
  Store descriptors are located by scanning bounded windows for size fields that
  match the data length at that offset (`compressedSize == uncompressedSize` for
  plain Store; for encrypted Store `compressedSize` includes encryption header
  overhead and any AES tag while `uncompressedSize` is plaintext length; signed
  candidates take precedence over unsigned candidates). Reading to EOF verifies
  AES HMAC tags (AES only), CRC32 (unencrypted, ZipCrypto, AE-1; skipped for AE-2
  per spec), and descriptor sizes. Skipping an entry (`nextEntry()`) deliberately
  skips CRC/HMAC checks and can still locate signed or unsigned Store descriptors
  by size fields. When the first descriptor word equals `0x08074B50`, a
  size-matching signed interpretation takes priority. If signed sizes do not
  match but unsigned sizes do, it is rejected with `ZipException` (an unsigned
  CRC would equal the signature). If both size interpretations match, it is
  treated as signed: reads reject it via CRC verification unless the data CRC
  also matches, whereas skipping (no CRC check) can consume it as signed and
  cross 4 extra bytes.
  Adversarial payloads with self-consistent fake size fields can mimic a
  descriptor boundary: CRC/HMAC and size checks catch this on reads, whereas a
  skip may accept a fake candidate and fail on subsequent headers. Locating
  unsigned or encrypted Store descriptors scans stream bytes, so CPU time is
  proportional to data size. Use `ZipReader` with central metadata for fully
  untrusted archives.
- 7-Zip interop note: a fixture generated by 7-Zip 26.06 (`-tzip -so -mm=Deflate`)
  covers signed Deflate descriptors and split byte parts. 7-Zip 26.06 does not
  stream Store entries to stdout (`-mm=Copy -so` returns `E_NOTIMPL`).
- For Deflate entries, data descriptor signatures (`0x08074B50`) are optional:
  if the first descriptor word equals the signature, it is consumed as a
  signature; otherwise it is the CRC32. A CRC32 that happens to equal the
  signature cannot be parsed as an unsigned Deflate descriptor.
- Descriptor sizes use 64-bit fields when the local header contains a ZIP64
  size sentinel or ZIP64 extra record, and 32-bit fields otherwise. Non-standard
  writers that use 64-bit descriptors without that local ZIP64 marker are not
  supported.
- Deflate descriptor entries use the pure Dart inflater so bytes after the
  DEFLATE stream can be recovered; known-size entries continue to use the
  platform inflater.

### Encrypted ZIP reads and writes (ZipCrypto and WinZip AES)

Pass `password` to `ZipReader.openRead` or `ZipReader.readBytes` to decrypt
ZipCrypto (traditional PKZIP encryption) and WinZip AES entries. AES supports
AE-1 and AE-2 with AES-128, AES-192, and AES-256 key strengths, using Store or
Deflate as the underlying compression. Decryption uses `pointycastle` (pure Dart)
and works on both VM and Web platforms.

```dart
final reader = await ZipReader.openBytes(encryptedZipBytes);
try {
  final entry = (await reader.findEntry('secret.txt'))!;
  final plain = await reader.readBytes(entry, password: 'my password');
  print(utf8.decode(plain));
} finally {
  await reader.close();
}
```

- Passwords are encoded as UTF-8. Only `null` means "no password supplied"; an
  empty string is treated as an empty password. Passing `password` for an
  unencrypted entry ignores it.
- ZipCrypto checks its 12-byte encryption header check byte (high byte of CRC32,
  or high byte of local DOS time when a data descriptor is used). WinZip AES
  checks its 2-byte password verifier before opening the source.
- The password verifier/check byte is not strong authentication. Wrong passwords
  can pass that early check with small probability and fail later during
  decompression, CRC32, or AES HMAC verification. ZipCrypto has weak
  cryptographic strength and no authentication code.
- AES entries verify a 10-byte HMAC-SHA1 authentication tag at the end of the
  stream. AE-1 also verifies CRC32; AE-2 skips CRC32 per specification and relies
  on HMAC. For encrypted entries, `compressedSize` includes encryption headers,
  salt/verifier, and authentication trailer; `uncompressedSize` is plaintext size.
- `ZipEntry.isEncrypted` remains `true` for encrypted entries. For AES entries
  `compressionMethod` remains the raw value `99` and `compression` returns the
  effective Store/Deflate method from the `0x9901` extra field.
- AES plaintext produced before the end has not yet been authenticated. If a
  streaming read later fails HMAC verification, discard output already consumed.
  Early `source.close()` skips end-of-entry HMAC/CRC verification, matching the
  behavior of unencrypted sources.
- The local file header's WinZip AES `0x9901` extra field must also be present
  and match the central directory version, vendor, key strength, and actual
  compression method.
- Non-AES strong encryption (`flags` bit 6 on methods other than `99`), other AES
  versions/vendors/key strengths, and unsupported compression methods throw
  `ZipException`.

To encrypt entries when writing, pass a `ZipEncryptionOptions` to each entry:

```dart
final writer = ZipWriter(sink);
await writer.addBytes(
  'secret.txt',
  utf8.encode('secret'),
  encryption: const ZipEncryptionOptions(password: 'my password'),
); // WinZip AES-256 AE-2 by default
await writer.addBytes('public.txt', utf8.encode('public')); // plaintext
await writer.addDirectory('empty/'); // directories are never encrypted
await writer.close();
```

`ZipEntryData.bytes` / `ZipEntryData.symlink` accept the same per-entry
`encryption` option for `ZipEncoder`. `ZipEncryptionOptions` supports
`zipCrypto`, `winZipAes128`, `winZipAes192`, and `winZipAes256`; WinZip AES is
always written as AE-2 (zero CRC field, HMAC-SHA1 tag). Salts and ZipCrypto
encryption headers use `Random.secure()`. User extra fields must not contain a
ZIP64 (`0x0001`) record or, when encryption is enabled, an AES (`0x9901`) record.

## Streaming writes

```dart
// A caller-supplied anio AsyncSink; for example an anfs sink or a
// StreamController sink adapted with StreamSinkExtensions.asSink().
final writer = ZipWriter(sink, closeSink: false);
await writer.addBytes('notes.txt', utf8.encode('hello'));
await writer.addSource('data.bin', source); // data descriptor (bit 3)
await writer.addDirectory('empty');
await writer.close(); // writes central directory and EOCD, flushes sink
```

- `addBytes` compresses known data before writing, so the local header contains
  the CRC and sizes.
- `addSource` reads the source lazily, sets general purpose bit 3, and writes a
  data descriptor after the compressed data. The writer does not close the
  source. When encryption is used, the encryption header is written before the
  encrypted data and an AES authentication tag precedes the data descriptor.
- Pass `encryption: ZipEncryptionOptions(...)` to `addBytes`, `addSource`, or
  `addSymlink` to encrypt individual entries; `addDirectory` entries are always
  unencrypted.
- `close()` writes the central directory and end records. It closes the
  underlying sink by default; pass `closeSink: false` to only flush it.
- A failure after an entry has started being written makes the writer
  unusable. `close()` does not finalize a broken archive; it closes the sink
  when configured and completes with the original error.

## ZIP64

`Zip64` is enabled by passing `zip64: true` to the `ZipWriter` or
`ZipEncoder` constructor. In forced mode every entry uses ZIP64 local/central
fields and the archive uses ZIP64 EOCD records.

Without the flag, known-size entries and the archive end records automatically
use ZIP64 when a value reaches the 32-bit sentinel. Streamed `addSource`
entries cannot know their final size before writing the local header; if they
would exceed the 32-bit limit, enable `zip64: true` (their local header and
data descriptor then use 64-bit fields).

ZIP64 values are supported up to `2^53 - 1` so behavior is identical on the
VM and on JavaScript/WebAssembly targets. Larger values are rejected with
`ZipException`.

## Streaming rewrites

`ZipRewriter` reads entries from an existing `ZipReader` and writes a new
archive to an `AsyncSink`:

```dart
final reader = await ZipReader.openBytes(oldBytes);
final writer = ZipRewriter(
  reader,
  sink,
  sourcePassword: 'old-password', // decrypt encrypted source entries
  comment: 'updated',
);
await writer.copyAll(where: (entry) => entry.name != 'old.txt');
await writer.addBytes(
  'new.txt',
  utf8.encode('new content'),
  encryption: const ZipEncryptionOptions(password: 'new-password'),
);
await writer.addBytes('public.txt', utf8.encode('public content'));
await writer.addSymlink('link.txt', 'new.txt');
await writer.close(); // finalizes the new archive; reader stays open
await reader.close();
```

- `copyEntry` / `copyAll` stream each entry through `openRead` and recompress
  it; content is never buffered as a whole archive. Names, comments,
  modification times, non-ZIP64/non-AES extra fields, external attributes,
  symlink attributes, and compression methods are preserved (ZIP64 and AES
  `0x9901` extra records are stripped and regenerated by the writer).
- Encrypted source entries are decrypted with `sourcePassword`; missing or
  wrong passwords throw `ZipException`. Whether a copied or newly added entry
  is encrypted is controlled by the `encryption` argument on that call;
  omitting it writes plaintext. Directories are never encrypted.
- `copyAll` keeps the first selected entry when the source archive contains
  duplicate names and skips later duplicates. Adding an entry whose name
  collides with an already written entry throws `ArgumentError` from the
  underlying writer.
- Unsupported compression methods throw `ZipException`; entries with no valid
  DOS time (`lastModified == null`) are written using the writer's default
  current time. Rewriting re-encodes names/comments as UTF-8 and rebuilds
  flags/version fields.
- The source reader remains owned by the caller and is not closed by
  `ZipRewriter.close()`.

## Extra fields and symbolic links

```dart
final bytes = ZipEncoder().encodeBytes([
  ZipEntryData.bytes(
    'data.txt',
    utf8.encode('data'),
    extra: const <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB],
    externalAttributes: 0x81A00000, // Optional raw Unix/DOS attributes.
  ),
  ZipEntryData.symlink('link.txt', 'data.txt'),
]);

// Streaming writer equivalents:
final writer = ZipWriter(sink);
await writer.addBytes(
  'data.txt',
  utf8.encode('data'),
  extra: const <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB],
);
await writer.addSymlink('link.txt', 'data.txt');
await writer.close();
```

Extra fields must contain complete `(id, size, data)` records and must not use
the ZIP64 (`0x0001`) record, which is generated automatically. Encrypted entries
must also not supply an AES (`0x9901`) record; the writer generates it from
`ZipEncryptionOptions`. Symbolic links
store their UTF-8 target as the entry content, use Store compression by
default, and receive Unix attributes `0120777 << 16` unless
`externalAttributes` overrides them. Custom external attributes are written
as-is; a custom value that does not encode a symlink/directory mode changes
how readers classify the entry.

### Safe entry path validation

Reading never rewrites or rejects unsafe entry names beyond structural and
encoding validation. Before writing entries to disk, validate them explicitly:

```dart
for (final entry in await reader.readEntries()) {
  final safePath = normalizeZipEntryPath(entry.name);
  print('${entry.name} -> $safePath');
}
// Or validate all entries plus cross-entry conflicts at once:
final safeMap = await reader.safeEntryPaths();
```

- `normalizeZipEntryPath(name)` throws `ZipException` for NUL bytes, leading
  `/` or `\` (absolute/UNC), Windows drive prefixes (`^[A-Za-z]:`), any `..`
  segment (including `a/../b`), or empty results such as `.`/`./`. It converts
  `\` to `/`, collapses `.` and repeated separators, and keeps a trailing `/`.
- `ZipReader.safeEntryPaths()` returns an unmodifiable `Map<ZipEntry, String>`
  (async) and additionally rejects duplicate non-directory normalized paths,
  file/directory collisions, and file/symlink ancestor conflicts (for example
  file `a` with entry `a/b`). Duplicate directory entries are allowed. It treats
  symlinks as non-directory entries and does not validate symlink target strings
  or Windows reserved device names (`CON`, `NUL`, etc.), nor is it a replacement
  for joining paths under a trusted extraction root.

## Compression and platform notes

- On the VM, known-size `ZipReader` entries and writers use `dart:io`'s
  `RawZLibFilter` for raw Deflate compression and decompression. Entries with a
  data descriptor read by `ZipStreamReader` always use the pure Dart inflater
  so the bytes after the DEFLATE stream can be recovered.
- `package:anzip/io.dart` is an optional VM-only file adapter; it is not
  imported by `package:anzip/anzip.dart` and is not available on the web.
- On the web, the pure Dart inflater supports stored, fixed-Huffman, and
  dynamic-Huffman DEFLATE blocks and uses a lookup-table fast path for Huffman
  decoding. The pure Dart deflater chooses the smallest of stored,
  fixed-Huffman, and dynamic-Huffman blocks for each 32 KiB block, with
  length-limited Huffman code generation and LZ77 matching.
- Compression levels `0` to `9` are accepted. Level `0` stores blocks without
  compression; higher levels increase the LZ77 hash-chain search depth. The
  layout of pure Dart output is valid DEFLATE and interoperates with zlib and
  standard ZIP tools.
- The pure Dart inflater rejects malformed Huffman trees, invalid distances,
  truncated streams, and invalid block types with a `FormatException`, which
  the ZIP layer converts to a `ZipException`.

## Errors and verification

- `ZipException` signals invalid ZIP structures, unsupported compression or
  encryption methods, missing/wrong passwords or failed authentication, CRC32
  mismatches, size mismatches, and malformed or unexpected multi-disk fields.
- `StateError` signals closed readers/sources/writers, a failed writer, or a
  source in an error state. Invalid arguments throw `ArgumentError` or
  `RangeError`.
- Reading an entry to its end verifies both its uncompressed size and CRC32.
  Early `ZipEntrySource.close()` skips the remaining compressed data and
  therefore skips verification. A `ZipStreamEntry` behaves the same way;
  skipping it with `close()` or by calling `nextEntry()` also skips
  verification, but still consumes the sequential stream structure.
- Output produced by an inflater is rejected immediately if it would exceed
  the entry's declared uncompressed size, guarding against oversized streams.
  `ZipReader.readBytes` still allocates the full uncompressed entry; prefer
  streaming `openRead` for large entries.

## Notes and limitations

- This release supports multi-volume writing via `ZipWriter` (`partSize` and
  `openPartSink`), and does not support multi-disk in-place updates
  (`updateZip` remains single-disk). `ZipReader.openParts` supports read-only
  multi-disk input. `ZipStreamReader` supports sequential, non-seekable
  local-header parsing (including decryption), and `ZipStreamReader.fromParts`
  accepts concatenated ordered part streams (without per-disk offset validation);
  neither parses central directories.
  `ZipRewriter` rewrites an archive into a new sink instead of modifying bytes
  in place; encrypted entries require `sourcePassword`, and unsupported
  compression methods cannot be rewritten.
- `ZipStreamReader` exposes only local-header metadata. It does not expose
  entry comments, external attributes, symbolic-link attributes, or the archive
  comment. Store entries support known local sizes or signed/unsigned data
  descriptors (including encrypted ZipCrypto/AES Store descriptors); at a
  leading `0x08074B50` word, size-matching signed layouts take priority and
  unsigned-only matches are rejected. An unsigned Deflate descriptor with no
  signature whose CRC32 equals the descriptor signature cannot be identified
  as unsigned.
- Encrypted entries are visible in `readEntries()`/`findEntry()` with
  `isEncrypted == true`.
  ZipCrypto and WinZip AES entries can be read with `openRead`/`readBytes` and
  `password`; non-AES strong encryption and unsupported AES parameters throw
  `ZipException`. AES writing always uses AE-2; directories are never encrypted.
  Multi-disk archives are rejected by
  `ZipReader.open`/`openBytes` and are accepted only by
  `ZipReader.openParts` with valid disk fields.
- Entry names, comments, and extra fields are preserved as stored. `anzip`
  itself does not write extracted files to a filesystem (`extractZip` in
  `package:anfs/zip.dart` provides validated `FileSystem` extraction). For
  manual extraction, check paths with `normalizeZipEntryPath(name)` and
  `ZipReader.safeEntryPaths()`: they reject NUL, absolute/UNC/drive paths, and
  any `..` segment, and `safeEntryPaths()` additionally rejects duplicate
  non-directory paths, file/directory collisions, and non-directory ancestor
  paths. Both throw `ZipException` and leave parsed metadata unchanged. Callers that
  extract files must also resolve destinations against a trusted root and
  handle symlinks/reserved names for their target OS.
- Entry names and comments that are entirely ASCII are encoded without the
  UTF-8 flag; if either contains non-ASCII characters, both are encoded as
  UTF-8 with bit 11 set. CP437 is used only when reading names/comments
  without bit 11. Invalid UTF-8 in bit-11 names throws `ZipException`.
- The archive comment has no encoding flag: it is decoded as UTF-8 when the
  bytes are valid UTF-8, and as CP437 otherwise; `ZipWriter`/`ZipEncoder` write
  archive comments as UTF-8.
- File entries (as opposed to directories) must not have names ending with
  `/`; such names are rejected when writing.
- `ZipReader.openBytes` retains the supplied `Uint8List` without copying;
  callers must not modify it while the reader is in use.
- DOS timestamps have two-second precision and no time zone. The `DateTime`
  fields are used as local wall-clock values without conversion; years must
  be `1980..2107` when writing.
- Extra fields supplied through `ZipEntryData.extra` or the `extra` parameter
  of `ZipWriter` methods must be valid `(id, size, data)` records and must not
  contain a ZIP64 (`0x0001`) record; encrypted entries must also not contain an
  AES (`0x9901`) record. Unknown extra fields are preserved as raw bytes on
  read.
- Custom `externalAttributes` are written as raw 32-bit values. The default
  Unix attributes are `0100644` for files, `040755` plus the DOS directory bit
  for directories, and `0120777` for symbolic links.
- `ZipReader.open` reads only EOCD/ZIP64 records up front and loads the central
  directory on demand in windows (and `openParts` does the same for multi-disk
  input). Entry data is streamed only while reading an entry; `readBytes`
  automatically reads small compressed entries whole by default.

## Development

Run from the package directory:

```bash
dart format lib test example
dart analyze --fatal-infos --fatal-warnings
dart test
```

Cross-platform tests (pure Dart codec and ZIP layers):

```bash
dart test -p node -c dart2js
dart test -p node -c dart2wasm
dart test -p chrome -c dart2js
dart test -p chrome -c dart2wasm
```

The `zlib_interop_test.dart` and `io_test.dart` suites are marked
`@TestOn('vm')` and are skipped on browser and Node.js platforms. The
`io_test.dart` suite tests the VM-only `package:anzip/io.dart` file adapter.
