import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

final class _Sink implements AsyncSink {
  final BytesBuilder _builder = BytesBuilder(copy: false);

  @override
  Future<void> write(Buffer source, int byteCount) async {
    _builder.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}

  Uint8List bytes() => _builder.toBytes();
}

void main() {
  group('normalizeZipEntryPath', () {
    test('normalizes separators, dots, and trailing slash', () {
      const valid = <String, String>{
        'a/b': 'a/b',
        r'a\b': 'a/b',
        'a//b': 'a/b',
        'a/./b': 'a/b',
        './a': 'a',
        'a/b/': 'a/b/',
        r'a\b\': 'a/b/',
        'a/./': 'a/',
        '.hidden': '.hidden',
        '..a': '..a',
        '...': '...',
        'a..b': 'a..b',
        '目录/文件.txt': '目录/文件.txt',
      };
      valid.forEach((input, expected) {
        expect(normalizeZipEntryPath(input), expected, reason: input);
      });
    });

    test('rejects unsafe paths with ZipException and entryName', () {
      const invalid = <String>[
        '',
        'a\u0000b',
        '/a',
        r'\a',
        r'\\server\share',
        '//server/share',
        'C:/x',
        r'C:\x',
        'C:foo',
        'C:',
        'c:x',
        'a:b',
        '..',
        '../a',
        'a/../b',
        'a/..',
        r'a\..\b',
        '.',
        './',
        r'.\',
        './.',
        'a/./..',
        './C:/x',
        r'.//C:\Windows\evil',
        './c:foo',
      ];
      for (final name in invalid) {
        try {
          normalizeZipEntryPath(name);
          fail('Expected ZipException for $name');
        } on ZipException catch (error) {
          expect(error.entryName, name, reason: name);
        }
      }
    });
  });

  group('ZipReader.safeEntryPaths', () {
    Future<ZipReader> readerFor(
      Future<void> Function(ZipWriter w) build,
    ) async {
      final sink = _Sink();
      final writer = ZipWriter(sink);
      await build(writer);
      await writer.close();
      return await ZipReader.openBytes(sink.bytes());
    }

    test(
      'returns normalized paths and allows duplicate directory nodes',
      () async {
        final reader = await readerFor((w) async {
          await w.addBytes('parent/child.txt', utf8.encode('child'));
          await w.addDirectory('parent');
          await w.addDirectory('d');
          await w.addBytes(
            r'd\',
            const <int>[],
            externalAttributes: 0x41ED0010,
          );
          await w.addBytes('a', utf8.encode('a'));
          await w.addBytes('ab', utf8.encode('ab'));
          await w.addBytes('a-b', utf8.encode('a-b'));
          await w.addSymlink('s', '../outside-target');
          await w.addBytes('CON', utf8.encode('con'));
          await w.addBytes('NUL', utf8.encode('nul'));
        });
        try {
          final paths = await reader.safeEntryPaths();
          expect(paths, hasLength((await reader.readEntries()).length));
          for (final entry in (await reader.readEntries())) {
            expect(paths[entry], normalizeZipEntryPath(entry.name));
          }
          final dirEntries = (await reader.readEntries())
              .where((e) => normalizeZipEntryPath(e.name) == 'd/')
              .toList();
          expect(dirEntries, hasLength(2));
          expect(paths.containsKey(dirEntries[0]), isTrue);
          expect(paths.containsKey(dirEntries[1]), isTrue);
          final firstEntry = (await reader.readEntries()).first;
          expect(() => paths[firstEntry] = 'other', throwsUnsupportedError);
        } finally {
          await reader.close();
        }
        await expectLater(reader.safeEntryPaths(), throwsStateError);
      },
    );

    Future<void> expectConflict(
      Future<void> Function(ZipWriter w) build, {
      String? expectedOffender,
    }) async {
      final reader = await readerFor(build);
      try {
        try {
          await reader.safeEntryPaths();
          fail('Expected path conflict');
        } on ZipException catch (error) {
          if (expectedOffender != null) {
            expect(error.entryName, expectedOffender);
          }
          expect(error.message, contains('conflict'));
        }
      } finally {
        await reader.close();
      }
    }

    test('rejects duplicate non-directory paths', () async {
      await expectConflict((w) async {
        await w.addBytes('a/b', [1]);
        await w.addBytes(r'a\b', [2]);
      }, expectedOffender: r'a\b');

      await expectConflict((w) async {
        await w.addBytes('a/b', [1]);
        await w.addBytes('a//b', [2]);
      }, expectedOffender: 'a//b');

      await expectConflict((w) async {
        await w.addBytes('a/./b', [1]);
        await w.addBytes('a/b', [2]);
      }, expectedOffender: 'a/b');
    });

    test('rejects file/directory collisions in either order', () async {
      await expectConflict((w) async {
        await w.addBytes('a', [1]);
        await w.addDirectory('a');
      }, expectedOffender: 'a/');

      await expectConflict((w) async {
        await w.addDirectory('a');
        await w.addBytes('a', [1]);
      }, expectedOffender: 'a');

      await expectConflict((w) async {
        await w.addBytes(r'd\', const <int>[], externalAttributes: 0x41ED0010);
        await w.addBytes('d', [1]);
      }, expectedOffender: 'd');
    });

    test('rejects file or symlink ancestor paths in either order', () async {
      await expectConflict((w) async {
        await w.addBytes('a', [1]);
        await w.addBytes('a/b.txt', [2]);
      }, expectedOffender: 'a/b.txt');

      await expectConflict((w) async {
        await w.addBytes('a/b.txt', [2]);
        await w.addBytes('a', [1]);
      }, expectedOffender: 'a');

      await expectConflict((w) async {
        await w.addBytes('a', [1]);
        await w.addDirectory('a/b');
      }, expectedOffender: 'a/b/');

      await expectConflict((w) async {
        await w.addSymlink('link', 'target');
        await w.addBytes('link/x', [1]);
      }, expectedOffender: 'link/x');

      // Symlink with both symlink and directory attribute bits is non-directory.
      final symlinkDir = await readerFor((w) async {
        await w.addSymlink('s', 'target', externalAttributes: 0xA1FF0010);
        await w.addBytes('s/x', [1]);
      });
      try {
        final s = (await symlinkDir.readEntries()).firstWhere(
          (e) => e.name == 's',
        );
        expect(s.isSymlink, isTrue);
        expect(s.isDirectory, isTrue);
        await expectLater(
          symlinkDir.safeEntryPaths(),
          throwsA(isA<ZipException>()),
        );
      } finally {
        await symlinkDir.close();
      }
    });

    test('rejects unsafe entry names stored in archives', () async {
      final unsafeNames = <String>[
        '../outside.txt',
        '/absolute.txt',
        r'\\server\share\a.txt',
        r'C:\evil.txt',
        'a\u0000b.txt',
        '.',
        'a/../b.txt',
      ];
      for (final name in unsafeNames) {
        final bytes = ZipEncoder().encodeBytes([
          ZipEntryData.bytes(name, const <int>[1]),
        ]);
        final reader = await ZipReader.openBytes(bytes);
        try {
          try {
            await reader.safeEntryPaths();
            fail('Expected ZipException for stored name $name');
          } on ZipException catch (error) {
            expect(error.entryName, name);
          }
        } finally {
          await reader.close();
        }
      }
      final rootDirBytes = ZipEncoder().encodeBytes([
        ZipEntryData.directory('/'),
      ]);
      final rootReader = await ZipReader.openBytes(rootDirBytes);
      try {
        await expectLater(
          rootReader.safeEntryPaths(),
          throwsA(isA<ZipException>()),
        );
      } finally {
        await rootReader.close();
      }
    });
  });
}
