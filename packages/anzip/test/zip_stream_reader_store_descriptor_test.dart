import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:anzip/src/crc32.dart';
import 'package:test/test.dart';

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.bytes, {this.chunkSize = 16384});
  final Uint8List bytes;
  final int chunkSize;
  int _offset = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_offset >= bytes.length) return -1;
    var n = byteCount < chunkSize ? byteCount : chunkSize;
    if (n > bytes.length - _offset) n = bytes.length - _offset;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + n));
    _offset += n;
    return n;
  }

  @override
  Future<void> close() async {}
}

final class _StreamSink implements AsyncSink {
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

Future<Uint8List> _readAll(ZipStreamEntry entry) async {
  final out = Buffer();
  while (true) {
    final n = await entry.read(out, 997);
    if (n == -1) break;
  }
  return out.readByteArray();
}

List<int> _u32List(int value) => <int>[
  value & 0xFF,
  (value >>> 8) & 0xFF,
  (value >>> 16) & 0xFF,
  (value >>> 24) & 0xFF,
];

Uint8List _rawStoreDescriptorArchive(
  List<int> data, {
  required Uint8List descriptor,
  String name = 's.bin',
}) {
  final nameBytes = utf8.encode(name);
  final b = BytesBuilder(copy: false);
  b.add(const <int>[0x50, 0x4B, 0x03, 0x04]); // local header signature
  b.add(const <int>[
    20,
    0,
    0x08,
    0x00,
    0,
    0,
    0,
    0,
    0,
    0,
  ]); // ver, flags(bit3), method 0, time
  b.add(Uint8List.fromList(List<int>.filled(12, 0))); // crc, csize, usize = 0
  b.add(<int>[nameBytes.length, 0, 0, 0]); // nameLen u16, extraLen u16 = 0
  b.add(nameBytes);
  b.add(data);
  b.add(descriptor);
  return b.takeBytes();
}

Uint8List _signedDescriptor32(List<int> data) {
  final size = data.length;
  final b = BytesBuilder(copy: false);
  b.add(_u32List(0x08074B50));
  b.add(_u32List(Crc32.compute(data)));
  b.add(_u32List(size));
  b.add(_u32List(size));
  return b.takeBytes();
}

Future<Uint8List> _writerStoreStreamArchive(
  List<int> data, {
  bool zip64 = false,
  String name = 'stream.bin',
}) async {
  final sink = _StreamSink();
  final writer = ZipWriter(sink, zip64: zip64);
  await writer.addSource(
    name,
    _ChunkedSource(Uint8List.fromList(data), chunkSize: 257),
    compression: ZipCompression.store,
  );
  await writer.addBytes('tail.txt', utf8.encode('after-store'));
  await writer.close();
  return sink.bytes();
}

List<int> _patternData(int length) =>
    List<int>.generate(length, (i) => (i * 73 + (i >> 5)) & 0xFF);

void main() {
  test(
    'writer addSource(Store) descriptor streams roundtrip across chunk sizes',
    () async {
      for (final length in <int>[0, 1, 2, 3, 4, 8, 17, 500, 70000]) {
        final data = _patternData(length);
        final archive = await _writerStoreStreamArchive(data);
        for (final chunkSize in <int>[1, 2, 3, 7, 16, 16384]) {
          final reader = ZipStreamReader(
            _ChunkedSource(archive, chunkSize: chunkSize),
          );
          try {
            final e1 = await reader.nextEntry();
            expect(e1, isNotNull);
            expect(e1!.name, 'stream.bin');
            expect(e1.compression, ZipCompression.store);
            expect(e1.hasDataDescriptor, isTrue);
            expect(e1.crc32, isNull);
            expect(
              await _readAll(e1),
              data,
              reason: 'len=$length chunk=$chunkSize',
            );
            expect(e1.crc32, Crc32.compute(data));
            expect(e1.uncompressedSize, length);
            expect(e1.compressedSize, length);
            final e2 = await reader.nextEntry();
            expect(e2, isNotNull);
            expect(e2!.name, 'tail.txt');
            expect(await _readAll(e2), utf8.encode('after-store'));
            expect(await reader.nextEntry(), isNull);
          } finally {
            await reader.close();
          }
        }
      }
    },
  );

  test(
    'empty Store descriptor entry returns empty bytes then next entry',
    () async {
      final archive = _rawStoreDescriptorArchive(
        const <int>[],
        descriptor: _signedDescriptor32(const <int>[]),
      );
      for (final chunkSize in <int>[1, 3, 64]) {
        final reader = ZipStreamReader(
          _ChunkedSource(archive, chunkSize: chunkSize),
        );
        try {
          final e = await reader.nextEntry();
          expect(await _readAll(e!), isEmpty);
          expect(e.crc32, 0);
        } finally {
          await reader.close();
        }
      }
    },
  );

  test(
    'data with fake signatures and adjacent fake signature runs stays intact',
    () async {
      final b = BytesBuilder(copy: false);
      // Fake signature followed by non-matching size words:
      b.add(<int>[
        0x50,
        0x4B,
        0x07,
        0x08,
        0x01,
        0x00,
        0x00,
        0x00,
        0x99,
        0x88,
        0x77,
      ]);
      // Run of 600 consecutive signature patterns (2400 bytes) to stress fake loop:
      for (var i = 0; i < 600; i++) {
        b.add(<int>[0x50, 0x4B, 0x07, 0x08]);
      }
      // Partial prefix 'PK' immediately before the real descriptor signature:
      b.add(<int>[0x50, 0x4B]);
      b.add(<int>[0x10, 0x20, 0x30]);
      final data = b.takeBytes();
      final archive = _rawStoreDescriptorArchive(
        data,
        descriptor: _signedDescriptor32(data),
      );
      for (final chunkSize in <int>[1, 2, 3, 5, 7, 64]) {
        final reader = ZipStreamReader(
          _ChunkedSource(archive, chunkSize: chunkSize),
        );
        try {
          final e = await reader.nextEntry();
          expect(await _readAll(e!), data);
          expect(e.crc32, Crc32.compute(data));
        } finally {
          await reader.close();
        }
      }
    },
  );

  test(
    'ZIP64 fake candidate with overflowing u64 sizes is skipped safely',
    () async {
      final b = BytesBuilder(copy: false);
      b.add(_u32List(0x08074B50)); // fake signature
      b.add(_u32List(0x12345678)); // crc field (arbitrary)
      // 0xFFFFFFFFFFFFFFFF compressed and uncompressed sizes -> overflow u64 check:
      b.add(Uint8List.fromList(List<int>.filled(16, 0xFF)));
      b.add(<int>[1, 2, 3, 4, 5]);
      final data = b.takeBytes();

      final sink = _StreamSink();
      final writer = ZipWriter(sink, zip64: true);
      await writer.addSource(
        'fakezip64.bin',
        _ChunkedSource(data, chunkSize: 3),
        compression: ZipCompression.store,
      );
      await writer.close();

      for (final chunkSize in <int>[1, 3, 16]) {
        final reader = ZipStreamReader(
          _ChunkedSource(sink.bytes(), chunkSize: chunkSize),
        );
        try {
          final e = await reader.nextEntry();
          expect(e!.isZip64, isTrue);
          expect(await _readAll(e), data);
        } finally {
          await reader.close();
        }
      }
    },
  );

  test(
    'ZIP64 writer Store descriptors roundtrip and detect size mismatch',
    () async {
      for (final length in <int>[0, 45, 50000]) {
        final data = _patternData(length);
        final archive = await _writerStoreStreamArchive(data, zip64: true);
        for (final chunkSize in <int>[3, 64, 16384]) {
          final reader = ZipStreamReader(
            _ChunkedSource(archive, chunkSize: chunkSize),
          );
          try {
            final e = await reader.nextEntry();
            expect(e!.isZip64, isTrue);
            expect(await _readAll(e), data);
            final tail = await reader.nextEntry();
            expect(await _readAll(tail!), utf8.encode('after-store'));
          } finally {
            await reader.close();
          }
        }
      }

      final valid = await _writerStoreStreamArchive(
        _patternData(60),
        zip64: true,
      );
      final corrupted = Uint8List.fromList(valid);
      // Locate descriptor signature after entry data and corrupt an uncompressed size byte.
      final reader0 = ZipReader.decodeBytes(valid);
      final e0 = reader0.entries[0];
      await reader0.close();
      final lh0 = e0.localHeaderOffset;
      final dataOff =
          lh0 +
          30 +
          (_u32(archive: valid, off: lh0 + 26) & 0xFFFF) +
          (_u32(archive: valid, off: lh0 + 28) & 0xFFFF);
      final descOff = dataOff + e0.compressedSize;
      expect(_u32(archive: corrupted, off: descOff), 0x08074B50);
      corrupted[descOff + 16] ^= 0x7F; // perturb 8-byte uncompressed size
      final badReader = ZipStreamReader(_ChunkedSource(corrupted));
      await expectLater(
        () async => _readAll((await badReader.nextEntry())!),
        throwsA(isA<ZipException>()),
      );
      await badReader.close();
    },
  );

  test('CRC mismatch fails including before delivering final byte', () async {
    final data = _patternData(300);
    final archive = _rawStoreDescriptorArchive(
      data,
      descriptor: _signedDescriptor32(data),
    );
    final corrupt = Uint8List.fromList(archive);
    // Flip first data byte (offset 30 + nameLen 5 = 35):
    corrupt[35] ^= 0x55;

    final r1 = ZipStreamReader(_ChunkedSource(corrupt));
    await expectLater(
      () async => _readAll((await r1.nextEntry())!),
      throwsA(
        isA<ZipException>().having(
          (e) => e.message.contains('CRC32 mismatch'),
          'crcMessage',
          isTrue,
        ),
      ),
    );
    await r1.close();

    // Single read for full entry length: descriptor pre-verification runs
    // before all currently available output is reported consumed.
    final r2 = ZipStreamReader(_ChunkedSource(corrupt));
    final e2 = await r2.nextEntry();
    final buf = Buffer();
    await expectLater(() async {
      while (true) {
        final n = await e2!.read(buf, data.length);
        if (n == -1) break;
      }
    }(), throwsA(isA<ZipException>()));
    await r2.close();
  });

  test(
    'truncated and unsigned Store descriptors fail with ZipException',
    () async {
      final data = _patternData(80);
      final fullDesc = _signedDescriptor32(data);
      final rawArchive = _rawStoreDescriptorArchive(data, descriptor: fullDesc);

      Future<void> expectFail(Uint8List bytes) async {
        final r = ZipStreamReader(_ChunkedSource(bytes, chunkSize: 3));
        await expectLater(() async {
          while (true) {
            final e = await r.nextEntry();
            if (e == null) break;
            await _readAll(e);
          }
        }(), throwsA(isA<ZipException>()));
        await r.close();
      }

      // No descriptor at all (just local header + data).
      await expectFail(
        Uint8List.sublistView(
          rawArchive,
          0,
          rawArchive.length - fullDesc.length,
        ),
      );
      // Half a descriptor.
      await expectFail(
        Uint8List.sublistView(rawArchive, 0, rawArchive.length - 8),
      );
      // Unsigned descriptor (strip the 4-byte signature).
      final unsigned = Uint8List.sublistView(
        rawArchive,
        0,
        rawArchive.length - fullDesc.length,
      );
      final unsignedArchive = BytesBuilder(copy: false)
        ..add(unsigned)
        ..add(fullDesc.sublist(4));
      await expectFail(unsignedArchive.toBytes());
      // Zero-data entry with truncated descriptor.
      final emptyShort = _rawStoreDescriptorArchive(
        const <int>[],
        descriptor: fullDesc.sublist(0, 6),
      );
      await expectFail(emptyShort);
    },
  );

  test(
    'skipping unread/partial Store descriptor entries resumes next entries',
    () async {
      final sink = _StreamSink();
      final writer = ZipWriter(sink);
      await writer.addSource(
        's1.bin',
        _ChunkedSource(
          Uint8List.fromList(
            List<int>.generate(
              280,
              (i) => const <int>[0x50, 0x4B, 0x07, 0x08, 1, 2, 3][i % 7],
            ),
          ),
        ),
        compression: ZipCompression.store,
      );
      await writer.addSource(
        's2.bin',
        _ChunkedSource(Uint8List.fromList(_patternData(5000))),
        compression: ZipCompression.store,
      );
      await writer.addSource(
        's3.bin',
        _ChunkedSource(utf8.encode('third-payload')),
        compression: ZipCompression.store,
      );
      await writer.addBytes('after.txt', utf8.encode('after-all'));
      await writer.close();
      final archive = sink.bytes();

      for (final chunkSize in <int>[1, 13, 4096]) {
        final r = ZipStreamReader(
          _ChunkedSource(archive, chunkSize: chunkSize),
        );
        try {
          final first = await r.nextEntry(); // skip s1 without reading
          expect(first!.name, 's1.bin');
          final second = await r.nextEntry(); // nextEntry auto-skips s1
          expect(second!.name, 's2.bin');
          final partial = Buffer();
          await second.read(partial, 100); // read part of s2, then skip rest
          final third = await r.nextEntry();
          expect(third!.name, 's3.bin');
          expect(await _readAll(third), utf8.encode('third-payload'));
          final after = await r.nextEntry();
          expect(after!.name, 'after.txt');
          expect(await _readAll(after), utf8.encode('after-all'));
          expect(await r.nextEntry(), isNull);
        } finally {
          await r.close();
        }
      }

      // Skip ignores CRC mismatch on Store descriptor data.
      final crcData = _patternData(64);
      final crcArchive = _rawStoreDescriptorArchive(
        crcData,
        descriptor: _signedDescriptor32(crcData),
      );
      // Append a tiny valid archive's entry so there is a next entry to reach.
      final secondEntry = _rawStoreDescriptorArchive(
        utf8.encode('next'),
        descriptor: _signedDescriptor32(utf8.encode('next')),
        name: 'second.bin',
      );
      final combined = BytesBuilder(copy: false)
        ..add(crcArchive)
        ..add(secondEntry);
      final corruptSkip = Uint8List.fromList(combined.toBytes());
      corruptSkip[35] ^= 0x01; // corrupt data byte inside first entry
      final skipReader = ZipStreamReader(
        _ChunkedSource(corruptSkip, chunkSize: 3),
      );
      try {
        final e1 = await skipReader.nextEntry();
        expect(e1!.name, 's.bin');
        final e2 = await skipReader.nextEntry(); // skips e1 despite bad CRC
        expect(e2!.name, 'second.bin');
        expect(await _readAll(e2), utf8.encode('next'));
      } finally {
        await skipReader.close();
      }
    },
  );

  test('skipping a truncated Store descriptor still fails', () async {
    final raw = _rawStoreDescriptorArchive(
      _patternData(20),
      descriptor: Uint8List(4),
    );
    final r = ZipStreamReader(_ChunkedSource(raw, chunkSize: 3));
    expect(await r.nextEntry(), isNotNull);
    await expectLater(r.nextEntry(), throwsA(isA<ZipException>()));
    await r.close();
  });

  test('works with ZipStreamReader.fromParts across every cut', () async {
    final data = List<int>.from(_patternData(200))
      ..addAll(<int>[0x50, 0x4B, 0x07, 0x08, 0, 0]);
    final archive = await _writerStoreStreamArchive(data);
    for (var cut = 1; cut < 120; cut += 3) {
      final parts = <AsyncSource>[
        _ChunkedSource(Uint8List.sublistView(archive, 0, cut), chunkSize: 5),
        _ChunkedSource(Uint8List.sublistView(archive, cut), chunkSize: 5),
      ];
      final r = ZipStreamReader.fromParts(parts);
      try {
        final e1 = await r.nextEntry();
        expect(await _readAll(e1!), data);
        final e2 = await r.nextEntry();
        expect(await _readAll(e2!), utf8.encode('after-store'));
        expect(await r.nextEntry(), isNull);
      } finally {
        await r.close();
      }
    }
  });

  test(
    'reads deflate descriptor followed by store descriptor sharing buffer',
    () async {
      final sink = _StreamSink();
      final writer = ZipWriter(sink);
      final deflateData = utf8.encode('deflate descriptor content ' * 80);
      final storeData = Uint8List.fromList(<int>[
        ..._patternData(120),
        0x50,
        0x4B,
        0x07,
        0x08,
        9,
        9,
        9,
        9,
        ..._patternData(40),
      ]);
      await writer.addSource(
        'first_deflate.txt',
        _ChunkedSource(deflateData, chunkSize: 11),
        compression: ZipCompression.deflate,
      );
      await writer.addSource(
        'second_store.bin',
        _ChunkedSource(storeData, chunkSize: 7),
        compression: ZipCompression.store,
      );
      await writer.addBytes('tail.txt', utf8.encode('after-mixed'));
      await writer.close();
      final archive = sink.bytes();

      for (final chunkSize in <int>[1, 5, 17, 4096]) {
        final r = ZipStreamReader(
          _ChunkedSource(archive, chunkSize: chunkSize),
        );
        try {
          final e1 = await r.nextEntry();
          expect(e1!.name, 'first_deflate.txt');
          expect(await _readAll(e1), deflateData);
          final e2 = await r.nextEntry();
          expect(e2!.name, 'second_store.bin');
          expect(e2.hasDataDescriptor, isTrue);
          expect(await _readAll(e2), storeData);
          final e3 = await r.nextEntry();
          expect(e3!.name, 'tail.txt');
          expect(await _readAll(e3), utf8.encode('after-mixed'));
          expect(await r.nextEntry(), isNull);
        } finally {
          await r.close();
        }
      }
    },
  );

  test(
    'ZIP64 store descriptor skip after partial read and truncation failure',
    () async {
      final sink = _StreamSink();
      final writer = ZipWriter(sink, zip64: true);
      await writer.addSource(
        'z1.bin',
        _ChunkedSource(Uint8List.fromList(_patternData(4000)), chunkSize: 31),
        compression: ZipCompression.store,
      );
      await writer.addSource(
        'z2.bin',
        _ChunkedSource(Uint8List.fromList(_patternData(1500)), chunkSize: 17),
        compression: ZipCompression.store,
      );
      await writer.addBytes('ztail.txt', utf8.encode('zip64-tail'));
      await writer.close();
      final archive = sink.bytes();

      for (final chunkSize in <int>[1, 7, 4096]) {
        final r = ZipStreamReader(
          _ChunkedSource(archive, chunkSize: chunkSize),
        );
        try {
          final e1 = await r.nextEntry();
          expect(e1!.isZip64, isTrue);
          final partial = Buffer();
          await e1.read(partial, 333);
          final e2 = await r
              .nextEntry(); // skip remaining ZIP64 Store descriptor entry
          expect(e2!.name, 'z2.bin');
          expect(await _readAll(e2), _patternData(1500));
          final tail = await r.nextEntry();
          expect(await _readAll(tail!), utf8.encode('zip64-tail'));
        } finally {
          await r.close();
        }
      }

      // Truncated ZIP64 descriptor fails when read or skipped.
      final data = _patternData(40);
      final raw = BytesBuilder(copy: false);
      raw.add(const <int>[0x50, 0x4B, 0x03, 0x04, 45, 0, 0x08, 0x00, 0, 0]);
      raw.add(const <int>[0, 0, 0, 0, 0, 0, 0, 0]);
      raw.add(_u32List(0xFFFFFFFF)); // compressed sentinel
      raw.add(_u32List(0xFFFFFFFF)); // uncompressed sentinel
      raw.add(const <int>[5, 0, 20, 0]); // nameLen=5, extraLen=20
      raw.add(utf8.encode('z.bin'));
      raw.add(<int>[0x01, 0x00, 16, 0]);
      raw.add(Uint8List(16)); // ZIP64 extra sizes (0,0)
      raw.add(data);
      raw.add(const <int>[0x50, 0x4B, 0x07, 0x08, 1, 2, 3, 4, 5, 6, 7, 8]);
      final truncated = raw.toBytes();

      final readFail = ZipStreamReader(_ChunkedSource(truncated, chunkSize: 5));
      try {
        final e1 = await readFail.nextEntry();
        expect(e1!.isZip64, isTrue);
        await expectLater(_readAll(e1), throwsA(isA<ZipException>()));
      } finally {
        await readFail.close();
      }

      final skipFail = ZipStreamReader(_ChunkedSource(truncated, chunkSize: 5));
      try {
        final e1 = await skipFail.nextEntry();
        expect(e1, isNotNull);
        await expectLater(skipFail.nextEntry(), throwsA(isA<ZipException>()));
      } finally {
        await skipFail.close();
      }
    },
  );
}

int _u32({required Uint8List archive, required int off}) =>
    archive[off] +
    archive[off + 1] * 0x100 +
    archive[off + 2] * 0x10000 +
    archive[off + 3] * 0x1000000;
