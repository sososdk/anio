import 'dart:convert';
import 'dart:typed_data';

import 'package:anepub/anepub.dart';

Future<void> main() async {
  final cover = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
    '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  final builder =
      EpubBookBuilder(
          title: 'Example Book',
          authors: const ['Example Author'],
          language: 'en',
          identifier: 'urn:uuid:example-book',
        )
        ..addChapter(
          EpubChapter(
            title: 'Chapter 1',
            content: '<p>Hello EPUB!</p>',
            children: [
              EpubChapter(
                title: 'Section 1.1',
                content: '<p>Nested section.</p>',
              ),
            ],
          ),
        )
        ..addChapter(
          EpubChapter(title: 'Chapter 2', content: '<p>Second chapter.</p>'),
        )
        ..addTextResource(
          'styles/main.css',
          'body { font-family: sans-serif; }',
        )
        ..setCover(cover, path: 'images/cover.png');

  final book = builder.build();
  final bytes = await EpubWriter.writeBook(book);
  print('Wrote ${bytes.length} bytes');

  final ref = await EpubReader.openBook(Uint8List.fromList(bytes));
  print('Title: ${ref.title}');
  print('Authors: ${ref.authorList.join(', ')}');
  print('Cover: ${(await ref.readCover())?.length} bytes');
  print('EPUB version: ${ref.schema.package.epubVersion.name}');
  for (final chapter in await ref.getReadingOrder()) {
    final text = await chapter.readContent();
    print('Chapter ${chapter.key}: ${text.length} chars');
  }
  final navigation = await ref.getNavigation();
  print('Navigation: ${navigation?.map((item) => item.title).join(' > ')}');
  await ref.close();

  final eager = await EpubReader.readBook(bytes);
  print('Eager chapters: ${eager.readingOrder.map((f) => f.key).join(', ')}');
  print(
    jsonEncode({
      'title': eager.title,
      'chapters': eager.readingOrder.length,
      'hasCover': eager.coverImage != null,
    }),
  );
}
