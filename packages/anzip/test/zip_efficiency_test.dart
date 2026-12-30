import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

final class _CountingRandomAccess implements ZipRandomAccess {
  _CountingRandomAccess(Uint8List bytes)
    : _inner = ZipRandomAccess.fromBytes(bytes);

  final ZipRandomAccess _inner;
  final List<({int offset, int length})> reads = [];
  bool closed = false;

  int get bytesRead => reads.fold(0, (sum, read) => sum + read.length);

  void reset() => reads.clear();

  @override
  Future<int> length() => _inner.length();

  @override
  Future<Uint8List> read(int offset, int length) async {
    reads.add((offset: offset, length: length));
    return _inner.read(offset, length);
  }

  @override
  Future<void> close() async {
    closed = true;
    await _inner.close();
  }
}

Uint8List _storedArchive({
  required int count,
  int payloadSize = 0,
  String? comment,
}) {
  final entries = <ZipEntryData>[
    for (var i = 0; i < count; i++)
      ZipEntryData.bytes(
        'entry-${i.toString().padLeft(4, '0')}-${'x' * 40}.txt',
        Uint8List(payloadSize),
        compression: ZipCompression.store,
        comment: 'entry comment $i',
      ),
  ];
  return ZipEncoder(comment: comment).encodeBytes(entries);
}

Future<Uint8List> _readAll(ZipEntrySource source) async {
  final buffer = Buffer();
  try {
    while (true) {
      final count = await source.read(buffer, 4096);
      if (count == -1) break;
    }
    return buffer.readByteArray();
  } finally {
    await source.close();
  }
}

int _eocdOffset(Uint8List bytes) {
  for (var i = bytes.length - 22; i >= 0; i--) {
    if (bytes[i] == 0x50 &&
        bytes[i + 1] == 0x4B &&
        bytes[i + 2] == 0x05 &&
        bytes[i + 3] == 0x06) {
      return i;
    }
  }
  throw StateError('EOCD not found');
}

void _writeU32(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >>> 8) & 0xFF;
  bytes[offset + 2] = (value >>> 16) & 0xFF;
  bytes[offset + 3] = (value >>> 24) & 0xFF;
}

void main() {
  group('byte-range efficiency', () {
    test(
      'opening a no-comment archive reads only the final 22 bytes',
      () async {
        final bytes = _storedArchive(count: 5);
        final access = _CountingRandomAccess(bytes);
        final reader = await ZipReader.open(access);

        expect(access.reads, hasLength(1));
        expect(access.reads.single.offset, bytes.length - 22);
        expect(access.reads.single.length, 22);
        expect(reader.entryCount, 5);
        await reader.close();
        expect(access.closed, isTrue);
      },
    );

    test('opening an archive with a comment expands the tail window', () async {
      final bytes = _storedArchive(count: 5, comment: 'short comment');
      final access = _CountingRandomAccess(bytes);
      final reader = await ZipReader.open(access);

      expect(reader.comment, 'short comment');
      expect(access.reads.length, lessThanOrEqualTo(2));
      expect(access.bytesRead, lessThanOrEqualTo(22 + 512));
      await reader.close();
    });

    test(
      'findEntry reads only the windows needed for the first entries',
      () async {
        final bytes = _storedArchive(count: 120);
        final access = _CountingRandomAccess(bytes);
        final reader = await ZipReader.open(
          access,
          options: const ZipReaderOptions(
            centralDirectoryWindowSize: 512,
            centralDirectoryCacheWindows: 2,
          ),
        );
        access.reset();

        final first = await reader.findEntry('entry-0000-${'x' * 40}.txt');
        expect(first, isNotNull);
        expect(access.reads, isNotEmpty);
        expect(access.reads.every((read) => read.length <= 512), isTrue);
        expect(access.bytesRead, lessThanOrEqualTo(1024));
        await reader.close();
      },
    );

    test(
      'readEntries supports records spanning small central windows',
      () async {
        final bytes = _storedArchive(count: 8);
        final access = _CountingRandomAccess(bytes);
        final reader = await ZipReader.open(
          access,
          options: const ZipReaderOptions(
            centralDirectoryWindowSize: 64,
            centralDirectoryCacheWindows: 2,
          ),
        );
        access.reset();

        final entries = await reader.readEntries();
        expect(entries, hasLength(8));
        expect(entries.first.name, startsWith('entry-0000-'));
        expect(entries.last.name, startsWith('entry-0007-'));
        expect(access.reads.every((read) => read.length <= 64), isTrue);
        await reader.close();
      },
    );

    test(
      'readEntries pagination and findEntry share the parsed window cache',
      () async {
        final bytes = _storedArchive(count: 12);
        final reader = await ZipReader.openBytes(
          bytes,
          options: const ZipReaderOptions(centralDirectoryWindowSize: 128),
        );
        final page = await reader.readEntries(startIndex: 2, count: 3);
        expect(page.map((entry) => entry.name.substring(0, 10)), [
          'entry-0002',
          'entry-0003',
          'entry-0004',
        ]);
        expect(await reader.readEntries(startIndex: 99), isEmpty);
        expect(
          (await reader.findEntry('entry-0003-${'x' * 40}.txt'))?.name,
          'entry-0003-${'x' * 40}.txt',
        );
        await expectLater(reader.readEntries(startIndex: -1), throwsRangeError);
        await expectLater(reader.readEntries(count: -1), throwsRangeError);
        await reader.close();
      },
    );

    test('readChunkSize controls Store entry read requests', () async {
      final payload = Uint8List.fromList(
        List<int>.generate(40 * 1024, (i) => i & 0xFF),
      );
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes(
          'data.bin',
          payload,
          compression: ZipCompression.store,
        ),
      ]);
      final access = _CountingRandomAccess(bytes);
      final reader = await ZipReader.open(
        access,
        options: const ZipReaderOptions(
          readChunkSize: 4096,
          wholeEntryReadThreshold: 0,
        ),
      );
      final entry = (await reader.findEntry('data.bin'))!;
      final source = await reader.openRead(entry);
      access.reset();
      final result = await _readAll(source);

      expect(result, payload);
      final dataReads = access.reads
          .where((read) => read.length <= 4096)
          .toList();
      expect(dataReads.length, greaterThanOrEqualTo(10));
      expect(access.reads.every((read) => read.length <= 4096), isTrue);
      await reader.close();
    });

    test('per-entry chunkSize overrides the reader default', () async {
      final payload = Uint8List.fromList(
        List<int>.generate(32 * 1024, (i) => i & 0xFF),
      );
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes(
          'data.bin',
          payload,
          compression: ZipCompression.store,
        ),
      ]);
      final access = _CountingRandomAccess(bytes);
      final reader = await ZipReader.open(
        access,
        options: const ZipReaderOptions(wholeEntryReadThreshold: 0),
      );
      final entry = (await reader.findEntry('data.bin'))!;
      final source = await reader.openRead(
        entry,
        options: const ZipEntryReadOptions(
          mode: ZipEntryReadMode.chunked,
          chunkSize: 16384,
        ),
      );
      access.reset();
      expect(await _readAll(source), payload);
      expect(access.reads.map((read) => read.length), [16384, 16384]);
      await reader.close();
    });

    test('whole-entry mode reads a small entry in one data range', () async {
      final payload = Uint8List.fromList(
        List<int>.generate(20 * 1024, (i) => i & 0xFF),
      );
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes(
          'data.bin',
          payload,
          compression: ZipCompression.store,
        ),
      ]);
      final access = _CountingRandomAccess(bytes);
      final reader = await ZipReader.open(
        access,
        options: const ZipReaderOptions(wholeEntryReadThreshold: 64 * 1024),
      );
      final entry = (await reader.findEntry('data.bin'))!;

      final chunkedSource = await reader.openRead(
        entry,
        options: const ZipEntryReadOptions(mode: ZipEntryReadMode.chunked),
      );
      access.reset();
      expect(await _readAll(chunkedSource), payload);
      final chunkedReads = List.of(access.reads);

      final wholeSource = await reader.openRead(
        entry,
        options: const ZipEntryReadOptions(mode: ZipEntryReadMode.whole),
      );
      access.reset();
      expect(await _readAll(wholeSource), payload);
      expect(access.reads, hasLength(1));
      expect(access.reads.single.length, 20 * 1024);
      expect(chunkedReads.length, greaterThan(access.reads.length));
      await reader.close();
    });

    test(
      'readBytes uses automatic whole-entry reads for small entries',
      () async {
        final payload = utf8.encode('small entry payload ' * 100);
        final bytes = ZipEncoder().encodeBytes([
          ZipEntryData.bytes(
            'small.txt',
            payload,
            compression: ZipCompression.store,
          ),
        ]);
        final access = _CountingRandomAccess(bytes);
        final reader = await ZipReader.open(
          access,
          options: const ZipReaderOptions(wholeEntryReadThreshold: 4096),
        );
        final entry = (await reader.findEntry('small.txt'))!;
        access.reset();
        expect(await reader.readBytes(entry), payload);
        final dataReads = access.reads
            .where((read) => read.length == payload.length)
            .toList();
        expect(dataReads, hasLength(1));
        await reader.close();
      },
    );

    test('whole-entry mode verifies deflate and WinZip AES entries', () async {
      final payload = utf8.encode('deflated and encrypted payload ' * 100);
      final bytes = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('plain.txt', payload),
        ZipEntryData.bytes(
          'secret.txt',
          payload,
          encryption: const ZipEncryptionOptions(
            password: 'secret',
            encryption: ZipEncryption.winZipAes256,
          ),
        ),
      ]);
      final reader = await ZipReader.openBytes(bytes);
      expect(
        await reader.readBytes(
          (await reader.findEntry('plain.txt'))!,
          options: const ZipEntryReadOptions(mode: ZipEntryReadMode.whole),
        ),
        payload,
      );
      expect(
        await reader.readBytes(
          (await reader.findEntry('secret.txt'))!,
          password: 'secret',
          options: const ZipEntryReadOptions(mode: ZipEntryReadMode.whole),
        ),
        payload,
      );
      await reader.close();
    });

    test('validates reader and entry read options', () async {
      final bytes = _storedArchive(count: 1);
      await expectLater(
        ZipReader.openBytes(
          bytes,
          options: const ZipReaderOptions(readChunkSize: 0),
        ),
        throwsArgumentError,
      );
      await expectLater(
        ZipReader.openBytes(
          bytes,
          options: const ZipReaderOptions(centralDirectoryWindowSize: 0),
        ),
        throwsArgumentError,
      );
      await expectLater(
        ZipReader.openBytes(
          bytes,
          options: const ZipReaderOptions(centralDirectoryCacheWindows: 0),
        ),
        throwsArgumentError,
      );
      await expectLater(
        ZipReader.openBytes(
          bytes,
          options: const ZipReaderOptions(wholeEntryReadThreshold: -1),
        ),
        throwsRangeError,
      );
      final reader = await ZipReader.openBytes(bytes);
      final entry = (await reader.findEntry('entry-0000-${'x' * 40}.txt'))!;
      await expectLater(
        reader.openRead(
          entry,
          options: const ZipEntryReadOptions(chunkSize: 0),
        ),
        throwsArgumentError,
      );
      await expectLater(
        reader.readBytesByName('missing.txt'),
        throwsA(isA<ZipException>()),
      );
      await reader.close();
    });

    test(
      'concurrent metadata reads share the central-directory cursor',
      () async {
        final bytes = _storedArchive(count: 40);
        final reader = await ZipReader.openBytes(
          bytes,
          options: const ZipReaderOptions(
            centralDirectoryWindowSize: 128,
            centralDirectoryCacheWindows: 2,
          ),
        );
        final names = [
          for (var i = 0; i < 40; i++)
            'entry-${i.toString().padLeft(4, '0')}-${'x' * 40}.txt',
        ];
        final found = await Future.wait([
          for (final name in names) reader.findEntry(name),
        ]);
        expect(found.map((entry) => entry?.name), names);

        final pages = await Future.wait([
          for (var i = 0; i < 20; i++)
            reader.readEntries(startIndex: i, count: 2),
        ]);
        expect(pages.every((page) => page.length == 2), isTrue);

        final results = await Future.wait<Object?>([
          reader.readEntries(),
          reader.safeEntryPaths(),
          reader.findEntry(names.last),
        ]);
        expect((results[0] as List<ZipEntry>).length, 40);
        expect((results[1] as Map<ZipEntry, String>).length, 40);
        expect((results[2] as ZipEntry?)?.name, names.last);
        await reader.close();
      },
    );

    test('trailing central-directory data fails stickily', () async {
      final base = _storedArchive(count: 3);
      final eocd = _eocdOffset(base);
      final centralSize =
          base[eocd + 12] |
          (base[eocd + 13] << 8) |
          (base[eocd + 14] << 16) |
          (base[eocd + 15] << 24);
      const extraLength = 7;
      final bytes = Uint8List(base.length + extraLength);
      bytes
        ..setRange(0, eocd, base)
        ..setRange(eocd, eocd + extraLength, List<int>.filled(extraLength, 0))
        ..setRange(eocd + extraLength, bytes.length, base, eocd);
      _writeU32(bytes, eocd + extraLength + 12, centralSize + extraLength);

      final reader = await ZipReader.openBytes(bytes);
      await expectLater(reader.readEntries(), throwsA(isA<ZipException>()));
      await expectLater(
        reader.findEntry('entry-0000-${'x' * 40}.txt'),
        throwsA(isA<ZipException>()),
      );
      await expectLater(
        reader.readEntries(startIndex: 0, count: 1),
        throwsA(isA<ZipException>()),
      );
      await expectLater(reader.safeEntryPaths(), throwsA(isA<ZipException>()));
      await reader.close();
    });

    test(
      'whole-entry Store reads skip verification when closed early',
      () async {
        final payload = utf8.encode('whole store payload');
        final archive = ZipEncoder().encodeBytes([
          ZipEntryData.bytes(
            'data.txt',
            payload,
            compression: ZipCompression.store,
          ),
        ]);
        final probe = await ZipReader.openBytes(archive);
        final probeEntry = (await probe.findEntry('data.txt'))!;
        final local = probeEntry.localHeaderOffset;
        final nameLength = archive[local + 26] | (archive[local + 27] << 8);
        final extraLength = archive[local + 28] | (archive[local + 29] << 8);
        await probe.close();

        final tampered = Uint8List.fromList(archive);
        tampered[local + 30 + nameLength + extraLength] ^= 0xFF;

        final reader = await ZipReader.openBytes(tampered);
        final entry = (await reader.findEntry('data.txt'))!;
        final source = await reader.openRead(
          entry,
          options: const ZipEntryReadOptions(mode: ZipEntryReadMode.whole),
        );
        final buffer = Buffer();
        expect(await source.read(buffer, 1), 1);
        await source.close();
        await reader.close();

        final verifyingReader = await ZipReader.openBytes(tampered);
        final verifyingEntry = (await verifyingReader.findEntry('data.txt'))!;
        await expectLater(
          verifyingReader.readBytes(verifyingEntry),
          throwsA(isA<ZipException>()),
        );
        await verifyingReader.close();
      },
    );

    test('maximum archive comment expands the EOCD search window', () async {
      final comment = 'c' * 60000;
      final bytes = _storedArchive(count: 2, comment: comment);
      final access = _CountingRandomAccess(bytes);
      final reader = await ZipReader.open(access);
      expect(reader.comment, comment);
      expect(access.bytesRead, lessThanOrEqualTo(bytes.length));
      expect(access.reads.every((read) => read.length <= 32768), isTrue);
      await reader.close();
    });
  });
}
