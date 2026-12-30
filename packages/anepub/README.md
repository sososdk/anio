# anepub

Note: `anepub` is not published to pub.dev (`publish_to: none`).

Pure Dart, cross-platform, asynchronous EPUB 2 and EPUB 3 reader and writer,
modeled on [VersOne.Epub](https://github.com/vers-one/EpubReader) and built on
[`anzip`](../anzip), [`anio`](../anio), and `package:xml`.

The package has no `dart:io` dependency: books are opened from `Uint8List`,
`Stream<List<int>>`, or `anio` `AsyncSource`, and written to `Uint8List` or
`anio` `AsyncSink`.

## Features

- **Lazy and eager reading** — `EpubReader.openBook*` returns an `EpubBookRef`
  that holds the archive open and loads content on demand; `EpubReader.readBook*`
  loads all content into an immutable `EpubBook` and closes the archive.
- **VersOne-style schema** — `EpubSchema` exposes the parsed OPF package
  (`EpubPackage`, metadata, manifest, spine, guide, EPUB 3 collections),
  EPUB 2 NCX (`Epub2Ncx`), EPUB 3 navigation document (`Epub3NavDocument`),
  and SMIL media overlays (`EpubSmil`).
- **Content model** — `EpubContent` / `EpubContentRef` group local and remote
  content into `html`, `css`, `images`, `fonts`, `audio`, and `allFiles`
  collections with key/path/URL lookups. Local content is read lazily from the
  archive; remote content is downloaded through an optional
  `EpubContentDownloader`.
- **Cover, reading order, and navigation** — cover detection follows VersOne
  order (EPUB 3 `cover-image` property, EPUB 2 `meta name="cover"`, EPUB 2
  guide `cover`), reading order follows the spine, and navigation is built from
  the EPUB 2 NCX `navMap` or the EPUB 3 `nav` with `epub:type="toc"`.
- **Reader options and presets** — `EpubReaderOptions.withPreset` supports
  `strict` (default), `relaxed`, and `ignoreAllErrors`, and every sub-reader
  has fine-grained options mirroring VersOne.Epub.
- **Writing** — `EpubBookBuilder` + `EpubChapter` build a new book with
  metadata, chapters, resources, navigation, and cover. `EpubWriter.writeBook`
  and `EpubWriter.writeBookToSink` write EPUB 2 or EPUB 3 archives (including
  repacking an existing `EpubBook`). The writer emits `mimetype` as the first
  ZIP entry with Store compression, `META-INF/container.xml`, the OPF package,
  a generated EPUB 3 navigation document or EPUB 2 NCX, and all content files.

## Quick start

### Reading

```dart
import 'package:anepub/anepub.dart';

final bytes = /* Uint8List containing an EPUB file */;

// Lazy: keep the archive open and read on demand.
final ref = await EpubReader.openBook(bytes);
print('${ref.title} by ${ref.author}');
final cover = await ref.readCover();
final chapters = await ref.getReadingOrder();
for (final chapter in chapters) {
  print(await chapter.readContent());
}
final navigation = await ref.getNavigation();
await ref.close();

// Eager: load everything and close the archive automatically.
final book = await EpubReader.readBook(bytes);
print(book.readingOrder.map((f) => f.key).toList());
```

Inputs can also be supplied with `openBookFromBytes`, `openBookFromStream`,
`openBookFromSource`, and the matching `readBook*` methods.

### Options

```dart
final options = EpubReaderOptions.withPreset(EpubReaderOptionsPreset.relaxed);
final ref = await EpubReader.openBook(
  bytes,
  options: EpubReaderOptions(
    packageReaderOptions: options.packageReaderOptions,
    navigationReaderOptions: options.navigationReaderOptions,
    remoteContentDownloader: (uri) async => await myDownload(uri),
  ),
);
```

### Writing

```dart
final builder = EpubBookBuilder(
  version: EpubVersion.epub3, // or EpubVersion.epub2
  title: 'My Book',
  authors: const ['Jane Doe'],
  language: 'en',
  identifier: 'urn:uuid:...',
)
  ..addChapter(
    EpubChapter(
      title: 'Chapter 1',
      content: '<p>Hello EPUB!</p>',
      children: [EpubChapter(title: 'Section 1.1', content: '<p>Nested</p>')],
    ),
  )
  ..addTextResource('styles/main.css', 'body { font-family: sans-serif; }')
  ..setCover(coverBytes, path: 'images/cover.png');

final book = builder.build();
final bytes = await EpubWriter.writeBook(book);
await EpubWriter.writeBookToSink(book, sink);
```

An existing `EpubBook` read with `EpubReader.readBook` can be written back
with `EpubWriter.writeBook`; local content files are repacked, metadata,
guide, collections, spine properties, and media overlays are preserved, and
the navigation document or NCX is regenerated from `book.navigation`.

## Behavior notes

- EPUB archives are buffered in memory for reading; `openBook*` keeps a
  `ZipReader` over the supplied bytes and `EpubBookRef.close()` releases it.
  Reading from a closed reference throws `StateError`.
- Manifest hrefs are percent-decoded once at parse time; NCX content sources,
  guide references, and EPUB 3 navigation anchor hrefs are split into path and
  fragment at `#` *before* percent-decoding each part, so `%23` inside a file
  name is not confused with an anchor separator. Archive lookups also tolerate
  percent-encoded ZIP entry names. Remote manifest and guide hrefs retain their
  original raw URI for writing and remote content references, while the parsed
  `href` remains decoded. Remote SMIL manifest items are not loaded as local
  SMIL files (they remain listed in remote content collections).
- `EpubReaderOptions.remoteContentDownloader` is the cross-platform
  replacement for VersOne's `ContentDownloaderOptions`. When it is `null`,
  remote files are still listed in `content.*.remote` but reading them throws
  `EpubContentException`; eager reading leaves their `content` as `null`.
- Writing validates that the book has a title, language, identifier, and at
  least one spine item. The OPF is written to
  `${contentDirectoryPath}/content.opf` (`content.opf` when the content
  directory is empty). EPUB 2 books get a generated NCX and a `meta
  name="cover"` entry; EPUB 3 books get a generated XHTML navigation document.
- Writer paths (`EpubChapter.href`, resource paths, and parsed content hrefs)
  are decoded literal paths; do not percent-encode them in `EpubBookBuilder`.
  The writer percent-encodes path segments (including `#`, `?`, spaces, and
  non-ASCII characters) and encodes fragments separately per OCF while keeping
  ZIP entry names as literal UTF-8 paths, and the reader decodes them when
  parsing. EPUB 3 refinements (`file-as`, `role`, `event`, `identifier-type`)
  are emitted as `<meta refines>` elements and deduplicated when repacking,
  `manifest@id` is preserved, unrecognized property/`rel` tokens are retained,
  and auto-generated manifest, builder, and metadata IDs avoid all explicit IDs
  in the package. Remote covers are matched by their original raw remote URI.
- Exception types mirror VersOne.Epub: `EpubContainerException` for container
  and package file/XML errors, `EpubPackageException` for OPF structure
  errors, `Epub2NcxException`, `Epub3NavException`, `EpubSmilException`,
  `EpubContentException`, `EpubContentCollectionException`,
  `EpubContentCollectionRefException`, and `EpubWriteException` (all derive
  from `EpubException`).

## Platform support

The library is pure Dart and works on the VM and in web runtimes
(`dart2js` and `dart2wasm`, Chrome and Node.js). It never imports `dart:io`.

## License

MIT
