# Changelog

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
