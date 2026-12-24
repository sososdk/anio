@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io' as io;

import 'package:anfs/anfs.dart';
import 'package:anfs/zip.dart';
import 'package:anzip/anzip.dart' as anzip;
import 'package:test/test.dart';

void main() {
  late io.Directory tempDir;
  late FileSystem fs;
  late Path base;
  late Path zipPath;

  setUp(() async {
    tempDir = await io.Directory.systemTemp.createTemp('anfs_extract_test_');
    fs = FileSystem.system();
    base = Path.parse(tempDir.path, context: fs.path);
    zipPath = base.resolve('archive.zip');
  });

  tearDown(() async {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> writeZip(List<anzip.ZipEntryData> entries) async {
    final file = io.File(zipPath.toString());
    await file.writeAsBytes(anzip.ZipEncoder().encodeBytes(entries));
  }

  test('extracts real files on disk with overwrite and password', () async {
    await writeZip(<anzip.ZipEntryData>[
      anzip.ZipEntryData.bytes('dir/hello.txt', utf8.encode('hello disk')),
    ]);
    final dest = base.resolve('out');
    await extractZip(fs, zipPath, dest);
    final f = io.File(
      '${dest.toString()}${io.Platform.pathSeparator}dir${io.Platform.pathSeparator}hello.txt',
    );
    expect(await f.readAsString(), 'hello disk');

    await expectLater(
      extractZip(fs, zipPath, dest),
      throwsA(isA<ZipException>()),
    );
    await extractZip(fs, zipPath, dest, overwrite: true);
    expect(await f.readAsString(), 'hello disk');
  });

  test('rejects pre-existing symlink ancestor and protects victim', () async {
    final outsideDir = io.Directory(
      '${tempDir.path}${io.Platform.pathSeparator}outside',
    )..createSync();
    final linkPath =
        '${tempDir.path}${io.Platform.pathSeparator}out${io.Platform.pathSeparator}esc';
    io.Directory('${tempDir.path}${io.Platform.pathSeparator}out').createSync();
    io.Link(linkPath).createSync(outsideDir.path);

    await writeZip(<anzip.ZipEntryData>[
      anzip.ZipEntryData.bytes('esc/pwn.txt', utf8.encode('escaped')),
    ]);
    await expectLater(
      extractZip(
        fs,
        zipPath,
        Path.parse(
          '${tempDir.path}${io.Platform.pathSeparator}out',
          context: fs.path,
        ),
      ),
      throwsA(isA<ZipException>()),
    );
    expect(io.Directory(outsideDir.path).listSync(), isEmpty);
  });

  test(
    'extracts near-255-character file names without temp name overflow',
    () async {
      final longName = '${'a' * 240}.txt';
      await writeZip(<anzip.ZipEntryData>[
        anzip.ZipEntryData.bytes(longName, utf8.encode('long name content')),
      ]);
      final dest = base.resolve('out');
      await extractZip(fs, zipPath, dest);
      final file = io.File(
        '${dest.toString()}${io.Platform.pathSeparator}$longName',
      );
      expect(file.readAsStringSync(), 'long name content');
      expect(io.Directory(dest.toString()).listSync().length, 1);
    },
  );

  test('creates real symlinks on POSIX with relative target text', () async {
    if (io.Platform.isWindows) return;
    await writeZip(<anzip.ZipEntryData>[
      anzip.ZipEntryData.bytes(
        'sub/target.txt',
        utf8.encode('symlink content'),
      ),
      anzip.ZipEntryData.symlink('sub/link.txt', 'target.txt'),
      anzip.ZipEntryData.symlink('sub/up_link.txt', '../top.txt'),
      anzip.ZipEntryData.bytes('top.txt', utf8.encode('top real content')),
    ]);
    final dest = base.resolve('out');
    await extractZip(fs, zipPath, dest, allowSymlinks: true);
    final sep = io.Platform.pathSeparator;
    final linkStr = '${dest.toString()}${sep}sub${sep}link.txt';
    final target = io.Link(linkStr).targetSync();
    expect(target, isNot(startsWith(sep)));
    expect(target, 'target.txt');
    expect(io.File(linkStr).readAsStringSync(), 'symlink content');

    final upLinkStr = '${dest.toString()}${sep}sub${sep}up_link.txt';
    expect(io.Link(upLinkStr).targetSync(), '../top.txt');
    expect(io.File(upLinkStr).readAsStringSync(), 'top real content');
  });
}
