import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

final class _CollectingSink implements AsyncSink {
  final BytesBuilder _builder = BytesBuilder(copy: false);
  bool flushed = false;
  bool closed = false;
  int closeCalls = 0;
  Object? failOnWrite;
  Object? failOnClose;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (failOnWrite != null) throw failOnWrite!;
    final bytes = source.readByteArray(byteCount: byteCount);
    _builder.add(bytes);
  }

  @override
  Future<void> flush() async {
    flushed = true;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    closed = true;
    if (failOnClose != null) throw failOnClose!;
  }

  Uint8List takeBytes() => _builder.takeBytes();
}

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.bytes, {this.chunkSize = 7});

  final Uint8List bytes;
  final int chunkSize;
  int _offset = 0;
  bool closed = false;
  int? failAfterBytes;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (closed) throw StateError('closed');
    if (failAfterBytes != null && _offset >= failAfterBytes!) {
      throw StateError('source failed');
    }
    if (_offset >= bytes.length) return -1;
    var count = byteCount < chunkSize ? byteCount : chunkSize;
    final remaining = bytes.length - _offset;
    if (count > remaining) count = remaining;
    if (failAfterBytes != null) {
      final allowed = failAfterBytes! - _offset;
      if (allowed <= 0) throw StateError('source failed');
      if (count > allowed) count = allowed;
    }
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

int _findSignature(Uint8List bytes, int signature, {int from = 0}) {
  for (var i = from; i + 4 <= bytes.length; i++) {
    final value =
        bytes[i] +
        bytes[i + 1] * 0x100 +
        bytes[i + 2] * 0x10000 +
        bytes[i + 3] * 0x1000000;
    if (value == signature) return i;
  }
  return -1;
}

void _writeUint16(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >>> 8) & 0xFF;
}

void _writeUint32(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >>> 8) & 0xFF;
  bytes[offset + 2] = (value >>> 16) & 0xFF;
  bytes[offset + 3] = (value >>> 24) & 0xFF;
}

void main() {
  group('ZipEncoder and ZipReader', () {
    test(
      'roundtrips files, directories, comments, unicode and metadata',
      () async {
        final text = utf8.encode('Hello, anzip! ' * 100);
        final binary = Uint8List.fromList(
          List<int>.generate(1000, (i) => i & 0xFF),
        );
        final modified = DateTime(2024, 1, 2, 3, 4, 6);
        final bytes = ZipEncoder(comment: 'archive comment').encodeBytes([
          ZipEntryData.bytes(
            'docs/hello.txt',
            text,
            lastModified: modified,
            comment: 'entry comment',
          ),
          ZipEntryData.bytes(
            'data.bin',
            binary,
            compression: ZipCompression.store,
            lastModified: DateTime(2020, 12, 31, 23, 59, 58),
          ),
          ZipEntryData.directory(
            'empty',
            lastModified: DateTime(2021, 5, 6, 7, 8, 10),
          ),
          ZipEntryData.bytes('café/文件.txt', utf8.encode('unicode name')),
        ]);

        final reader = await ZipReader.openBytes(bytes);
        expect(reader.isZip64, isFalse);
        expect(reader.comment, 'archive comment');
        expect((await reader.readEntries()).map((e) => e.name), [
          'docs/hello.txt',
          'data.bin',
          'empty/',
          'café/文件.txt',
        ]);
        final hello = (await reader.findEntry('docs/hello.txt'))!;
        expect(hello.isDirectory, isFalse);
        expect(hello.isEncrypted, isFalse);
        expect(hello.compression, ZipCompression.deflate);
        expect(hello.uncompressedSize, text.length);
        expect(hello.lastModified, modified);
        expect(hello.comment, 'entry comment');
        expect(await reader.readBytes(hello), text);

        final data = (await reader.findEntry('data.bin'))!;
        expect(data.compression, ZipCompression.store);
        expect(data.compressedSize, binary.length);
        expect(data.uncompressedSize, binary.length);
        expect(await reader.readBytes(data), binary);

        final dir = (await reader.findEntry('empty/'))!;
        expect(dir.isDirectory, isTrue);
        expect(dir.compression, ZipCompression.store);
        await expectLater(reader.openRead(dir), throwsA(isA<ZipException>()));

        final unicode = (await reader.findEntry('café/文件.txt'))!;
        expect(await reader.readBytes(unicode), utf8.encode('unicode name'));
        expect((await reader.findEntry('missing')), isNull);
        await reader.close();
        await reader.close();
        expect(reader.isClosed, isTrue);
      },
    );

    test('encodes and decodes an empty archive', () async {
      final bytes = ZipEncoder(comment: 'empty').encodeBytes([]);
      final reader = await ZipReader.openBytes(bytes);
      expect((await reader.readEntries()), isEmpty);
      expect(reader.comment, 'empty');
    });

    test('decodes CP437 names without UTF-8 flag', () async {
      // Minimal stored ZIP with name "café" encoded as CP437 (0x63 0x61 0x66 0x82).
      final name = <int>[0x63, 0x61, 0x66, 0x82];
      final data = <int>[1, 2, 3, 4, 5];
      final out = BytesBuilder();
      void u16(int v) => out.add([v & 0xFF, (v >>> 8) & 0xFF]);
      void u32(int v) => out.add([
        v & 0xFF,
        (v >>> 8) & 0xFF,
        (v >>> 16) & 0xFF,
        (v >>> 24) & 0xFF,
      ]);

      final crc = _crc32(data);
      u32(0x04034B50);
      u16(20);
      u16(0);
      u16(0);
      u16(0);
      u16(0);
      u32(crc);
      u32(data.length);
      u32(data.length);
      u16(name.length);
      u16(0);
      out.add(name);
      out.add(data);
      final centralOffset = out.length;
      u32(0x02014B50);
      u16(0x031E);
      u16(20);
      u16(0);
      u16(0);
      u16(0);
      u16(0);
      u32(crc);
      u32(data.length);
      u32(data.length);
      u16(name.length);
      u16(0);
      u16(0);
      u16(0);
      u16(0);
      u32(0);
      u32(0);
      out.add(name);
      final centralSize = out.length - centralOffset;
      u32(0x06054B50);
      u16(0);
      u16(0);
      u16(1);
      u16(1);
      u32(centralSize);
      u32(centralOffset);
      final comment = <int>[0x82, 0x21]; // CP437 'é!'.
      u16(comment.length);
      out.add(comment);

      final reader = await ZipReader.openBytes(out.takeBytes());
      expect((await reader.readEntries()).single.name, 'café');
      expect(reader.comment, 'é!');
      expect(await reader.readBytes((await reader.readEntries()).single), data);
    });

    test('reads through ZipRandomAccess and closes input', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('a.txt', utf8.encode('abc')),
      ]);
      final input = ZipRandomAccess.fromBytes(bytes);
      final reader = await ZipReader.open(input);
      expect(
        await reader.readBytes((await reader.findEntry('a.txt'))!),
        utf8.encode('abc'),
      );
      await reader.close();
      await expectLater(input.length(), throwsStateError);
    });

    test('closes input when parsing fails', () async {
      final input = ZipRandomAccess.fromBytes(Uint8List.fromList([1, 2, 3]));
      await expectLater(ZipReader.open(input), throwsA(isA<ZipException>()));
      await expectLater(input.length(), throwsStateError);
    });
  });

  group('ZipWriter', () {
    test('streams entries and writes data descriptors', () async {
      final sink = _CollectingSink();
      final writer = ZipWriter(sink, comment: 'streamed');
      final sourceBytes = Uint8List.fromList(
        List<int>.generate(50000, (i) => (i * 13) & 0xFF),
      );
      final source = _ChunkedSource(sourceBytes);
      final storedSource = _ChunkedSource(
        Uint8List.fromList(utf8.encode('stored stream')),
      );
      await writer.addBytes('known.txt', utf8.encode('known bytes'));
      await writer.addSource('streamed.bin', source);
      await writer.addSource(
        'stored.txt',
        storedSource,
        compression: ZipCompression.store,
      );
      await writer.addDirectory('dir');
      await writer.close();
      expect(source.closed, isFalse);
      expect(storedSource.closed, isFalse);
      expect(sink.flushed, isTrue);
      expect(sink.closed, isTrue);
      expect(writer.isClosed, isTrue);
      await writer.close();

      final reader = await ZipReader.openBytes(sink.takeBytes());
      expect(reader.comment, 'streamed');
      final known = (await reader.findEntry('known.txt'))!;
      expect(known.flags & 0x0008, 0);
      expect(await reader.readBytes(known), utf8.encode('known bytes'));
      final streamed = (await reader.findEntry('streamed.bin'))!;
      expect(streamed.flags & 0x0008, 0x0008);
      expect(streamed.uncompressedSize, sourceBytes.length);
      expect(await reader.readBytes(streamed), sourceBytes);
      final stored = (await reader.findEntry('stored.txt'))!;
      expect(stored.flags & 0x0008, 0x0008);
      expect(stored.compression, ZipCompression.store);
      expect(await reader.readBytes(stored), utf8.encode('stored stream'));
      expect((await reader.findEntry('dir/'))!.isDirectory, isTrue);
    });

    test('supports closeSink false and empty writer', () async {
      final sink = _CollectingSink();
      final writer = ZipWriter(sink, closeSink: false);
      await writer.close();
      expect(sink.flushed, isTrue);
      expect(sink.closed, isFalse);
      final reader = await ZipReader.openBytes(sink.takeBytes());
      expect((await reader.readEntries()), isEmpty);
    });

    test('rejects duplicate names and invalid arguments', () async {
      final sink = _CollectingSink();
      final writer = ZipWriter(sink);
      await writer.addBytes('a.txt', [1]);
      await expectLater(
        writer.addBytes('a.txt', [2]),
        throwsA(isA<ArgumentError>()),
      );
      expect(() => writer.addBytes('', [1]), throwsA(isA<ArgumentError>()));
      expect(
        () => writer.addBytes('b.txt', [1], compressionLevel: 10),
        throwsRangeError,
      );
      expect(
        () => writer.addBytes('c.txt', [1], lastModified: DateTime(1970)),
        throwsA(isA<ArgumentError>()),
      );
      await writer.close();
      expect(() => writer.addBytes('d.txt', [1]), throwsStateError);
    });

    test(
      'marks writer failed and rethrows original source error on close',
      () async {
        final sink = _CollectingSink();
        final writer = ZipWriter(sink);
        final source = _ChunkedSource(
          Uint8List.fromList(List<int>.filled(100, 1)),
        )..failAfterBytes = 20;
        final error = await writer
            .addSource('broken.bin', source)
            .then<Object?>((_) => null, onError: (Object e) => e);
        expect(error, isA<StateError>());
        await expectLater(writer.addBytes('other.txt', [1]), throwsStateError);
        await expectLater(writer.close(), throwsA(same(error)));
        expect(sink.closed, isTrue);
      },
    );

    test('propagates sink write failures', () async {
      final sink = _CollectingSink()..failOnWrite = StateError('disk full');
      final writer = ZipWriter(sink);
      await expectLater(
        writer.addBytes('a.txt', [1, 2, 3]),
        throwsA(isA<StateError>()),
      );
      await expectLater(writer.close(), throwsA(isA<StateError>()));
    });

    test('closes a throwing sink once and respects closeSink false', () async {
      final failing = _CollectingSink()..failOnClose = StateError('close');
      final writer = ZipWriter(failing);
      await writer.addBytes('a.txt', [1, 2, 3]);
      await expectLater(writer.close(), throwsA(isA<StateError>()));
      expect(failing.closeCalls, 1);

      final open = _CollectingSink()..failOnWrite = StateError('write');
      final writer2 = ZipWriter(open, closeSink: false);
      await expectLater(
        writer2.addBytes('b.txt', [1]),
        throwsA(isA<StateError>()),
      );
      await expectLater(writer2.close(), throwsA(isA<StateError>()));
      expect(open.closeCalls, 0);
      expect(open.closed, isFalse);
    });
  });

  group('ZIP64', () {
    test('roundtrips forced ZIP64 with encoder', () async {
      final bytes = ZipEncoder(zip64: true).encodeBytes([
        ZipEntryData.bytes('small.txt', utf8.encode('small zip64 entry')),
        ZipEntryData.directory('dir'),
      ]);
      final reader = await ZipReader.openBytes(bytes);
      expect(reader.isZip64, isTrue);
      expect((await reader.readEntries()).every((e) => e.isZip64), isTrue);
      expect(
        await reader.readBytes((await reader.findEntry('small.txt'))!),
        utf8.encode('small zip64 entry'),
      );
    });

    test('roundtrips forced ZIP64 with streaming writer', () async {
      final sink = _CollectingSink();
      final writer = ZipWriter(sink, zip64: true);
      final data = Uint8List.fromList(
        List<int>.generate(30000, (i) => (i * 3) & 0xFF),
      );
      await writer.addSource(
        'stream.bin',
        _ChunkedSource(data, chunkSize: 1000),
      );
      await writer.addDirectory('dir');
      await writer.close();
      final reader = await ZipReader.openBytes(sink.takeBytes());
      expect(reader.isZip64, isTrue);
      final entry = (await reader.findEntry('stream.bin'))!;
      expect(entry.isZip64, isTrue);
      expect(entry.flags & 0x0008, 0x0008);
      expect(await reader.readBytes(entry), data);
      expect((await reader.findEntry('dir/'))!.isDirectory, isTrue);
    });

    test('opens forced ZIP64 archives through ZipRandomAccess', () async {
      final bytes = ZipEncoder(
        zip64: true,
        comment: 'z64',
      ).encodeBytes([ZipEntryData.bytes('a.txt', utf8.encode('async zip64'))]);
      final reader = await ZipReader.open(ZipRandomAccess.fromBytes(bytes));
      expect(reader.isZip64, isTrue);
      expect(reader.comment, 'z64');
      expect(
        await reader.readBytes((await reader.findEntry('a.txt'))!),
        utf8.encode('async zip64'),
      );
      await reader.close();
    });
  });

  group('validation and corruption', () {
    test('detects CRC mismatch', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes(
          'a.txt',
          utf8.encode('hello'),
          compression: ZipCompression.store,
        ),
      ]);
      final index = _findSignature(bytes, 0x04034B50);
      final header = bytes.sublist(index, index + 30);
      final nameLength = header[26] + header[27] * 0x100;
      final extraLength = header[28] + header[29] * 0x100;
      final dataOffset = index + 30 + nameLength + extraLength;
      bytes[dataOffset] ^= 0xFF;
      final reader = await ZipReader.openBytes(bytes);
      await expectLater(
        reader.readBytes((await reader.findEntry('a.txt'))!),
        throwsA(isA<ZipException>()),
      );
    });

    test('detects size exceeding declared uncompressed size', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('a.txt', utf8.encode('hello world' * 20)),
      ]);
      final central = _findSignature(bytes, 0x02014B50);
      _writeUint32(bytes, central + 24, 10); // Claim 10 uncompressed bytes.
      final reader = await ZipReader.openBytes(bytes);
      await expectLater(
        reader.readBytes((await reader.findEntry('a.txt'))!),
        throwsA(isA<ZipException>()),
      );
    });

    test('rejects encrypted and unsupported entries', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('a.txt', [1, 2, 3]),
      ]);
      final local = _findSignature(bytes, 0x04034B50);
      final central = _findSignature(bytes, 0x02014B50);
      _writeUint16(bytes, local + 6, 1);
      _writeUint16(bytes, central + 8, 1);
      final encryptedReader = await ZipReader.openBytes(bytes);
      final encryptedEntry = (await encryptedReader.readEntries()).single;
      expect(encryptedEntry.isEncrypted, isTrue);
      await expectLater(
        encryptedReader.openRead(encryptedEntry),
        throwsA(isA<ZipException>()),
      );

      final unsupported = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('b.txt', [1, 2, 3]),
      ]);
      final local2 = _findSignature(unsupported, 0x04034B50);
      final central2 = _findSignature(unsupported, 0x02014B50);
      _writeUint16(unsupported, local2 + 8, 12);
      _writeUint16(unsupported, central2 + 10, 12);
      final unsupportedReader = await ZipReader.openBytes(unsupported);
      final unsupportedEntry = (await unsupportedReader.readEntries()).single;
      expect(unsupportedEntry.compression, isNull);
      await expectLater(
        unsupportedReader.openRead(unsupportedEntry),
        throwsA(isA<ZipException>()),
      );
    });

    test('rejects multi-disk archives', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('a.txt', [1]),
      ]);
      final eocd = _findSignature(bytes, 0x06054B50);
      _writeUint16(bytes, eocd + 4, 1);
      await expectLater(
        ZipReader.openBytes(bytes),
        throwsA(isA<ZipException>()),
      );
    });

    test('rejects invalid and truncated archives', () async {
      await expectLater(
        ZipReader.openBytes(Uint8List(10)),
        throwsA(isA<ZipException>()),
      );
      await expectLater(
        ZipReader.openBytes(Uint8List.fromList(List.filled(100, 0))),
        throwsA(isA<ZipException>()),
      );
      final valid = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('a.txt', [1, 2, 3]),
      ]);
      await expectLater(
        ZipReader.openBytes(valid.sublist(0, valid.length - 5)),
        throwsA(isA<ZipException>()),
      );
    });

    test('rejects entries from another reader', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('a.txt', [1]),
      ]);
      final first = await ZipReader.openBytes(bytes);
      final second = await ZipReader.openBytes(bytes);
      await expectLater(
        second.openRead((await first.readEntries()).single),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('source close is idempotent and skips verification', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('a.txt', List<int>.filled(1000, 1)),
      ]);
      final reader = await ZipReader.openBytes(bytes);
      final source = await reader.openRead((await reader.findEntry('a.txt'))!);
      final buffer = Buffer();
      expect(await source.read(buffer, 10), 10);
      await source.close();
      await source.close();
      await expectLater(source.read(Buffer(), 1), throwsStateError);
      await reader.close();
    });

    test('roundtrips empty files with both compression methods', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('empty-deflate', const <int>[]),
        ZipEntryData.bytes(
          'empty-store',
          const <int>[],
          compression: ZipCompression.store,
        ),
      ]);
      final reader = await ZipReader.openBytes(bytes);
      for (final entry in (await reader.readEntries())) {
        expect(entry.uncompressedSize, 0);
        expect(await reader.readBytes(entry), isEmpty);
      }
    });

    test('rejects declared size larger than decompressed data', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('a.txt', utf8.encode('hello')),
      ]);
      final central = _findSignature(bytes, 0x02014B50);
      _writeUint32(bytes, central + 24, 10);
      final reader = await ZipReader.openBytes(bytes);
      await expectLater(
        reader.readBytes((await reader.findEntry('a.txt'))!),
        throwsA(isA<ZipException>()),
      );
    });

    test('rejects local header name mismatch', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('abc.txt', utf8.encode('data')),
      ]);
      final local = _findSignature(bytes, 0x04034B50);
      bytes[local + 30] = 0x7A; // 'z' instead of 'a'.
      final reader = await ZipReader.openBytes(bytes);
      await expectLater(
        reader.openRead((await reader.readEntries()).single),
        throwsA(isA<ZipException>()),
      );
    });

    test('rejects invalid UTF-8 in a UTF-8 flagged name', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('abc.txt', const <int>[]),
      ]);
      final local = _findSignature(bytes, 0x04034B50);
      final central = _findSignature(bytes, 0x02014B50);
      _writeUint16(bytes, local + 6, 0x0800);
      _writeUint16(bytes, central + 8, 0x0800);
      bytes[local + 30] = 0xFF;
      bytes[central + 46] = 0xFF;
      final reader = await ZipReader.openBytes(bytes);
      await expectLater(reader.readEntries(), throwsA(isA<ZipException>()));
      await reader.close();
    });

    test('rejects malformed and reserved extra fields', () {
      expect(
        () => ZipEncoder().encodeBytes([
          ZipEntryData.bytes('a', const <int>[1], extra: const <int>[1, 2]),
        ]),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => ZipEncoder().encodeBytes([
          ZipEntryData.bytes(
            'a',
            const <int>[1],
            extra: const <int>[1, 0, 0, 0],
          ),
        ]),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => ZipEncoder().encodeBytes([
          ZipEntryData.bytes('a', const <int>[1], compressionLevel: 10),
        ]),
        throwsRangeError,
      );
    });

    test('fails source reads after the reader is closed', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('a.txt', List<int>.filled(100, 1)),
      ]);
      final reader = await ZipReader.openBytes(bytes);
      final source = await reader.openRead((await reader.findEntry('a.txt'))!);
      await reader.close();
      await expectLater(source.read(Buffer(), 10), throwsStateError);
      await source.close();
    });

    test('preserves valid extra fields and UTF-8 comments', () async {
      const extra = <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB];
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes(
          'a.txt',
          utf8.encode('data'),
          comment: 'café',
          extra: extra,
        ),
      ]);
      final reader = await ZipReader.openBytes(bytes);
      final entry = (await reader.readEntries()).single;
      expect(entry.flags & 0x0800, 0x0800);
      expect(entry.comment, 'café');
      expect(entry.extra, extra);
      expect(await reader.readBytes(entry), utf8.encode('data'));
    });

    test('only interprets Unix mode bits for Unix host systems', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('link', const <int>[
          1,
          2,
          3,
        ], compression: ZipCompression.store),
      ]);
      final central = _findSignature(bytes, 0x02014B50);
      _writeUint32(bytes, central + 38, 0xA1FF0000); // Unix symlink mode.
      final unixReader = await ZipReader.openBytes(bytes);
      final unixEntry = (await unixReader.readEntries()).single;
      expect(unixEntry.isSymlink, isTrue);
      expect(unixEntry.isDirectory, isFalse);

      _writeUint16(bytes, central + 4, 0x001E); // DOS/Windows host.
      final dosReader = await ZipReader.openBytes(bytes);
      final dosEntry = (await dosReader.readEntries()).single;
      expect(dosEntry.isSymlink, isFalse);
      expect(dosEntry.isDirectory, isFalse);
    });

    test(
      'rejects trailing slash file names and validates store levels',
      () async {
        expect(
          () => ZipEntryData.bytes('dir/', const <int>[1]),
          throwsArgumentError,
        );
        expect(
          () => ZipEncoder().encodeBytes([
            ZipEntryData.bytes('dir/', const <int>[
              1,
            ], compression: ZipCompression.deflate),
          ]),
          throwsArgumentError,
        );
        expect(
          () => ZipEncoder().encodeBytes([
            ZipEntryData.bytes(
              'x',
              const <int>[1],
              compression: ZipCompression.store,
              compressionLevel: 10,
            ),
          ]),
          throwsRangeError,
        );

        final writer = ZipWriter(_CollectingSink());
        expect(
          () => writer.addBytes('dir/', const <int>[1]),
          throwsArgumentError,
        );
        expect(
          () => writer.addSource('dir/', _ChunkedSource(Uint8List(1))),
          throwsArgumentError,
        );
        expect(
          () => writer.addBytes(
            'x',
            const <int>[1],
            compression: ZipCompression.store,
            compressionLevel: 10,
          ),
          throwsRangeError,
        );
        expect(() => writer.addDirectory(''), throwsArgumentError);
        await writer.close();
      },
    );
  });

  group('extra fields, attributes and symlinks', () {
    test('writes extra fields to local and central headers', () async {
      const extra = <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB];
      final sink = _CollectingSink();
      final writer = ZipWriter(sink);
      await writer.addBytes('a.txt', utf8.encode('data'), extra: extra);
      await writer.addSource(
        'b.txt',
        _ChunkedSource(utf8.encode('stream')),
        extra: extra,
      );
      await writer.addDirectory('dir', extra: extra);
      await writer.close();

      final bytes = sink.takeBytes();
      final reader = await ZipReader.openBytes(bytes);
      for (final name in <String>['a.txt', 'b.txt', 'dir/']) {
        expect((await reader.findEntry(name))!.extra, extra);
      }
      final local = _findSignature(bytes, 0x04034B50);
      final nameLength = bytes[local + 26] + bytes[local + 27] * 0x100;
      final extraLength = bytes[local + 28] + bytes[local + 29] * 0x100;
      expect(extraLength, extra.length);
      expect(
        bytes.sublist(
          local + 30 + nameLength,
          local + 30 + nameLength + extraLength,
        ),
        extra,
      );
      expect(
        await reader.readBytes((await reader.findEntry('a.txt'))!),
        utf8.encode('data'),
      );
      expect(
        await reader.readBytes((await reader.findEntry('b.txt'))!),
        utf8.encode('stream'),
      );
    });

    test('supports custom external attributes and defaults', () async {
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('file.txt', const <int>[1]),
        ZipEntryData.bytes('custom.txt', const <int>[
          2,
        ], externalAttributes: 0x81A00000),
        ZipEntryData.directory('dir'),
        ZipEntryData.directory('custom-dir', externalAttributes: 0x41C00010),
        ZipEntryData.symlink('link', 'target'),
      ]);
      final reader = await ZipReader.openBytes(bytes);
      expect(
        (await reader.findEntry('file.txt'))!.externalAttributes,
        0x81A40000,
      );
      expect(
        (await reader.findEntry('custom.txt'))!.externalAttributes,
        0x81A00000,
      );
      expect((await reader.findEntry('dir/'))!.externalAttributes, 0x41ED0010);
      expect(
        (await reader.findEntry('custom-dir/'))!.externalAttributes,
        0x41C00010,
      );
      final link = (await reader.findEntry('link'))!;
      expect(link.externalAttributes, 0xA1FF0000);
      expect(link.isSymlink, isTrue);
      expect(link.isDirectory, isFalse);

      final sink = _CollectingSink();
      final writer = ZipWriter(sink);
      await writer.addBytes('w.txt', const <int>[
        3,
      ], externalAttributes: 0x81A00000);
      await writer.addDirectory('wdir', externalAttributes: 0x41C00010);
      await writer.close();
      final written = await ZipReader.openBytes(sink.takeBytes());
      expect(
        (await written.findEntry('w.txt'))!.externalAttributes,
        0x81A00000,
      );
      expect(
        (await written.findEntry('wdir/'))!.externalAttributes,
        0x41C00010,
      );
    });

    test('writes symlinks with encoder and writer', () async {
      final encoded = ZipEncoder().encodeBytes([
        ZipEntryData.symlink(
          'link',
          'docs/target.txt',
          comment: 'symlink comment',
          extra: const <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB],
        ),
      ]);
      final encodedReader = await ZipReader.openBytes(encoded);
      final encodedLink = (await encodedReader.findEntry('link'))!;
      expect(encodedLink.isSymlink, isTrue);
      expect(encodedLink.isDirectory, isFalse);
      expect(encodedLink.compression, ZipCompression.store);
      expect(encodedLink.comment, 'symlink comment');
      expect(encodedLink.extra, const <int>[
        0x34,
        0x12,
        0x02,
        0x00,
        0xAA,
        0xBB,
      ]);
      expect(
        await encodedReader.readBytes(encodedLink),
        utf8.encode('docs/target.txt'),
      );

      final sink = _CollectingSink();
      final writer = ZipWriter(sink);
      await writer.addSymlink('link-store', 'target-store');
      await writer.addSymlink(
        'link-deflate',
        'target-deflate' * 20,
        compression: ZipCompression.deflate,
      );
      await writer.close();
      final reader = await ZipReader.openBytes(sink.takeBytes());
      final storeLink = (await reader.findEntry('link-store'))!;
      expect(storeLink.isSymlink, isTrue);
      expect(storeLink.compression, ZipCompression.store);
      expect(storeLink.externalAttributes, 0xA1FF0000);
      expect(await reader.readBytes(storeLink), utf8.encode('target-store'));
      final deflateLink = (await reader.findEntry('link-deflate'))!;
      expect(deflateLink.isSymlink, isTrue);
      expect(deflateLink.compression, ZipCompression.deflate);
      expect(
        await reader.readBytes(deflateLink),
        utf8.encode('target-deflate' * 20),
      );
    });

    test('validates extra, attributes and symlink arguments', () async {
      expect(
        () => ZipEntryData.symlink('link/', 'target'),
        throwsArgumentError,
      );
      expect(() => ZipEntryData.symlink('link', ''), throwsArgumentError);
      expect(
        () => ZipEntryData.bytes('x', const <int>[1], externalAttributes: -1),
        throwsRangeError,
      );
      expect(
        () => ZipEntryData.bytes('x', const <int>[
          1,
        ], externalAttributes: 0x100000000),
        throwsRangeError,
      );

      final sink = _CollectingSink();
      final writer = ZipWriter(sink);
      expect(
        () => writer.addBytes('x', const <int>[1], extra: const <int>[1, 2]),
        throwsArgumentError,
      );
      expect(
        () => writer.addBytes(
          'x',
          const <int>[1],
          extra: const <int>[1, 0, 0, 0],
        ),
        throwsArgumentError,
      );
      expect(() => writer.addSymlink('link/', 'target'), throwsArgumentError);
      expect(() => writer.addSymlink('link', ''), throwsArgumentError);
      expect(
        () => writer.addBytes('x', const <int>[
          1,
        ], externalAttributes: 0x100000000),
        throwsRangeError,
      );
      await writer.addSymlink('ok-link', 'target');
      await expectLater(
        writer.addSymlink('ok-link', 'other'),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => writer.addBytes('too-long', const <int>[
          1,
        ], extra: List<int>.filled(65536, 0)),
        throwsA(isA<ZipException>()),
      );
      await writer.addBytes('too-long', const <int>[2]);
      await writer.addBytes('still-works', const <int>[3]);
      await writer.close();

      expect(
        () => ZipEncoder().encodeBytes([
          ZipEntryData.bytes('x', const <int>[
            1,
          ], extra: List<int>.filled(65536, 0)),
        ]),
        throwsA(isA<ZipException>()),
      );
    });

    test(
      'validates extra and attributes on source, directory and symlink',
      () async {
        final sink = _CollectingSink();
        final writer = ZipWriter(sink);
        expect(
          () => writer.addSource(
            's',
            _ChunkedSource(Uint8List(1)),
            extra: const <int>[1, 2],
          ),
          throwsArgumentError,
        );
        expect(
          () => writer.addDirectory('d', extra: const <int>[1, 0, 0, 0]),
          throwsArgumentError,
        );
        expect(
          () => writer.addSymlink('l', 'target', extra: const <int>[1, 2]),
          throwsArgumentError,
        );
        await writer.addSource(
          's',
          _ChunkedSource(utf8.encode('source')),
          externalAttributes: 0x81A00000,
        );
        await writer.addSymlink('l', 'target', externalAttributes: 0x81A00000);
        await writer.addDirectory('d', externalAttributes: 0x41C00010);
        await writer.close();

        final reader = await ZipReader.openBytes(sink.takeBytes());
        expect((await reader.findEntry('s'))!.externalAttributes, 0x81A00000);
        expect((await reader.findEntry('l'))!.externalAttributes, 0x81A00000);
        expect((await reader.findEntry('l'))!.isSymlink, isFalse);
        expect((await reader.findEntry('d/'))!.externalAttributes, 0x41C00010);
        expect(
          await reader.readBytes((await reader.findEntry('s'))!),
          utf8.encode('source'),
        );
        expect(
          await reader.readBytes((await reader.findEntry('l'))!),
          utf8.encode('target'),
        );
      },
    );

    test('validates ZIP64 extra length boundaries and name retries', () async {
      Uint8List validExtra(int length) {
        final bytes = Uint8List(length);
        final size = length - 4;
        bytes[0] = 0x34;
        bytes[1] = 0x12;
        bytes[2] = size & 0xFF;
        bytes[3] = (size >>> 8) & 0xFF;
        return bytes;
      }

      final maxZip64Extra = validExtra(65515);
      final tooLongZip64Extra = validExtra(65516);
      final sink = _CollectingSink();
      final writer = ZipWriter(sink, zip64: true);
      expect(
        () => writer.addBytes('a', const <int>[1], extra: tooLongZip64Extra),
        throwsA(isA<ZipException>()),
      );
      await writer.addBytes('a', const <int>[1], extra: maxZip64Extra);
      expect(
        () => writer.addSource(
          's',
          _ChunkedSource(Uint8List.fromList(const <int>[2])),
          extra: tooLongZip64Extra,
        ),
        throwsA(isA<ZipException>()),
      );
      await writer.addSource(
        's',
        _ChunkedSource(Uint8List.fromList(const <int>[2])),
        extra: maxZip64Extra,
      );
      expect(
        () => writer.addDirectory('d', extra: tooLongZip64Extra),
        throwsA(isA<ZipException>()),
      );
      await writer.addDirectory('d', extra: maxZip64Extra);
      expect(
        () => writer.addSymlink('l', 'target', extra: tooLongZip64Extra),
        throwsA(isA<ZipException>()),
      );
      await writer.addSymlink('l', 'target', extra: maxZip64Extra);
      await writer.close();

      final reader = await ZipReader.openBytes(sink.takeBytes());
      for (final name in <String>['a', 's', 'd/', 'l']) {
        final entry = (await reader.findEntry(name))!;
        expect(entry.extra.length, 65535);
        expect(entry.extra.sublist(20), maxZip64Extra);
      }
      expect(
        await reader.readBytes((await reader.findEntry('a'))!),
        const <int>[1],
      );
      expect(
        await reader.readBytes((await reader.findEntry('s'))!),
        const <int>[2],
      );
      expect(
        await reader.readBytes((await reader.findEntry('l'))!),
        utf8.encode('target'),
      );

      final nonZipSink = _CollectingSink();
      final nonZipWriter = ZipWriter(nonZipSink);
      expect(
        () => nonZipWriter.addSource(
          's',
          _ChunkedSource(Uint8List.fromList(const <int>[3])),
          extra: List<int>.filled(65536, 0),
        ),
        throwsA(isA<ZipException>()),
      );
      await nonZipWriter.addSource(
        's',
        _ChunkedSource(Uint8List.fromList(const <int>[3])),
      );
      await nonZipWriter.close();
      final nonZipReader = await ZipReader.openBytes(nonZipSink.takeBytes());
      expect(
        await nonZipReader.readBytes((await nonZipReader.findEntry('s'))!),
        [3],
      );
    });

    test(
      'combines ZIP64 extra with user extra and accepts 65535 bytes',
      () async {
        const userExtra = <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB];
        final sink = _CollectingSink();
        final writer = ZipWriter(sink, zip64: true);
        await writer.addBytes('a.txt', utf8.encode('a'), extra: userExtra);
        await writer.addSource(
          'b.txt',
          _ChunkedSource(utf8.encode('b')),
          extra: userExtra,
        );
        await writer.addDirectory('d', extra: userExtra);
        await writer.addSymlink('l', 'target', extra: userExtra);
        await writer.close();

        final reader = await ZipReader.openBytes(sink.takeBytes());
        for (final name in <String>['a.txt', 'b.txt', 'd/', 'l']) {
          final entry = (await reader.findEntry(name))!;
          expect(entry.isZip64, isTrue);
          expect(entry.extra.length, 20 + userExtra.length);
          expect(entry.extra.sublist(20), userExtra);
        }
        expect(
          await reader.readBytes((await reader.findEntry('a.txt'))!),
          utf8.encode('a'),
        );
        expect(
          await reader.readBytes((await reader.findEntry('b.txt'))!),
          utf8.encode('b'),
        );
        expect(
          await reader.readBytes((await reader.findEntry('l'))!),
          utf8.encode('target'),
        );

        final largeExtra = Uint8List(65535);
        largeExtra[0] = 0x34;
        largeExtra[1] = 0x12;
        largeExtra[2] = 0xFB; // 65531 little-endian size.
        largeExtra[3] = 0xFF;
        final largeSink = _CollectingSink();
        final largeWriter = ZipWriter(largeSink);
        await largeWriter.addBytes('large.txt', const <int>[
          1,
        ], extra: largeExtra);
        await largeWriter.close();
        final largeReader = await ZipReader.openBytes(largeSink.takeBytes());
        final largeEntry = (await largeReader.findEntry('large.txt'))!;
        expect(largeEntry.extra.length, 65535);
        expect(largeEntry.extra.sublist(0, 4), [0x34, 0x12, 0xFB, 0xFF]);
        expect(await largeReader.readBytes(largeEntry), const <int>[1]);
      },
    );
  });
}

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (0xEDB88320 ^ (crc >>> 1)) : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
