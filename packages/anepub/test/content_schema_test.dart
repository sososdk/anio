import 'dart:convert';
import 'dart:typed_data';

import 'package:anepub/anepub.dart';
import 'package:test/test.dart';

EpubLocalTextContentFile textFile(String key, String path, String content) =>
    EpubLocalTextContentFile(
      key: key,
      contentType: EpubContentType.xhtml11,
      contentMimeType: 'application/xhtml+xml',
      filePath: path,
      content: content,
    );

EpubLocalByteContentFile byteFile(String key, String path, List<int> content) =>
    EpubLocalByteContentFile(
      key: key,
      contentType: EpubContentType.imagePng,
      contentMimeType: 'image/png',
      filePath: path,
      content: Uint8List.fromList(content),
    );

EpubRemoteTextContentFile remoteText(String url, {String? content}) =>
    EpubRemoteTextContentFile(
      key: url,
      contentType: EpubContentType.css,
      contentMimeType: 'text/css',
      url: url,
      content: content,
    );

EpubRemoteByteContentFile remoteByte(String url, {List<int>? content}) =>
    EpubRemoteByteContentFile(
      key: url,
      contentType: EpubContentType.imagePng,
      contentMimeType: 'image/png',
      url: url,
      content: content == null ? null : Uint8List.fromList(content),
    );

EpubLocalByteContentFileRef byteRef(String key, String path) =>
    EpubLocalByteContentFileRef(
      key: key,
      contentType: EpubContentType.imagePng,
      contentMimeType: 'image/png',
      filePath: path,
      loader: () async => Uint8List.fromList([1, 2, 3]),
    );

EpubLocalTextContentFileRef textRef(String key, String path) =>
    EpubLocalTextContentFileRef(
      key: key,
      contentType: EpubContentType.xhtml11,
      contentMimeType: 'application/xhtml+xml',
      filePath: path,
      loader: () async => utf8.encode('hello'),
    );

EpubRemoteTextContentFileRef remoteTextRef(String url) =>
    EpubRemoteTextContentFileRef(
      key: url,
      contentType: EpubContentType.css,
      contentMimeType: 'text/css',
      url: url,
    );

EpubRemoteByteContentFileRef remoteByteRef(String url) =>
    EpubRemoteByteContentFileRef(
      key: url,
      contentType: EpubContentType.imagePng,
      contentMimeType: 'image/png',
      url: url,
    );

void main() {
  group('EpubContentCollection', () {
    test('validates duplicate local keys and file paths', () {
      expect(
        () =>
            EpubContentCollection<
              EpubLocalTextContentFile,
              EpubRemoteTextContentFile
            >(
              local: [
                textFile('a.xhtml', 'OEBPS/a.xhtml', 'a'),
                textFile('a.xhtml', 'OEBPS/b.xhtml', 'b'),
              ],
            ),
        throwsA(isA<EpubPackageException>()),
      );
      final skipKey =
          EpubContentCollection<
            EpubLocalTextContentFile,
            EpubRemoteTextContentFile
          >(
            local: [
              textFile('a.xhtml', 'OEBPS/a.xhtml', 'a'),
              textFile('a.xhtml', 'OEBPS/b.xhtml', 'b'),
            ],
            contentReaderOptions: const ContentReaderOptions(
              skipItemsWithDuplicateHrefs: true,
            ),
          );
      expect(skipKey.local.length, 1);
      expect(skipKey.local.single.content, 'a');

      expect(
        () =>
            EpubContentCollection<
              EpubLocalTextContentFile,
              EpubRemoteTextContentFile
            >(
              local: [
                textFile('a.xhtml', 'OEBPS/a.xhtml', 'a'),
                textFile('b.xhtml', 'OEBPS/a.xhtml', 'b'),
              ],
            ),
        throwsA(isA<EpubPackageException>()),
      );
      final skipPath =
          EpubContentCollection<
            EpubLocalTextContentFile,
            EpubRemoteTextContentFile
          >(
            local: [
              textFile('a.xhtml', 'OEBPS/a.xhtml', 'a'),
              textFile('b.xhtml', 'OEBPS/a.xhtml', 'b'),
            ],
            contentReaderOptions: const ContentReaderOptions(
              skipItemsWithDuplicateFilePaths: true,
            ),
          );
      expect(skipPath.local.length, 1);
    });

    test('validates duplicate remote URLs and performs lookups', () {
      expect(
        () =>
            EpubContentCollection<
              EpubLocalTextContentFile,
              EpubRemoteTextContentFile
            >(
              remote: [
                remoteText('https://example.com/a.css', content: 'a'),
                remoteText('https://example.com/a.css', content: 'b'),
              ],
            ),
        throwsA(isA<EpubPackageException>()),
      );
      final collection =
          EpubContentCollection<
            EpubLocalTextContentFile,
            EpubRemoteTextContentFile
          >(
            local: [textFile('a.xhtml', 'OEBPS/a.xhtml', 'a')],
            remote: [
              remoteText('https://example.com/a.css', content: 'css'),
              remoteText('https://example.com/a.css', content: 'css2'),
            ],
            contentReaderOptions: const ContentReaderOptions(
              skipItemsWithDuplicateUrls: true,
            ),
          );
      expect(collection.remote.length, 1);
      expect(collection.containsLocalFileWithKey('a.xhtml'), isTrue);
      expect(collection.containsLocalFileWithKey('missing'), isFalse);
      expect(collection.getLocalFileByKey('a.xhtml').content, 'a');
      expect(collection.findLocalFileByKey('missing'), isNull);
      expect(collection.containsLocalFileWithFilePath('OEBPS/a.xhtml'), isTrue);
      expect(collection.getLocalFileByFilePath('OEBPS/a.xhtml').key, 'a.xhtml');
      expect(collection.findLocalFileByFilePath('missing'), isNull);
      expect(
        collection.containsRemoteFileWithUrl('https://example.com/a.css'),
        isTrue,
      );
      expect(
        collection.getRemoteFileByUrl('https://example.com/a.css').content,
        'css',
      );
      expect(collection.findRemoteFileByUrl('missing'), isNull);
      expect(
        () => collection.getLocalFileByKey('missing'),
        throwsA(isA<EpubContentCollectionException>()),
      );
      expect(
        () => collection.getLocalFileByFilePath('missing'),
        throwsA(isA<EpubContentCollectionException>()),
      );
      expect(
        () => collection.getRemoteFileByUrl('missing'),
        throwsA(isA<EpubContentCollectionException>()),
      );
      expect(
        collection.local.single.contentLocation,
        EpubContentLocation.local,
      );
      expect(collection.local.single.contentFileType, EpubContentFileType.text);
      expect(
        collection.remote.single.contentLocation,
        EpubContentLocation.remote,
      );
      expect(
        collection.remote.single.contentFileType,
        EpubContentFileType.text,
      );
      final image = byteFile('a.png', 'OEBPS/a.png', [1]);
      expect(image.contentLocation, EpubContentLocation.local);
      expect(image.contentFileType, EpubContentFileType.byte);
      final remoteImage = remoteByte('https://example.com/a.png', content: [2]);
      expect(remoteImage.contentLocation, EpubContentLocation.remote);
      expect(remoteImage.contentFileType, EpubContentFileType.byte);
    });
  });

  group('EpubContentCollectionRef', () {
    test('validates duplicates and performs lookups', () {
      expect(
        () =>
            EpubContentCollectionRef<
              EpubLocalByteContentFileRef,
              EpubRemoteByteContentFileRef
            >(
              local: [
                byteRef('a.png', 'OEBPS/a.png'),
                byteRef('a.png', 'OEBPS/b.png'),
              ],
            ),
        throwsA(isA<EpubPackageException>()),
      );
      expect(
        () =>
            EpubContentCollectionRef<
              EpubLocalByteContentFileRef,
              EpubRemoteByteContentFileRef
            >(
              local: [
                byteRef('a.png', 'OEBPS/a.png'),
                byteRef('b.png', 'OEBPS/a.png'),
              ],
            ),
        throwsA(isA<EpubPackageException>()),
      );
      expect(
        () =>
            EpubContentCollectionRef<
              EpubLocalByteContentFileRef,
              EpubRemoteByteContentFileRef
            >(
              remote: [
                remoteByteRef('https://example.com/a.png'),
                remoteByteRef('https://example.com/a.png'),
              ],
            ),
        throwsA(isA<EpubPackageException>()),
      );
      final collection =
          EpubContentCollectionRef<
            EpubLocalByteContentFileRef,
            EpubRemoteByteContentFileRef
          >(
            local: [byteRef('a.png', 'OEBPS/a.png')],
            remote: [remoteByteRef('https://example.com/a.png')],
            contentReaderOptions: const ContentReaderOptions(
              skipItemsWithDuplicateHrefs: true,
              skipItemsWithDuplicateFilePaths: true,
              skipItemsWithDuplicateUrls: true,
            ),
          );
      expect(collection.containsLocalFileRefWithKey('a.png'), isTrue);
      expect(collection.getLocalFileRefByKey('a.png').filePath, 'OEBPS/a.png');
      expect(collection.findLocalFileRefByKey('missing'), isNull);
      expect(
        collection.containsLocalFileRefWithFilePath('OEBPS/a.png'),
        isTrue,
      );
      expect(collection.getLocalFileRefByFilePath('OEBPS/a.png').key, 'a.png');
      expect(collection.findLocalFileRefByFilePath('missing'), isNull);
      expect(
        collection.containsRemoteFileRefWithUrl('https://example.com/a.png'),
        isTrue,
      );
      expect(
        collection
            .getRemoteFileRefByUrl('https://example.com/a.png')
            .contentLocation,
        EpubContentLocation.remote,
      );
      expect(collection.findRemoteFileRefByUrl('missing'), isNull);
      expect(
        () => collection.getLocalFileRefByKey('missing'),
        throwsA(isA<EpubContentCollectionRefException>()),
      );
      expect(
        () => collection.getLocalFileRefByFilePath('missing'),
        throwsA(isA<EpubContentCollectionRefException>()),
      );
      expect(
        () => collection.getRemoteFileRefByUrl('missing'),
        throwsA(isA<EpubContentCollectionRefException>()),
      );
      expect(collection.local.single.contentFileType, EpubContentFileType.byte);
      expect(
        collection.local.single.contentLocation,
        EpubContentLocation.local,
      );
      final text = textRef('a.xhtml', 'OEBPS/a.xhtml');
      expect(text.contentFileType, EpubContentFileType.text);
      expect(text.contentLocation, EpubContentLocation.local);
      final remoteTextFile = remoteTextRef('https://example.com/a.css');
      expect(remoteTextFile.contentFileType, EpubContentFileType.text);
      expect(remoteTextFile.contentLocation, EpubContentLocation.remote);
    });
  });

  group('content file references', () {
    test('local text and byte references read and convert', () async {
      final text = textRef('a.xhtml', 'OEBPS/a.xhtml');
      expect(await text.readContent(), 'hello');
      expect(await text.readContentAsText(), 'hello');
      expect(await text.readContentAsBytes(), utf8.encode('hello'));
      final asByte = text.asEpubLocalByteContentFileRef();
      expect(asByte.key, 'a.xhtml');
      expect(asByte.filePath, 'OEBPS/a.xhtml');
      expect(await asByte.readContentAsBytes(), utf8.encode('hello'));
      expect(await asByte.readContentAsText(), 'hello');

      final byte = byteRef('a.png', 'OEBPS/a.png');
      expect(await byte.readContentAsBytes(), [1, 2, 3]);
      final asText = byte.asEpubLocalTextContentFileRef();
      expect(asText.key, 'a.png');
      expect(asText.filePath, 'OEBPS/a.png');
      expect(
        await asText.readContent(),
        [1, 2, 3].map(String.fromCharCode).join(),
      );
    });

    test('local text decoding strips UTF-8 BOM', () async {
      final ref = EpubLocalTextContentFileRef(
        key: 'a.xhtml',
        contentType: EpubContentType.xhtml11,
        contentMimeType: 'application/xhtml+xml',
        filePath: 'OEBPS/a.xhtml',
        loader: () async => Uint8List.fromList([0xEF, 0xBB, 0xBF, 0x68, 0x69]),
      );
      expect(await ref.readContent(), 'hi');
    });

    test('remote references use the downloader and wrap errors', () async {
      final text = EpubRemoteTextContentFileRef(
        key: 'https://example.com/a.css',
        contentType: EpubContentType.css,
        contentMimeType: 'text/css',
        url: 'https://example.com/a.css',
        downloader: (uri) async => utf8.encode('body {}'),
      );
      expect(await text.readContent(), 'body {}');
      expect(await text.readContentAsText(), 'body {}');
      expect(await text.readContentAsBytes(), utf8.encode('body {}'));

      final byte = EpubRemoteByteContentFileRef(
        key: 'https://example.com/a.png',
        contentType: EpubContentType.imagePng,
        contentMimeType: 'image/png',
        url: 'https://example.com/a.png',
        downloader: (uri) async => Uint8List.fromList([7, 8]),
      );
      expect(await byte.readContentAsBytes(), [7, 8]);

      final noDownloader = remoteTextRef('https://example.com/a.css');
      await expectLater(
        noDownloader.readContentAsText(),
        throwsA(isA<EpubContentException>()),
      );
      final failing = EpubRemoteByteContentFileRef(
        key: 'https://example.com/a.png',
        contentType: EpubContentType.imagePng,
        contentMimeType: 'image/png',
        url: 'https://example.com/a.png',
        downloader: (uri) async => throw StateError('offline'),
      );
      await expectLater(
        failing.readContentAsBytes(),
        throwsA(
          isA<EpubContentException>().having(
            (e) => e.cause,
            'cause',
            isA<StateError>(),
          ),
        ),
      );
    });
  });

  group('EpubNavigationItemLink', () {
    test('parses href, anchor, and base directory', () {
      final link = EpubNavigationItemLink.fromHref(
        '../text/ch1.xhtml#section-1',
        'OPS/nav',
      );
      expect(link.contentFileUrl, '../text/ch1.xhtml');
      expect(link.contentFilePath, 'OPS/text/ch1.xhtml');
      expect(link.anchor, 'section-1');
      expect(link.toString(), 'OPS/text/ch1.xhtml#section-1');

      final plain = EpubNavigationItemLink.fromHref('ch1.xhtml', '');
      expect(plain.contentFileUrl, 'ch1.xhtml');
      expect(plain.contentFilePath, 'ch1.xhtml');
      expect(plain.anchor, isNull);
      expect(plain.toString(), 'ch1.xhtml');

      final emptyAnchor = EpubNavigationItemLink.fromHref('ch1.xhtml#', 'OPS');
      expect(emptyAnchor.anchor, isNull);
    });

    test('rejects remote paths', () {
      expect(
        () => EpubNavigationItemLink.fromHref(
          'https://example.com/ch1.xhtml',
          'OPS',
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => EpubNavigationItemLink(
          contentFileUrl: 'https://example.com/ch1.xhtml',
          contentFilePath: 'OPS/ch1.xhtml',
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => EpubNavigationItemLink(
          contentFileUrl: '//example.com/ch1.xhtml',
          contentFilePath: 'OPS/ch1.xhtml',
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('schema enums and value classes', () {
    test('EpubVersion parsing and flags', () {
      expect(EpubVersion.tryParse('2'), EpubVersion.epub2);
      expect(EpubVersion.tryParse('2.0'), EpubVersion.epub2);
      expect(EpubVersion.tryParse('2.0.1'), EpubVersion.epub2);
      expect(EpubVersion.tryParse('3'), EpubVersion.epub3);
      expect(EpubVersion.tryParse('3.0'), EpubVersion.epub3);
      expect(EpubVersion.tryParse('3.0.1'), EpubVersion.epub3);
      expect(EpubVersion.tryParse('3.2'), EpubVersion.epub3);
      expect(EpubVersion.tryParse('3.3'), EpubVersion.epub3);
      expect(EpubVersion.tryParse('3.1'), EpubVersion.epub31);
      expect(EpubVersion.tryParse('4.0'), isNull);
      expect(EpubVersion.tryParse(null), isNull);
      expect(EpubVersion.epub2.isEpub2, isTrue);
      expect(EpubVersion.epub2.isEpub3, isFalse);
      expect(EpubVersion.epub3.isEpub3, isTrue);
      expect(EpubVersion.epub31.isEpub3, isTrue);
      expect(EpubVersion.epub31.versionString, '3.1');
    });

    test('text direction and page progression parsing', () {
      expect(EpubTextDirection.parse('ltr'), EpubTextDirection.ltr);
      expect(EpubTextDirection.parse('RTL'), EpubTextDirection.rtl);
      expect(EpubTextDirection.parse('auto'), EpubTextDirection.auto);
      expect(EpubTextDirection.parse('weird'), EpubTextDirection.unknown);
      expect(EpubTextDirection.parse(null), EpubTextDirection.unknown);
      expect(
        EpubPageProgressionDirection.parse('default'),
        EpubPageProgressionDirection.defaultDirection,
      );
      expect(
        EpubPageProgressionDirection.parse('ltr'),
        EpubPageProgressionDirection.ltr,
      );
      expect(
        EpubPageProgressionDirection.parse('rtl'),
        EpubPageProgressionDirection.rtl,
      );
      expect(
        EpubPageProgressionDirection.parse('x'),
        EpubPageProgressionDirection.unknown,
      );
    });

    test('manifest, spine, and link property parsing and tokens', () {
      expect(EpubManifestProperty.parseList(null), isEmpty);
      expect(EpubManifestProperty.parseList(' '), isEmpty);
      expect(EpubManifestProperty.parseList('cover-image nav unknown-token'), [
        EpubManifestProperty.coverImage,
        EpubManifestProperty.nav,
        EpubManifestProperty.unknown,
      ]);
      expect(EpubManifestProperty.coverImage.token, 'cover-image');
      expect(EpubManifestProperty.mathml.token, 'mathml');
      expect(EpubManifestProperty.nav.token, 'nav');
      expect(EpubManifestProperty.remoteResources.token, 'remote-resources');
      expect(EpubManifestProperty.scripted.token, 'scripted');
      expect(EpubManifestProperty.svg.token, 'svg');
      expect(EpubManifestProperty.unknown.token, '');

      expect(
        EpubSpineProperty.parseList(
          'page-spread-left rendition:page-spread-right x',
        ),
        [
          EpubSpineProperty.pageSpreadLeft,
          EpubSpineProperty.pageSpreadRight,
          EpubSpineProperty.unknown,
        ],
      );
      expect(
        EpubSpineProperty.layoutPrePaginated.token,
        'rendition:layout-pre-paginated',
      );
      expect(EpubSpineProperty.pageSpreadLeft.token, 'page-spread-left');
      expect(EpubSpineProperty.unknown.token, '');
      for (final value in EpubSpineProperty.values) {
        if (value == EpubSpineProperty.unknown) continue;
        expect(EpubSpineProperty.parse(value.token), value);
      }
      expect(
        EpubSpineProperty.parse('rendition:layout-reflowable'),
        EpubSpineProperty.layoutReflowable,
      );

      expect(EpubMetadataLinkProperty.parseList('onix other'), [
        EpubMetadataLinkProperty.onix,
        EpubMetadataLinkProperty.unknown,
      ]);
      expect(EpubMetadataLinkProperty.onix.token, 'onix');
      expect(EpubMetadataLinkProperty.unknown.token, '');
      expect(
        EpubMetadataLinkRelationship.parseList(
          'alternate marc21xml-record mods-record onix-record record voicing xml-signature xmp-record weird',
        ),
        [
          EpubMetadataLinkRelationship.alternate,
          EpubMetadataLinkRelationship.marc21xmlRecord,
          EpubMetadataLinkRelationship.modsRecord,
          EpubMetadataLinkRelationship.onixRecord,
          EpubMetadataLinkRelationship.record,
          EpubMetadataLinkRelationship.voicing,
          EpubMetadataLinkRelationship.xmlSignature,
          EpubMetadataLinkRelationship.xmpRecord,
          EpubMetadataLinkRelationship.unknown,
        ],
      );
      for (final value in EpubMetadataLinkRelationship.values) {
        if (value == EpubMetadataLinkRelationship.unknown) continue;
        expect(EpubMetadataLinkRelationship.parse(value.token), value);
      }
      expect(EpubMetadataLinkRelationship.unknown.token, '');
    });

    test('NCX page target type and SMIL version', () {
      expect(
        Epub2NcxPageTargetType.parse('front'),
        Epub2NcxPageTargetType.front,
      );
      expect(
        Epub2NcxPageTargetType.parse('NORMAL'),
        Epub2NcxPageTargetType.normal,
      );
      expect(
        Epub2NcxPageTargetType.parse('special'),
        Epub2NcxPageTargetType.special,
      );
      expect(
        Epub2NcxPageTargetType.parse('other'),
        Epub2NcxPageTargetType.unknown,
      );
      expect(Epub2NcxPageTargetType.normal.token, 'normal');
      expect(Epub2NcxPageTargetType.unknown.token, 'unknown');
      expect(EpubSmilVersion.tryParse('3.0'), EpubSmilVersion.smil3);
      expect(EpubSmilVersion.tryParse('3'), isNull);
      expect(EpubSmilVersion.tryParse(null), isNull);
      expect(EpubSmilVersion.smil3.versionString, '3.0');
    });

    test('EpubStructuralSemanticsProperty preserves unknown values', () {
      final toc = EpubStructuralSemanticsProperty.parse(' TOC ');
      expect(toc, EpubStructuralSemanticsProperty.toc);
      expect(toc.value, 'toc');
      expect(toc.hashCode, EpubStructuralSemanticsProperty.toc.hashCode);
      expect(toc.toString(), 'toc');
      final custom = EpubStructuralSemanticsProperty.parse('custom-token');
      expect(custom.value, 'custom-token');
      expect(custom, isNot(EpubStructuralSemanticsProperty.toc));
      expect(
        EpubStructuralSemanticsProperty.parseList('toc chapter custom-token'),
        [
          EpubStructuralSemanticsProperty.toc,
          EpubStructuralSemanticsProperty.chapter,
          custom,
        ],
      );
      expect(EpubStructuralSemanticsProperty.parseList(null), isEmpty);
      expect(EpubStructuralSemanticsProperty.parse(''), isNotNull);
      expect(EpubStructuralSemanticsProperty.landmarks.value, 'landmarks');
      expect(EpubStructuralSemanticsProperty.pageList.value, 'page-list');
      expect(EpubStructuralSemanticsProperty.cover.value, 'cover');
      expect(EpubStructuralSemanticsProperty.pagebreak.value, 'pagebreak');
    });
  });

  group('exceptions and entities', () {
    test('exception hierarchy and toString', () {
      const container = EpubContainerException('bad container');
      expect(container, isA<EpubSchemaException>());
      expect(container, isA<EpubReaderException>());
      expect(container, isA<EpubException>());
      expect(container.schemaFileType, EpubSchemaFileType.metaInfContainer);
      expect(container.toString(), contains('bad container'));

      const package = EpubPackageException('bad opf', cause: 'xml');
      expect(package.schemaFileType, EpubSchemaFileType.opfPackage);
      expect(package.toString(), contains('bad opf'));
      expect(package.toString(), contains('xml'));

      const ncx = Epub2NcxException('bad ncx');
      expect(ncx.schemaFileType, EpubSchemaFileType.epub2Ncx);
      const nav = Epub3NavException('bad nav');
      expect(nav.schemaFileType, EpubSchemaFileType.epub3NavDocument);
      const smil = EpubSmilException('bad smil');
      expect(smil.schemaFileType, EpubSchemaFileType.smil);
      const write = EpubWriteException('bad write');
      expect(write, isA<EpubWriterException>());
      expect(write, isA<EpubException>());
      expect(const EpubException('').toString(), 'EpubException');
    });

    test('EpubBook copies lists defensively', () {
      final content = EpubContent();
      final schema = const EpubSchema(
        package: EpubPackage(
          epubVersion: EpubVersion.epub2,
          metadata: EpubMetadata(),
          manifest: EpubManifest(),
          spine: EpubSpine(),
        ),
        packageFilePath: 'content.opf',
        contentDirectoryPath: '',
      );
      final authors = ['A'];
      final order = [textFile('a.xhtml', 'a.xhtml', 'a')];
      final nav = [
        const EpubNavigationItem(
          type: EpubNavigationItemType.header,
          title: 'Header',
        ),
      ];
      final book = EpubBook(
        title: 'T',
        author: 'A',
        authorList: authors,
        readingOrder: order,
        navigation: nav,
        schema: schema,
        content: content,
      );
      authors.add('B');
      order.clear();
      nav.clear();
      expect(book.authorList, ['A']);
      expect(book.readingOrder.length, 1);
      expect(book.navigation!.length, 1);
      expect(book.toString(), contains('T'));
      expect(book.navigation!.single.toString(), contains('Header'));
      expect(book.readingOrder.single.toString(), isNotEmpty);
      expect(content.allFiles.local, isEmpty);
      expect(content.html.local, isEmpty);
      expect(content.css.local, isEmpty);
      expect(content.images.local, isEmpty);
      expect(content.fonts.local, isEmpty);
      expect(content.audio.local, isEmpty);
      final refContent = EpubContentRef();
      expect(refContent.allFiles.local, isEmpty);
      expect(refContent.cover, isNull);
      expect(refContent.navigationHtmlFile, isNull);
    });
  });
}
