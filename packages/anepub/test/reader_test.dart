import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anepub/anepub.dart';
import 'package:anio/anio.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('EpubReader EPUB 3', () {
    test(
      'openBook parses schema, content refs, cover, reading order, and navigation',
      () async {
        final ref = await EpubReader.openBook(epub3Bytes());
        addTearDown(ref.close);

        expect(ref.title, 'Sample EPUB 3');
        expect(ref.author, 'Jane Doe, John Smith');
        expect(ref.authorList, ['Jane Doe', 'John Smith']);
        expect(ref.description, 'A sample book.');

        final schema = ref.schema;
        expect(schema.package.epubVersion, EpubVersion.epub3);
        expect(schema.packageFilePath, 'OEBPS/content.opf');
        expect(schema.contentDirectoryPath, 'OEBPS');
        expect(schema.package.uniqueIdentifier, 'pub-id');
        expect(schema.package.id, 'pkg');
        expect(schema.package.textDirection, EpubTextDirection.ltr);
        expect(
          schema.package.prefix,
          'rendition: http://www.idpf.org/vocab/rendition/#',
        );
        expect(schema.package.language, 'en');

        final metadata = schema.package.metadata;
        expect(metadata.titles.map((t) => t.title), [
          'Sample EPUB 3',
          'Second Title',
        ]);
        expect(metadata.titles.first.id, 't1');
        expect(metadata.creators.length, 2);
        expect(metadata.creators.first.creator, 'Jane Doe');
        expect(metadata.creators.first.fileAs, 'Doe, Jane');
        expect(metadata.creators.first.role, 'aut');
        expect(metadata.creators.last.creator, 'John Smith');
        expect(metadata.creators.last.fileAs, isNull);
        expect(metadata.creators.last.role, isNull);
        expect(metadata.contributors.single.contributor, 'Ed Editor');
        expect(metadata.contributors.single.fileAs, 'Editor, Ed');
        expect(metadata.contributors.single.role, 'edt');
        expect(metadata.subjects.single.subject, 'Fiction');
        expect(metadata.descriptions.single.description, 'A sample book.');
        expect(metadata.publishers.single.publisher, 'Example Press');
        expect(metadata.dates.single.date, '2024-01-02');
        expect(metadata.dates.single.event, 'publication');
        expect(metadata.types.single.type, 'Text');
        expect(metadata.formats.single.format, 'application/epub+zip');
        expect(metadata.identifiers.single.identifier, 'urn:uuid:12345');
        expect(metadata.identifiers.single.id, 'pub-id');
        expect(metadata.identifiers.single.scheme, isNull);
        expect(metadata.sources.single.source, 'https://example.com/source');
        expect(metadata.languages.single.language, 'en');
        expect(metadata.relations.single.relation, 'rel');
        expect(metadata.coverages.single.coverage, 'World');
        expect(metadata.rights.single.rights, 'All rights reserved');
        expect(metadata.metaItems.length, 3);
        expect(
          metadata.metaItems
              .where((m) => m.property == 'dcterms:modified')
              .single
              .content,
          '2024-01-02T00:00:00Z',
        );
        final link = metadata.links.single;
        expect(link.href, 'https://example.com/meta.xml');
        expect(link.relationships, [EpubMetadataLinkRelationship.record]);
        expect(link.properties, [EpubMetadataLinkProperty.onix]);
        expect(link.mediaType, 'application/xml');
        expect(link.hrefLanguage, 'en');

        final manifest = schema.package.manifest;
        expect(manifest.items.length, 10);
        final navItem = manifest.items.singleWhere((i) => i.id == 'nav');
        expect(navItem.properties, [EpubManifestProperty.nav]);
        final ch1Item = manifest.items.singleWhere((i) => i.id == 'ch1');
        expect(ch1Item.href, 'text/chapter 1.xhtml');
        final ch2Item = manifest.items.singleWhere((i) => i.id == 'ch2');
        expect(ch2Item.mediaOverlay, 'smil');
        expect(ch2Item.properties, [EpubManifestProperty.svg]);
        final coverItem = manifest.items.singleWhere((i) => i.id == 'cover');
        expect(coverItem.properties, [EpubManifestProperty.coverImage]);

        expect(schema.package.manifest.id, 'manifest1');
        final spine = schema.package.spine;
        expect(spine.id, 'spine1');
        expect(spine.toc, isNull);
        expect(
          spine.pageProgressionDirection,
          EpubPageProgressionDirection.ltr,
        );
        expect(spine.items.length, 2);
        expect(spine.items.first.id, 'r1');
        expect(spine.items.first.idRef, 'ch1');
        expect(spine.items.first.isLinear, isTrue);
        expect(spine.items.last.idRef, 'ch2');
        expect(spine.items.last.isLinear, isTrue);
        expect(spine.items.last.properties, [EpubSpineProperty.pageSpreadLeft]);

        expect(schema.package.guide!.items.single.type, 'cover');
        expect(schema.package.guide!.items.single.title, 'Cover');
        expect(schema.package.guide!.items.single.href, 'images/cover.png');

        final collection = schema.package.collections.single;
        expect(collection.role, 'index');
        expect(collection.id, 'col1');
        expect(collection.textDirection, EpubTextDirection.ltr);
        expect(collection.language, 'en');
        expect(collection.metadata!.titles.single.title, 'Index');
        expect(collection.links.single.relationships, [
          EpubMetadataLinkRelationship.record,
        ]);
        expect(collection.nestedCollections.single.role, 'nested');
        expect(
          collection.nestedCollections.single.metadata!.titles.single.title,
          'Nested',
        );

        expect(schema.epub2Ncx, isNull);
        final navDoc = schema.epub3NavDocument!;
        expect(navDoc.filePath, 'OEBPS/nav.xhtml');
        expect(navDoc.navs.length, 2);
        final toc = navDoc.navs.first;
        expect(toc.type, EpubStructuralSemanticsProperty.toc);
        expect(toc.isHidden, isFalse);
        expect(toc.head, 'Contents');
        expect(toc.ol.lis.length, 3);
        final firstLi = toc.ol.lis.first;
        expect(firstLi.anchor!.href, 'text/chapter 1.xhtml');
        expect(firstLi.anchor!.text, 'Chapter 1');
        expect(
          firstLi.childOl!.lis.single.anchor!.href,
          'text/chapter2.xhtml#s1',
        );
        expect(firstLi.childOl!.lis.single.anchor!.title, 'Section title');
        expect(toc.ol.lis[1].span!.text, 'Part 2');
        expect(toc.ol.lis[2].anchor!.href, isNull);
        expect(toc.ol.lis[2].anchor!.text, 'No Href');
        final landmarks = navDoc.navs.last;
        expect(landmarks.type, EpubStructuralSemanticsProperty.landmarks);
        expect(landmarks.isHidden, isTrue);
        expect(
          landmarks.ol.lis.single.anchor!.type,
          EpubStructuralSemanticsProperty.bodymatter,
        );

        expect(schema.mediaOverlays.length, 1);
        final smil = schema.mediaOverlays.single;
        expect(smil.id, 'smil1');
        expect(smil.version, EpubSmilVersion.smil3);
        expect(smil.epubPrefix, isNotNull);
        expect(smil.head!.metadata!.rawItems.length, 2);
        expect(smil.body.id, 'b1');
        expect(smil.body.epubTypes, [
          EpubStructuralSemanticsProperty.bodymatter,
        ]);
        expect(smil.body.epubTextRef, 'text/chapter%201.xhtml');
        expect(smil.body.seqs.single.id, 's1');
        final par = smil.body.seqs.single.pars.single;
        expect(par.id, 'p1');
        expect(par.epubTypes, [EpubStructuralSemanticsProperty.chapter]);
        expect(par.text!.id, 'tx1');
        expect(par.text!.src, 'text/chapter%201.xhtml#p1');
        expect(par.audio!.id, 'au1');
        expect(par.audio!.src, 'audio/sample.mp3');
        expect(par.audio!.clipBegin, '0s');
        expect(par.audio!.clipEnd, '5s');

        final content = ref.content;
        expect(content.cover!.key, 'images/cover.png');
        expect(content.cover!.contentType, EpubContentType.imagePng);
        expect(content.cover!.filePath, 'OEBPS/images/cover.png');
        expect(content.navigationHtmlFile!.key, 'nav.xhtml');
        expect(content.html.local.map((f) => f.key), [
          'nav.xhtml',
          'text/chapter 1.xhtml',
          'text/chapter2.xhtml',
        ]);
        expect(content.css.local.single.key, 'styles/main.css');
        expect(content.css.remote.single.url, 'https://example.com/remote.css');
        expect(content.images.local.single.key, 'images/cover.png');
        expect(content.images.remote.single.url, 'https://example.com/pic.jpg');
        expect(content.fonts.local.single.key, 'fonts/font.woff2');
        expect(content.audio.local.single.key, 'audio/sample.mp3');
        expect(content.allFiles.local.length, 8);
        expect(content.allFiles.remote.length, 2);
        expect(
          content.allFiles.getLocalFileRefByKey('styles/main.css').contentType,
          EpubContentType.css,
        );
        expect(
          content.allFiles
              .findLocalFileRefByFilePath('OEBPS/text/chapter 1.xhtml')!
              .key,
          'text/chapter 1.xhtml',
        );
        expect(
          content.allFiles
              .getRemoteFileRefByUrl('https://example.com/pic.jpg')
              .contentType,
          EpubContentType.imageJpeg,
        );
        expect(
          await content.html.local.first.readContent(),
          contains('epub:type="toc"'),
        );
        expect(
          await content.allFiles
              .getLocalFileRefByKey('text/chapter 1.xhtml')
              .readContentAsText(),
          contains('Chapter 1 body'),
        );
        expect(await content.cover!.readContentAsBytes(), coverPngBytes);
        expect(await ref.readCover(), coverPngBytes);

        final order = await ref.getReadingOrder();
        expect(order.map((f) => f.key), [
          'text/chapter 1.xhtml',
          'text/chapter2.xhtml',
        ]);
        expect(await order.first.readContent(), contains('Chapter 1 body'));

        final navigation = (await ref.getNavigation())!;
        expect(navigation.length, 1);
        final tocHeader = navigation.single;
        expect(tocHeader.type, EpubNavigationItemType.header);
        expect(tocHeader.title, 'Contents');
        expect(tocHeader.link, isNull);
        expect(tocHeader.nestedItems.length, 3);
        final chapter1 = tocHeader.nestedItems.first;
        expect(chapter1.type, EpubNavigationItemType.link);
        expect(chapter1.title, 'Chapter 1');
        expect(chapter1.link!.contentFileUrl, 'text/chapter 1.xhtml');
        expect(chapter1.link!.contentFilePath, 'OEBPS/text/chapter 1.xhtml');
        expect(chapter1.link!.anchor, isNull);
        expect(chapter1.contentFileRef!.key, 'text/chapter 1.xhtml');
        expect(chapter1.nestedItems.single.title, 'Section 1.1');
        expect(chapter1.nestedItems.single.link!.anchor, 's1');
        expect(
          chapter1.nestedItems.single.link!.contentFilePath,
          'OEBPS/text/chapter2.xhtml',
        );
        final part = tocHeader.nestedItems[1];
        expect(part.type, EpubNavigationItemType.header);
        expect(part.title, 'Part 2');
        expect(part.nestedItems.single.title, 'Chapter 2');
        final noHref = tocHeader.nestedItems[2];
        expect(noHref.type, EpubNavigationItemType.header);
        expect(noHref.title, 'No Href');
        expect(noHref.nestedItems, isEmpty);
      },
    );

    test('readBook loads all content eagerly', () async {
      final book = await EpubReader.readBook(epub3Bytes());
      expect(book.title, 'Sample EPUB 3');
      expect(book.author, 'Jane Doe, John Smith');
      expect(book.description, 'A sample book.');
      expect(book.coverImage, coverPngBytes);
      expect(book.readingOrder.length, 2);
      expect(book.readingOrder.first.content, contains('Chapter 1 body'));
      expect(book.readingOrder.last.content, contains('Chapter 2 body'));
      expect(book.content.cover!.content, coverPngBytes);
      expect(book.content.navigationHtmlFile!.content, contains('epub:type'));
      expect(book.content.html.local.length, 3);
      expect(book.content.html.remote, isEmpty);
      expect(book.content.css.local.single.content, 'body { color: black; }');
      expect(book.content.images.local.single.content, coverPngBytes);
      expect(book.content.fonts.local.single.content, fontBytes);
      expect(book.content.audio.local.single.content, audioBytes);
      expect(book.content.allFiles.local.length, 8);
      expect(book.content.allFiles.remote.length, 2);
      expect(book.content.css.remote.single.content, isNull);
      expect(book.content.images.remote.single.content, isNull);
      final navigation = book.navigation!;
      expect(navigation.single.title, 'Contents');
      expect(
        navigation.single.nestedItems.first.contentFile!.content,
        contains('Chapter 1 body'),
      );
    });

    test('opens from bytes, stream, and AsyncSource', () async {
      final bytes = epub3Bytes();

      final fromBytes = await EpubReader.openBookFromBytes(bytes);
      expect(fromBytes.title, 'Sample EPUB 3');
      await fromBytes.close();

      final fromStream = await EpubReader.openBookFromStream(
        Stream<List<int>>.fromIterable([
          bytes.sublist(0, 40),
          bytes.sublist(40, 400),
          bytes.sublist(400),
        ]),
      );
      expect(fromStream.title, 'Sample EPUB 3');
      await fromStream.close();

      final fromSource = await EpubReader.openBookFromSource(
        Stream<List<int>>.value(bytes).asSource(),
      );
      expect(fromSource.title, 'Sample EPUB 3');
      await fromSource.close();

      final eagerFromBytes = await EpubReader.readBookFromBytes(bytes);
      expect(eagerFromBytes.title, 'Sample EPUB 3');

      final eagerFromStream = await EpubReader.readBookFromStream(
        Stream<List<int>>.fromIterable([
          bytes.sublist(0, 10),
          bytes.sublist(10),
        ]),
      );
      expect(eagerFromStream.coverImage, coverPngBytes);

      final eagerFromSource = await EpubReader.readBookFromSource(
        Stream<List<int>>.value(bytes).asSource(),
      );
      expect(eagerFromSource.readingOrder.length, 2);
    });

    test('downloads remote content with a custom downloader', () async {
      final calls = <String>[];
      final options = EpubReaderOptions(
        remoteContentDownloader: (uri) async {
          calls.add(uri.toString());
          if (uri.path.endsWith('.css')) {
            return utf8.encode('remote { color: red; }');
          }
          return Uint8List.fromList([9, 9, 9]);
        },
      );
      final ref = await EpubReader.openBook(epub3Bytes(), options: options);
      expect(
        await ref.content.css.remote.single.readContentAsText(),
        'remote { color: red; }',
      );
      expect(await ref.content.images.remote.single.readContentAsBytes(), [
        9,
        9,
        9,
      ]);
      expect(calls, [
        'https://example.com/remote.css',
        'https://example.com/pic.jpg',
      ]);
      await ref.close();

      calls.clear();
      final book = await EpubReader.readBook(epub3Bytes(), options: options);
      expect(book.content.css.remote.single.content, 'remote { color: red; }');
      expect(book.content.images.remote.single.content, [9, 9, 9]);
      expect(calls.length, 2);
    });

    test('wraps remote downloader failures in EpubContentException', () async {
      final options = EpubReaderOptions(
        remoteContentDownloader: (uri) async {
          throw StateError('network down');
        },
      );
      final ref = await EpubReader.openBook(epub3Bytes(), options: options);
      await expectLater(
        ref.content.css.remote.single.readContentAsText(),
        throwsA(
          isA<EpubContentException>().having(
            (e) => e.cause,
            'cause',
            isA<StateError>(),
          ),
        ),
      );
      await ref.close();
      await expectLater(
        EpubReader.readBook(epub3Bytes(), options: options),
        throwsA(isA<EpubContentException>()),
      );
    });

    test('readBook fails when only some remote downloads fail', () async {
      var cssCalls = 0;
      final options = EpubReaderOptions(
        remoteContentDownloader: (uri) async {
          if (uri.path.endsWith('.css')) {
            cssCalls++;
            return utf8.encode('remote { color: red; }');
          }
          throw StateError('image unavailable');
        },
      );
      await expectLater(
        EpubReader.readBook(epub3Bytes(), options: options),
        throwsA(
          isA<EpubContentException>().having(
            (e) => e.cause,
            'cause',
            isA<StateError>(),
          ),
        ),
      );
      expect(cssCalls, 1);
    });

    test(
      'remote content without downloader throws EpubContentException',
      () async {
        final ref = await EpubReader.openBook(epub3Bytes());
        await expectLater(
          ref.content.css.remote.single.readContentAsText(),
          throwsA(isA<EpubContentException>()),
        );
        await ref.close();
      },
    );

    test(
      'closing a book reference is idempotent and prevents further reads',
      () async {
        final ref = await EpubReader.openBook(epub3Bytes());
        expect(ref.isClosed, isFalse);
        await ref.close();
        expect(ref.isClosed, isTrue);
        await ref.close();
        expect(() => ref.readCover(), throwsStateError);
        expect(() => ref.getReadingOrder(), throwsStateError);
        expect(() => ref.getNavigation(), throwsStateError);
      },
    );
  });

  group('EpubReader EPUB 2', () {
    test(
      'openBook parses NCX, metadata, cover, reading order, and navigation',
      () async {
        final ref = await EpubReader.openBook(epub2Bytes());
        addTearDown(ref.close);

        expect(ref.title, 'Sample EPUB 2');
        expect(ref.author, 'Jane Doe, John Smith');
        expect(ref.authorList, ['Jane Doe', 'John Smith']);
        expect(ref.description, isNull);

        final schema = ref.schema;
        expect(schema.package.epubVersion, EpubVersion.epub2);
        expect(schema.packageFilePath, 'OPS/package.opf');
        expect(schema.contentDirectoryPath, 'OPS');
        expect(schema.package.uniqueIdentifier, 'bookid');

        final metadata = schema.package.metadata;
        expect(metadata.titles.single.title, 'Sample EPUB 2');
        expect(metadata.creators.length, 2);
        expect(metadata.creators.first.fileAs, 'Doe, Jane');
        expect(metadata.creators.first.role, 'aut');
        expect(metadata.creators.last.fileAs, 'Smith, John');
        expect(metadata.creators.last.role, 'aut');
        expect(metadata.contributors.single.fileAs, 'Editor, Ed');
        expect(metadata.contributors.single.role, 'edt');
        expect(metadata.dates.single.event, 'publication');
        expect(metadata.identifiers.single.scheme, 'ISBN');
        expect(metadata.identifiers.single.id, 'bookid');
        expect(metadata.metaItems.length, 4);
        expect(
          metadata.metaItems.singleWhere((m) => m.name == 'cover').content,
          'cover-img',
        );
        expect(
          metadata.metaItems.singleWhere((m) => m.name == 'custom').content,
          'value',
        );

        final spine = schema.package.spine;
        expect(spine.id, 'spine');
        expect(spine.toc, 'ncx');
        expect(
          spine.pageProgressionDirection,
          EpubPageProgressionDirection.rtl,
        );
        expect(spine.items.length, 2);
        expect(spine.items.first.id, 'r1');
        expect(spine.items.first.isLinear, isTrue);
        expect(spine.items.last.isLinear, isFalse);
        expect(spine.items.last.properties, [EpubSpineProperty.pageSpreadLeft]);
        expect(schema.package.guide!.items.length, 2);
        expect(schema.package.guide!.items.first.type, 'cover');
        expect(schema.package.guide!.items.last.href, 'text/ch1.xhtml');

        expect(schema.epub3NavDocument, isNull);
        expect(schema.mediaOverlays, isEmpty);
        final ncx = schema.epub2Ncx!;
        expect(ncx.filePath, 'OPS/toc.ncx');
        expect(ncx.head.metaItems.length, 2);
        expect(ncx.head.metaItems.first.name, 'dtb:uid');
        expect(ncx.head.metaItems.first.content, '978-0-00-000000-0');
        expect(ncx.docTitle, 'Sample EPUB 2');
        expect(ncx.docAuthors, ['Jane Doe']);
        expect(ncx.navMap.items.length, 2);
        final firstPoint = ncx.navMap.items.first;
        expect(firstPoint.id, 'np1');
        expect(firstPoint.classAttribute, 'chapter');
        expect(firstPoint.playOrder, '1');
        expect(firstPoint.navigationLabels.single.text, 'Chapter 1');
        expect(firstPoint.content.source, 'text/ch1.xhtml');
        expect(firstPoint.childNavigationPoints.single.id, 'np1-1');
        expect(
          firstPoint.childNavigationPoints.single.content.source,
          'text/ch1.xhtml#s1',
        );
        expect(ncx.pageList!.items.single.type, Epub2NcxPageTargetType.normal);
        expect(ncx.pageList!.items.single.value, '1');
        expect(ncx.navLists.single.id, 'nl1');
        expect(
          ncx.navLists.single.navigationLabels.single.text,
          'Illustrations',
        );
        expect(
          ncx.navLists.single.navigationTargets.single.content!.source,
          'text/ch2.xhtml',
        );

        final content = ref.content;
        expect(content.cover!.key, 'images/cover.jpg');
        expect(content.cover!.contentType, EpubContentType.imageJpeg);
        expect(content.navigationHtmlFile, isNull);
        expect(content.html.local.map((f) => f.key), [
          'text/ch1.xhtml',
          'text/ch2.xhtml',
        ]);
        expect(content.css.local.single.key, 'styles.css');
        expect(await ref.readCover(), coverJpgBytes);

        final order = await ref.getReadingOrder();
        expect(order.map((f) => f.key), ['text/ch1.xhtml', 'text/ch2.xhtml']);

        final navigation = (await ref.getNavigation())!;
        expect(navigation.length, 2);
        final item1 = navigation.first;
        expect(item1.type, EpubNavigationItemType.link);
        expect(item1.title, 'Chapter 1');
        expect(item1.link!.contentFileUrl, 'text/ch1.xhtml');
        expect(item1.link!.contentFilePath, 'OPS/text/ch1.xhtml');
        expect(item1.contentFileRef!.key, 'text/ch1.xhtml');
        expect(item1.nestedItems.single.title, 'Section 1.1');
        expect(item1.nestedItems.single.link!.anchor, 's1');
        expect(navigation.last.title, 'Chapter 2');
        expect(navigation.last.nestedItems, isEmpty);
      },
    );

    test('readBook loads EPUB 2 content eagerly', () async {
      final book = await EpubReader.readBook(epub2Bytes());
      expect(book.title, 'Sample EPUB 2');
      expect(book.coverImage, coverJpgBytes);
      expect(book.readingOrder.length, 2);
      expect(book.readingOrder.first.content, contains('Chapter 1 body'));
      expect(book.readingOrder.last.content, contains('Chapter 2 body'));
      expect(book.navigation!.length, 2);
      expect(
        book.navigation!.first.contentFile!.content,
        contains('Chapter 1 body'),
      );
      expect(book.content.cover!.content, coverJpgBytes);
      expect(book.content.allFiles.local.length, 5);
    });
  });

  group('cover detection', () {
    test('EPUB 3 falls back to EPUB 2 cover metadata', () async {
      var opf = epub3Opf.replaceFirst(' properties="cover-image"', '');
      opf = opf.replaceFirst(
        '<meta property="dcterms:modified">',
        '<meta name="cover" content="cover"/>\n    '
            '<meta property="dcterms:modified">',
      );
      final ref = await EpubReader.openBook(epub3With(opf: opf));
      expect(ref.content.cover!.key, 'images/cover.png');
      await ref.close();
    });

    test(
      'EPUB 2 falls back to guide cover and resolves relative hrefs',
      () async {
        var opf = epub2Opf.replaceFirst(
          '    <meta name="cover" content="cover-img"/>\n',
          '',
        );
        opf = opf.replaceFirst(
          '<reference type="cover" title="Cover" href="images/cover.jpg"/>',
          '<reference type="cover" title="Cover" href="./images/cover.jpg#frag"/>',
        );
        final ref = await EpubReader.openBook(epub2With(opf: opf));
        expect(ref.content.cover!.key, 'images/cover.jpg');
        await ref.close();
      },
    );

    test('EPUB 2 ignores missing cover metadata content with option', () async {
      var opf = epub2Opf.replaceFirst(
        '<meta name="cover" content="cover-img"/>',
        '<meta name="cover" content="  "/>',
      );
      opf = opf.replaceFirst(
        '  <guide>\n'
            '    <reference type="cover" title="Cover" href="images/cover.jpg"/>\n'
            '    <reference type="text" title="Start" href="text/ch1.xhtml"/>\n'
            '  </guide>\n',
        '',
      );
      await expectLater(
        EpubReader.openBook(epub2With(opf: opf)),
        throwsA(isA<EpubPackageException>()),
      );
      final ref = await EpubReader.openBook(
        epub2With(opf: opf),
        options: const EpubReaderOptions(
          bookCoverReaderOptions: BookCoverReaderOptions(
            epub2MetadataIgnoreMissingContent: true,
          ),
        ),
      );
      expect(ref.content.cover, isNull);
      expect(await ref.readCover(), isNull);
      await ref.close();
    });

    test(
      'EPUB 2 ignores missing cover manifest item with option and uses guide',
      () async {
        final opf = epub2Opf.replaceFirst(
          '<meta name="cover" content="cover-img"/>',
          '<meta name="cover" content="missing-id"/>',
        );
        await expectLater(
          EpubReader.openBook(epub2With(opf: opf)),
          throwsA(isA<EpubPackageException>()),
        );
        final ref = await EpubReader.openBook(
          epub2With(opf: opf),
          options: const EpubReaderOptions(
            bookCoverReaderOptions: BookCoverReaderOptions(
              epub2MetadataIgnoreMissingManifestItem: true,
            ),
          ),
        );
        expect(ref.content.cover!.key, 'images/cover.jpg');
        await ref.close();
      },
    );

    test('EPUB 3 ignores non-image cover-image property with option', () async {
      var opf = epub3Opf.replaceFirst(' properties="cover-image"', '');
      opf = opf.replaceFirst(
        '<item id="ch1" href="text/chapter%201.xhtml" media-type="application/xhtml+xml"/>',
        '<item id="ch1" href="text/chapter%201.xhtml" media-type="application/xhtml+xml" properties="cover-image"/>',
      );
      opf = opf.replaceFirst(
        '  <guide>\n'
            '    <reference type="cover" title="Cover" href="images/cover.png"/>\n'
            '  </guide>\n',
        '',
      );
      await expectLater(
        EpubReader.openBook(epub3With(opf: opf)),
        throwsA(isA<EpubPackageException>()),
      );
      final ref = await EpubReader.openBook(
        epub3With(opf: opf),
        options: const EpubReaderOptions(
          bookCoverReaderOptions: BookCoverReaderOptions(
            epub3IgnoreMissingContentFile: true,
          ),
        ),
      );
      expect(ref.content.cover, isNull);
      await ref.close();
    });

    test('remote guide cover throws unless ignored', () async {
      var opf = epub2Opf.replaceFirst(
        '    <meta name="cover" content="cover-img"/>\n',
        '',
      );
      opf = opf.replaceFirst(
        '    <item id="css" href="styles.css" media-type="text/css"/>',
        '    <item id="css" href="styles.css" media-type="text/css"/>\n'
            '    <item id="remote-cover" href="https://example.com/cover.jpg" media-type="image/jpeg"/>',
      );
      opf = opf.replaceFirst(
        '<reference type="cover" title="Cover" href="images/cover.jpg"/>',
        '<reference type="cover" title="Cover" href="https://example.com/cover.jpg"/>',
      );
      await expectLater(
        EpubReader.openBook(epub2With(opf: opf)),
        throwsA(isA<EpubPackageException>()),
      );
      final ref = await EpubReader.openBook(
        epub2With(opf: opf),
        options: const EpubReaderOptions(
          bookCoverReaderOptions: BookCoverReaderOptions(
            ignoreRemoteContentFileError: true,
          ),
        ),
      );
      expect(ref.content.cover, isNull);
      await ref.close();
    });
  });

  group('reader options and presets', () {
    test('relaxed preset ignores missing EPUB 2 spine toc', () async {
      final opf = epub2Opf.replaceFirst(' toc="ncx"', '');
      await expectLater(
        EpubReader.openBook(epub2With(opf: opf)),
        throwsA(isA<EpubPackageException>()),
      );
      final ref = await EpubReader.openBook(
        epub2With(opf: opf),
        options: EpubReaderOptions.withPreset(EpubReaderOptionsPreset.relaxed),
      );
      expect(ref.schema.epub2Ncx, isNull);
      expect(ref.schema.package.spine.toc, isNull);
      expect(await ref.getNavigation(), isNull);
      await ref.close();
    });

    test(
      'relaxed preset skips navigation items with missing content',
      () async {
        final ncx = epub2Ncx.replaceFirst(
          '<content src="text/ch2.xhtml"/>',
          '<content src="text/missing.xhtml"/>',
        );
        final bytes = epub2With(ncx: ncx);
        final strictRef = await EpubReader.openBook(bytes);
        await expectLater(
          strictRef.getNavigation(),
          throwsA(isA<Epub2NcxException>()),
        );
        await strictRef.close();

        final relaxedRef = await EpubReader.openBook(
          bytes,
          options: EpubReaderOptions.withPreset(
            EpubReaderOptionsPreset.relaxed,
          ),
        );
        final navigation = (await relaxedRef.getNavigation())!;
        expect(navigation.map((i) => i.title), ['Chapter 1']);
        await relaxedRef.close();
      },
    );

    test('relaxed preset skips navigation points without ids', () async {
      final ncx = epub2Ncx.replaceFirst(
        '<navPoint id="np2" playOrder="3">',
        '<navPoint playOrder="3">',
      );
      final bytes = epub2With(ncx: ncx);
      await expectLater(
        EpubReader.openBook(bytes),
        throwsA(isA<Epub2NcxException>()),
      );
      final ref = await EpubReader.openBook(
        bytes,
        options: EpubReaderOptions.withPreset(EpubReaderOptionsPreset.relaxed),
      );
      expect(ref.schema.epub2Ncx!.navMap.items.length, 1);
      await ref.close();
    });

    test('ignoreAllErrors salvages a book with a missing container', () async {
      final bytes = buildEpub({'OEBPS/random.txt': 'not an epub structure'});
      await expectLater(
        EpubReader.openBook(bytes),
        throwsA(isA<EpubContainerException>()),
      );
      final ref = await EpubReader.openBook(
        bytes,
        options: EpubReaderOptions.withPreset(
          EpubReaderOptionsPreset.ignoreAllErrors,
        ),
      );
      expect(ref.title, '');
      expect(ref.author, '');
      expect(ref.schema.package.epubVersion, EpubVersion.epub2);
      expect(ref.content.allFiles.local, isEmpty);
      expect(await ref.readCover(), isNull);
      expect(await ref.getReadingOrder(), isEmpty);
      expect(await ref.getNavigation(), isNull);
      await ref.close();
    });

    test('missing content file error is ignored at read time', () async {
      final bytes = epub3With(remove: {'OEBPS/text/chapter2.xhtml'});
      final ref = await EpubReader.openBook(bytes);
      final chapter2 = ref.content.allFiles.findLocalFileRefByKey(
        'text/chapter2.xhtml',
      )!;
      await expectLater(
        chapter2.readContentAsText(),
        throwsA(isA<EpubContentException>()),
      );
      await ref.close();

      final ignoredRef = await EpubReader.openBook(
        bytes,
        options: const EpubReaderOptions(
          contentReaderOptions: ContentReaderOptions(
            ignoreMissingFileError: true,
          ),
        ),
      );
      expect(
        await ignoredRef.content.allFiles
            .getLocalFileRefByKey('text/chapter2.xhtml')
            .readContentAsText(),
        '',
      );
      await ignoredRef.close();

      await expectLater(
        EpubReader.readBook(bytes),
        throwsA(isA<EpubContentException>()),
      );
      final book = await EpubReader.readBook(
        bytes,
        options: const EpubReaderOptions(
          contentReaderOptions: ContentReaderOptions(
            ignoreMissingFileError: true,
          ),
        ),
      );
      expect(book.readingOrder.last.content, '');
    });

    test('spine reader options control missing and non-document items', () async {
      final missingManifestOpf = epub3Opf.replaceFirst(
        '<item id="ch1" href="text/chapter%201.xhtml" media-type="application/xhtml+xml"/>',
        '',
      );
      final missingBytes = epub3With(opf: missingManifestOpf);
      final ref = await EpubReader.openBook(missingBytes);
      await expectLater(
        ref.getReadingOrder(),
        throwsA(isA<EpubPackageException>()),
      );
      await ref.close();
      final relaxed = await EpubReader.openBook(
        missingBytes,
        options: const EpubReaderOptions(
          spineReaderOptions: SpineReaderOptions(
            ignoreMissingManifestItems: true,
          ),
        ),
      );
      expect((await relaxed.getReadingOrder()).map((f) => f.key), [
        'text/chapter2.xhtml',
      ]);
      await relaxed.close();

      final nonDocOpf = epub3Opf.replaceFirst(
        '<itemref id="r1" idref="ch1"/>\n    <itemref idref="ch2" properties="page-spread-left"/>',
        '<itemref idref="css"/>',
      );
      expect(nonDocOpf, isNot(epub3Opf));
      final nonDocBytes = epub3With(opf: nonDocOpf);
      final nonDocRef = await EpubReader.openBook(nonDocBytes);
      await expectLater(
        nonDocRef.getReadingOrder(),
        throwsA(isA<EpubPackageException>()),
      );
      await nonDocRef.close();
      final ignoreNonDoc = await EpubReader.openBook(
        nonDocBytes,
        options: const EpubReaderOptions(
          spineReaderOptions: SpineReaderOptions(
            ignoreContentFileIsNotContentDocumentError: true,
          ),
        ),
      );
      expect(await ignoreNonDoc.getReadingOrder(), isEmpty);
      await ignoreNonDoc.close();

      final remoteSpineOpf = epub3Opf
          .replaceFirst(
            '<item id="remote-css" href="https://example.com/remote.css" media-type="text/css"/>',
            '<item id="remote-css" href="https://example.com/remote.css" media-type="text/css"/>\n'
                '    <item id="remote-html" href="https://example.com/page.xhtml" media-type="application/xhtml+xml"/>',
          )
          .replaceFirst(
            '<itemref idref="ch2" properties="page-spread-left"/>',
            '<itemref idref="remote-html"/>',
          );
      final remoteBytes = epub3With(opf: remoteSpineOpf);
      final remoteRef = await EpubReader.openBook(remoteBytes);
      await expectLater(
        remoteRef.getReadingOrder(),
        throwsA(isA<EpubPackageException>()),
      );
      await remoteRef.close();
      final skipRemote = await EpubReader.openBook(
        remoteBytes,
        options: const EpubReaderOptions(
          spineReaderOptions: SpineReaderOptions(
            skipSpineItemsReferencingRemoteContent: true,
          ),
        ),
      );
      expect((await skipRemote.getReadingOrder()).map((f) => f.key), [
        'text/chapter 1.xhtml',
      ]);
      await skipRemote.close();
    });

    test('metadata link options skip or ignore invalid links', () async {
      final noHref = epub3Opf.replaceFirst(
        '<link href="https://example.com/meta.xml" rel="record" media-type="application/xml" properties="onix" hreflang="en"/>',
        '<link rel="record"/>',
      );
      await expectLater(
        EpubReader.openBook(epub3With(opf: noHref)),
        throwsA(isA<EpubPackageException>()),
      );
      final skipped = await EpubReader.openBook(
        epub3With(opf: noHref),
        options: const EpubReaderOptions(
          metadataReaderOptions: MetadataReaderOptions(
            skipLinksWithoutHrefs: true,
          ),
        ),
      );
      expect(skipped.schema.package.metadata.links, isEmpty);
      await skipped.close();

      final noRel = epub3Opf.replaceFirst(
        '<link href="https://example.com/meta.xml" rel="record" media-type="application/xml" properties="onix" hreflang="en"/>',
        '<link href="https://example.com/meta.xml"/>',
      );
      await expectLater(
        EpubReader.openBook(epub3With(opf: noRel)),
        throwsA(isA<EpubPackageException>()),
      );
      final ignored = await EpubReader.openBook(
        epub3With(opf: noRel),
        options: const EpubReaderOptions(
          metadataReaderOptions: MetadataReaderOptions(
            ignoreLinkWithoutRelError: true,
          ),
        ),
      );
      expect(
        ignored.schema.package.metadata.links.single.relationships,
        isEmpty,
      );
      await ignored.close();
    });

    test('duplicate manifest ids and hrefs can be skipped', () async {
      final dupId = epub3Opf.replaceFirst(
        '<item id="css" href="styles/main.css" media-type="text/css"/>',
        '<item id="css" href="styles/main.css" media-type="text/css"/>\n'
            '    <item id="css" href="styles/extra.css" media-type="text/css"/>',
      );
      await expectLater(
        EpubReader.openBook(epub3With(opf: dupId)),
        throwsA(isA<EpubPackageException>()),
      );
      final skipId = await EpubReader.openBook(
        epub3With(opf: dupId),
        options: const EpubReaderOptions(
          packageReaderOptions: PackageReaderOptions(
            skipDuplicateManifestItemIds: true,
          ),
        ),
      );
      expect(
        skipId.schema.package.manifest.items.where((i) => i.id == 'css').length,
        1,
      );
      await skipId.close();

      final dupHref = epub3Opf.replaceFirst(
        '<item id="css" href="styles/main.css" media-type="text/css"/>',
        '<item id="css" href="styles/main.css" media-type="text/css"/>\n'
            '    <item id="css2" href="styles/main.css" media-type="text/css"/>',
      );
      await expectLater(
        EpubReader.openBook(epub3With(opf: dupHref)),
        throwsA(isA<EpubPackageException>()),
      );
      final skipHref = await EpubReader.openBook(
        epub3With(opf: dupHref),
        options: const EpubReaderOptions(
          packageReaderOptions: PackageReaderOptions(
            skipDuplicateManifestHrefs: true,
          ),
        ),
      );
      expect(
        skipHref.schema.package.manifest.items
            .where((i) => i.href == 'styles/main.css')
            .length,
        1,
      );
      await skipHref.close();
    });

    test(
      'duplicate content file paths can be skipped by content options',
      () async {
        final opf = epub3Opf.replaceFirst(
          '<item id="css" href="styles/main.css" media-type="text/css"/>',
          '<item id="css" href="styles/main.css" media-type="text/css"/>\n'
              '    <item id="css2" href="styles/./main.css" media-type="text/css"/>',
        );
        final bytes = epub3With(opf: opf);
        await expectLater(
          EpubReader.openBook(bytes),
          throwsA(isA<EpubPackageException>()),
        );
        final ref = await EpubReader.openBook(
          bytes,
          options: const EpubReaderOptions(
            contentReaderOptions: ContentReaderOptions(
              skipItemsWithDuplicateFilePaths: true,
            ),
          ),
        );
        expect(ref.content.css.local.length, 1);
        await ref.close();
      },
    );

    test(
      'skipInvalidCollections skips top-level and nested invalid collections',
      () async {
        final opf = epub3Opf.replaceFirst(
          '<collection role="nested">',
          '<collection id="bad">',
        );
        await expectLater(
          EpubReader.openBook(epub3With(opf: opf)),
          throwsA(isA<EpubPackageException>()),
        );
        final ref = await EpubReader.openBook(
          epub3With(opf: opf),
          options: const EpubReaderOptions(
            packageReaderOptions: PackageReaderOptions(
              skipInvalidCollections: true,
            ),
          ),
        );
        expect(ref.schema.package.collections.length, 1);
        expect(
          ref.schema.package.collections.single.nestedCollections,
          isEmpty,
        );
        await ref.close();
      },
    );
  });

  group('container and package errors', () {
    test('invalid ZIP archive throws EpubReaderException', () async {
      await expectLater(
        EpubReader.openBook(Uint8List.fromList([1, 2, 3, 4])),
        throwsA(isA<EpubReaderException>()),
      );
    });

    test('missing or invalid container file', () async {
      final missing = buildEpub({});
      await expectLater(
        EpubReader.openBook(missing),
        throwsA(isA<EpubContainerException>()),
      );
      final invalid = buildEpub({'META-INF/container.xml': '<container'});
      await expectLater(
        EpubReader.openBook(invalid),
        throwsA(isA<EpubContainerException>()),
      );
      final noPath = buildEpub({
        'META-INF/container.xml':
            '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
            '<rootfiles/></container>',
      });
      await expectLater(
        EpubReader.openBook(noPath),
        throwsA(isA<EpubContainerException>()),
      );
      final ignored = await EpubReader.openBook(
        missing,
        options: EpubReaderOptions.withPreset(
          EpubReaderOptionsPreset.ignoreAllErrors,
        ),
      );
      expect(ignored.title, '');
      await ignored.close();
    });

    test('package document errors', () async {
      final missingPackage = buildEpub({
        'META-INF/container.xml': epub3Container,
      });
      await expectLater(
        EpubReader.openBook(missingPackage),
        throwsA(isA<EpubContainerException>()),
      );
      final ignoredPackage = await EpubReader.openBook(
        missingPackage,
        options: const EpubReaderOptions(
          packageReaderOptions: PackageReaderOptions(
            ignoreMissingPackageFile: true,
          ),
        ),
      );
      expect(ignoredPackage.schema.package.metadata.titles, isEmpty);
      await ignoredPackage.close();

      final invalidXml = epub3With(opf: '<package');
      await expectLater(
        EpubReader.openBook(invalidXml),
        throwsA(isA<EpubContainerException>()),
      );
      final ignoredXml = await EpubReader.openBook(
        invalidXml,
        options: const EpubReaderOptions(
          packageReaderOptions: PackageReaderOptions(
            ignorePackageFileIsNotValidXmlError: true,
          ),
        ),
      );
      expect(ignoredXml.schema.package.manifest.items, isEmpty);
      await ignoredXml.close();

      final noPackage = epub3With(opf: '<foo/>');
      await expectLater(
        EpubReader.openBook(noPackage),
        throwsA(isA<EpubPackageException>()),
      );
      final ignoredNode = await EpubReader.openBook(
        noPackage,
        options: const EpubReaderOptions(
          packageReaderOptions: PackageReaderOptions(
            ignoreMissingPackageNode: true,
          ),
        ),
      );
      expect(ignoredNode.title, '');
      await ignoredNode.close();

      final noMetadata = epub3Opf.replaceFirst(
        RegExp(r'  <metadata>.*?  </metadata>\n', dotAll: true),
        '',
      );
      await expectLater(
        EpubReader.openBook(epub3With(opf: noMetadata)),
        throwsA(isA<EpubPackageException>()),
      );
      final noManifest = epub3Opf.replaceFirst(
        RegExp(r'  <manifest.*?</manifest>\n', dotAll: true),
        '',
      );
      await expectLater(
        EpubReader.openBook(epub3With(opf: noManifest)),
        throwsA(isA<EpubPackageException>()),
      );
      final noSpine = epub3Opf.replaceFirst(
        RegExp(r'  <spine.*?</spine>\n', dotAll: true),
        '',
      );
      await expectLater(
        EpubReader.openBook(epub3With(opf: noSpine)),
        throwsA(isA<EpubPackageException>()),
      );
      final ignoreMissingNodes = await EpubReader.openBook(
        epub3With(opf: noMetadata),
        options: const EpubReaderOptions(
          packageReaderOptions: PackageReaderOptions(
            ignoreMissingMetadataNode: true,
            ignoreMissingManifestNode: true,
            ignoreMissingSpineNode: true,
          ),
        ),
      );
      expect(ignoreMissingNodes.schema.package.metadata.titles, isEmpty);
      await ignoreMissingNodes.close();
    });

    test('version missing or unsupported with fallback option', () async {
      final noVersion = epub3Opf.replaceFirst('version="3.0"', '');
      await expectLater(
        EpubReader.openBook(epub3With(opf: noVersion)),
        throwsA(isA<EpubPackageException>()),
      );
      final fallback = await EpubReader.openBook(
        epub3With(opf: noVersion),
        options: const EpubReaderOptions(
          packageReaderOptions: PackageReaderOptions(
            fallbackEpubVersion: EpubVersion.epub3,
          ),
        ),
      );
      expect(fallback.schema.package.epubVersion, EpubVersion.epub3);
      await fallback.close();

      final badVersion = epub3Opf.replaceFirst(
        'version="3.0"',
        'version="9.9"',
      );
      await expectLater(
        EpubReader.openBook(epub3With(opf: badVersion)),
        throwsA(isA<EpubPackageException>()),
      );
      final fallbackBad = await EpubReader.openBook(
        epub3With(opf: badVersion),
        options: const EpubReaderOptions(
          packageReaderOptions: PackageReaderOptions(
            fallbackEpubVersion: EpubVersion.epub3,
          ),
        ),
      );
      expect(fallbackBad.schema.package.epubVersion, EpubVersion.epub3);
      await fallbackBad.close();
      final fallbackEpub2 = await EpubReader.openBook(
        epub3With(opf: badVersion),
        options: const EpubReaderOptions(
          packageReaderOptions: PackageReaderOptions(
            fallbackEpubVersion: EpubVersion.epub2,
            ignoreMissingToc: true,
          ),
        ),
      );
      expect(fallbackEpub2.schema.package.epubVersion, EpubVersion.epub2);
      await fallbackEpub2.close();
    });
  });

  group('EPUB 2 NCX errors and options', () {
    test('missing toc manifest item and file', () async {
      final missingItem = epub2Opf.replaceFirst(' toc="ncx"', ' toc="nope"');
      await expectLater(
        EpubReader.openBook(epub2With(opf: missingItem)),
        throwsA(isA<Epub2NcxException>()),
      );
      final ignoreItem = await EpubReader.openBook(
        epub2With(opf: missingItem),
        options: const EpubReaderOptions(
          epub2NcxReaderOptions: Epub2NcxReaderOptions(
            ignoreMissingTocManifestItemError: true,
          ),
        ),
      );
      expect(ignoreItem.schema.epub2Ncx, isNull);
      await ignoreItem.close();

      final missingFile = epub2With(remove: {'OPS/toc.ncx'});
      await expectLater(
        EpubReader.openBook(missingFile),
        throwsA(isA<Epub2NcxException>()),
      );
      final ignoreFile = await EpubReader.openBook(
        missingFile,
        options: const EpubReaderOptions(
          epub2NcxReaderOptions: Epub2NcxReaderOptions(
            ignoreMissingTocFileError: true,
          ),
        ),
      );
      expect(ignoreFile.schema.epub2Ncx, isNull);
      await ignoreFile.close();
    });

    test('invalid NCX XML and missing elements', () async {
      await expectLater(
        EpubReader.openBook(epub2With(ncx: '<ncx>')),
        throwsA(isA<Epub2NcxException>()),
      );
      final ignoreXml = await EpubReader.openBook(
        epub2With(ncx: '<ncx>'),
        options: const EpubReaderOptions(
          epub2NcxReaderOptions: Epub2NcxReaderOptions(
            ignoreTocFileIsNotValidXmlError: true,
          ),
        ),
      );
      expect(ignoreXml.schema.epub2Ncx, isNull);
      await ignoreXml.close();

      final noNcx = epub2With(ncx: '<foo/>');
      await expectLater(
        EpubReader.openBook(noNcx),
        throwsA(isA<Epub2NcxException>()),
      );
      final ignoreNoNcx = await EpubReader.openBook(
        noNcx,
        options: const EpubReaderOptions(
          epub2NcxReaderOptions: Epub2NcxReaderOptions(
            ignoreMissingNcxElementError: true,
          ),
        ),
      );
      expect(ignoreNoNcx.schema.epub2Ncx, isNull);
      await ignoreNoNcx.close();

      final noHead = epub2Ncx.replaceFirst(
        RegExp(r'  <head>.*?  </head>\n', dotAll: true),
        '',
      );
      await expectLater(
        EpubReader.openBook(epub2With(ncx: noHead)),
        throwsA(isA<Epub2NcxException>()),
      );
      final noDocTitle = epub2Ncx.replaceFirst(
        '  <docTitle><text>Sample EPUB 2</text></docTitle>\n',
        '',
      );
      await expectLater(
        EpubReader.openBook(epub2With(ncx: noDocTitle)),
        throwsA(isA<Epub2NcxException>()),
      );
      final noNavMap = epub2Ncx.replaceFirst(
        RegExp(r'  <navMap>.*?  </navMap>\n', dotAll: true),
        '',
      );
      await expectLater(
        EpubReader.openBook(epub2With(ncx: noNavMap)),
        throwsA(isA<Epub2NcxException>()),
      );
      final ignoreAll = await EpubReader.openBook(
        epub2With(ncx: noNavMap),
        options: const EpubReaderOptions(
          epub2NcxReaderOptions: Epub2NcxReaderOptions(
            ignoreMissingHeadElementError: true,
            ignoreMissingDocTitleElementError: true,
            ignoreMissingNavMapElementError: true,
          ),
        ),
      );
      expect(ignoreAll.schema.epub2Ncx!.navMap.items, isEmpty);
      expect(ignoreAll.schema.epub2Ncx!.head.metaItems.length, 2);
      await ignoreAll.close();
    });

    test(
      'page target type, navPoint content, labels, and navTarget options',
      () async {
        final noType = epub2Ncx.replaceFirst(' type="normal"', '');
        await expectLater(
          EpubReader.openBook(epub2With(ncx: noType)),
          throwsA(isA<Epub2NcxException>()),
        );
        final replaced = await EpubReader.openBook(
          epub2With(ncx: noType),
          options: const EpubReaderOptions(
            epub2NcxReaderOptions: Epub2NcxReaderOptions(
              replaceMissingPageTargetTypesWithUnknown: true,
            ),
          ),
        );
        expect(
          replaced.schema.epub2Ncx!.pageList!.items.single.type,
          Epub2NcxPageTargetType.unknown,
        );
        await replaced.close();

        final badType = epub2Ncx.replaceFirst('type="normal"', 'type="weird"');
        final parsedBad = await EpubReader.openBook(epub2With(ncx: badType));
        expect(
          parsedBad.schema.epub2Ncx!.pageList!.items.single.type,
          Epub2NcxPageTargetType.unknown,
        );
        await parsedBad.close();

        final missingContent = epub2Ncx.replaceFirst(
          '<navLabel><text>Chapter 2</text></navLabel>\n'
              '      <content src="text/ch2.xhtml"/>',
          '<navLabel><text>Chapter 2</text></navLabel>',
        );
        await expectLater(
          EpubReader.openBook(epub2With(ncx: missingContent)),
          throwsA(isA<Epub2NcxException>()),
        );
        final ignoreContent = await EpubReader.openBook(
          epub2With(ncx: missingContent),
          options: const EpubReaderOptions(
            epub2NcxReaderOptions: Epub2NcxReaderOptions(
              ignoreMissingContentForNavigationPoints: true,
            ),
          ),
        );
        expect(ignoreContent.schema.epub2Ncx!.navMap.items.length, 1);
        await ignoreContent.close();

        final noLabel = epub2Ncx.replaceFirst(
          '<navLabel><text>Chapter 2</text></navLabel>\n'
              '      <content src="text/ch2.xhtml"/>',
          '<content src="text/ch2.xhtml"/>',
        );
        await expectLater(
          EpubReader.openBook(epub2With(ncx: noLabel)),
          throwsA(isA<Epub2NcxException>()),
        );
        final allowLabel = await EpubReader.openBook(
          epub2With(ncx: noLabel),
          options: const EpubReaderOptions(
            epub2NcxReaderOptions: Epub2NcxReaderOptions(
              allowNavigationPointsWithoutLabels: true,
            ),
          ),
        );
        final strictNav = allowLabel;
        await expectLater(
          strictNav.getNavigation(),
          throwsA(isA<Epub2NcxException>()),
        );
        await strictNav.close();
        final emptyTitle = await EpubReader.openBook(
          epub2With(ncx: noLabel),
          options: const EpubReaderOptions(
            epub2NcxReaderOptions: Epub2NcxReaderOptions(
              allowNavigationPointsWithoutLabels: true,
            ),
            navigationReaderOptions: NavigationReaderOptions(
              allowEpub2NavigationItemsWithEmptyTitles: true,
            ),
          ),
        );
        expect((await emptyTitle.getNavigation())!.last.title, '');
        await emptyTitle.close();

        final noTargetId = epub2Ncx.replaceFirst(
          '<navTarget id="nt1" ',
          '<navTarget ',
        );
        await expectLater(
          EpubReader.openBook(epub2With(ncx: noTargetId)),
          throwsA(isA<Epub2NcxException>()),
        );
        final skipTarget = await EpubReader.openBook(
          epub2With(ncx: noTargetId),
          options: const EpubReaderOptions(
            epub2NcxReaderOptions: Epub2NcxReaderOptions(
              skipInvalidNavigationTargets: true,
            ),
          ),
        );
        expect(
          skipTarget.schema.epub2Ncx!.navLists.single.navigationTargets,
          isEmpty,
        );
        await skipTarget.close();

        final noNavListLabel = epub2Ncx.replaceFirst(
          '<navLabel><text>Illustrations</text></navLabel>\n',
          '',
        );
        await expectLater(
          EpubReader.openBook(epub2With(ncx: noNavListLabel)),
          throwsA(isA<Epub2NcxException>()),
        );
        final allowNavList = await EpubReader.openBook(
          epub2With(ncx: noNavListLabel),
          options: const EpubReaderOptions(
            epub2NcxReaderOptions: Epub2NcxReaderOptions(
              allowNavigationListsWithoutLabels: true,
            ),
          ),
        );
        expect(
          allowNavList.schema.epub2Ncx!.navLists.single.navigationLabels,
          isEmpty,
        );
        await allowNavList.close();

        final noTargetLabel = epub2Ncx.replaceFirst(
          '<navLabel><text>Figure 1</text></navLabel>\n',
          '',
        );
        await expectLater(
          EpubReader.openBook(epub2With(ncx: noTargetLabel)),
          throwsA(isA<Epub2NcxException>()),
        );
        final allowTargetLabel = await EpubReader.openBook(
          epub2With(ncx: noTargetLabel),
          options: const EpubReaderOptions(
            epub2NcxReaderOptions: Epub2NcxReaderOptions(
              allowNavigationTargetsWithoutLabels: true,
            ),
          ),
        );
        expect(
          allowTargetLabel
              .schema
              .epub2Ncx!
              .navLists
              .single
              .navigationTargets
              .single
              .navigationLabels,
          isEmpty,
        );
        await allowTargetLabel.close();
      },
    );

    test(
      'navigation reader options skip remote, missing, and non-document items',
      () async {
        final remoteNav = epub2Ncx.replaceFirst(
          '<content src="text/ch2.xhtml"/>',
          '<content src="https://example.com/ch2.xhtml"/>',
        );
        final ref = await EpubReader.openBook(epub2With(ncx: remoteNav));
        await expectLater(
          ref.getNavigation(),
          throwsA(isA<Epub2NcxException>()),
        );
        await ref.close();
        final skipRemote = await EpubReader.openBook(
          epub2With(ncx: remoteNav),
          options: const EpubReaderOptions(
            navigationReaderOptions: NavigationReaderOptions(
              skipRemoteNavigationItems: true,
            ),
          ),
        );
        expect((await skipRemote.getNavigation())!.length, 1);
        await skipRemote.close();

        final nonDocNav = epub2Ncx.replaceFirst(
          '<content src="text/ch2.xhtml"/>',
          '<content src="styles.css"/>',
        );
        final nonDocRef = await EpubReader.openBook(epub2With(ncx: nonDocNav));
        await expectLater(
          nonDocRef.getNavigation(),
          throwsA(isA<Epub2NcxException>()),
        );
        await nonDocRef.close();
        final skipNonDoc = await EpubReader.openBook(
          epub2With(ncx: nonDocNav),
          options: const EpubReaderOptions(
            navigationReaderOptions: NavigationReaderOptions(
              skipNavigationItemsReferencingNonContentDocuments: true,
            ),
          ),
        );
        expect((await skipNonDoc.getNavigation())!.length, 1);
        await skipNonDoc.close();
      },
    );
  });

  group('EPUB 3 navigation document errors and options', () {
    test('missing nav manifest item and missing file', () async {
      final noNavItem = epub3Opf.replaceFirst(' properties="nav"', '');
      await expectLater(
        EpubReader.openBook(epub3With(opf: noNavItem)),
        throwsA(isA<Epub3NavException>()),
      );
      final ignoreItem = await EpubReader.openBook(
        epub3With(opf: noNavItem),
        options: const EpubReaderOptions(
          epub3NavDocumentReaderOptions: Epub3NavDocumentReaderOptions(
            ignoreMissingNavManifestItemError: true,
          ),
        ),
      );
      expect(ignoreItem.schema.epub3NavDocument, isNull);
      expect(await ignoreItem.getNavigation(), isNull);
      await ignoreItem.close();

      final noFile = epub3With(remove: {'OEBPS/nav.xhtml'});
      await expectLater(
        EpubReader.openBook(noFile),
        throwsA(isA<Epub3NavException>()),
      );
      final ignoreFile = await EpubReader.openBook(
        noFile,
        options: const EpubReaderOptions(
          epub3NavDocumentReaderOptions: Epub3NavDocumentReaderOptions(
            ignoreMissingNavFileError: true,
          ),
        ),
      );
      expect(ignoreFile.schema.epub3NavDocument, isNull);
      await ignoreFile.close();
    });

    test(
      'invalid nav XML, missing html/body, missing ol, invalid li',
      () async {
        await expectLater(
          EpubReader.openBook(epub3With(nav: '<html>')),
          throwsA(isA<Epub3NavException>()),
        );
        final ignoreXml = await EpubReader.openBook(
          epub3With(nav: '<html>'),
          options: const EpubReaderOptions(
            epub3NavDocumentReaderOptions: Epub3NavDocumentReaderOptions(
              ignoreNavFileIsNotValidXmlError: true,
            ),
          ),
        );
        expect(ignoreXml.schema.epub3NavDocument, isNull);
        await ignoreXml.close();

        final noHtml = epub3With(nav: '<foo/>');
        await expectLater(
          EpubReader.openBook(noHtml),
          throwsA(isA<Epub3NavException>()),
        );
        final ignoreHtml = await EpubReader.openBook(
          noHtml,
          options: const EpubReaderOptions(
            epub3NavDocumentReaderOptions: Epub3NavDocumentReaderOptions(
              ignoreMissingHtmlElementError: true,
            ),
          ),
        );
        expect(ignoreHtml.schema.epub3NavDocument, isNull);
        await ignoreHtml.close();

        final noBody =
            '<html xmlns="http://www.w3.org/1999/xhtml"><head/></html>';
        await expectLater(
          EpubReader.openBook(epub3With(nav: noBody)),
          throwsA(isA<Epub3NavException>()),
        );
        final ignoreBody = await EpubReader.openBook(
          epub3With(nav: noBody),
          options: const EpubReaderOptions(
            epub3NavDocumentReaderOptions: Epub3NavDocumentReaderOptions(
              ignoreMissingBodyElementError: true,
            ),
          ),
        );
        expect(ignoreBody.schema.epub3NavDocument, isNull);
        await ignoreBody.close();

        final missingOl =
            '<html xmlns="http://www.w3.org/1999/xhtml" '
            'xmlns:epub="http://www.idpf.org/2007/ops"><body>'
            '<nav epub:type="toc"></nav></body></html>';
        await expectLater(
          EpubReader.openBook(epub3With(nav: missingOl)),
          throwsA(isA<Epub3NavException>()),
        );
        final skipOl = await EpubReader.openBook(
          epub3With(nav: missingOl),
          options: const EpubReaderOptions(
            epub3NavDocumentReaderOptions: Epub3NavDocumentReaderOptions(
              skipNavsWithMissingOlElements: true,
            ),
          ),
        );
        expect(skipOl.schema.epub3NavDocument!.navs, isEmpty);
        expect(await skipOl.getNavigation(), isEmpty);
        await skipOl.close();

        final invalidLi =
            '<html xmlns="http://www.w3.org/1999/xhtml" '
            'xmlns:epub="http://www.idpf.org/2007/ops"><body>'
            '<nav epub:type="toc"><ol><li><b>Bad</b></li>'
            '<li><a href="text/chapter2.xhtml">Good</a></li></ol></nav>'
            '</body></html>';
        await expectLater(
          EpubReader.openBook(epub3With(nav: invalidLi)),
          throwsA(isA<Epub3NavException>()),
        );
        final skipLi = await EpubReader.openBook(
          epub3With(nav: invalidLi),
          options: const EpubReaderOptions(
            epub3NavDocumentReaderOptions: Epub3NavDocumentReaderOptions(
              skipInvalidLiElements: true,
            ),
          ),
        );
        expect(skipLi.schema.epub3NavDocument!.navs.single.ol.lis.length, 1);
        expect((await skipLi.getNavigation())!.single.title, 'Good');
        await skipLi.close();
      },
    );

    test('remote nav item errors and options', () async {
      final opf = epub3Opf.replaceFirst(
        '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
        '<item id="nav" href="https://example.com/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
      );
      final bytes = epub3With(opf: opf, remove: {'OEBPS/nav.xhtml'});
      await expectLater(
        EpubReader.openBook(bytes),
        throwsA(isA<Epub3NavException>()),
      );
      await expectLater(
        EpubReader.openBook(
          bytes,
          options: const EpubReaderOptions(
            epub3NavDocumentReaderOptions: Epub3NavDocumentReaderOptions(
              ignoreMissingNavFileError: true,
            ),
          ),
        ),
        throwsA(isA<EpubPackageException>()),
      );
      final ref = await EpubReader.openBook(
        bytes,
        options: const EpubReaderOptions(
          epub3NavDocumentReaderOptions: Epub3NavDocumentReaderOptions(
            ignoreMissingNavFileError: true,
          ),
          contentReaderOptions: ContentReaderOptions(
            ignoreRemoteEpub3NavigationFileError: true,
          ),
        ),
      );
      expect(ref.schema.epub3NavDocument, isNull);
      expect(
        ref.content.html.remote.map((f) => f.url),
        contains('https://example.com/nav.xhtml'),
      );
      await ref.close();
    });

    test('navigation reader options for EPUB 3 anchors', () async {
      final nav = epub3Nav.replaceFirst(
        'href="text/chapter2.xhtml#s1"',
        'href="https://example.com/x.xhtml"',
      );
      final bytes = epub3With(nav: nav);
      final ref = await EpubReader.openBook(bytes);
      await expectLater(ref.getNavigation(), throwsA(isA<Epub3NavException>()));
      await ref.close();
      final skipRemote = await EpubReader.openBook(
        bytes,
        options: const EpubReaderOptions(
          navigationReaderOptions: NavigationReaderOptions(
            skipRemoteNavigationItems: true,
          ),
        ),
      );
      final navItems = (await skipRemote.getNavigation())!;
      expect(navItems.single.nestedItems.first.nestedItems, isEmpty);
      await skipRemote.close();

      final navMissing = epub3Nav.replaceFirst(
        'href="text/chapter2.xhtml#s1"',
        'href="text/missing.xhtml"',
      );
      final missingBytes = epub3With(nav: navMissing);
      final missingRef = await EpubReader.openBook(missingBytes);
      await expectLater(
        missingRef.getNavigation(),
        throwsA(isA<Epub3NavException>()),
      );
      await missingRef.close();
      final skipMissing = await EpubReader.openBook(
        missingBytes,
        options: const EpubReaderOptions(
          navigationReaderOptions: NavigationReaderOptions(
            skipNavigationItemsReferencingMissingContent: true,
          ),
        ),
      );
      final skipNav = (await skipMissing.getNavigation())!;
      expect(skipNav.single.nestedItems.first.nestedItems, isEmpty);
      await skipMissing.close();
    });
  });

  group('SMIL errors and options', () {
    test('missing or invalid SMIL file', () async {
      final missing = epub3With(remove: {'OEBPS/overlays/overlay.smil'});
      await expectLater(
        EpubReader.openBook(missing),
        throwsA(isA<EpubSmilException>()),
      );
      final ignoreMissing = await EpubReader.openBook(
        missing,
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            ignoreMissingSmilFileError: true,
          ),
        ),
      );
      expect(ignoreMissing.schema.mediaOverlays, isEmpty);
      await ignoreMissing.close();

      final invalid = epub3With(smil: '<smil>');
      await expectLater(
        EpubReader.openBook(invalid),
        throwsA(isA<EpubSmilException>()),
      );
      final ignoreInvalid = await EpubReader.openBook(
        invalid,
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            ignoreSmilFileIsNotValidXmlError: true,
          ),
        ),
      );
      expect(ignoreInvalid.schema.mediaOverlays, isEmpty);
      await ignoreInvalid.close();

      final noSmil = epub3With(smil: '<foo/>');
      await expectLater(
        EpubReader.openBook(noSmil),
        throwsA(isA<EpubSmilException>()),
      );
      final ignoreNoSmil = await EpubReader.openBook(
        noSmil,
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            ignoreMissingSmilElementError: true,
          ),
        ),
      );
      expect(ignoreNoSmil.schema.mediaOverlays, isEmpty);
      await ignoreNoSmil.close();
    });

    test('SMIL version and body errors', () async {
      final noVersion = epub3Smil.replaceFirst(
        '      version="3.0" id="smil1"\n',
        '      id="smil1"\n',
      );
      await expectLater(
        EpubReader.openBook(epub3With(smil: noVersion)),
        throwsA(isA<EpubSmilException>()),
      );
      final ignoreVersion = await EpubReader.openBook(
        epub3With(smil: noVersion),
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            ignoreMissingSmilVersionError: true,
          ),
        ),
      );
      expect(
        ignoreVersion.schema.mediaOverlays.single.version,
        EpubSmilVersion.smil3,
      );
      await ignoreVersion.close();

      final badVersion = epub3Smil.replaceFirst(
        'version="3.0"',
        'version="2.0"',
      );
      await expectLater(
        EpubReader.openBook(epub3With(smil: badVersion)),
        throwsA(isA<EpubSmilException>()),
      );
      final ignoreBadVersion = await EpubReader.openBook(
        epub3With(smil: badVersion),
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            ignoreUnsupportedSmilVersionError: true,
          ),
        ),
      );
      expect(
        ignoreBadVersion.schema.mediaOverlays.single.version,
        EpubSmilVersion.smil3,
      );
      await ignoreBadVersion.close();

      final noBody = epub3Smil.replaceFirst(
        RegExp(r'  <body.*?</body>\n', dotAll: true),
        '',
      );
      await expectLater(
        EpubReader.openBook(epub3With(smil: noBody)),
        throwsA(isA<EpubSmilException>()),
      );
      final ignoreBody = await EpubReader.openBook(
        epub3With(smil: noBody),
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            ignoreMissingBodyElementError: true,
          ),
        ),
      );
      expect(ignoreBody.schema.mediaOverlays, isEmpty);
      await ignoreBody.close();
    });

    test('SMIL seq/par/text/audio errors and options', () async {
      final emptyBody = '''<?xml version="1.0"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0"><body></body></smil>''';
      await expectLater(
        EpubReader.openBook(epub3With(smil: emptyBody)),
        throwsA(isA<EpubSmilException>()),
      );
      final ignoreBody = await EpubReader.openBook(
        epub3With(smil: emptyBody),
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            ignoreBodyMissingSeqOrParElementsError: true,
          ),
        ),
      );
      expect(ignoreBody.schema.mediaOverlays.single.body.seqs, isEmpty);
      await ignoreBody.close();

      final emptySeq = '''<?xml version="1.0"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0"><body><seq></seq></body></smil>''';
      await expectLater(
        EpubReader.openBook(epub3With(smil: emptySeq)),
        throwsA(isA<EpubSmilException>()),
      );
      final ignoreSeq = await EpubReader.openBook(
        epub3With(smil: emptySeq),
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            ignoreSeqMissingSeqOrParElementsError: true,
          ),
        ),
      );
      expect(
        ignoreSeq.schema.mediaOverlays.single.body.seqs.single.pars,
        isEmpty,
      );
      await ignoreSeq.close();

      final noText = '''<?xml version="1.0"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0"><body><par></par></body></smil>''';
      await expectLater(
        EpubReader.openBook(epub3With(smil: noText)),
        throwsA(isA<EpubSmilException>()),
      );
      final skipPar = await EpubReader.openBook(
        epub3With(smil: noText),
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            skipParsWithoutTextElements: true,
            ignoreBodyMissingSeqOrParElementsError: true,
          ),
        ),
      );
      expect(skipPar.schema.mediaOverlays.single.body.pars, isEmpty);
      await skipPar.close();

      final noSrc = '''<?xml version="1.0"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0"><body><par><text/></par></body></smil>''';
      await expectLater(
        EpubReader.openBook(epub3With(smil: noSrc)),
        throwsA(isA<EpubSmilException>()),
      );
      await expectLater(
        EpubReader.openBook(
          epub3With(smil: noSrc),
          options: const EpubReaderOptions(
            smilReaderOptions: SmilReaderOptions(
              skipTextsWithoutSrcAttributes: true,
            ),
          ),
        ),
        throwsA(isA<EpubSmilException>()),
      );
      final skipParNoSrc = await EpubReader.openBook(
        epub3With(smil: noSrc),
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            skipTextsWithoutSrcAttributes: true,
            skipParsWithoutTextElements: true,
            ignoreBodyMissingSeqOrParElementsError: true,
          ),
        ),
      );
      expect(skipParNoSrc.schema.mediaOverlays.single.body.pars, isEmpty);
      await skipParNoSrc.close();

      final noAudioSrc = '''<?xml version="1.0"?>
<smil xmlns="http://www.w3.org/ns/SMIL" version="3.0"><body><par>
<text src="text/chapter2.xhtml"/><audio/></par></body></smil>''';
      await expectLater(
        EpubReader.openBook(epub3With(smil: noAudioSrc)),
        throwsA(isA<EpubSmilException>()),
      );
      final skipAudio = await EpubReader.openBook(
        epub3With(smil: noAudioSrc),
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            skipAudiosWithoutSrcAttributes: true,
          ),
        ),
      );
      expect(
        skipAudio.schema.mediaOverlays.single.body.pars.single.audio,
        isNull,
      );
      await skipAudio.close();
    });
  });

  group('XML header and percent-encoded paths', () {
    test('XML 1.1 header is skipped with skipXmlHeaders option', () async {
      final opf = epub3Opf.replaceFirst(
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<?xml version="1.1" encoding="UTF-8"?>',
      );
      final bytes = epub3With(opf: opf);
      final ref = await EpubReader.openBook(
        bytes,
        options: const EpubReaderOptions(
          xmlReaderOptions: XmlReaderOptions(skipXmlHeaders: true),
        ),
      );
      expect(ref.title, 'Sample EPUB 3');
      await ref.close();
    });

    test('archive lookup handles percent-encoded entry names', () async {
      final files = epub3Files();
      files.remove('OEBPS/text/chapter 1.xhtml');
      files['OEBPS/text/chapter%201.xhtml'] = chapter1Xhtml;
      final ref = await EpubReader.openBook(buildEpub(files));
      final chapter = ref.content.allFiles.findLocalFileRefByKey(
        'text/chapter 1.xhtml',
      )!;
      expect(await chapter.readContentAsText(), contains('Chapter 1 body'));
      await ref.close();
    });

    test('NCX content sources are decoded', () async {
      final ncx = epub2Ncx
          .replaceFirst(
            '<content src="text/ch1.xhtml"/>',
            '<content src="text/ch%201.xhtml"/>',
          )
          .replaceFirst(
            '<content src="text/ch1.xhtml#s1"/>',
            '<content src="text/ch%201.xhtml#s1"/>',
          );
      final files = epub2Files();
      files['OPS/package.opf'] = epub2Opf.replaceFirst(
        'href="text/ch1.xhtml"',
        'href="text/ch%201.xhtml"',
      );
      files['OPS/toc.ncx'] = ncx;
      files.remove('OPS/text/ch1.xhtml');
      files['OPS/text/ch 1.xhtml'] = chapter1Xhtml;
      final ref = await EpubReader.openBook(buildEpub(files));
      expect(
        ref.schema.epub2Ncx!.navMap.items.first.content.source,
        'text/ch 1.xhtml',
      );
      expect((await ref.getNavigation())!.first.link!.anchor, isNull);
      await ref.close();
    });
  });

  group('AsyncSource/stream errors', () {
    test('stream error propagates', () async {
      final controller = StreamController<List<int>>();
      final future = EpubReader.readBookFromStream(controller.stream);
      final expectation = expectLater(future, throwsA(isA<StateError>()));
      controller.add([1, 2, 3]);
      controller.addError(StateError('broken stream'));
      await controller.close();
      await expectation;
    });

    test('AsyncSource error propagates', () async {
      await expectLater(
        EpubReader.openBookFromSource(
          Stream<List<int>>.error(StateError('broken source')).asSource(),
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        EpubReader.readBookFromSource(
          Stream<List<int>>.error(StateError('broken source')).asSource(),
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('SMIL remote manifest items', () {
    test('follow missing SMIL file options', () async {
      final files = epub3Files();
      files['OEBPS/content.opf'] = epub3Opf.replaceFirst(
        '<item id="remote-img" href="https://example.com/pic.jpg" media-type="image/jpeg"/>',
        '<item id="remote-img" href="https://example.com/pic.jpg" media-type="image/jpeg"/>\n'
            '    <item id="remote-smil" href="https://example.com/overlay.smil" media-type="application/smil+xml"/>',
      );
      await expectLater(
        EpubReader.openBook(buildEpub(files)),
        throwsA(isA<EpubSmilException>()),
      );
      final ref = await EpubReader.openBook(
        buildEpub(files),
        options: const EpubReaderOptions(
          smilReaderOptions: SmilReaderOptions(
            ignoreMissingSmilFileError: true,
          ),
        ),
      );
      expect(ref.schema.mediaOverlays.length, 1);
      await ref.close();
    });
  });
}
