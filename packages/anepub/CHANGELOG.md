# Changelog

## Unreleased

- Updated archive lookup for `anzip` 4.0.0's asynchronous lazy `ZipReader` API (`findEntry`), preserving percent-decoded path fallbacks.
- Set `publish_to: none` so `anepub` is not published to pub.dev (Melos and the tag-based publish workflow also skip it).

- Split hrefs at `#` before percent-decoding and after encoding so literal `#` in file names (for example `%23`) and `?`/`&` reserved path characters work in navigation, guide covers, and writer round-trips.
- Prevented writer-generated manifest navigation/item/cover IDs and metadata IDs from colliding with existing OPF XML IDs, and preserved unrecognized manifest/spine/link property tokens on round-trip.
- Made `EpubBookBuilder` auto-generated chapter/resource/identifier/cover IDs avoid metadata IDs, and matched remote covers (including encoded URIs) using their original raw remote URL.
- Preserved original raw remote URIs for manifest and guide hrefs (and remote content URLs) when parsing and repacking, so percent-escapes such as `%20` and `%2523` are not decoded into invalid URLs.
- Skipped remote SMIL manifest items when building `mediaOverlays` instead of treating their URLs as archive paths, anchored `skipXmlHeaders` stripping to the document start, preserved original read errors when cleanup close also fails, and corrected NCX `dtb:depth` calculation for header-only branches.

## 2.0.0

- New pure Dart, cross-platform, asynchronous EPUB 2/3 reader and writer.
- Reader follows VersOne.Epub concepts: `EpubReader.openBook`/`readBook`
  (lazy `EpubBookRef` and eager `EpubBook`), `EpubSchema` (OPF package,
  metadata, manifest, spine, guide, collections, EPUB 2 NCX, EPUB 3
  navigation document, SMIL media overlays), content collections and lazy
  content file references, cover detection, reading order, navigation trees,
  and strict/relaxed/ignore-all-errors option presets.
- Writer provides `EpubWriter.writeBook`/`writeBookToSink` for EPUB 2/3
  generation and repacking, plus `EpubBookBuilder`/`EpubChapter` for building
  new books with metadata, chapters, resources, navigation, and cover.
- Pure Dart inputs and outputs: bytes, streams, and `anio` `AsyncSource`/
  `AsyncSink`; no `dart:io` dependency.
