import 'dart:convert';
import 'dart:typed_data';

import 'package:anzip/anzip.dart';

/// Builds a ZIP archive from [files] with `mimetype` first and stored.
Uint8List buildEpub(Map<String, Object> files) {
  final entries = <ZipEntryData>[
    ZipEntryData.bytes(
      'mimetype',
      utf8.encode('application/epub+zip'),
      compression: ZipCompression.store,
    ),
  ];
  for (final entry in files.entries) {
    final value = entry.value;
    entries.add(
      ZipEntryData.bytes(
        entry.key,
        value is String ? utf8.encode(value) : value as List<int>,
      ),
    );
  }
  return ZipEncoder().encodeBytes(entries);
}

const epub3Container = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

const epub3Opf = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf"
         xmlns:dc="http://purl.org/dc/elements/1.1/"
         xmlns:epub="http://www.idpf.org/2007/ops"
         version="3.0" unique-identifier="pub-id" id="pkg" dir="ltr"
         prefix="rendition: http://www.idpf.org/vocab/rendition/#"
         xml:lang="en">
  <metadata>
    <dc:title id="t1">Sample EPUB 3</dc:title>
    <dc:title>Second Title</dc:title>
    <dc:creator id="c1">Jane Doe</dc:creator>
    <meta refines="#c1" property="file-as">Doe, Jane</meta>
    <meta refines="#c1" property="role" scheme="marc:relators">aut</meta>
    <dc:creator>John Smith</dc:creator>
    <dc:contributor id="ct1" file-as="Editor, Ed" role="edt">Ed Editor</dc:contributor>
    <dc:subject>Fiction</dc:subject>
    <dc:description>A sample book.</dc:description>
    <dc:publisher>Example Press</dc:publisher>
    <dc:date id="d1" event="publication">2024-01-02</dc:date>
    <dc:type>Text</dc:type>
    <dc:format>application/epub+zip</dc:format>
    <dc:identifier id="pub-id">urn:uuid:12345</dc:identifier>
    <dc:source>https://example.com/source</dc:source>
    <dc:language>en</dc:language>
    <dc:relation>rel</dc:relation>
    <dc:coverage>World</dc:coverage>
    <dc:rights>All rights reserved</dc:rights>
    <meta property="dcterms:modified">2024-01-02T00:00:00Z</meta>
    <link href="https://example.com/meta.xml" rel="record" media-type="application/xml" properties="onix" hreflang="en"/>
  </metadata>
  <manifest id="manifest1">
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="ch1" href="text/chapter%201.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="text/chapter2.xhtml" media-type="application/xhtml+xml" media-overlay="smil" properties="svg"/>
    <item id="css" href="styles/main.css" media-type="text/css"/>
    <item id="cover" href="images/cover.png" media-type="image/png" properties="cover-image"/>
    <item id="font" href="fonts/font.woff2" media-type="font/woff2"/>
    <item id="audio" href="audio/sample.mp3" media-type="audio/mpeg"/>
    <item id="smil" href="overlays/overlay.smil" media-type="application/smil+xml"/>
    <item id="remote-css" href="https://example.com/remote.css" media-type="text/css"/>
    <item id="remote-img" href="https://example.com/pic.jpg" media-type="image/jpeg"/>
  </manifest>
  <spine id="spine1" page-progression-direction="ltr">
    <itemref id="r1" idref="ch1"/>
    <itemref idref="ch2" properties="page-spread-left"/>
  </spine>
  <guide>
    <reference type="cover" title="Cover" href="images/cover.png"/>
  </guide>
  <collection role="index" id="col1" dir="ltr" xml:lang="en">
    <metadata><dc:title>Index</dc:title></metadata>
    <link href="https://example.com/col.xml" rel="record" media-type="application/xml"/>
    <collection role="nested">
      <metadata><dc:title>Nested</dc:title></metadata>
    </collection>
  </collection>
</package>''';

const epub3Nav = '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml"
      xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="en">
  <head><title>Navigation</title></head>
  <body>
    <div class="wrapper">
      <nav epub:type="toc" id="toc">
        <h1>Contents</h1>
        <ol>
          <li>
            <a href="text/chapter%201.xhtml">Chapter 1</a>
            <ol>
              <li><a href="text/chapter2.xhtml#s1" title="Section title">Section 1.1</a></li>
            </ol>
          </li>
          <li>
            <span title="Part">Part 2</span>
            <ol><li><a href="text/chapter2.xhtml">Chapter 2</a></li></ol>
          </li>
          <li><a>No Href</a></li>
        </ol>
      </nav>
      <nav epub:type="landmarks" hidden>
        <ol><li><a epub:type="bodymatter" href="text/chapter2.xhtml">Start</a></li></ol>
      </nav>
      <nav id="untyped"><ol><li><span>Ignored</span></li></ol></nav>
    </div>
  </body>
</html>''';

const epub3Smil = '''<?xml version="1.0" encoding="UTF-8"?>
<smil xmlns="http://www.w3.org/ns/SMIL"
      xmlns:epub="http://www.idpf.org/2007/ops"
      version="3.0" id="smil1"
      prefix="rendition: http://www.idpf.org/vocab/rendition/#">
  <head>
    <metadata>
      <meta name="a" content="b"/>
      <meta name="c" content="d"/>
    </metadata>
  </head>
  <body id="b1" epub:textref="text/chapter%201.xhtml" epub:type="bodymatter">
    <seq id="s1" epub:textref="text/chapter%201.xhtml">
      <par id="p1" epub:type="chapter">
        <text id="tx1" src="text/chapter%201.xhtml#p1"/>
        <audio id="au1" src="audio/sample.mp3" clipBegin="0s" clipEnd="5s"/>
      </par>
    </seq>
  </body>
</smil>''';

const chapter1Xhtml = '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Chapter 1</title></head>
  <body><p>Chapter 1 body</p></body>
</html>''';

const chapter2Xhtml = '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Chapter 2</title></head>
  <body><p id="s1">Chapter 2 body</p></body>
</html>''';

const coverPngBytes = <int>[137, 80, 78, 71, 13, 10, 26, 10];
const coverJpgBytes = <int>[255, 216, 255, 224];
const fontBytes = <int>[1, 2, 3, 4];
const audioBytes = <int>[5, 6, 7, 8];

Map<String, Object> epub3Files() => <String, Object>{
  'META-INF/container.xml': epub3Container,
  'OEBPS/content.opf': epub3Opf,
  'OEBPS/nav.xhtml': epub3Nav,
  'OEBPS/text/chapter 1.xhtml': chapter1Xhtml,
  'OEBPS/text/chapter2.xhtml': chapter2Xhtml,
  'OEBPS/styles/main.css': 'body { color: black; }',
  'OEBPS/images/cover.png': coverPngBytes,
  'OEBPS/fonts/font.woff2': fontBytes,
  'OEBPS/audio/sample.mp3': audioBytes,
  'OEBPS/overlays/overlay.smil': epub3Smil,
};

Uint8List epub3Bytes() => buildEpub(epub3Files());

/// Builds a modified EPUB 3 archive.
Uint8List epub3With({
  String? opf,
  String? nav,
  String? smil,
  String? chapter1,
  Map<String, Object?> override = const {},
  Set<String> remove = const {},
}) {
  final files = epub3Files();
  if (opf != null) files['OEBPS/content.opf'] = opf;
  if (nav != null) files['OEBPS/nav.xhtml'] = nav;
  if (smil != null) files['OEBPS/overlays/overlay.smil'] = smil;
  if (chapter1 != null) files['OEBPS/text/chapter 1.xhtml'] = chapter1;
  for (final key in remove) {
    files.remove(key);
  }
  for (final entry in override.entries) {
    final value = entry.value;
    if (value == null) {
      files.remove(entry.key);
    } else {
      files[entry.key] = value;
    }
  }
  return buildEpub(files);
}

const epub2Container = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

const epub2Opf = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Sample EPUB 2</dc:title>
    <dc:creator id="c1" file-as="Doe, Jane" role="aut">Jane Doe</dc:creator>
    <dc:creator id="c2">John Smith</dc:creator>
    <meta refines="#c2" property="file-as">Smith, John</meta>
    <meta refines="#c2" property="role">aut</meta>
    <dc:contributor id="ct1" file-as="Editor, Ed" role="edt">Ed Editor</dc:contributor>
    <dc:date event="publication">2020-05-06</dc:date>
    <dc:identifier id="bookid" scheme="ISBN">978-0-00-000000-0</dc:identifier>
    <dc:language>en</dc:language>
    <meta name="cover" content="cover-img"/>
    <meta name="custom" content="value"/>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="cover-img" href="images/cover.jpg" media-type="image/jpeg"/>
    <item id="css" href="styles.css" media-type="text/css"/>
  </manifest>
  <spine id="spine" toc="ncx" page-progression-direction="rtl">
    <itemref id="r1" idref="ch1"/>
    <itemref idref="ch2" linear="no" properties="page-spread-left"/>
  </spine>
  <guide>
    <reference type="cover" title="Cover" href="images/cover.jpg"/>
    <reference type="text" title="Start" href="text/ch1.xhtml"/>
  </guide>
</package>''';

const epub2Ncx = '''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head>
    <meta name="dtb:uid" content="978-0-00-000000-0"/>
    <meta name="dtb:depth" content="2"/>
  </head>
  <docTitle><text>Sample EPUB 2</text></docTitle>
  <docAuthor><text>Jane Doe</text></docAuthor>
  <navMap>
    <navPoint id="np1" playOrder="1" class="chapter">
      <navLabel><text>Chapter 1</text></navLabel>
      <content src="text/ch1.xhtml"/>
      <navPoint id="np1-1" playOrder="2">
        <navLabel><text>Section 1.1</text></navLabel>
        <content src="text/ch1.xhtml#s1"/>
      </navPoint>
    </navPoint>
    <navPoint id="np2" playOrder="3">
      <navLabel><text>Chapter 2</text></navLabel>
      <content src="text/ch2.xhtml"/>
    </navPoint>
  </navMap>
  <pageList>
    <pageTarget id="pt1" value="1" type="normal" playOrder="1">
      <navLabel><text>1</text></navLabel>
      <content src="text/ch1.xhtml"/>
    </pageTarget>
  </pageList>
  <navList id="nl1">
    <navLabel><text>Illustrations</text></navLabel>
    <navTarget id="nt1" value="1" playOrder="1">
      <navLabel><text>Figure 1</text></navLabel>
      <content src="text/ch2.xhtml"/>
    </navTarget>
  </navList>
</ncx>''';

Map<String, Object> epub2Files() => <String, Object>{
  'META-INF/container.xml': epub2Container,
  'OPS/package.opf': epub2Opf,
  'OPS/toc.ncx': epub2Ncx,
  'OPS/text/ch1.xhtml': chapter1Xhtml,
  'OPS/text/ch2.xhtml': chapter2Xhtml,
  'OPS/images/cover.jpg': coverJpgBytes,
  'OPS/styles.css': 'p { margin: 0; }',
};

Uint8List epub2Bytes() => buildEpub(epub2Files());

/// Builds a modified EPUB 2 archive.
Uint8List epub2With({
  String? opf,
  String? ncx,
  Map<String, Object?> override = const {},
  Set<String> remove = const {},
}) {
  final files = epub2Files();
  if (opf != null) files['OPS/package.opf'] = opf;
  if (ncx != null) files['OPS/toc.ncx'] = ncx;
  for (final key in remove) {
    files.remove(key);
  }
  for (final entry in override.entries) {
    final value = entry.value;
    if (value == null) {
      files.remove(entry.key);
    } else {
      files[entry.key] = value;
    }
  }
  return buildEpub(files);
}
