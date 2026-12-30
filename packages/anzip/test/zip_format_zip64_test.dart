import 'dart:typed_data';

import 'package:anzip/anzip.dart';
import 'package:anzip/src/zip/zip_format_encoding.dart';
import 'package:test/test.dart';

int _u16(Uint8List b, int o) => b[o] + b[o + 1] * 0x100;
int _u32(Uint8List b, int o) =>
    b[o] + b[o + 1] * 0x100 + b[o + 2] * 0x10000 + b[o + 3] * 0x1000000;
int _u64(Uint8List b, int o) => _u32(b, o) + _u32(b, o + 4) * 0x100000000;
Uint8List _bytes(List<int> v) => Uint8List.fromList(v);

Uint8List _central({
  Uint8List? nameBytes,
  Uint8List? commentBytes,
  Uint8List? userExtra,
  int flags = 0,
  int method = 0,
  int dosDateTime = 0,
  int crc32 = 0,
  int compressedSize = 0,
  int uncompressedSize = 0,
  int localHeaderOffset = 0,
  int versionMadeBy = 0x031E,
  int versionNeeded = 20,
  int externalAttributes = 0,
  int internalAttributes = 0,
  bool zip64Sizes = false,
  int diskNumber = 0,
}) => encodeCentralHeader(
  nameBytes: nameBytes ?? _bytes(<int>[0x61]),
  commentBytes: commentBytes ?? Uint8List(0),
  userExtra: userExtra ?? Uint8List(0),
  flags: flags,
  method: method,
  dosDateTime: dosDateTime,
  crc32: crc32,
  compressedSize: compressedSize,
  uncompressedSize: uncompressedSize,
  localHeaderOffset: localHeaderOffset,
  versionMadeBy: versionMadeBy,
  versionNeeded: versionNeeded,
  externalAttributes: externalAttributes,
  internalAttributes: internalAttributes,
  zip64Sizes: zip64Sizes,
  diskNumber: diskNumber,
);

Uint8List _end({
  required int entryCount,
  int centralDirectoryOffset = 0,
  int centralDirectorySize = 0,
  required bool zip64,
  Uint8List? commentBytes,
  int diskNumber = 0,
  int centralDirectoryDisk = 0,
  int? entriesOnDisk,
  int? diskWithZip64,
  int? zip64OffsetInDisk,
  int? totalDisks,
}) => encodeEndRecords(
  entryCount: entryCount,
  centralDirectoryOffset: centralDirectoryOffset,
  centralDirectorySize: centralDirectorySize,
  zip64: zip64,
  commentBytes: commentBytes ?? Uint8List(0),
  diskNumber: diskNumber,
  centralDirectoryDisk: centralDirectoryDisk,
  entriesOnDisk: entriesOnDisk,
  diskWithZip64: diskWithZip64,
  zip64OffsetInDisk: zip64OffsetInDisk,
  totalDisks: totalDisks,
);

Matcher _zipException(String message) =>
    isA<ZipException>().having((e) => e.message, 'message', message);

void main() {
  group('encodeCentralHeader and buildZip64Extra sentinels', () {
    test(
      'disk sentinel writes 0xFFFF, promotes versionNeeded, and appends userExtra',
      () {
        final h = _central(
          diskNumber: 0xFFFF,
          userExtra: _bytes(<int>[0x55, 0x54, 0x02, 0x00, 0xAA, 0xBB]),
        );
        expect(h.length, 61);
        expect(_u32(h, 0), 0x02014B50);
        expect(_u16(h, 4), 0x031E);
        expect(_u16(h, 6), 45);
        expect(_u32(h, 20), 0);
        expect(_u32(h, 24), 0);
        expect(_u16(h, 28), 1);
        expect(_u16(h, 30), 14);
        expect(_u16(h, 32), 0);
        expect(_u16(h, 34), 0xFFFF);
        expect(_u32(h, 42), 0);
        expect(h.sublist(47, 61), <int>[
          0x01, 0x00, 0x04, 0x00, //
          0xFF, 0xFF, 0x00, 0x00,
          0x55, 0x54, 0x02, 0x00, 0xAA, 0xBB,
        ]);

        final higherVersion = _central(diskNumber: 0xFFFF, versionNeeded: 51);
        expect(_u16(higherVersion, 6), 51);
      },
    );

    test('diskNumber below sentinel stays in the 16-bit field', () {
      final h = _central(diskNumber: 0xFFFE);
      expect(h.length, 47);
      expect(_u16(h, 6), 20);
      expect(_u16(h, 30), 0);
      expect(_u16(h, 34), 0xFFFE);
    });

    test(
      'localHeaderOffset sentinel writes u64 offset and 0xFFFFFFFF field',
      () {
        final atLimit = _central(localHeaderOffset: 0xFFFFFFFF);
        expect(atLimit.length, 59);
        expect(_u16(atLimit, 6), 45);
        expect(_u16(atLimit, 30), 12);
        expect(_u16(atLimit, 34), 0);
        expect(_u32(atLimit, 42), 0xFFFFFFFF);
        expect(atLimit.sublist(47, 59), <int>[
          0x01, 0x00, 0x08, 0x00, //
          0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00,
        ]);

        final aboveLimit = _central(localHeaderOffset: 0x1_2345_6789);
        expect(aboveLimit.length, 59);
        expect(_u16(aboveLimit, 6), 45);
        expect(_u16(aboveLimit, 30), 12);
        expect(_u32(aboveLimit, 42), 0xFFFFFFFF);
        expect(_u64(aboveLimit, 51), 0x1_2345_6789);
        expect(aboveLimit.sublist(47, 59), <int>[
          0x01, 0x00, 0x08, 0x00, //
          0x89, 0x67, 0x45, 0x23, 0x01, 0x00, 0x00, 0x00,
        ]);

        final belowLimit = _central(localHeaderOffset: 0xFFFFFFFE);
        expect(belowLimit.length, 47);
        expect(_u16(belowLimit, 6), 20);
        expect(_u16(belowLimit, 30), 0);
        expect(_u32(belowLimit, 42), 0xFFFFFFFE);
      },
    );

    test(
      'central header stacks sizes, offset, and disk fields in ZIP order',
      () {
        final h = _central(
          commentBytes: _bytes(<int>[0x63]),
          userExtra: _bytes(<int>[0xDE, 0xAD, 0xBE]),
          zip64Sizes: true,
          uncompressedSize: 0x1_0000_0002,
          compressedSize: 0x1_0000_0003,
          localHeaderOffset: 0x1_0000_0000,
          diskNumber: 0xFFFF,
          versionNeeded: 20,
        );
        expect(h.length, 83);
        expect(_u16(h, 6), 45);
        expect(_u32(h, 20), 0xFFFFFFFF);
        expect(_u32(h, 24), 0xFFFFFFFF);
        expect(_u16(h, 28), 1);
        expect(_u16(h, 30), 35);
        expect(_u16(h, 32), 1);
        expect(_u16(h, 34), 0xFFFF);
        expect(_u32(h, 42), 0xFFFFFFFF);
        expect(h[46], 0x61);
        expect(h[82], 0x63);
        expect(h.sublist(47, 82), <int>[
          0x01, 0x00, 0x1C, 0x00, //
          0x02, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
          0x03, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
          0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
          0xFF, 0xFF, 0x00, 0x00,
          0xDE, 0xAD, 0xBE,
        ]);
        expect(_u64(h, 51), 0x1_0000_0002);
        expect(_u64(h, 59), 0x1_0000_0003);
        expect(_u64(h, 67), 0x1_0000_0000);
        expect(_u32(h, 75), 0xFFFF);
      },
    );

    test('central header rejects extra fields above 65535 bytes', () {
      expect(
        () => _central(userExtra: Uint8List(65536)),
        throwsA(_zipException('Central extra field exceeds 65535 bytes')),
      );
      expect(
        () => _central(diskNumber: 0xFFFF, userExtra: Uint8List(65528)),
        throwsA(_zipException('Central extra field exceeds 65535 bytes')),
      );
      final h = _central(diskNumber: 0xFFFF, userExtra: Uint8List(65527));
      expect(h.length, 46 + 1 + 65535);
      expect(_u16(h, 30), 65535);
    });

    test('buildZip64Extra writes fields in order and empty when all null', () {
      expect(buildZip64Extra(), isEmpty);
      expect(buildZip64Extra(diskNumber: 0x12345678), <int>[
        0x01,
        0x00,
        0x04,
        0x00,
        0x78,
        0x56,
        0x34,
        0x12,
      ]);
      final extra = buildZip64Extra(
        uncompressedSize: 0x1_0000_0002,
        compressedSize: 0x1_0000_0003,
        localHeaderOffset: 0x1_0000_0000,
        diskNumber: 0xFFFF,
      );
      expect(extra.length, 32);
      expect(extra.sublist(0, 4), <int>[0x01, 0x00, 0x1C, 0x00]);
      expect(_u64(extra, 4), 0x1_0000_0002);
      expect(_u64(extra, 12), 0x1_0000_0003);
      expect(_u64(extra, 20), 0x1_0000_0000);
      expect(_u32(extra, 28), 0xFFFF);
    });
  });

  group('low-level integer and header guards', () {
    test('integer writers enforce ranges and roundtrip 2^53 - 1', () {
      final maxOut = BytesBuilder();
      writeZipUint64(maxOut, zipMaxSafeInteger);
      expect(maxOut.toBytes(), <int>[
        0xFF,
        0xFF,
        0xFF,
        0xFF,
        0xFF,
        0xFF,
        0x1F,
        0x00,
      ]);
      final zeroOut = BytesBuilder();
      writeZipUint64(zeroOut, 0);
      expect(zeroOut.toBytes(), List<int>.filled(8, 0));

      expect(
        () => writeZipUint64(BytesBuilder(), -1),
        throwsA(
          _zipException('ZIP64 value exceeds the supported integer range'),
        ),
      );
      expect(
        () => writeZipUint64(BytesBuilder(), zipMaxSafeInteger + 1),
        throwsA(
          _zipException('ZIP64 value exceeds the supported integer range'),
        ),
      );
      expect(
        () => writeZipUint16(BytesBuilder(), -1),
        throwsA(isA<RangeError>()),
      );
      expect(
        () => writeZipUint16(BytesBuilder(), 0x10000),
        throwsA(isA<RangeError>()),
      );
      expect(
        () => writeZipUint32(BytesBuilder(), -1),
        throwsA(isA<RangeError>()),
      );
      expect(
        () => writeZipUint32(BytesBuilder(), 0x100000000),
        throwsA(isA<RangeError>()),
      );
    });

    test('non-zip64 sizes above 32-bit range throw and size precedes name', () {
      expect(
        () => _central(compressedSize: 0x100000000),
        throwsA(_zipException('Entry size exceeds the 32-bit ZIP limit')),
      );
      expect(
        () => _central(uncompressedSize: 0x100000000),
        throwsA(_zipException('Entry size exceeds the 32-bit ZIP limit')),
      );
      expect(
        () => _central(
          compressedSize: 0x100000000,
          nameBytes: Uint8List(65536),
          userExtra: Uint8List(10),
        ),
        throwsA(_zipException('Entry size exceeds the 32-bit ZIP limit')),
      );
      // Caller (`ZipWriter`) promotes sizes >= 0xFFFFFFFF to zip64Sizes; the
      // internal encoder's size guard intentionally uses `>` (preserved as-is).
      final boundary = _central(compressedSize: 0xFFFFFFFF);
      expect(_u32(boundary, 20), 0xFFFFFFFF);
      expect(_u16(boundary, 30), 0);
    });

    test(
      'extra overflow precedes size error; name/comment overflow throws',
      () {
        expect(
          () => _central(
            userExtra: Uint8List(65536),
            compressedSize: 0x100000000,
          ),
          throwsA(_zipException('Central extra field exceeds 65535 bytes')),
        );
        expect(
          () => _central(nameBytes: Uint8List(65536)),
          throwsA(_zipException('Entry name or comment exceeds 65535 bytes')),
        );
        expect(
          () => _central(commentBytes: Uint8List(65536)),
          throwsA(_zipException('Entry name or comment exceeds 65535 bytes')),
        );
        final exact = _central(nameBytes: Uint8List(65535));
        expect(_u16(exact, 28), 65535);
      },
    );
  });

  group('checkCentralExtraLength boundaries', () {
    test('accepts the 65535 boundary and rejects 65536', () {
      final cases =
          <({bool zip64Sizes, int offset, int disk, int len, bool ok})>[
            (zip64Sizes: false, offset: 0, disk: 0, len: 65535, ok: true),
            (zip64Sizes: false, offset: 0, disk: 0, len: 65536, ok: false),
            (zip64Sizes: true, offset: 0, disk: 0, len: 65515, ok: true),
            (zip64Sizes: true, offset: 0, disk: 0, len: 65516, ok: false),
            (
              zip64Sizes: false,
              offset: 0xFFFFFFFF,
              disk: 0,
              len: 65523,
              ok: true,
            ),
            (
              zip64Sizes: false,
              offset: 0xFFFFFFFF,
              disk: 0,
              len: 65524,
              ok: false,
            ),
            (
              zip64Sizes: false,
              offset: 0xFFFFFFFE,
              disk: 0,
              len: 65535,
              ok: true,
            ),
            (zip64Sizes: false, offset: 0, disk: 0xFFFF, len: 65527, ok: true),
            (zip64Sizes: false, offset: 0, disk: 0xFFFF, len: 65528, ok: false),
            (zip64Sizes: false, offset: 0, disk: 0xFFFE, len: 65535, ok: true),
            (
              zip64Sizes: true,
              offset: 0xFFFFFFFF,
              disk: 0xFFFF,
              len: 65503,
              ok: true,
            ),
            (
              zip64Sizes: true,
              offset: 0xFFFFFFFF,
              disk: 0xFFFF,
              len: 65504,
              ok: false,
            ),
          ];
      for (final c in cases) {
        final userExtra = Uint8List(c.len);
        if (c.ok) {
          expect(
            () => checkCentralExtraLength(
              userExtra,
              zip64Sizes: c.zip64Sizes,
              localHeaderOffset: c.offset,
              diskNumber: c.disk,
            ),
            returnsNormally,
          );
        } else {
          expect(
            () => checkCentralExtraLength(
              userExtra,
              zip64Sizes: c.zip64Sizes,
              localHeaderOffset: c.offset,
              diskNumber: c.disk,
            ),
            throwsA(_zipException('Extra field exceeds 65535 bytes')),
          );
        }
      }
    });

    test('disk sentinel adds 4 bytes and can be the tipping point', () {
      final near = Uint8List(65504);
      checkCentralExtraLength(
        near,
        zip64Sizes: true,
        localHeaderOffset: 0xFFFFFFFF,
      );
      checkCentralExtraLength(
        near,
        zip64Sizes: true,
        localHeaderOffset: 0xFFFFFFFF,
        diskNumber: 0xFFFE,
      );
      expect(
        () => checkCentralExtraLength(
          near,
          zip64Sizes: true,
          localHeaderOffset: 0xFFFFFFFF,
          diskNumber: 0xFFFF,
        ),
        throwsA(_zipException('Extra field exceeds 65535 bytes')),
      );

      final exact = Uint8List(65507);
      checkCentralExtraLength(
        exact,
        zip64Sizes: true,
        localHeaderOffset: 0xFFFFFFFF,
      );
      expect(
        () => checkCentralExtraLength(
          exact,
          zip64Sizes: true,
          localHeaderOffset: 0xFFFFFFFF,
          diskNumber: 0xFFFF,
        ),
        throwsA(_zipException('Extra field exceeds 65535 bytes')),
      );
    });
  });

  group('encodeEndRecords multi-disk fields', () {
    test('zip64 end records write 32-bit disks and saturate EOCD fields', () {
      final r = _end(
        entryCount: 5,
        centralDirectoryOffset: 0x1_0000_0100,
        centralDirectorySize: 0x200,
        zip64: true,
        commentBytes: _bytes(<int>[0x68, 0x69]),
        diskNumber: 0x0001_0000,
        centralDirectoryDisk: 0x0002_0000,
        entriesOnDisk: 3,
        diskWithZip64: 0x0001_0000,
        zip64OffsetInDisk: 0x1_0000_0200,
        totalDisks: 4,
      );
      expect(r.length, 100);
      expect(_u32(r, 0), 0x06064B50);
      expect(_u64(r, 4), 44);
      expect(_u16(r, 12), 45);
      expect(_u16(r, 14), 45);
      expect(_u32(r, 16), 0x00010000);
      expect(_u32(r, 20), 0x00020000);
      expect(_u64(r, 24), 3);
      expect(_u64(r, 32), 5);
      expect(_u64(r, 40), 0x200);
      expect(_u64(r, 48), 0x1_0000_0100);

      expect(_u32(r, 56), 0x07064B50);
      expect(_u32(r, 60), 0x00010000);
      expect(_u64(r, 64), 0x1_0000_0200);
      expect(_u32(r, 72), 4);

      expect(_u32(r, 76), 0x06054B50);
      expect(_u16(r, 80), 0xFFFF);
      expect(_u16(r, 82), 0xFFFF);
      expect(_u16(r, 84), 0xFFFF);
      expect(_u16(r, 86), 0xFFFF);
      expect(_u32(r, 88), 0xFFFFFFFF);
      expect(_u32(r, 92), 0xFFFFFFFF);
      expect(_u16(r, 96), 2);
      expect(r.sublist(98, 100), <int>[0x68, 0x69]);
    });

    test(
      'zip64 end records at 0xFFFF keep disk fields and use locator defaults',
      () {
        final r = _end(
          entryCount: 1,
          centralDirectoryOffset: 0x100,
          centralDirectorySize: 0x20,
          zip64: true,
          diskNumber: 0xFFFF,
          centralDirectoryDisk: 0xFFFF,
        );
        expect(r.length, 98);
        expect(_u32(r, 16), 0xFFFF);
        expect(_u32(r, 20), 0xFFFF);
        expect(_u64(r, 24), 1);
        expect(_u64(r, 32), 1);
        expect(_u32(r, 60), 0xFFFF);
        expect(_u64(r, 64), 0x120);
        expect(_u32(r, 72), 1);
        expect(_u16(r, 80), 0xFFFF);
        expect(_u16(r, 82), 0xFFFF);
        expect(_u16(r, 84), 0xFFFF);
        expect(_u16(r, 86), 0xFFFF);
        expect(_u32(r, 88), 0xFFFFFFFF);
        expect(_u32(r, 92), 0xFFFFFFFF);
        expect(_u16(r, 96), 0);

        final smallDisks = _end(
          entryCount: 3,
          centralDirectoryOffset: 0x100,
          centralDirectorySize: 0x20,
          zip64: true,
          diskNumber: 2,
          centralDirectoryDisk: 1,
          entriesOnDisk: 2,
          totalDisks: 3,
        );
        expect(_u16(smallDisks, 80), 2);
        expect(_u16(smallDisks, 82), 1);
        expect(_u16(smallDisks, 84), 0xFFFF);
        expect(_u16(smallDisks, 86), 0xFFFF);
      },
    );

    test(
      'end records reject comment above 65535 and check size before disks',
      () {
        expect(
          () =>
              _end(entryCount: 1, zip64: true, commentBytes: Uint8List(65536)),
          throwsA(_zipException('Archive comment exceeds 65535 bytes')),
        );
        expect(
          () => _end(
            entryCount: 0xFFFF,
            centralDirectoryOffset: 0xFFFFFFFF,
            zip64: false,
            diskNumber: 0xFFFF,
          ),
          throwsA(_zipException('Entry count requires ZIP64')),
        );
      },
    );

    test('non-zip64 end records reject multi-disk fields at 0xFFFF', () {
      for (final params in <Map<String, int>>[
        <String, int>{'diskNumber': 0xFFFF},
        <String, int>{'diskNumber': 0x10000},
        <String, int>{'centralDirectoryDisk': 0xFFFF},
        <String, int>{'entriesOnDisk': 0xFFFF},
      ]) {
        expect(
          () => _end(
            entryCount: 1,
            zip64: false,
            diskNumber: params['diskNumber'] ?? 0,
            centralDirectoryDisk: params['centralDirectoryDisk'] ?? 0,
            entriesOnDisk: params['entriesOnDisk'],
          ),
          throwsA(_zipException('Multi-disk directory fields require ZIP64')),
        );
      }

      expect(
        () => _end(entryCount: 0xFFFF, zip64: false, entriesOnDisk: 0),
        throwsA(_zipException('Entry count requires ZIP64')),
      );
      expect(
        () => _end(
          entryCount: 1,
          centralDirectoryOffset: 0xFFFFFFFF,
          zip64: false,
          diskNumber: 0xFFFF,
        ),
        throwsA(_zipException('Central directory requires ZIP64')),
      );
      expect(
        () => _end(
          entryCount: 1,
          centralDirectorySize: 0xFFFFFFFF,
          zip64: false,
          diskNumber: 0xFFFF,
        ),
        throwsA(_zipException('Central directory requires ZIP64')),
      );
    });

    test('non-zip64 end records accept 0xFFFE boundary values', () {
      final r = _end(
        entryCount: 0xFFFE,
        entriesOnDisk: 0xFFFE,
        centralDirectoryOffset: 0xFFFFFFFE,
        centralDirectorySize: 0xFFFFFFFE,
        diskNumber: 0xFFFE,
        centralDirectoryDisk: 0xFFFE,
        zip64: false,
      );
      expect(r.length, 22);
      expect(_u32(r, 0), 0x06054B50);
      expect(_u16(r, 4), 0xFFFE);
      expect(_u16(r, 6), 0xFFFE);
      expect(_u16(r, 8), 0xFFFE);
      expect(_u16(r, 10), 0xFFFE);
      expect(_u32(r, 12), 0xFFFFFFFE);
      expect(_u32(r, 16), 0xFFFFFFFE);
      expect(_u16(r, 20), 0);

      final defaultEntries = _end(
        entryCount: 3,
        zip64: false,
        entriesOnDisk: null,
      );
      expect(_u16(defaultEntries, 8), 3);
      expect(_u16(defaultEntries, 10), 3);
    });
  });

  group('ZipReader.decodeBytes roundtrip for large offsets', () {
    test('decodes central entries with ZIP64 offsets beyond 4 GiB', () async {
      for (final offset in <int>[0xFFFFFFFF, 0x1_2345_6789]) {
        final central = _central(localHeaderOffset: offset);
        final eocd = _end(
          entryCount: 1,
          centralDirectoryOffset: 0,
          centralDirectorySize: central.length,
          zip64: false,
        );
        final archive = concatZipBytes(<Uint8List>[central, eocd]);
        final reader = await ZipReader.openBytes(archive);
        try {
          final entry = (await reader.readEntries()).single;
          expect(entry.name, 'a');
          expect(entry.localHeaderOffset, offset);
          expect(entry.versionNeeded, 45);
          expect(entry.isZip64, isTrue);
          expect(entry.compressedSize, 0);
          expect(entry.uncompressedSize, 0);
          if (offset == 0xFFFFFFFF) {
            expect(entry.extra, <int>[
              0x01, 0x00, 0x08, 0x00, //
              0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00,
            ]);
          } else {
            expect(entry.extra, <int>[
              0x01, 0x00, 0x08, 0x00, //
              0x89, 0x67, 0x45, 0x23, 0x01, 0x00, 0x00, 0x00,
            ]);
          }
        } finally {
          await reader.close();
        }
      }
    });
  });
}
