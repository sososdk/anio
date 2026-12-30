import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

import 'src/split_zip_builder.dart';

void _putU16(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >>> 8) & 0xFF;
}

int _u32ForTest(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

void _putU32(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >>> 8) & 0xFF;
  bytes[offset + 2] = (value >>> 16) & 0xFF;
  bytes[offset + 3] = (value >>> 24) & 0xFF;
}

Uint8List _concat(List<Uint8List> parts) {
  final out = BytesBuilder(copy: false);
  for (final part in parts) {
    out.add(part);
  }
  return out.takeBytes();
}

void _expectDataCrossesParts(MultiDiskFixture fixture, ZipEntry entry) {
  var headerPart = 0;
  for (var i = 0; i < fixture.partStarts.length; i++) {
    if (fixture.partStarts[i] <= entry.localHeaderOffset) headerPart = i;
  }
  final localOffset = entry.localHeaderOffset - fixture.partStarts[headerPart];
  final partBytes = fixture.parts[headerPart];
  final dataOffsetGlobal =
      entry.localHeaderOffset +
      30 +
      partBytes[localOffset + 26] +
      (partBytes[localOffset + 27] << 8) +
      partBytes[localOffset + 28] +
      (partBytes[localOffset + 29] << 8);
  var dataStartPart = 0;
  var dataEndPart = 0;
  for (var i = 0; i < fixture.partStarts.length; i++) {
    if (fixture.partStarts[i] <= dataOffsetGlobal) dataStartPart = i;
    if (fixture.partStarts[i] <= dataOffsetGlobal + entry.compressedSize - 1) {
      dataEndPart = i;
    }
  }
  expect(dataEndPart, greaterThan(dataStartPart));
}

List<ZipRandomAccess> _inputs(List<Uint8List> parts) => [
  for (final part in parts) ZipRandomAccess.fromBytes(part),
];

final class _TrackingInput implements ZipRandomAccess {
  _TrackingInput(Uint8List bytes, {this.failOnClose = false}) : _bytes = bytes;

  final Uint8List _bytes;
  final bool failOnClose;
  bool closed = false;
  int closeCalls = 0;

  @override
  Future<int> length() async {
    if (closed) throw StateError('closed');
    return _bytes.length;
  }

  @override
  Future<Uint8List> read(int offset, int length) async {
    if (closed) throw StateError('closed');
    return Uint8List.fromList(_bytes.sublist(offset, offset + length));
  }

  @override
  Future<void> close() async {
    closeCalls++;
    closed = true;
    if (failOnClose) throw StateError('close failed');
  }
}

void main() {
  List<ZipEntryData> sampleEntries() => [
    ZipEntryData.bytes(
      'store.bin',
      List<int>.generate(4000, (i) => (i * 7) & 0xFF),
      compression: ZipCompression.store,
      comment: 'store comment',
    ),
    ZipEntryData.bytes('deflate.bin', utf8.encode('deflate payload ' * 300)),
    ZipEntryData.bytes(
      'tail.txt',
      utf8.encode('tail content'),
      compression: ZipCompression.store,
    ),
  ];

  test(
    'reads entries crossing part boundaries and preserves comments',
    () async {
      final fixture = await buildMultiDiskZip(
        entries: sampleEntries(),
        partCount: 2,
        splitDataEntries: const <int>{0, 1},
        chunkCuts: const <int>[1],
        comment: 'split archive comment',
      );
      final reader = await ZipReader.openParts(_inputs(fixture.parts));
      try {
        expect(reader.comment, 'split archive comment');
        _expectDataCrossesParts(
          fixture,
          (await reader.findEntry('store.bin'))!,
        );
        expect((await reader.readEntries()).map((e) => e.name), [
          'store.bin',
          'deflate.bin',
          'tail.txt',
        ]);
        expect(
          await reader.readBytes((await reader.findEntry('store.bin'))!),
          List<int>.generate(4000, (i) => (i * 7) & 0xFF),
        );
        expect(
          await reader.readBytes((await reader.findEntry('deflate.bin'))!),
          utf8.encode('deflate payload ' * 300),
        );
        expect(
          await reader.readBytes((await reader.findEntry('tail.txt'))!),
          utf8.encode('tail content'),
        );
      } finally {
        await reader.close();
      }
    },
  );

  test('reads central directory across parts with spanning marker', () async {
    final fixture = await buildMultiDiskZip(
      entries: sampleEntries(),
      partCount: 3,
      spanningMarker: true,
      comment: 'marker',
      // Three local chunks, then central records: cut so CD starts on disk 1
      // and continues onto disk 2.
      chunkCuts: const <int>[1, 4],
    );
    expect(fixture.cdDisk, 1);
    expect(fixture.entriesOnLastDisk, lessThan(fixture.totalEntries));

    final inputs = _inputs(fixture.parts);
    final reader = await ZipReader.openParts(inputs);
    try {
      expect(reader.comment, 'marker');
      expect((await reader.readEntries()).length, 3);
      for (final entry in (await reader.readEntries())) {
        final expected = switch (entry.name) {
          'store.bin' => List<int>.generate(4000, (i) => (i * 7) & 0xFF),
          'deflate.bin' => utf8.encode('deflate payload ' * 300),
          _ => utf8.encode('tail content'),
        };
        expect(await reader.readBytes(entry), expected);
      }
    } finally {
      await reader.close();
    }
  });

  test('reads ZIP64 multi-disk fields and disk number extra records', () async {
    final fixture = await buildMultiDiskZip(
      entries: sampleEntries(),
      partCount: 3,
      splitDataEntries: const <int>{0},
      zip64: true,
      diskSentinels: true,
      eocdDiskSentinel: true,
      chunkCuts: const <int>[1, 5],
      comment: 'zip64 split',
    );
    final reader = await ZipReader.openParts(_inputs(fixture.parts));
    try {
      expect(reader.isZip64, isTrue);
      expect(reader.comment, 'zip64 split');
      expect(
        (await reader.readEntries()).every((entry) => entry.isZip64),
        isTrue,
      );
      expect(
        (await reader.readEntries()).every((entry) => entry.extra.isNotEmpty),
        isTrue,
      );
      expect(
        await reader.readBytes((await reader.findEntry('store.bin'))!),
        List<int>.generate(4000, (i) => (i * 7) & 0xFF),
      );
      expect(
        await reader.readBytes((await reader.findEntry('deflate.bin'))!),
        utf8.encode('deflate payload ' * 300),
      );
    } finally {
      await reader.close();
    }
  });

  test(
    'supports only disk number ZIP64 extra sentinel without ZIP64 EOCD',
    () async {
      final fixture = await buildMultiDiskZip(
        entries: sampleEntries(),
        partCount: 2,
        diskSentinels: true,
        chunkCuts: const <int>[1],
      );
      final reader = await ZipReader.openParts(_inputs(fixture.parts));
      try {
        expect(reader.isZip64, isFalse);
        expect(
          (await reader.readEntries()).every((entry) => entry.isZip64),
          isTrue,
        );
        expect(
          await reader.readBytes((await reader.findEntry('store.bin'))!),
          List<int>.generate(4000, (i) => (i * 7) & 0xFF),
        );
      } finally {
        await reader.close();
      }
    },
  );

  test(
    'supports streamed entries with data descriptors across parts',
    () async {
      final sink = _Sink();
      final writer = ZipWriter(sink);
      final data = utf8.encode('descriptor data across parts ' * 200);
      await writer.addSource('streamed.txt', _BytesSource(data));
      await writer.close();
      final fixture = await buildMultiDiskZip(
        sourceArchive: sink.takeBytes(),
        partCount: 2,
        splitDataEntries: const <int>{0},
        chunkCuts: const <int>[1],
      );
      final reader = await ZipReader.openParts(_inputs(fixture.parts));
      try {
        expect(
          await reader.readBytes((await reader.findEntry('streamed.txt'))!),
          data,
        );
      } finally {
        await reader.close();
      }
    },
  );

  test(
    'openParts supports a single part and rejects multi-disk with open/decodeBytes',
    () async {
      final single = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('a.txt', utf8.encode('single')),
      ]);
      final reader = await ZipReader.openParts([
        ZipRandomAccess.fromBytes(single),
      ]);
      expect(
        await reader.readBytes((await reader.findEntry('a.txt'))!),
        utf8.encode('single'),
      );
      await reader.close();

      final zip64Single = ZipEncoder(
        zip64: true,
      ).encodeBytes([ZipEntryData.bytes('z.txt', utf8.encode('single zip64'))]);
      final zip64SingleReader = await ZipReader.openParts([
        ZipRandomAccess.fromBytes(zip64Single),
      ]);
      expect(
        await zip64SingleReader.readBytes(
          (await zip64SingleReader.findEntry('z.txt'))!,
        ),
        utf8.encode('single zip64'),
      );
      await zip64SingleReader.close();

      final fixture = await buildMultiDiskZip(
        entries: sampleEntries(),
        partCount: 2,
      );
      await expectLater(
        ZipReader.openParts(const <ZipRandomAccess>[]),
        throwsArgumentError,
      );

      final multiSingleInput = ZipRandomAccess.fromBytes(fixture.parts.last);
      await expectLater(
        ZipReader.open(multiSingleInput),
        throwsA(isA<ZipException>()),
      );
      await expectLater(multiSingleInput.length(), throwsStateError);

      final concatenated = _concat(fixture.parts);
      await expectLater(
        ZipReader.openBytes(concatenated),
        throwsA(isA<ZipException>()),
      );
    },
  );

  test('rewrites a multi-disk reader into a single-disk archive', () async {
    final fixture = await buildMultiDiskZip(
      entries: sampleEntries(),
      partCount: 3,
      chunkCuts: const <int>[1, 4],
    );
    final reader = await ZipReader.openParts(_inputs(fixture.parts));
    final sink = _Sink();
    final rewriter = ZipRewriter(reader, sink);
    await rewriter.copyAll();
    await rewriter.close();
    await reader.close();

    final single = await ZipReader.openBytes(sink.takeBytes());
    expect((await single.readEntries()).map((e) => e.name), [
      'store.bin',
      'deflate.bin',
      'tail.txt',
    ]);
    expect(
      await single.readBytes((await single.findEntry('tail.txt'))!),
      utf8.encode('tail content'),
    );
    await single.close();
  });

  test('rejects invalid multi-disk fields and closes all inputs', () async {
    final base = await buildMultiDiskZip(
      entries: sampleEntries(),
      partCount: 3,
      chunkCuts: const <int>[1, 4],
    );

    Future<void> expectRejected(List<Uint8List> parts) async {
      final inputs = [for (final part in parts) _TrackingInput(part)];
      try {
        final reader = await ZipReader.openParts(inputs);
        try {
          await reader.readEntries();
          fail('Expected ZipException');
        } on ZipException {
          // Central-directory validation is lazy.
        } finally {
          await reader.close();
        }
      } on ZipException {
        // EOCD-level validation fails during openParts.
      }
      expect(inputs.every((input) => input.closed), isTrue);
    }

    // EOCD diskNumber must be the last disk.
    var parts = base.copyParts();
    final eocdInLast = base.eocdOffsetInLast!;
    _putU16(parts.last, eocdInLast + 4, 0);
    await expectRejected(parts);

    // entriesOnDisk must not exceed totalEntries.
    parts = base.copyParts();
    _putU16(parts.last, eocdInLast + 8, base.totalEntries + 1);
    await expectRejected(parts);

    // Central directory disk out of range.
    parts = base.copyParts();
    _putU16(parts.last, eocdInLast + 6, base.parts.length + 1);
    await expectRejected(parts);

    // Central directory entry diskStart out of range.
    parts = base.copyParts();
    _putU16(parts[base.cdDisk], base.cdOffsetInDisk + 34, 0x007F);
    await expectRejected(parts);

    // Local header offset pointing beyond its part.
    parts = base.copyParts();
    _putU32(parts[base.cdDisk], base.cdOffsetInDisk + 42, 0x7FFFFFFF);
    await expectRejected(parts);

    // Central directory offset pointing at the end of its disk.
    parts = base.copyParts();
    final partLength = parts[base.cdDisk].length;
    _putU32(parts.last, eocdInLast + 16, partLength);
    await expectRejected(parts);

    // Reversed part order.
    parts = base.parts.reversed.toList();
    await expectRejected(parts);

    final zip64Base = await buildMultiDiskZip(
      entries: sampleEntries(),
      partCount: 3,
      zip64: true,
    );
    parts = zip64Base.copyParts();
    final locator = zip64Base.locatorOffsetInLast!;
    _putU32(parts.last, locator + 16, zip64Base.parts.length + 1);
    await expectRejected(parts);

    parts = zip64Base.copyParts();
    _putU32(parts.last, zip64Base.zip64OffsetInDisk! + 16, 1);
    await expectRejected(parts);

    parts = zip64Base.copyParts();
    _putU32(parts.last, locator + 8, 0x7FFFFFFF);
    await expectRejected(parts);

    // Non-sentinel EOCD entriesOnDisk must match ZIP64 when on the same disk.
    parts = zip64Base.copyParts();
    final zip64EntriesOnDisk = _u32ForTest(
      parts.last,
      zip64Base.zip64OffsetInDisk! + 24,
    );
    _putU16(
      parts.last,
      zip64Base.eocdOffsetInLast! + 8,
      zip64EntriesOnDisk + 1,
    );
    await expectRejected(parts);

    // Single-input parsers still reject concatenated ZIP64 multi-disk data.
    await expectLater(
      ZipReader.openBytes(_concat(zip64Base.parts)),
      throwsA(isA<ZipException>()),
    );
    final concatInput = ZipRandomAccess.fromBytes(_concat(zip64Base.parts));
    await expectLater(
      ZipReader.open(concatInput),
      throwsA(isA<ZipException>()),
    );
    await expectLater(concatInput.length(), throwsStateError);
  });

  test('handles ownership, close errors, and length failures', () async {
    final single = ZipEncoder().encodeBytes([
      ZipEntryData.bytes('a.txt', utf8.encode('abc')),
    ]);

    final marker = StateError('custom length error');
    final failingInput = _LengthErrorInput(single, marker);
    await expectLater(
      ZipReader.openParts([failingInput]),
      throwsA(same(marker)),
    );
    expect(failingInput.closed, isTrue);

    final closeFailureInput = _TrackingInput(single, failOnClose: true);
    final readerWithCloseError = await ZipReader.openParts([closeFailureInput]);
    await expectLater(readerWithCloseError.close(), throwsStateError);
    await expectLater(readerWithCloseError.close(), throwsStateError);
    expect(closeFailureInput.closed, isTrue);

    final fixture = await buildMultiDiskZip(
      entries: [ZipEntryData.bytes('a.txt', utf8.encode('abc'))],
      partCount: 2,
      splitDataEntries: const <int>{0},
    );
    final brokenParts = fixture.copyParts();
    _putU16(brokenParts.last, fixture.eocdOffsetInLast! + 4, 0);
    final brokenCloseError = _TrackingInput(brokenParts[0], failOnClose: true);
    final brokenSecond = _TrackingInput(brokenParts[1]);
    await expectLater(
      ZipReader.openParts([brokenCloseError, brokenSecond]),
      throwsA(isA<ZipException>()),
    );
    expect(brokenCloseError.closed && brokenSecond.closed, isTrue);

    final a = _TrackingInput(fixture.parts[0]);
    final b = _TrackingInput(fixture.parts[1]);
    final multi = await ZipReader.openParts([a, b]);
    await multi.close();
    await multi.close();
    expect(a.closeCalls, 1);
    expect(b.closeCalls, 1);

    final emptyPart = _TrackingInput(Uint8List(0));
    final goodPart = _TrackingInput(single);
    await expectLater(
      ZipReader.openParts([emptyPart, goodPart]),
      throwsA(isA<ZipException>()),
    );
    expect(emptyPart.closed && goodPart.closed, isTrue);
  });
}

final class _LengthErrorInput implements ZipRandomAccess {
  _LengthErrorInput(this._bytes, this.error);

  final Uint8List _bytes;
  final Object error;
  bool closed = false;

  @override
  Future<int> length() => Future.error(error);

  @override
  Future<Uint8List> read(int offset, int length) async =>
      Uint8List.sublistView(_bytes, offset, offset + length);

  @override
  Future<void> close() async {
    closed = true;
  }
}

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

  Uint8List takeBytes() => _builder.takeBytes();
}

final class _BytesSource implements AsyncSource {
  _BytesSource(this.bytes);

  final Uint8List bytes;
  int _offset = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_offset >= bytes.length) return -1;
    final count = byteCount < 311 ? byteCount : 311;
    final remaining = bytes.length - _offset;
    final actual = count < remaining ? count : remaining;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + actual));
    _offset += actual;
    return actual;
  }

  @override
  Future<void> close() async {}
}
