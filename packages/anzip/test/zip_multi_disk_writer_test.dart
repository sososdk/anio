import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

final class _PartSink implements AsyncSink {
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int flushCalls = 0;
  int closeCalls = 0;
  Object? writeError;
  Object? flushError;
  Object? closeError;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (writeError != null) throw writeError!;
    _builder.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  Future<void> flush() async {
    flushCalls++;
    if (flushError != null) throw flushError!;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    if (closeError != null) throw closeError!;
  }

  Uint8List bytes() => _builder.toBytes();
}

final class _BytesSource implements AsyncSource {
  _BytesSource(this.bytes, {this.chunkSize = 97});

  final Uint8List bytes;
  final int chunkSize;
  int _offset = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_offset >= bytes.length) return -1;
    var count = byteCount < chunkSize ? byteCount : chunkSize;
    final remaining = bytes.length - _offset;
    if (count > remaining) count = remaining;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {}
}

int _u16(Uint8List b, int o) => b[o] | (b[o + 1] << 8);
int _u32(Uint8List b, int o) =>
    b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);

int _findEocd(Uint8List bytes) {
  for (var i = bytes.length - 22; i >= 0; i--) {
    if (_u32(bytes, i) == 0x06054B50 &&
        i + 22 + _u16(bytes, i + 20) == bytes.length) {
      return i;
    }
  }
  throw StateError('EOCD not found');
}

Uint8List _concat(List<Uint8List> parts) {
  final out = BytesBuilder(copy: false);
  for (final part in parts) {
    out.add(part);
  }
  return out.takeBytes();
}

Future<ZipReader> _openParts(List<_PartSink> parts) {
  return ZipReader.openParts([
    for (final part in parts) ZipRandomAccess.fromBytes(part.bytes()),
  ]);
}

void _expectLayoutValid(
  List<_PartSink> parts,
  int partSize, {
  bool zip64Expected = false,
}) {
  final bytes = [for (final part in parts) part.bytes()];
  for (var i = 0; i < bytes.length; i++) {
    expect(bytes[i].isNotEmpty, isTrue, reason: 'part $i empty');
    expect(
      bytes[i].length <= partSize,
      isTrue,
      reason: 'part $i exceeds partSize',
    );
  }
  final last = bytes.last;
  final eocd = _findEocd(last);
  expect(eocd, greaterThanOrEqualTo(0));
  final lastDisk = bytes.length - 1;
  final diskNumber = _u16(last, eocd + 4);
  final cdDisk = _u16(last, eocd + 6);
  final entriesOnDisk = _u16(last, eocd + 8);
  final totalEntries = _u16(last, eocd + 10);
  expect(entriesOnDisk <= totalEntries, isTrue);
  if (!zip64Expected) {
    expect(diskNumber, lastDisk);
    expect(cdDisk, lessThan(bytes.length));
  }

  // Verify central records stay within one part and point to a local header
  // that also stays within its starting part.
  final all = _concat(bytes);
  int partStart(int disk) {
    var sum = 0;
    for (var i = 0; i < disk; i++) {
      sum += bytes[i].length;
    }
    return sum;
  }

  var cdStartGlobal = 0;
  int cdSizeGlobal = 0;
  int? zipEntriesOnDisk;
  if (zip64Expected) {
    final locator = eocd - 20;
    expect(_u32(last, locator), 0x07064B50);
    expect(_u32(last, locator + 16), bytes.length);
    final zip64Disk = _u32(last, locator + 4);
    expect(zip64Disk, lastDisk);
    final zip64OffsetInDisk = _u32(last, locator + 8);
    final zip64Global = partStart(zip64Disk) + zip64OffsetInDisk;
    expect(_u32(all, zip64Global), 0x06064B50);
    final cdDisk32 = _u32(all, zip64Global + 20);
    expect(cdDisk32, lessThan(bytes.length));
    final cdOffset64 = _u32(all, zip64Global + 48);
    cdStartGlobal = partStart(cdDisk32) + cdOffset64;
    cdSizeGlobal = _u32(all, zip64Global + 40);
    expect(_u32(all, zip64Global + 16), lastDisk);
    zipEntriesOnDisk = _u32(all, zip64Global + 24);
  } else {
    cdStartGlobal = partStart(cdDisk) + _u32(last, eocd + 16);
    cdSizeGlobal = _u32(last, eocd + 12);
  }

  var cursor = cdStartGlobal;
  final cdEnd = cdStartGlobal + cdSizeGlobal;
  var count = 0;
  final countsByPart = List<int>.filled(bytes.length, 0);
  while (cursor < cdEnd) {
    expect(_u32(all, cursor), 0x02014B50);
    final nameLen = _u16(all, cursor + 28);
    final extraLen = _u16(all, cursor + 30);
    final commentLen = _u16(all, cursor + 32);
    final recordLen = 46 + nameLen + extraLen + commentLen;
    var disk = 0;
    for (var d = 0; d < bytes.length; d++) {
      final start = partStart(d);
      if (start <= cursor && cursor < start + bytes[d].length) disk = d;
    }
    final localInPart = cursor - partStart(disk);
    expect(
      localInPart + recordLen <= bytes[disk].length,
      isTrue,
      reason: 'central record crosses part $disk',
    );
    countsByPart[disk]++;

    final entryDisk = _u16(all, cursor + 34);
    expect(entryDisk, lessThan(bytes.length));
    final entryLocalOffset = _u32(all, cursor + 42);
    final localGlobal = partStart(entryDisk) + entryLocalOffset;
    expect(_u32(all, localGlobal), 0x04034B50);
    final headerLen =
        30 + _u16(all, localGlobal + 26) + _u16(all, localGlobal + 28);
    expect(
      entryLocalOffset + headerLen <= bytes[entryDisk].length,
      isTrue,
      reason: 'local header crosses starting part $entryDisk',
    );
    cursor += recordLen;
    count++;
  }
  expect(cursor, cdEnd);
  if (zip64Expected) {
    expect(zipEntriesOnDisk, countsByPart[lastDisk]);
  } else {
    expect(count, totalEntries);
    expect(entriesOnDisk, countsByPart[lastDisk]);
  }
}

void main() {
  test('constructor validates multi-part parameters', () {
    final sink = _PartSink();
    Future<AsyncSink> openPart(int _) async => _PartSink();
    expect(() => ZipWriter(sink, partSize: 200), throwsArgumentError);
    expect(() => ZipWriter(sink, openPartSink: openPart), throwsArgumentError);
    expect(() => ZipWriter(sink, spanningMarker: true), throwsArgumentError);
    expect(
      () => ZipWriter(sink, partSize: 97, openPartSink: openPart),
      throwsArgumentError,
    );
    expect(
      () => ZipWriter(
        sink,
        partSize: 98,
        comment: '12345',
        openPartSink: openPart,
      ),
      throwsArgumentError,
    );
    expect(
      () => ZipWriter(sink, partSize: 0, openPartSink: openPart),
      throwsArgumentError,
    );
  });

  test(
    'writes multi-part archives with mixed, streamed, and encrypted entries',
    () async {
      final large = Uint8List.fromList(
        List<int>.generate(30000, (i) => (i * 29 + i ~/ 11) & 0xFF),
      );
      final text = utf8.encode('multi part deflate payload ' * 1000);
      final disk0 = _PartSink();
      final parts = <_PartSink>[disk0];
      final openedDisks = <int>[];
      final writer = ZipWriter(
        disk0,
        partSize: 1024,
        comment: 'multi comment',
        openPartSink: (diskNumber) {
          openedDisks.add(diskNumber);
          final s = _PartSink();
          parts.add(s);
          return s;
        },
      );

      await writer.addBytes(
        'store.bin',
        large,
        compression: ZipCompression.store,
      );
      await writer.addBytes('deflate.txt', text);
      await writer.addSource(
        'streamed-deflate.bin',
        _BytesSource(large, chunkSize: 73),
        compression: ZipCompression.deflate,
      );
      await writer.addSource(
        'streamed-store.bin',
        _BytesSource(large, chunkSize: 41),
        compression: ZipCompression.store,
      );
      await writer.addBytes(
        'zc.bin',
        large,
        compression: ZipCompression.store,
        encryption: const ZipEncryptionOptions(
          password: 'zc-pass',
          encryption: ZipEncryption.zipCrypto,
        ),
      );
      await writer.addSource(
        'aes-stream.bin',
        _BytesSource(large, chunkSize: 89),
        encryption: const ZipEncryptionOptions(
          password: 'aes-pass',
          encryption: ZipEncryption.winZipAes256,
        ),
      );
      await writer.addBytes(
        'aes-store.bin',
        large,
        compression: ZipCompression.store,
        encryption: const ZipEncryptionOptions(
          password: 'aes-pass',
          encryption: ZipEncryption.winZipAes128,
        ),
      );
      await writer.addSymlink(
        'link.txt',
        'store.bin',
        encryption: const ZipEncryptionOptions(password: 'aes-pass'),
      );
      await writer.addBytes('plain.txt', utf8.encode('plain sibling'));
      await writer.addDirectory('dir');
      await writer.close();

      expect(parts.length, greaterThan(10));
      expect(openedDisks, [for (var i = 1; i < parts.length; i++) i]);
      for (final part in parts) {
        expect(part.closeCalls, 1);
      }
      _expectLayoutValid(parts, 1024);

      final reader = await _openParts(parts);
      try {
        expect(reader.comment, 'multi comment');
        expect(
          await reader.readBytes((await reader.findEntry('store.bin'))!),
          large,
        );
        expect(
          await reader.readBytes((await reader.findEntry('deflate.txt'))!),
          text,
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('streamed-deflate.bin'))!,
          ),
          large,
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('streamed-store.bin'))!,
          ),
          large,
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('zc.bin'))!,
            password: 'zc-pass',
          ),
          large,
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('aes-stream.bin'))!,
            password: 'aes-pass',
          ),
          large,
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('aes-store.bin'))!,
            password: 'aes-pass',
          ),
          large,
        );
        expect(
          await reader.readBytes(
            (await reader.findEntry('link.txt'))!,
            password: 'aes-pass',
          ),
          utf8.encode('store.bin'),
        );
        expect(
          await reader.readBytes((await reader.findEntry('plain.txt'))!),
          utf8.encode('plain sibling'),
        );
        expect((await reader.findEntry('dir/'))!.isDirectory, isTrue);
      } finally {
        await reader.close();
      }
    },
  );

  test(
    'handles part boundary layouts, ZIP64 end records, and spanning marker',
    () async {
      final data = List<int>.generate(300, (i) => (i * 13) & 0xFF);
      var sawMultiPartCd = false;
      var sawZeroEntriesOnLast = false;

      for (var partSize = 120; partSize <= 360; partSize += 7) {
        final parts = <_PartSink>[_PartSink()];
        final writer = ZipWriter(
          parts.first,
          partSize: partSize,
          comment: 'c' * 10,
          openPartSink: (diskNumber) {
            final s = _PartSink();
            parts.add(s);
            return s;
          },
        );
        await writer.addBytes(
          'one.bin',
          data,
          compression: ZipCompression.store,
        );
        await writer.addBytes(
          'two.bin',
          data,
          compression: ZipCompression.store,
        );
        await writer.addDirectory('dir');
        await writer.close();
        _expectLayoutValid(parts, partSize);

        final last = parts.last.bytes();
        final eocd = _findEocd(last);
        final cdDisk = _u16(last, eocd + 6);
        final entriesOnLast = _u16(last, eocd + 8);
        // Determine if CD spans parts: entries on other disks after cdDisk exist
        // or CD ends after start of another part.
        if (cdDisk < parts.length - 1) {
          var cdStart = 0;
          for (var i = 0; i < cdDisk; i++) {
            cdStart += parts[i].bytes().length;
          }
          cdStart += _u32(last, eocd + 16);
          final cdSize = _u32(last, eocd + 12);
          var partStartOfCdDisk = 0;
          for (var i = 0; i < cdDisk; i++) {
            partStartOfCdDisk += parts[i].bytes().length;
          }
          final cdDiskLength = parts[cdDisk].bytes().length;
          if (cdStart - partStartOfCdDisk + cdSize > cdDiskLength) {
            sawMultiPartCd = true;
          }
        }
        if (entriesOnLast == 0 && parts.length > 1) {
          sawZeroEntriesOnLast = true;
        }

        final reader = await _openParts(parts);
        try {
          expect(
            await reader.readBytes((await reader.findEntry('one.bin'))!),
            data,
          );
          expect(
            await reader.readBytes((await reader.findEntry('two.bin'))!),
            data,
          );
        } finally {
          await reader.close();
        }
      }
      expect(sawMultiPartCd, isTrue);
      expect(sawZeroEntriesOnLast, isTrue);

      // ZIP64 multi-part with spanning marker and comment.
      final zipParts = <_PartSink>[_PartSink()];
      final zipWriter = ZipWriter(
        zipParts.first,
        zip64: true,
        partSize: 1024,
        spanningMarker: true,
        comment: 'zip64 多卷',
        openPartSink: (diskNumber) {
          final s = _PartSink();
          zipParts.add(s);
          return s;
        },
      );
      await zipWriter.addBytes(
        'secret.bin',
        data,
        encryption: const ZipEncryptionOptions(password: 'secret'),
      );
      await zipWriter.addSource(
        'stream.bin',
        _BytesSource(Uint8List.fromList(data)),
      );
      await zipWriter.close();
      expect(zipParts.first.bytes().sublist(0, 4), [0x50, 0x4B, 0x07, 0x08]);
      _expectLayoutValid(zipParts, 1024, zip64Expected: true);
      final zipReader = await _openParts(zipParts);
      try {
        expect(zipReader.isZip64, isTrue);
        expect(zipReader.comment, 'zip64 多卷');
        expect(
          await zipReader.readBytes(
            (await zipReader.findEntry('secret.bin'))!,
            password: 'secret',
          ),
          data,
        );
        expect(
          await zipReader.readBytes((await zipReader.findEntry('stream.bin'))!),
          data,
        );
      } finally {
        await zipReader.close();
      }

      // Spanning marker on disk 0 and small entries (marker offsets included).
      final markerParts = <_PartSink>[_PartSink()];
      final markerWriter = ZipWriter(
        markerParts.first,
        partSize: 118,
        spanningMarker: true,
        openPartSink: (diskNumber) {
          final s = _PartSink();
          markerParts.add(s);
          return s;
        },
      );
      await markerWriter.addBytes('a' * 60, utf8.encode('marker boundary'));
      await markerWriter.close();
      expect(markerParts.first.bytes().sublist(0, 4), [0x50, 0x4B, 0x07, 0x08]);
      _expectLayoutValid(markerParts, 118);
      final markerReader = await _openParts(markerParts);
      try {
        expect(
          await markerReader.readBytes(
            (await markerReader.findEntry('a' * 60))!,
          ),
          utf8.encode('marker boundary'),
        );
      } finally {
        await markerReader.close();
      }

      // Empty archive with spanning marker.
      final emptyParts = <_PartSink>[_PartSink()];
      final emptyWriter = ZipWriter(
        emptyParts.first,
        partSize: 120,
        spanningMarker: true,
        openPartSink: (_) async => throw StateError('must not open part 1'),
      );
      await emptyWriter.close();
      expect(emptyParts, hasLength(1));
      final emptyReader = await _openParts(emptyParts);
      try {
        expect((await emptyReader.readEntries()), isEmpty);
      } finally {
        await emptyReader.close();
      }
    },
  );

  test('closeSink false flushes but does not close part sinks', () async {
    final parts = <_PartSink>[_PartSink()];
    final writer = ZipWriter(
      parts.first,
      closeSink: false,
      partSize: 200,
      openPartSink: (diskNumber) {
        final s = _PartSink();
        parts.add(s);
        return s;
      },
    );
    await writer.addBytes(
      'a.bin',
      List<int>.filled(1000, 7),
      compression: ZipCompression.store,
    );
    await writer.close();
    expect(parts.length, greaterThan(1));
    for (final part in parts) {
      expect(part.closeCalls, 0);
      expect(part.flushCalls, greaterThan(0));
    }
    final reader = await _openParts(parts);
    try {
      expect(
        await reader.readBytes((await reader.findEntry('a.bin'))!),
        List<int>.filled(1000, 7),
      );
    } finally {
      await reader.close();
    }
  });

  test(
    'handles openPartSink and write/close failures without double closing',
    () async {
      // openPartSink failure.
      final disk0 = _PartSink();
      final opened = <_PartSink>[disk0];
      final error = StateError('open part failed');
      final writer = ZipWriter(
        disk0,
        partSize: 150,
        openPartSink: (diskNumber) {
          throw error;
        },
      );
      await expectLater(
        writer.addBytes(
          'big.bin',
          List<int>.filled(1000, 1),
          compression: ZipCompression.store,
        ),
        throwsA(same(error)),
      );
      await expectLater(writer.addBytes('after.bin', [1]), throwsStateError);
      await expectLater(writer.close(), throwsA(same(error)));
      expect(disk0.closeCalls, 1);
      expect(opened, hasLength(1));

      // Local header larger than partSize fails validation without corrupting
      // writer state; subsequent entries and close still work.
      final h0 = _PartSink();
      final headerParts = <_PartSink>[h0];
      final headerWriter = ZipWriter(
        h0,
        partSize: 120,
        openPartSink: (_) async {
          final s = _PartSink();
          headerParts.add(s);
          return s;
        },
      );
      await expectLater(
        headerWriter.addBytes('x' * 200, [1]),
        throwsA(isA<ZipException>()),
      );
      await headerWriter.addBytes('ok.bin', [1]);
      await headerWriter.close();
      final hReader = await _openParts(headerParts);
      try {
        expect(await hReader.readBytes((await hReader.findEntry('ok.bin'))!), [
          1,
        ]);
      } finally {
        await hReader.close();
      }

      // Sink close failure is attempted once and original error preserved.
      final closeError = StateError('close failed');
      final c0 = _PartSink()..closeError = closeError;
      final c1 = _PartSink();
      final closeWriter = ZipWriter(
        c0,
        partSize: 120,
        openPartSink: (_) async => c1,
      );
      await expectLater(
        closeWriter.addBytes(
          'a.bin',
          List<int>.filled(500, 1),
          compression: ZipCompression.store,
        ),
        throwsA(same(closeError)),
      );
      await expectLater(closeWriter.close(), throwsA(same(closeError)));
      expect(c0.closeCalls, 1);
      expect(c1.closeCalls, 0);

      // Write failure on a later part closes every opened sink at most once.
      final p0 = _PartSink();
      final failingP2 = _PartSink()
        ..writeError = StateError('part write failed');
      final writer2 = ZipWriter(
        p0,
        partSize: 120,
        openPartSink: (_) async => failingP2,
      );
      await expectLater(
        writer2.addBytes(
          'data.bin',
          List<int>.filled(500, 3),
          compression: ZipCompression.store,
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(writer2.close(), throwsA(isA<StateError>()));
      expect(p0.closeCalls, 1);
      expect(failingP2.closeCalls, 1);

      // Central record larger than partSize fails during close and closes sinks.
      final k0 = _PartSink();
      final k1 = _PartSink();
      final k2 = _PartSink();
      final centralParts = <_PartSink>[k0];
      final centralWriter = ZipWriter(
        k0,
        partSize: 120,
        openPartSink: (diskNumber) {
          final sink = diskNumber == 1 ? k1 : k2;
          centralParts.add(sink);
          return sink;
        },
      );
      await centralWriter.addBytes('c' * 60, [1], comment: 'm' * 100);
      await expectLater(centralWriter.close(), throwsA(isA<ZipException>()));
      final cachedClose = centralWriter.close();
      await expectLater(cachedClose, throwsA(isA<ZipException>()));
      for (final part in centralParts) {
        expect(part.closeCalls, 1);
      }
    },
  );

  test('failed flush with closeSink false is not retried in cleanup', () async {
    final flushError = StateError('rotation flush failed');
    final f0 = _PartSink()..flushError = flushError;
    final writer = ZipWriter(
      f0,
      closeSink: false,
      partSize: 150,
      openPartSink: (_) async => _PartSink(),
    );
    await expectLater(
      writer.addBytes(
        'a.bin',
        List<int>.filled(500, 1),
        compression: ZipCompression.store,
      ),
      throwsA(same(flushError)),
    );
    await expectLater(writer.close(), throwsA(same(flushError)));
    expect(f0.flushCalls, 1);
    expect(f0.closeCalls, 0);

    final finalFlushError = StateError('final flush failed');
    final f1 = _PartSink()..flushError = finalFlushError;
    final writer2 = ZipWriter(
      f1,
      closeSink: false,
      partSize: 200,
      openPartSink: (_) async => _PartSink(),
    );
    await writer2.addBytes('b.bin', const <int>[
      1,
      2,
      3,
    ], compression: ZipCompression.store);
    await expectLater(writer2.close(), throwsA(same(finalFlushError)));
    expect(f1.flushCalls, 1);
    expect(f1.closeCalls, 0);
  });

  test(
    'reaches the 0xFFFF disk sentinel across 65536 real directory parts',
    () async {
      final first = _PartSink();
      final parts = <_PartSink>[first];
      final writer = ZipWriter(
        first,
        partSize: 98,
        openPartSink: (_) {
          final s = _PartSink();
          parts.add(s);
          return s;
        },
      );
      // Each directory local header is 51 bytes, so at most one fits per
      // 98-byte part. Entry i therefore starts on disk i, placing index 65535
      // on disk 65535 (0xFFFF).
      for (var i = 0; i < 65536; i++) {
        await writer.addDirectory('d${i.toString().padLeft(19, '0')}');
      }
      await writer.close();

      expect(parts.length, greaterThan(65536));
      final reader = await ZipReader.openParts(<ZipRandomAccess>[
        for (final part in parts) ZipRandomAccess.fromBytes(part.bytes()),
      ]);
      try {
        expect((await reader.readEntries()).length, 65536);
        final prev = (await reader.readEntries())[65534];
        final last = (await reader.readEntries())[65535];
        expect(prev.name, 'd0000000000000065534/');
        expect(prev.isZip64, isFalse);
        expect(prev.extra, isEmpty);
        expect(last.name, 'd0000000000000065535/');
        expect(last.isZip64, isTrue);
        expect(last.extra, <int>[
          0x01,
          0x00,
          0x04,
          0x00,
          0xFF,
          0xFF,
          0x00,
          0x00,
        ]);
        expect(last.localHeaderOffset, isNonNegative);
      } finally {
        await reader.close();
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
