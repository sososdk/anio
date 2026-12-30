import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anepub/anepub.dart';
import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

EpubBook copyBook(
  EpubBook base, {
  String? title,
  EpubMetadata? metadata,
  List<EpubManifestItem>? manifestItems,
  List<EpubSpineItemRef>? spineItems,
  EpubContent? content,
  List<EpubLocalTextContentFile>? readingOrder,
  List<EpubNavigationItem>? navigation,
}) {
  final pkg = base.schema.package;
  final schema = EpubSchema(
    package: EpubPackage(
      uniqueIdentifier: pkg.uniqueIdentifier,
      epubVersion: pkg.epubVersion,
      metadata: metadata ?? pkg.metadata,
      manifest: EpubManifest(
        id: pkg.manifest.id,
        items: manifestItems ?? pkg.manifest.items,
      ),
      spine: EpubSpine(
        id: pkg.spine.id,
        pageProgressionDirection: pkg.spine.pageProgressionDirection,
        toc: pkg.spine.toc,
        items: spineItems ?? pkg.spine.items,
      ),
      guide: pkg.guide,
      collections: pkg.collections,
      id: pkg.id,
      textDirection: pkg.textDirection,
      prefix: pkg.prefix,
      language: pkg.language,
    ),
    packageFilePath: base.schema.packageFilePath,
    contentDirectoryPath: base.schema.contentDirectoryPath,
  );
  return EpubBook(
    title: title ?? base.title,
    author: base.author,
    authorList: base.authorList,
    description: base.description,
    coverImage: base.coverImage,
    readingOrder: readingOrder ?? base.readingOrder,
    navigation: navigation ?? base.navigation,
    schema: schema,
    content: content ?? base.content,
  );
}

EpubMetadata metadataWith(
  EpubMetadata base, {
  List<EpubMetadataTitle>? titles,
  List<EpubMetadataLanguage>? languages,
  List<EpubMetadataIdentifier>? identifiers,
}) => EpubMetadata(
  titles: titles ?? base.titles,
  creators: base.creators,
  subjects: base.subjects,
  descriptions: base.descriptions,
  publishers: base.publishers,
  contributors: base.contributors,
  dates: base.dates,
  types: base.types,
  formats: base.formats,
  identifiers: identifiers ?? base.identifiers,
  sources: base.sources,
  languages: languages ?? base.languages,
  relations: base.relations,
  coverages: base.coverages,
  rights: base.rights,
  links: base.links,
  metaItems: base.metaItems,
);

void main() {
  group('EpubBookBuilder + EpubWriter', () {
    test('builds and writes a valid EPUB 3 archive', () async {
      final builder =
          EpubBookBuilder(
              title: 'Built EPUB 3',
              authors: const ['Alice Author'],
              language: 'en',
              identifier: 'urn:uuid:built-3',
            )
            ..addAuthor('Bob Author', role: 'ill', fileAs: 'Author, Bob')
            ..addContributor('Carol Editor', role: 'edt')
            ..setPublisher('Build Press')
            ..setDescription('Built from scratch.')
            ..addSubject('Testing')
            ..addDate('2025-01-01', event: 'publication')
            ..addMeta(
              property: 'dcterms:modified',
              content: '2025-01-01T00:00:00Z',
            )
            ..addLink(
              href: 'https://example.com/meta.xml',
              mediaType: 'application/xml',
              properties: const [EpubMetadataLinkProperty.onix],
              relationships: const [EpubMetadataLinkRelationship.record],
              hrefLanguage: 'en',
            )
            ..addChapter(
              EpubChapter(
                title: 'Chapter 1',
                content: '<p>Hello chapter one</p>',
                children: [
                  EpubChapter(
                    title: 'Section 1.1',
                    content: '<p>Nested section</p>',
                  ),
                ],
              ),
            )
            ..addChapter(
              EpubChapter(
                title: 'Chapter 2',
                content: '<p>Hello chapter two</p>',
                includeInNavigation: false,
              ),
            )
            ..addTextResource('styles/main.css', 'p { color: red; }')
            ..addResource(
              'images/pic.png',
              coverPngBytes,
              mediaType: 'image/png',
            )
            ..setCover(coverPngBytes, path: 'images/cover.png');

      final book = builder.build();
      expect(book.title, 'Built EPUB 3');
      expect(book.author, 'Alice Author, Bob Author');
      expect(book.description, 'Built from scratch.');
      expect(book.coverImage, coverPngBytes);
      expect(book.readingOrder.length, 3);
      expect(book.navigation!.length, 1);
      expect(book.navigation!.first.nestedItems.single.title, 'Section 1.1');

      final bytes = await EpubWriter.writeBook(book);

      final zip = await ZipReader.openBytes(bytes);
      expect((await zip.readEntries()).first.name, 'mimetype');
      expect((await zip.readEntries()).first.compression, ZipCompression.store);
      final mimetype = await zip.readBytes((await zip.readEntries()).first);
      expect(utf8.decode(mimetype), 'application/epub+zip');
      expect(
        (await zip.readEntries()).map((e) => e.name),
        containsAll([
          'META-INF/container.xml',
          'OEBPS/content.opf',
          'OEBPS/nav.xhtml',
          'OEBPS/text/chapter_1.xhtml',
          'OEBPS/text/chapter_2.xhtml',
          'OEBPS/text/chapter_3.xhtml',
          'OEBPS/styles/main.css',
          'OEBPS/images/pic.png',
          'OEBPS/images/cover.png',
        ]),
      );
      expect(
        (await zip.readEntries()).any((e) => e.name.endsWith('.ncx')),
        isFalse,
      );
      final opf = utf8.decode(
        await zip.readBytes((await zip.findEntry('OEBPS/content.opf'))!),
      );
      expect(opf, contains('version="3.0"'));
      expect(opf, contains('unique-identifier="pub-id"'));
      expect(opf, contains('properties="cover-image"'));
      expect(opf, contains('properties="nav"'));
      expect(opf, contains('<dc:creator id="creator-2"'));
      expect(opf, contains('property="file-as"'));
      expect(opf, contains('property="role"'));
      expect(opf, contains('<dc:contributor id="contributor-1"'));
      expect(opf, contains('<meta property="dcterms:modified">'));
      expect(opf, contains('<link href="https://example.com/meta.xml"'));
      expect(opf, contains('rel="record"'));
      expect(opf, contains('properties="onix"'));
      final nav = utf8.decode(
        await zip.readBytes((await zip.findEntry('OEBPS/nav.xhtml'))!),
      );
      expect(nav, contains('epub:type="toc"'));
      expect(nav, contains('href="text/chapter_1.xhtml"'));
      expect(nav, contains('href="text/chapter_2.xhtml"'));
      expect(nav, contains('Section 1.1'));
      expect(nav, isNot(contains('Chapter 2')));
      await zip.close();

      final readBack = await EpubReader.readBook(bytes);
      expect(readBack.title, 'Built EPUB 3');
      expect(readBack.authorList, ['Alice Author', 'Bob Author']);
      expect(readBack.description, 'Built from scratch.');
      expect(readBack.coverImage, coverPngBytes);
      expect(readBack.schema.package.epubVersion, EpubVersion.epub3);
      expect(
        readBack.schema.package.metadata.titles.single.title,
        'Built EPUB 3',
      );
      expect(
        readBack.schema.package.metadata.creators.last.fileAs,
        'Author, Bob',
      );
      expect(readBack.schema.package.metadata.creators.last.role, 'ill');
      expect(readBack.schema.package.metadata.contributors.single.role, 'edt');
      expect(
        readBack.schema.package.metadata.subjects.single.subject,
        'Testing',
      );
      expect(
        readBack.schema.package.metadata.dates.single.event,
        'publication',
      );
      expect(
        readBack.schema.package.metadata.links.single.href,
        'https://example.com/meta.xml',
      );
      expect(readBack.readingOrder.length, 3);
      expect(
        readBack.readingOrder.first.content,
        contains('Hello chapter one'),
      );
      expect(
        readBack.readingOrder.first.content,
        contains('<title>Chapter 1</title>'),
      );
      expect(readBack.readingOrder.last.content, contains('Hello chapter two'));
      expect(readBack.content.css.local.single.content, 'p { color: red; }');
      expect(readBack.content.images.local.length, 2);
      expect(readBack.content.cover!.key, 'images/cover.png');
      expect(readBack.navigation!.single.title, 'Contents');
      expect(readBack.navigation!.single.nestedItems.length, 1);
      expect(readBack.navigation!.single.nestedItems.single.title, 'Chapter 1');
      expect(
        readBack.navigation!.single.nestedItems.single.nestedItems.single.title,
        'Section 1.1',
      );
      expect(
        readBack.content.navigationHtmlFile!.content,
        contains('epub:type="toc"'),
      );
    });

    test('builds and writes a valid EPUB 2 archive', () async {
      final builder =
          EpubBookBuilder(
              version: EpubVersion.epub2,
              title: 'Built EPUB 2',
              authors: const ['Legacy Author'],
              identifier: 'legacy-id',
            )
            ..setLanguage('fr')
            ..addChapter(
              EpubChapter(
                title: 'Chapitre 1',
                content: '<p>Bonjour</p>',
                children: [
                  EpubChapter(title: 'Section', content: '<p>Suite</p>'),
                ],
              ),
            )
            ..setCover(coverJpgBytes, path: 'cover.jpg');

      final book = builder.build();
      final bytes = await EpubWriter.writeBook(book);
      final zip = await ZipReader.openBytes(bytes);
      expect((await zip.readEntries()).first.name, 'mimetype');
      expect(
        (await zip.readEntries()).any((e) => e.name == 'OEBPS/nav.xhtml'),
        isFalse,
      );
      expect(
        (await zip.readEntries()).any((e) => e.name == 'OEBPS/toc.ncx'),
        isTrue,
      );
      final opf = utf8.decode(
        await zip.readBytes((await zip.findEntry('OEBPS/content.opf'))!),
      );
      expect(opf, contains('version="2.0"'));
      expect(opf, contains('toc="ncx"'));
      expect(opf, contains('<meta name="cover" content="cover-image"/>'));
      expect(opf, isNot(contains('properties="cover-image"')));
      final ncx = utf8.decode(
        await zip.readBytes((await zip.findEntry('OEBPS/toc.ncx'))!),
      );
      expect(ncx, contains('Chapitre 1'));
      expect(ncx, contains('Section'));
      expect(
        ncx,
        contains('<navPoint id="navPoint-1" playOrder="1" style="depth1">'),
      );
      await zip.close();

      final readBack = await EpubReader.readBook(bytes);
      expect(readBack.title, 'Built EPUB 2');
      expect(readBack.author, 'Legacy Author');
      expect(readBack.schema.package.epubVersion, EpubVersion.epub2);
      expect(readBack.schema.package.metadata.languages.single.language, 'fr');
      expect(readBack.coverImage, coverJpgBytes);
      expect(readBack.content.cover!.key, 'cover.jpg');
      expect(readBack.readingOrder.length, 2);
      expect(readBack.readingOrder.first.content, contains('Bonjour'));
      final navigation = readBack.navigation!;
      expect(navigation.length, 1);
      expect(navigation.single.title, 'Chapitre 1');
      expect(navigation.single.nestedItems.single.title, 'Section');
    });

    test('writes to an AsyncSink and closes it', () async {
      final builder = EpubBookBuilder(title: 'Sink Book', language: 'en')
        ..addChapter(EpubChapter(title: 'One', content: '<p>one</p>'));
      final book = builder.build();

      final controller = StreamController<List<int>>();
      final chunks = <int>[];
      final done = Completer<void>();
      controller.stream.listen(chunks.addAll, onDone: done.complete);
      await EpubWriter.writeBookToSink(book, controller.sink.asSink());
      await done.future;
      final bytes = Uint8List.fromList(chunks);
      final readBack = await EpubReader.readBook(bytes);
      expect(readBack.title, 'Sink Book');
      expect(readBack.readingOrder.single.content, contains('one'));
    });

    test('write options support zip64 and compression levels', () async {
      final book = (EpubBookBuilder(
        title: 'Options',
        language: 'en',
      )..addChapter(EpubChapter(title: 'One', content: '<p>one</p>'))).build();
      final zip64Bytes = await EpubWriter.writeBook(
        book,
        options: const EpubWriteOptions(zip64: true),
      );
      final zip = await ZipReader.openBytes(zip64Bytes);
      expect(zip.isZip64, isTrue);
      await zip.close();
      expect((await EpubReader.readBook(zip64Bytes)).title, 'Options');

      for (final level in [0, 9]) {
        final bytes = await EpubWriter.writeBook(
          book,
          options: EpubWriteOptions(compressionLevel: level),
        );
        expect((await EpubReader.readBook(bytes)).title, 'Options');
      }
      await expectLater(
        EpubWriter.writeBook(
          book,
          options: const EpubWriteOptions(compressionLevel: 10),
        ),
        throwsA(isA<RangeError>()),
      );
    });

    test('builder validates inputs and duplicate paths', () {
      expect(
        () => EpubBookBuilder(language: 'en')
          ..addChapter(EpubChapter(title: 'One', content: '<p>one</p>'))
          ..build(),
        throwsA(isA<EpubWriteException>()),
      );
      expect(
        () => EpubBookBuilder(title: 'No language')
          ..setLanguage('  ')
          ..addChapter(EpubChapter(title: 'One', content: '<p>one</p>'))
          ..build(),
        throwsA(isA<EpubWriteException>()),
      );
      expect(
        () => EpubBookBuilder(title: 'Dup', language: 'en')
          ..addChapter(EpubChapter(id: 'dup', title: 'One', content: '<p/>'))
          ..addChapter(EpubChapter(id: 'dup', title: 'Two', content: '<p/>'))
          ..build(),
        throwsA(isA<EpubWriteException>()),
      );
      expect(
        () => EpubBookBuilder(title: 'Dup', language: 'en')
          ..addChapter(
            EpubChapter(title: 'One', content: '<p/>', href: 'a.xhtml'),
          )
          ..addChapter(
            EpubChapter(title: 'Two', content: '<p/>', href: 'a.xhtml'),
          )
          ..build(),
        throwsA(isA<EpubWriteException>()),
      );
      expect(
        () =>
            EpubBookBuilder(title: 'Bad', language: 'en')
              ..addResource('../escape.png', coverPngBytes),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () =>
            EpubBookBuilder(title: 'Bad', language: 'en')
              ..addResource('/absolute.png', coverPngBytes),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () =>
            EpubBookBuilder(title: 'Bad', language: 'en')
              ..addResource('a\\\\b.png', coverPngBytes),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => EpubBookBuilder(title: 'Dup', language: 'en')
          ..addResource('a.png', coverPngBytes)
          ..addResource('a.png', coverPngBytes)
          ..build(),
        throwsA(isA<EpubWriteException>()),
      );
      expect(
        () => EpubBookBuilder(title: 'Bad', language: 'en')
          ..addChapter(
            EpubChapter(title: 'One', content: '<p/>', href: '../a.xhtml'),
          )
          ..build(),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('repacking existing books', () {
    test(
      'repacks EPUB 3 preserving metadata, guide, collections, and remote entries',
      () async {
        final original = await EpubReader.readBook(epub3Bytes());
        final bytes = await EpubWriter.writeBook(original);
        final zip = await ZipReader.openBytes(bytes);
        expect((await zip.readEntries()).first.name, 'mimetype');
        expect(
          (await zip.readEntries()).any((e) => e.name == 'OEBPS/nav.xhtml'),
          isTrue,
        );
        final opf = utf8.decode(
          await zip.readBytes((await zip.findEntry('OEBPS/content.opf'))!),
        );
        expect(opf, contains('unique-identifier="pub-id"'));
        expect(opf, contains('dir="ltr"'));
        expect(opf, contains('prefix="rendition:'));
        expect(opf, contains('xml:lang="en"'));
        expect(opf, contains('<dc:creator id="c1">'));
        expect(opf, contains('property="file-as">Doe, Jane</meta>'));
        expect(
          opf,
          contains('property="role" scheme="marc:relators">aut</meta>'),
        );
        expect(RegExp(r'property="file-as"').allMatches(opf).length, 2);
        expect(RegExp(r'property="role"').allMatches(opf).length, 2);
        expect(
          RegExp(r'refines="#c1" property="file-as"').allMatches(opf),
          hasLength(1),
        );
        expect(
          RegExp(r'refines="#c1" property="role"').allMatches(opf),
          hasLength(1),
        );
        expect(opf, contains('id="manifest1"'));
        expect(opf, contains('<dc:date id="d1">2024-01-02</dc:date>'));
        expect(opf, isNot(contains('event="publication"')));
        expect(opf, contains('property="event">publication</meta>'));
        expect(opf, contains('<dc:contributor id="ct1"'));
        expect(
          opf,
          contains('refines="#ct1" property="file-as">Editor, Ed</meta>'),
        );
        expect(opf, contains('refines="#ct1" property="role"'));
        expect(opf, contains('href="https://example.com/remote.css"'));
        expect(opf, contains('<collection role="index"'));
        expect(opf, contains('<collection role="nested"'));
        expect(
          opf,
          contains(
            '<reference type="cover" title="Cover" href="images/cover.png"/>',
          ),
        );
        expect(opf, contains('<itemref id="r1" idref="ch1"/>'));
        expect(opf, contains('properties="page-spread-left"'));
        expect(opf, contains('media-overlay="smil"'));
        expect(opf, contains('media-type="application/smil+xml"'));
        await zip.close();

        final readBack = await EpubReader.readBook(bytes);
        expect(readBack.title, 'Sample EPUB 3');
        expect(readBack.authorList, ['Jane Doe', 'John Smith']);
        expect(readBack.description, 'A sample book.');
        expect(readBack.coverImage, coverPngBytes);
        expect(
          readBack.schema.package.metadata.creators.first.fileAs,
          'Doe, Jane',
        );
        expect(readBack.schema.package.metadata.creators.first.role, 'aut');
        expect(
          readBack.schema.package.metadata.contributors.single.role,
          'edt',
        );
        expect(
          readBack.schema.package.metadata.contributors.single.fileAs,
          'Editor, Ed',
        );
        expect(
          readBack.schema.package.metadata.dates.single.event,
          'publication',
        );
        expect(readBack.schema.package.manifest.id, 'manifest1');
        expect(readBack.schema.package.metadata.links.single.properties, [
          EpubMetadataLinkProperty.onix,
        ]);
        expect(readBack.schema.package.metadata.links.single.relationships, [
          EpubMetadataLinkRelationship.record,
        ]);
        expect(
          readBack.schema.package.guide!.items.single.href,
          'images/cover.png',
        );
        expect(readBack.schema.package.collections.single.role, 'index');
        expect(
          readBack
              .schema
              .package
              .collections
              .single
              .nestedCollections
              .single
              .role,
          'nested',
        );
        expect(
          readBack.schema.package.collections.single.links.single.href,
          'https://example.com/col.xml',
        );
        expect(readBack.schema.package.spine.items.last.properties, [
          EpubSpineProperty.pageSpreadLeft,
        ]);
        expect(readBack.schema.mediaOverlays.length, 1);
        expect(
          readBack.content.css.remote.single.url,
          'https://example.com/remote.css',
        );
        expect(readBack.content.html.local.length, 3);
        expect(readBack.readingOrder.length, 2);
        expect(readBack.readingOrder.first.content, contains('Chapter 1 body'));
        final navigation = readBack.navigation!;
        expect(navigation.single.title, 'Contents');
        expect(navigation.single.nestedItems.first.title, 'Chapter 1');
        expect(
          navigation.single.nestedItems.first.nestedItems.single.link!.anchor,
          's1',
        );
      },
    );

    test(
      'repacks EPUB 2 preserving creator attributes, NCX, guide, and cover meta',
      () async {
        final original = await EpubReader.readBook(epub2Bytes());
        final bytes = await EpubWriter.writeBook(original);
        final zip = await ZipReader.openBytes(bytes);
        final opf = utf8.decode(
          await zip.readBytes((await zip.findEntry('OPS/content.opf'))!),
        );
        expect(opf, contains('version="2.0"'));
        expect(
          opf,
          contains('<dc:creator id="c1" file-as="Doe, Jane" role="aut">'),
        );
        expect(
          opf,
          contains('<dc:contributor id="ct1" file-as="Editor, Ed" role="edt">'),
        );
        expect(opf, contains('<dc:date event="publication">'));
        expect(opf, contains('scheme="ISBN"'));
        expect(opf, contains('<meta name="cover" content="cover-img"/>'));
        expect(opf, contains('<meta name="custom" content="value"/>'));
        expect(opf, contains('toc="ncx"'));
        expect(opf, contains('page-progression-direction="rtl"'));
        expect(opf, contains('linear="no"'));
        expect(
          opf,
          contains(
            '<reference type="cover" title="Cover" href="images/cover.jpg"/>',
          ),
        );
        expect(opf, isNot(contains('property="file-as"')));
        await zip.close();

        final readBack = await EpubReader.readBook(bytes);
        expect(readBack.title, 'Sample EPUB 2');
        expect(readBack.authorList, ['Jane Doe', 'John Smith']);
        expect(readBack.coverImage, coverJpgBytes);
        expect(
          readBack.schema.package.metadata.creators.first.fileAs,
          'Doe, Jane',
        );
        expect(readBack.schema.package.metadata.creators.first.role, 'aut');
        expect(
          readBack.schema.package.metadata.creators.last.fileAs,
          'Smith, John',
        );
        expect(
          readBack.schema.package.metadata.identifiers.single.scheme,
          'ISBN',
        );
        expect(
          readBack.schema.package.spine.pageProgressionDirection,
          EpubPageProgressionDirection.rtl,
        );
        expect(readBack.schema.package.spine.items.last.isLinear, isFalse);
        expect(readBack.schema.package.guide!.items.length, 2);
        expect(readBack.schema.epub2Ncx!.navMap.items.length, 2);
        expect(readBack.navigation!.length, 2);
        expect(
          readBack.navigation!.first.nestedItems.single.link!.anchor,
          's1',
        );
        expect(readBack.readingOrder.length, 2);
        expect(readBack.readingOrder.last.content, contains('Chapter 2 body'));
      },
    );
  });

  group('writer validation', () {
    test('requires title, language, identifier, and spine items', () async {
      final base = (EpubBookBuilder(
        title: 'Valid',
        language: 'en',
      )..addChapter(EpubChapter(title: 'One', content: '<p>one</p>'))).build();

      await expectLater(
        EpubWriter.writeBook(
          copyBook(
            base,
            metadata: metadataWith(
              base.schema.package.metadata,
              titles: const [EpubMetadataTitle(title: '  ')],
            ),
          ),
        ),
        throwsA(isA<EpubWriteException>()),
      );
      await expectLater(
        EpubWriter.writeBook(
          copyBook(
            base,
            metadata: metadataWith(
              base.schema.package.metadata,
              languages: const [],
            ),
          ),
        ),
        throwsA(isA<EpubWriteException>()),
      );
      await expectLater(
        EpubWriter.writeBook(
          copyBook(
            base,
            metadata: metadataWith(
              base.schema.package.metadata,
              identifiers: const [],
            ),
          ),
        ),
        throwsA(isA<EpubWriteException>()),
      );
      await expectLater(
        EpubWriter.writeBook(
          copyBook(base, spineItems: const [], readingOrder: const []),
        ),
        throwsA(isA<EpubWriteException>()),
      );
    });

    test(
      'rejects missing content files, reserved paths, dangling spine refs, and bad nav path',
      () async {
        final base =
            (EpubBookBuilder(
                  title: 'Valid',
                  language: 'en',
                )..addChapter(EpubChapter(title: 'One', content: '<p>one</p>')))
                .build();

        final ghost = EpubManifestItem(
          id: 'ghost',
          href: 'ghost.xhtml',
          mediaType: 'application/xhtml+xml',
        );
        await expectLater(
          EpubWriter.writeBook(
            copyBook(
              base,
              manifestItems: [...base.schema.package.manifest.items, ghost],
            ),
          ),
          throwsA(isA<EpubWriteException>()),
        );

        final reserved = EpubLocalTextContentFile(
          key: 'mimetype',
          contentType: EpubContentType.other,
          contentMimeType: 'application/octet-stream',
          filePath: 'mimetype',
          content: 'bad',
        );
        await expectLater(
          EpubWriter.writeBook(
            copyBook(
              base,
              content: EpubContent(
                allFiles: EpubContentCollection(local: [reserved]),
              ),
            ),
          ),
          throwsA(isA<EpubWriteException>()),
        );

        final dangling = EpubSpineItemRef(idRef: 'missing');
        await expectLater(
          EpubWriter.writeBook(copyBook(base, spineItems: [dangling])),
          throwsA(isA<EpubWriteException>()),
        );

        final missingOrderFile = EpubLocalTextContentFile(
          key: 'missing.xhtml',
          contentType: EpubContentType.xhtml11,
          contentMimeType: 'application/xhtml+xml',
          filePath: 'OEBPS/missing.xhtml',
          content: '<html/>',
        );
        await expectLater(
          EpubWriter.writeBook(
            copyBook(
              base,
              spineItems: const [],
              readingOrder: [missingOrderFile],
            ),
          ),
          throwsA(isA<EpubWriteException>()),
        );

        final badNav = EpubManifestItem(
          id: 'nav',
          href: 'content.opf',
          mediaType: 'application/xhtml+xml',
          properties: const [EpubManifestProperty.nav],
        );
        await expectLater(
          EpubWriter.writeBook(
            copyBook(
              base,
              manifestItems: [...base.schema.package.manifest.items, badNav],
            ),
          ),
          throwsA(isA<EpubWriteException>()),
        );
      },
    );

    test('does not emit unknown text direction', () async {
      final base = (EpubBookBuilder(
        title: 'Dir',
        language: 'en',
      )..addChapter(EpubChapter(title: 'One', content: '<p>one</p>'))).build();
      final pkg = base.schema.package;
      final schema = EpubSchema(
        package: EpubPackage(
          uniqueIdentifier: pkg.uniqueIdentifier,
          epubVersion: pkg.epubVersion,
          metadata: pkg.metadata,
          manifest: pkg.manifest,
          spine: pkg.spine,
          textDirection: EpubTextDirection.unknown,
        ),
        packageFilePath: base.schema.packageFilePath,
        contentDirectoryPath: base.schema.contentDirectoryPath,
      );
      final book = EpubBook(
        title: base.title,
        author: base.author,
        authorList: base.authorList,
        readingOrder: base.readingOrder,
        navigation: base.navigation,
        schema: schema,
        content: base.content,
      );
      final bytes = await EpubWriter.writeBook(book);
      final zip = await ZipReader.openBytes(bytes);
      final opf = utf8.decode(
        await zip.readBytes((await zip.findEntry('OEBPS/content.opf'))!),
      );
      expect(opf, isNot(contains('dir="unknown"')));
      await zip.close();
    });

    test('rejects control characters in resource and archive paths', () async {
      expect(
        () =>
            EpubBookBuilder(title: 'Bad', language: 'en')
              ..addResource('bad\u0001.png', coverPngBytes),
        throwsA(isA<ArgumentError>()),
      );
      final base = (EpubBookBuilder(
        title: 'Valid',
        language: 'en',
      )..addChapter(EpubChapter(title: 'One', content: '<p>one</p>'))).build();
      final badFile = EpubLocalTextContentFile(
        key: 'bad.xhtml',
        contentType: EpubContentType.xhtml11,
        contentMimeType: 'application/xhtml+xml',
        filePath: 'OEBPS/bad\u0001.xhtml',
        content: '<html/>',
      );
      await expectLater(
        EpubWriter.writeBook(
          copyBook(
            base,
            content: EpubContent(
              allFiles: EpubContentCollection(
                local: [...base.content.allFiles.local, badFile],
              ),
            ),
          ),
        ),
        throwsA(isA<EpubWriteException>()),
      );
    });
  });

  group('additional writer round-trips', () {
    test('round-trips spaces and non-ASCII paths in EPUB 3', () async {
      final builder =
          EpubBookBuilder(
              title: 'Unicode Book',
              authors: const ['作者'],
              language: 'zh',
              identifier: 'urn:uuid:unicode',
            )
            ..addChapter(
              EpubChapter(
                title: '第一章',
                href: 'text/第 1 章.xhtml',
                content: '<p>你好，世界</p>',
              ),
            )
            ..setIdentifier('urn:uuid:unicode', scheme: 'ISBN')
            ..addTextResource('styles/my style.css', 'p { color: blue; }')
            ..setCover(coverPngBytes, path: 'images/my cover.png');
      final bytes = await EpubWriter.writeBook(builder.build());
      final zip = await ZipReader.openBytes(bytes);
      expect(
        (await zip.readEntries()).map((entry) => entry.name),
        containsAll([
          'OEBPS/text/第 1 章.xhtml',
          'OEBPS/styles/my style.css',
          'OEBPS/images/my cover.png',
        ]),
      );
      final opf = utf8.decode(
        await zip.readBytes((await zip.findEntry('OEBPS/content.opf'))!),
      );
      expect(opf, contains('href="text/%E7%AC%AC%201%20%E7%AB%A0.xhtml"'));
      expect(opf, contains('href="styles/my%20style.css"'));
      expect(opf, contains('href="images/my%20cover.png"'));
      expect(opf, isNot(contains('scheme="ISBN"')));
      expect(
        opf,
        contains('refines="#pub-id" property="identifier-type">ISBN</meta>'),
      );
      final nav = utf8.decode(
        await zip.readBytes((await zip.findEntry('OEBPS/nav.xhtml'))!),
      );
      expect(nav, contains('href="text/%E7%AC%AC%201%20%E7%AB%A0.xhtml"'));
      await zip.close();

      final readBack = await EpubReader.readBook(bytes);
      expect(readBack.title, 'Unicode Book');
      expect(readBack.coverImage, coverPngBytes);
      expect(
        readBack.schema.package.metadata.identifiers.single.scheme,
        'ISBN',
      );
      expect(readBack.readingOrder.single.content, contains('你好，世界'));
      expect(
        readBack.navigation!.single.nestedItems.first.link!.contentFilePath,
        'OEBPS/text/第 1 章.xhtml',
      );
    });

    test('round-trips spaces and non-ASCII paths in EPUB 2 NCX', () async {
      final builder =
          EpubBookBuilder(
            version: EpubVersion.epub2,
            title: 'Legacy Unicode',
            language: 'zh',
            identifier: 'urn:uuid:legacy-unicode',
          )..addChapter(
            EpubChapter(
              title: '第一章',
              href: 'text/第 1 章.xhtml',
              content: '<p>正文</p>',
            ),
          );
      final bytes = await EpubWriter.writeBook(builder.build());
      final zip = await ZipReader.openBytes(bytes);
      final ncx = utf8.decode(
        await zip.readBytes((await zip.findEntry('OEBPS/toc.ncx'))!),
      );
      expect(ncx, contains('src="text/%E7%AC%AC%201%20%E7%AB%A0.xhtml"'));
      await zip.close();

      final readBack = await EpubReader.readBook(bytes);
      expect(readBack.readingOrder.single.content, contains('正文'));
      expect(
        readBack.navigation!.single.link!.contentFilePath,
        'OEBPS/text/第 1 章.xhtml',
      );
    });

    test('round-trips empty and spaced content directory paths', () async {
      EpubBook makeBook(String directory) {
        final prefix = directory.isEmpty ? '' : '$directory/';
        final chapter = EpubLocalTextContentFile(
          key: 'ch.xhtml',
          contentType: EpubContentType.xhtml11,
          contentMimeType: 'application/xhtml+xml',
          filePath: '${prefix}ch.xhtml',
          content:
              '<html xmlns="http://www.w3.org/1999/xhtml">'
              '<body><p>Root chapter</p></body></html>',
        );
        final schema = EpubSchema(
          package: EpubPackage(
            uniqueIdentifier: 'pub-id',
            epubVersion: EpubVersion.epub3,
            metadata: const EpubMetadata(
              titles: [EpubMetadataTitle(title: 'Root Book')],
              languages: [EpubMetadataLanguage(language: 'en')],
              identifiers: [
                EpubMetadataIdentifier(
                  identifier: 'urn:uuid:root',
                  id: 'pub-id',
                ),
              ],
            ),
            manifest: const EpubManifest(
              items: [
                EpubManifestItem(
                  id: 'ch',
                  href: 'ch.xhtml',
                  mediaType: 'application/xhtml+xml',
                ),
              ],
            ),
            spine: const EpubSpine(items: [EpubSpineItemRef(idRef: 'ch')]),
          ),
          packageFilePath: '${prefix}content.opf',
          contentDirectoryPath: directory,
        );
        return EpubBook(
          title: 'Root Book',
          author: '',
          readingOrder: [chapter],
          navigation: const [],
          schema: schema,
          content: EpubContent(
            html: EpubContentCollection(local: [chapter]),
            allFiles: EpubContentCollection(local: [chapter]),
          ),
        );
      }

      final rootBytes = await EpubWriter.writeBook(makeBook(''));
      final rootZip = await ZipReader.openBytes(rootBytes);
      expect(
        (await rootZip.readEntries()).map((entry) => entry.name),
        containsAll(['content.opf', 'ch.xhtml', 'nav.xhtml']),
      );
      expect(
        (await rootZip.readEntries()).any(
          (entry) => entry.name.startsWith('OEBPS/'),
        ),
        isFalse,
      );
      final rootContainer = utf8.decode(
        await rootZip.readBytes(
          (await rootZip.findEntry('META-INF/container.xml'))!,
        ),
      );
      expect(rootContainer, contains('full-path="content.opf"'));
      await rootZip.close();
      final rootBook = await EpubReader.readBook(rootBytes);
      expect(rootBook.schema.packageFilePath, 'content.opf');
      expect(rootBook.schema.contentDirectoryPath, '');
      expect(rootBook.readingOrder.single.content, contains('Root chapter'));

      final spacedBytes = await EpubWriter.writeBook(makeBook('My Books'));
      final spacedZip = await ZipReader.openBytes(spacedBytes);
      expect(
        (await spacedZip.readEntries()).map((entry) => entry.name),
        containsAll([
          'My Books/content.opf',
          'My Books/ch.xhtml',
          'My Books/nav.xhtml',
        ]),
      );
      final spacedContainer = utf8.decode(
        await spacedZip.readBytes(
          (await spacedZip.findEntry('META-INF/container.xml'))!,
        ),
      );
      expect(spacedContainer, contains('full-path="My%20Books/content.opf"'));
      await spacedZip.close();
      final spacedBook = await EpubReader.readBook(spacedBytes);
      expect(spacedBook.schema.packageFilePath, 'My Books/content.opf');
      expect(spacedBook.schema.contentDirectoryPath, 'My Books');
      expect(spacedBook.readingOrder.single.content, contains('Root chapter'));
    });

    test('round-trips EPUB 3.1 packages', () async {
      final builder = EpubBookBuilder(
        version: EpubVersion.epub31,
        title: 'EPUB 3.1',
        language: 'en',
        identifier: 'urn:uuid:epub31',
      )..addChapter(EpubChapter(title: 'One', content: '<p>31</p>'));
      final bytes = await EpubWriter.writeBook(builder.build());
      final zip = await ZipReader.openBytes(bytes);
      final opf = utf8.decode(
        await zip.readBytes((await zip.findEntry('OEBPS/content.opf'))!),
      );
      expect(opf, contains('version="3.1"'));
      expect(
        (await zip.readEntries()).any(
          (entry) => entry.name == 'OEBPS/nav.xhtml',
        ),
        isTrue,
      );
      await zip.close();
      final readBack = await EpubReader.readBook(bytes);
      expect(readBack.schema.package.epubVersion, EpubVersion.epub31);
      expect(readBack.readingOrder.single.content, contains('31'));
    });

    test(
      'omits EPUB 3 spine toc pointing to a missing manifest item',
      () async {
        final base =
            (EpubBookBuilder(
                  title: 'Toc',
                  language: 'en',
                )..addChapter(EpubChapter(title: 'One', content: '<p>one</p>')))
                .build();
        final pkg = base.schema.package;
        final schema = EpubSchema(
          package: EpubPackage(
            uniqueIdentifier: pkg.uniqueIdentifier,
            epubVersion: pkg.epubVersion,
            metadata: pkg.metadata,
            manifest: pkg.manifest,
            spine: EpubSpine(toc: 'missing-ncx', items: pkg.spine.items),
          ),
          packageFilePath: base.schema.packageFilePath,
          contentDirectoryPath: base.schema.contentDirectoryPath,
        );
        final book = EpubBook(
          title: base.title,
          author: base.author,
          authorList: base.authorList,
          readingOrder: base.readingOrder,
          navigation: base.navigation,
          schema: schema,
          content: base.content,
        );
        final bytes = await EpubWriter.writeBook(book);
        final zip = await ZipReader.openBytes(bytes);
        final opf = utf8.decode(
          await zip.readBytes((await zip.findEntry('OEBPS/content.opf'))!),
        );
        expect(opf, isNot(contains('toc="missing-ncx"')));
        await zip.close();
        final readBack = await EpubReader.readBook(bytes);
        expect(readBack.schema.package.spine.toc, isNull);
      },
    );
  });
}
