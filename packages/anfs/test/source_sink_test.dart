import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:test/test.dart';

import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';

void main() {
  ensureLocationStub();
  late FileSystem fs;

  Path path(String value) => Path.parse(value, context: fs.path);

  setUp(() {
    fs = FileSystem.of(fs_memory.newFileSystemMemory());
  });

  group('source', () {
    test('reads file contents and closes idempotently', () async {
      await fs.write(path('/data.bin'), (sink) async {
        await sink.writeBytes(
          Uint8List.fromList(List.generate(20000, (i) => i & 0xFF)),
        );
      });
      final source = await fs.source(path('/data.bin'));
      final buffered = source.buffer();
      final bytes = await buffered.readByteString();
      expect(bytes.length, 20000);
      expect(bytes[0], 0);
      expect(bytes[255], 255);
      await source.close();
      await source.close();
      await expectLater(source.read(Buffer(), 1), throwsStateError);
    });

    test('fails eagerly for missing files and directories', () async {
      await expectLater(
        fs.source(path('/missing')),
        throwsA(isA<FileSystemException>()),
      );
      await fs.createDirectories(path('/dir'));
      await expectLater(
        fs.source(path('/dir')),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('exposes buffered helpers', () async {
      await fs.write(
        path('/lines.txt'),
        (s) => s.writeString('first\nsecond\n'),
      );
      final source = (await fs.source(path('/lines.txt'))).buffer();
      expect(await source.readUtf8Line(), 'first');
      expect(await source.readUtf8Line(), 'second');
      expect(await source.readUtf8Line(), isNull);
      await source.close();
    });
  });

  group('sink', () {
    test('creates and truncates files', () async {
      final file = path('/file.txt');
      final sink = await fs.sink(file);
      await sink.write(Buffer()..writeString('hello'), 5);
      await sink.flush();
      await sink.close();
      await sink.close();
      expect(await fs.read(file, (s) => s.readString()), 'hello');

      final sink2 = await fs.sink(file);
      await sink2.write(Buffer()..writeString('xy'), 2);
      await sink2.close();
      expect(await fs.read(file, (s) => s.readString()), 'xy');
    });

    test('mustCreate and directory checks', () async {
      await fs.write(path('/exists.txt'), (s) => s.writeString('a'));
      await expectLater(
        fs.sink(path('/exists.txt'), mustCreate: true),
        throwsA(isA<FileSystemException>()),
      );
      await fs.createDirectories(path('/dir'));
      await expectLater(
        fs.sink(path('/dir')),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.sink(path('/no-parent/file.txt')),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.sink(path('/exists.txt/file.txt')),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        fs.appendingSink(path('/no-parent/file.txt')),
        throwsA(isA<FileSystemException>()),
      );
      final sink = await fs.sink(path('/new.txt'), mustCreate: true);
      await sink.close();
      expect(await fs.exists(path('/new.txt')), isTrue);
    });

    test('write contract and closed state', () async {
      final sink = await fs.sink(path('/out.bin'));
      await expectLater(sink.write(Buffer(), -1), throwsRangeError);
      final tooMany = Buffer()..writeString('a');
      await expectLater(sink.write(tooMany, 2), throwsRangeError);
      expect(tooMany.length, 1);
      await sink.write(Buffer(), 0);
      await sink.close();
      final kept = Buffer()..writeString('abc');
      await expectLater(sink.write(kept, 3), throwsStateError);
      expect(kept.readString(), 'abc');
      await expectLater(sink.flush(), throwsStateError);
    });

    test('appendingSink appends and honors mustExist', () async {
      final file = path('/log.txt');
      await fs.write(file, (s) => s.writeString('a'));
      final sink = await fs.appendingSink(file);
      await sink.write(Buffer()..writeString('bc'), 2);
      await sink.close();
      expect(await fs.read(file, (s) => s.readString()), 'abc');

      final created = await fs.appendingSink(path('/new.txt'));
      await created.write(Buffer()..writeString('x'), 1);
      await created.close();
      expect(await fs.read(path('/new.txt'), (s) => s.readString()), 'x');

      await expectLater(
        fs.appendingSink(path('/missing.txt'), mustExist: true),
        throwsA(isA<FileSystemException>()),
      );
      await fs.createDirectories(path('/dir'));
      await expectLater(
        fs.appendingSink(path('/dir')),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('buffered sink writes through anio buffering', () async {
      final file = path('/buffered.txt');
      final sink = (await fs.sink(file)).buffer();
      await sink.writeString('hello ');
      await sink.writeString('world');
      await sink.emit();
      await sink.close();
      expect(await fs.read(file, (s) => s.readString()), 'hello world');
    });
  });

  group('scope helpers', () {
    test('read and write open and close', () async {
      final file = path('/scope.txt');
      final result = await fs.write(file, (sink) async {
        await sink.writeString('scope data');
        return 42;
      });
      expect(result, 42);
      expect(await fs.read(file, (s) => s.readString()), 'scope data');
    });

    test('action errors win and the source is closed', () async {
      final file = path('/scope.txt');
      await fs.write(file, (s) => s.writeString('x'));
      await expectLater(
        fs.read<String>(file, (source) async {
          throw StateError('action');
        }),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'action'),
        ),
      );
      await fs.delete(file);
      expect(await fs.exists(file), isFalse);
    });

    test('write closes the sink and flushes buffered bytes on error', () async {
      final file = path('/partial.txt');
      await expectLater(
        fs.write<void>(file, (sink) async {
          await sink.writeString('partial');
          throw StateError('boom');
        }),
        throwsA(isA<StateError>()),
      );
      expect(await fs.read(file, (s) => s.readString()), 'partial');
    });
  });
}
