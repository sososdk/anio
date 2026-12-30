import 'dart:convert';
import 'dart:typed_data';

import 'package:anepub/anepub.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

import 'test_helpers.dart';

void main() {
  test(
    'EPUB 3 navigation and guide cover handle encoded # in file names',
    () async {
      const opf = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
 <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
  <dc:identifier id="id">urn:uuid:hash-test</dc:identifier>
  <dc:title>Hash test</dc:title>
  <dc:language>en</dc:language>
 </metadata>
 <manifest>
  <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
  <item id="c1" href="text/chap%23one.xhtml" media-type="application/xhtml+xml"/>
  <item id="cover" href="images/c%23over.png" media-type="image/png"/>
 </manifest>
 <spine><itemref idref="c1"/></spine>
 <guide><reference type="cover" href="images/c%23over.png"/></guide>
</package>''';
      const nav = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<body><nav epub:type="toc"><ol><li><a href="text/chap%23one.xhtml#sec">Chapter</a></li></ol></nav></body></html>''';
      final files = <String, List<int>>{
        'META-INF/container.xml': utf8.encode(
          '<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
        ),
        'OEBPS/content.opf': utf8.encode(opf),
        'OEBPS/nav.xhtml': utf8.encode(nav),
        'OEBPS/text/chap#one.xhtml': utf8.encode(
          '<html xmlns="http://www.w3.org/1999/xhtml"><body><h1 id="sec">Hi</h1></body></html>',
        ),
        'OEBPS/images/c#over.png': [1, 2, 3, 4],
      };
      final bytes = buildEpub(files);

      final ref = await EpubReader.openBook(bytes);
      expect(ref.content.cover?.key, 'images/c#over.png');
      expect(await ref.readCover(), [1, 2, 3, 4]);
      final navItems = (await ref.getNavigation())!;
      expect(navItems.single.link, isNotNull);
      expect(
        navItems.single.link!.contentFilePath,
        'OEBPS/text/chap#one.xhtml',
      );
      expect(navItems.single.link!.anchor, 'sec');
      await ref.close();

      final eager = await EpubReader.readBook(bytes);
      expect(eager.navigation, isNotNull);
      expect(eager.coverImage, [1, 2, 3, 4]);
    },
  );

  test('EPUB 2 NCX navigation handles encoded # in content path', () async {
    final files = epub2Files();
    files['OPS/package.opf'] = utf8.encode(
      epub2Opf.replaceAll(
        'href="text/ch1.xhtml"',
        'href="text/chap%23one.xhtml"',
      ),
    );
    final ncxText = epub2Ncx
        .replaceAll('text/ch1.xhtml', 'text/chap%23one.xhtml')
        .replaceFirst(
          '<content src="text/chap%23one.xhtml"/>',
          '<content src="text/chap%23one.xhtml#sec"/>',
        );
    files['OPS/toc.ncx'] = utf8.encode(ncxText);
    final rawCh1 = files.remove('OPS/text/ch1.xhtml')!;
    files['OPS/text/chap#one.xhtml'] = rawCh1;

    final ref = await EpubReader.openBook(buildEpub(files));
    final nav = (await ref.getNavigation())!;
    expect(nav.first.link!.contentFilePath, 'OPS/text/chap#one.xhtml');
    expect(nav.first.link!.anchor, 'sec');
    await ref.close();
  });

  test('writer encodes reserved # and ? in literal chapter paths', () async {
    for (final version in [EpubVersion.epub3, EpubVersion.epub2]) {
      final builder =
          EpubBookBuilder(
            version: version,
            title: 'Reserved paths',
            authors: const ['A'],
          )..addChapter(
            EpubChapter(
              title: 'C',
              href: 'text/chap#one?x.xhtml',
              content: '<p>Body</p>',
            ),
          );
      final bytes = await EpubWriter.writeBook(builder.build());
      final zip = await ZipReader.openBytes(bytes);
      expect(
        (await zip.readEntries()).map((entry) => entry.name),
        contains('OEBPS/text/chap#one?x.xhtml'),
      );
      final opf = utf8.decode(
        await zip.readBytes((await zip.findEntry('OEBPS/content.opf'))!),
      );
      expect(opf, contains('href="text/chap%23one%3Fx.xhtml"'));
      await zip.close();

      final book = await EpubReader.readBook(bytes);
      final item = version.isEpub3
          ? book.navigation!.single.nestedItems.single
          : book.navigation!.single;
      expect(item.link!.contentFilePath, 'OEBPS/text/chap#one?x.xhtml');
      expect(item.contentFile, isNotNull);
    }
  });

  test('generated metadata IDs never collide with existing OPF IDs', () async {
    final builder = EpubBookBuilder(title: 'IDs', authors: ['A'])
      ..addAuthor('B', fileAs: 'B, B')
      ..addMeta(name: 'custom', id: 'creator-2', content: 'custom')
      ..addMeta(name: 'other', id: 'creator-3', content: 'custom')
      ..addMeta(name: 'third', id: 'creator-2-1', content: 'custom')
      ..addChapter(EpubChapter(title: 'C', content: '<p>x</p>'));

    final bytes = await EpubWriter.writeBook(builder.build());
    final zip = await ZipReader.openBytes(bytes);
    final opfBytes = await zip.readBytes(
      (await zip.findEntry('OEBPS/content.opf'))!,
    );
    await zip.close();
    final document = XmlDocument.parse(utf8.decode(opfBytes));
    final ids = document.descendants
        .whereType<XmlElement>()
        .map((element) => element.getAttribute('id'))
        .whereType<String>()
        .toList();
    expect(ids.toSet().length, ids.length);

    final book = await EpubReader.readBook(bytes);
    final creators = book.schema.package.metadata.creators;
    expect(creators[1].fileAs, 'B, B');
  });

  test(
    'generated navigation and manifest item IDs avoid all OPF IDs',
    () async {
      for (final version in [EpubVersion.epub3, EpubVersion.epub2]) {
        final builder =
            EpubBookBuilder(
                version: version,
                title: 'IDs',
                authors: const ['A'],
              )
              ..addMeta(
                name: 'custom',
                id: version.isEpub3 ? 'nav' : 'ncx',
                content: 'x',
              )
              ..addMeta(name: 'other', id: 'item-1', content: 'y')
              ..addChapter(EpubChapter(title: 'C', content: '<p>x</p>'));
        final base = builder.build();
        final extra = EpubLocalTextContentFile(
          key: 'extra.xhtml',
          contentType: EpubContentType.xhtml11,
          contentMimeType: 'application/xhtml+xml',
          filePath: 'OEBPS/extra.xhtml',
          content: '<p>extra</p>',
        );
        final book = EpubBook(
          title: base.title,
          author: base.author,
          authorList: base.authorList,
          description: base.description,
          coverImage: base.coverImage,
          readingOrder: base.readingOrder,
          navigation: base.navigation,
          schema: base.schema,
          content: EpubContent(
            navigationHtmlFile: base.content.navigationHtmlFile,
            html: EpubContentCollection(
              local: [...base.content.html.local, extra],
            ),
            allFiles: EpubContentCollection(
              local: [...base.content.allFiles.local, extra],
            ),
          ),
        );

        final bytes = await EpubWriter.writeBook(book);
        final zip = await ZipReader.openBytes(bytes);
        final opfBytes = await zip.readBytes(
          (await zip.findEntry('OEBPS/content.opf'))!,
        );
        await zip.close();
        final document = XmlDocument.parse(utf8.decode(opfBytes));
        final elements = document.descendants.whereType<XmlElement>().toList();
        final ids = elements
            .map((element) => element.getAttribute('id'))
            .whereType<String>()
            .toList();
        expect(ids.toSet().length, ids.length);
        final manifestIds = elements
            .where((element) => element.name.local == 'item')
            .map((element) => element.getAttribute('id'))
            .toSet();
        expect(manifestIds, contains(version.isEpub3 ? 'nav-1' : 'ncx-1'));
        expect(manifestIds, contains('item-1-1'));
      }
    },
  );

  test('remote manifest and guide URIs are preserved on repack', () async {
    const remoteHref = 'https://example.com/remote%20style.css?x=%2523';
    const guideHref = 'https://example.com/guide%20page.xhtml#sec%2523';
    final opf = epub3Opf
        .replaceFirst(
          'href="https://example.com/remote.css"',
          'href="$remoteHref"',
        )
        .replaceFirst(
          '<guide>',
          '<guide>\n    <reference type="text" title="Remote" href="$guideHref"/>',
        );
    final original = await EpubReader.readBook(epub3With(opf: opf));
    expect(original.content.css.remote.single.url, remoteHref);
    expect(
      original.schema.package.guide!.items
          .firstWhere((item) => item.type == 'text')
          .href,
      'https://example.com/guide page.xhtml#sec%23',
    );

    final written = await EpubWriter.writeBook(original);
    final zip = await ZipReader.openBytes(written);
    final opfText = utf8.decode(
      await zip.readBytes((await zip.findEntry('OEBPS/content.opf'))!),
    );
    await zip.close();
    expect(opfText, contains('href="$remoteHref"'));
    expect(opfText, contains('href="$guideHref"'));
  });

  test(
    'remote covers with encoded URIs are recognized and can be ignored',
    () async {
      const remoteCover = 'https://example.com/cover%20image.png';
      final opf = epub3Opf
          .replaceFirst(
            '<item id="cover" href="images/cover.png" media-type="image/png" properties="cover-image"/>',
            '<item id="cover" href="$remoteCover" media-type="image/png" properties="cover-image"/>',
          )
          .replaceFirst(RegExp(r'\s*<guide>[\s\S]*?</guide>'), '');
      final bytes = epub3With(opf: opf);
      await expectLater(
        EpubReader.openBook(bytes),
        throwsA(isA<EpubPackageException>()),
      );
      final ref = await EpubReader.openBook(
        bytes,
        options: const EpubReaderOptions(
          bookCoverReaderOptions: BookCoverReaderOptions(
            ignoreRemoteContentFileError: true,
          ),
        ),
      );
      expect(ref.content.cover, isNull);
      expect(
        ref.content.images.remote.map((file) => file.url),
        contains(remoteCover),
      );
      await ref.close();

      const remoteGuideCover = 'https://example.com/guide%20cover.jpg';
      var opf2 = epub2Opf.replaceFirst(
        '    <meta name="cover" content="cover-img"/>\n',
        '',
      );
      opf2 = opf2.replaceFirst(
        '    <item id="css" href="styles.css" media-type="text/css"/>',
        '    <item id="css" href="styles.css" media-type="text/css"/>\n'
            '    <item id="remote-cover" href="$remoteGuideCover" '
            'media-type="image/jpeg"/>',
      );
      opf2 = opf2.replaceFirst(
        '<reference type="cover" title="Cover" href="images/cover.jpg"/>',
        '<reference type="cover" title="Cover" href="$remoteGuideCover"/>',
      );
      final bytes2 = epub2With(opf: opf2);
      await expectLater(
        EpubReader.openBook(bytes2),
        throwsA(isA<EpubPackageException>()),
      );
      final ref2 = await EpubReader.openBook(
        bytes2,
        options: const EpubReaderOptions(
          bookCoverReaderOptions: BookCoverReaderOptions(
            ignoreRemoteContentFileError: true,
          ),
        ),
      );
      expect(ref2.content.cover, isNull);
      await ref2.close();
    },
  );

  test('builder generated IDs avoid metadata IDs', () async {
    for (final version in [EpubVersion.epub3, EpubVersion.epub2]) {
      final builder =
          EpubBookBuilder(
              version: version,
              title: 'Builder IDs',
              authors: const ['A'],
            )
            ..addMeta(name: 'm1', id: 'pub-id', content: 'x')
            ..addMeta(name: 'm2', id: 'chapter-1', content: 'x')
            ..addMeta(name: 'm3', id: 'resource-1', content: 'x')
            ..addMeta(name: 'm4', id: 'cover-image', content: 'x')
            ..addResource('extra.bin', const [
              1,
              2,
              3,
            ], mediaType: 'application/octet-stream')
            ..setCover(coverPngBytes, path: 'cover.png')
            ..addChapter(EpubChapter(title: 'C', content: '<p>x</p>'));
      final bytes = await EpubWriter.writeBook(builder.build());
      final zip = await ZipReader.openBytes(bytes);
      final opfText = utf8.decode(
        await zip.readBytes((await zip.findEntry('OEBPS/content.opf'))!),
      );
      await zip.close();
      final document = XmlDocument.parse(opfText);
      final elements = document.descendants.whereType<XmlElement>().toList();
      final ids = elements
          .map((element) => element.getAttribute('id'))
          .whereType<String>()
          .toList();
      expect(ids.toSet().length, ids.length);
      expect(
        ids,
        containsAll([
          'pub-id',
          'chapter-1',
          'resource-1',
          'cover-image',
          'pub-id-1',
          'chapter-1-1',
          'resource-2',
          'cover-image-1',
        ]),
      );
      final package = elements.firstWhere(
        (element) => element.name.local == 'package',
      );
      expect(package.getAttribute('unique-identifier'), 'pub-id-1');
      if (version.isEpub2) {
        final coverMeta = elements
            .where((element) => element.name.local == 'meta')
            .firstWhere((element) => element.getAttribute('name') == 'cover');
        expect(coverMeta.getAttribute('content'), 'cover-image-1');
      }
    }
  });

  test(
    'lazy central-directory ZIP errors are wrapped as EpubReaderException',
    () async {
      final bytes = Uint8List.fromList(epub3Bytes());
      var eocd = -1;
      for (var i = bytes.length - 22; i >= 0; i--) {
        if (bytes[i] == 0x50 &&
            bytes[i + 1] == 0x4B &&
            bytes[i + 2] == 0x05 &&
            bytes[i + 3] == 0x06) {
          eocd = i;
          break;
        }
      }
      expect(eocd, greaterThanOrEqualTo(0));
      final centralOffset =
          bytes[eocd + 16] |
          (bytes[eocd + 17] << 8) |
          (bytes[eocd + 18] << 16) |
          (bytes[eocd + 19] << 24);
      bytes[centralOffset] = 0; // Break the first central-directory signature.
      await expectLater(
        EpubReader.openBook(bytes),
        throwsA(isA<EpubReaderException>()),
      );
    },
  );

  test('reading content from a closed EPUB reference is wrapped', () async {
    final ref = await EpubReader.openBook(epub3Bytes());
    final file = ref.content.html.local.first;
    await ref.close();
    await expectLater(
      file.readContentAsBytes(),
      throwsA(isA<EpubContentException>()),
    );
  });

  test('unknown property and relationship tokens survive repacking', () async {
    const opf = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
 <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
  <dc:identifier id="id">urn:uuid:props</dc:identifier>
  <dc:title>Props</dc:title>
  <dc:language>en</dc:language>
  <link href="https://example.com/meta" rel="record custom-rel" properties="onix custom-link-prop"/>
 </metadata>
 <manifest>
  <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav custom:nav-prop"/>
  <item id="ch1" href="text/c1.xhtml" media-type="application/xhtml+xml" properties="custom:item-prop"/>
 </manifest>
 <spine><itemref idref="ch1" properties="custom:spine-prop"/></spine>
</package>''';
    const nav =
        '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc"><ol><li><a href="text/c1.xhtml">C</a></li></ol></nav></body></html>';
    final files = <String, List<int>>{
      'META-INF/container.xml': utf8.encode(
        '<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
      ),
      'OEBPS/content.opf': utf8.encode(opf),
      'OEBPS/nav.xhtml': utf8.encode(nav),
      'OEBPS/text/c1.xhtml': utf8.encode('<p>x</p>'),
    };
    final original = await EpubReader.readBook(buildEpub(files));
    final written = await EpubWriter.writeBook(original);
    final zip = await ZipReader.openBytes(written);
    final opfText = utf8.decode(
      await zip.readBytes((await zip.findEntry('OEBPS/content.opf'))!),
    );
    await zip.close();

    for (final token in [
      'custom:nav-prop',
      'custom:item-prop',
      'custom:spine-prop',
      'custom-rel',
      'custom-link-prop',
    ]) {
      expect(opfText, contains(token));
    }
    final readBack = await EpubReader.readBook(written);
    expect(
      readBack.schema.package.metadata.links.single.unknownRelationships,
      contains('custom-rel'),
    );
    expect(
      readBack.schema.package.metadata.links.single.unknownProperties,
      contains('custom-link-prop'),
    );
    expect(
      readBack.schema.package.manifest.items
          .firstWhere((i) => i.id == 'nav')
          .unknownProperties,
      contains('custom:nav-prop'),
    );
  });
}
