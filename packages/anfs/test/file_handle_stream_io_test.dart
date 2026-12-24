@TestOn('vm')
library;

import 'dart:io' as io;

import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:test/test.dart';

void main() {
  late io.Directory tempDir;
  late FileSystem fs;
  late Path base;

  setUp(() async {
    tempDir = await io.Directory.systemTemp.createTemp('anfs_handle_stream_');
    fs = FileSystem.system();
    base = Path.parse(tempDir.path, context: fs.path);
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('buffered source repositions on a real file', () async {
    final file = base.resolve('source.txt');
    io.File(file.toString()).writeAsStringSync('0123456789');
    final handle = await fs.openReadOnly(file);
    final buffered = handle.source().buffer();
    expect(await buffered.request(3), isTrue);
    expect(handle.position(buffered), 0);
    expect(await buffered.readString(byteCount: 2), '01');
    expect(handle.position(buffered), 2);
    await handle.reposition(buffered, 5);
    expect(handle.position(buffered), 5);
    expect(await buffered.readString(byteCount: 3), '567');
    await handle.reposition(buffered, 1);
    expect(await buffered.readString(), '123456789');
    await buffered.close();
    await handle.close();
  });

  test('buffered sink writes, emits and repositions on a real file', () async {
    final file = base.resolve('sink.txt');
    io.File(file.toString()).writeAsStringSync('abcdefghij');
    final handle = await fs.openReadWrite(file);
    final buffered = handle.sink(fileOffset: 2).buffer();
    await buffered.writeString('XY');
    expect(handle.position(buffered), 4);
    await handle.reposition(buffered, 0);
    expect(handle.position(buffered), 0);
    await buffered.writeString('12');
    await buffered.flush();
    expect(io.File(file.toString()).readAsStringSync(), '12XYefghij');
    await buffered.writeString('Z');
    await handle.reposition(buffered, 7);
    await buffered.writeString('!');
    await buffered.emit();
    expect(handle.position(buffered), 8);
    expect(io.File(file.toString()).readAsStringSync(), '12ZYefg!ij');
    await buffered.close();
    await handle.close();
  });

  test('appendingSink appends to a real file', () async {
    final file = base.resolve('append.txt');
    io.File(file.toString()).writeAsStringSync('first');
    final handle = await fs.openReadWrite(file);
    final sink = await handle.appendingSink();
    expect(handle.position(sink), 5);
    await sink.write(Buffer()..writeString('+second'), 7);
    await sink.close();
    await handle.close();
    expect(io.File(file.toString()).readAsStringSync(), 'first+second');
  });

  test(
    'handle close defers real file release until the last stream closes',
    () async {
      final file = base.resolve('deferred.txt');
      io.File(file.toString()).writeAsStringSync('abcdef');
      final handle = await fs.openReadWrite(file);
      final source = handle.source();
      final sink = handle.sink(fileOffset: 6);
      await handle.close();
      expect(handle.isClosed, isTrue);

      final sourceBuf = Buffer();
      expect(await source.read(sourceBuf, 3), 3);
      expect(sourceBuf.readString(), 'abc');
      await sink.write(Buffer()..writeString('Z'), 1);
      await sink.flush();
      await source.close();
      // Still one stream open: deleting on Windows must wait for sink.close().
      await sink.close();
      // All references are released; the file can be removed on Windows too.
      io.File(file.toString()).deleteSync();
      expect(io.File(file.toString()).existsSync(), isFalse);
    },
  );

  test(
    'closing streams before handle releases a real file for deletion',
    () async {
      final file = base.resolve('order.txt');
      io.File(file.toString()).writeAsStringSync('abc');
      final handle = await fs.openReadWrite(file);
      final source = handle.source();
      final sink = handle.sink();
      await sink.write(Buffer()..writeString('X'), 1);
      await sink.close();
      await source.close();
      await handle.close();
      io.File(file.toString()).renameSync('${file.toString()}.moved');
      expect(io.File('${file.toString()}.moved').existsSync(), isTrue);
    },
  );
}
