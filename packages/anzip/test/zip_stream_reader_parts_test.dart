import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

final class _PartSource implements AsyncSource {
  _PartSource(this.bytes, {this.chunkSize = 16384});

  final Uint8List bytes;
  final int chunkSize;
  int _offset = 0;
  int closeCount = 0;
  Object? closeError;
  int? failAfterOffset;
  Object? failError = StateError('part read failed');
  bool returnZero = false;
  int? mismatchAfterOffset;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (returnZero) return 0;
    if (mismatchAfterOffset != null &&
        _offset >= mismatchAfterOffset! &&
        _offset + 5 <= bytes.length) {
      sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + 2));
      _offset += 5;
      return 5;
    }
    if (failAfterOffset != null && _offset >= failAfterOffset!) {
      throw failError!;
    }
    if (_offset >= bytes.length) return -1;
    var count = byteCount < chunkSize ? byteCount : chunkSize;
    final remaining = bytes.length - _offset;
    if (count > remaining) count = remaining;
    if (failAfterOffset != null && _offset + count > failAfterOffset!) {
      count = failAfterOffset! - _offset;
    }
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {
    closeCount++;
    final error = closeError;
    if (error != null) throw error;
  }
}

final class _CollectingSink implements AsyncSink {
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

Future<Uint8List> _readAllEntry(ZipStreamEntry entry) async {
  final output = Buffer();
  while (true) {
    final count = await entry.read(output, 997);
    if (count == -1) break;
  }
  return output.readByteArray();
}

int _findSig(Uint8List bytes, int sig, {int from = 0}) {
  for (var i = from; i + 4 <= bytes.length; i++) {
    if (bytes[i] == (sig & 0xFF) &&
        bytes[i + 1] == ((sig >>> 8) & 0xFF) &&
        bytes[i + 2] == ((sig >>> 16) & 0xFF) &&
        bytes[i + 3] == ((sig >>> 24) & 0xFF)) {
      return i;
    }
  }
  return -1;
}

Uint8List _withoutBytes(Uint8List bytes, int offset, int count) {
  final result = Uint8List(bytes.length - count);
  result.setRange(0, offset, bytes);
  result.setRange(
    offset,
    result.length,
    Uint8List.sublistView(bytes, offset + count),
  );
  return result;
}

List<_PartSource> _sourcesFor(Uint8List bytes, List<int> cuts) {
  final sources = <_PartSource>[];
  var start = 0;
  for (final cut in cuts) {
    sources.add(_PartSource(Uint8List.sublistView(bytes, start, cut)));
    start = cut;
  }
  sources.add(_PartSource(Uint8List.sublistView(bytes, start)));
  return sources;
}

Future<Map<String, Uint8List>> _readAllEntries(ZipStreamReader reader) async {
  final result = <String, Uint8List>{};
  while (true) {
    final entry = await reader.nextEntry();
    if (entry == null) break;
    result[entry.name] = await _readAllEntry(entry);
  }
  expect(await reader.nextEntry(), isNull);
  return result;
}

Future<Uint8List> _writerArchive({
  required bool deflateStream,
  List<int>? extra,
  ZipEncryptionOptions? encryption,
  List<ZipEncryptionOptions?>? perEntryEncryption,
}) async {
  final sink = _CollectingSink();
  final writer = ZipWriter(sink);
  await writer.addBytes(
    'known.txt',
    utf8.encode('known-content-${'x' * 120}'),
    compression: ZipCompression.deflate,
    extra: extra,
    encryption: perEntryEncryption != null ? perEntryEncryption[0] : encryption,
  );
  final streamData = Uint8List.fromList(
    List<int>.generate(900, (i) => (i * 29 + i ~/ 7) & 0xFF),
  );
  if (deflateStream) {
    await writer.addSource(
      'stream.bin',
      _ChunkedSource(streamData),
      compression: ZipCompression.deflate,
      encryption: perEntryEncryption != null
          ? perEntryEncryption[1]
          : encryption,
    );
  } else {
    await writer.addBytes(
      'stream.bin',
      streamData,
      compression: ZipCompression.store,
      encryption: perEntryEncryption != null
          ? perEntryEncryption[1]
          : encryption,
    );
  }
  await writer.addBytes('last.txt', utf8.encode('tail'));
  await writer.close();
  return sink.bytes();
}

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.bytes);
  final Uint8List bytes;
  static const int _chunkSize = 37;
  int _offset = 0;
  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_offset >= bytes.length) return -1;
    var n = byteCount < _chunkSize ? byteCount : _chunkSize;
    if (n > bytes.length - _offset) n = bytes.length - _offset;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + n));
    _offset += n;
    return n;
  }

  @override
  Future<void> close() async {}
}

void main() {
  test('fromParts rejects an empty parts list synchronously', () {
    expect(
      () => ZipStreamReader.fromParts(const <AsyncSource>[]),
      throwsArgumentError,
    );
  });

  test('fromParts defensively copies the parts list', () async {
    final archive = await _writerArchive(deflateStream: true);
    final list = <AsyncSource>[_PartSource(archive)];
    final reader = ZipStreamReader.fromParts(list, closeInput: false);
    list.clear();
    final entries = await _readAllEntries(reader);
    expect(entries.length, 3);
    await reader.close();
  });

  test(
    'fromParts reads an archive split at every single byte offset',
    () async {
      final extra = <int>[0x11, 0x22, 0x03, 0x00, 0xAA, 0xBB, 0xCC];
      final archive = await _writerArchive(deflateStream: false, extra: extra);
      for (var cut = 1; cut < archive.length; cut++) {
        final reader = ZipStreamReader.fromParts(
          _sourcesFor(archive, <int>[cut]),
        );
        try {
          final entries = await _readAllEntries(reader);
          expect(entries.keys, <String>['known.txt', 'stream.bin', 'last.txt']);
          expect(entries['last.txt'], utf8.encode('tail'));
        } finally {
          await reader.close();
        }
      }
    },
  );

  test(
    'fromParts handles deflate descriptor streams split at key offsets',
    () async {
      final archive = await _writerArchive(deflateStream: true);
      final streamDataOffset = _localDataOffsetOfSecond(archive);
      final cuts = <int>[
        2, 15, 30, // header/signature splits
        streamDataOffset - 2, streamDataOffset + 50,
        streamDataOffset + 500,
      ].where((c) => c > 0 && c < archive.length).toList();
      // Multiple random multi-part splits:
      for (var start = 0; start < cuts.length; start++) {
        final selected = cuts.sublist(start).toList()..sort();
        final reader = ZipStreamReader.fromParts(
          _sourcesFor(archive, selected),
        );
        try {
          final entries = await _readAllEntries(reader);
          expect(entries['stream.bin']!.length, 900);
        } finally {
          await reader.close();
        }
      }

      // Unsigned descriptor archive cut at every byte around descriptor area.
      final signedDesc = await _writerArchive(deflateStream: true);
      final descSig = await _findDescSigNearEnd(signedDesc);
      final unsigned = _withoutBytes(signedDesc, descSig, 4);
      final unsignedReader = ZipStreamReader.fromParts(
        _sourcesFor(unsigned, <int>[
          descSig - 5,
          descSig - 4,
          descSig - 1,
          descSig,
        ]),
      );
      try {
        final entries = await _readAllEntries(unsignedReader);
        expect(entries['stream.bin']!.length, 900);
      } finally {
        await unsignedReader.close();
      }
    },
  );

  test(
    'fromParts does not strip a descriptor signature at a later part start',
    () async {
      final archive = await _writerArchive(deflateStream: true);
      final descSig = await _findDescSigNearEnd(archive);
      // Cut exactly before the descriptor's 0x08074B50 signature, so part k+1
      // begins with 50 4B 07 08. Only a global-start stripper would eat it.
      final reader = ZipStreamReader.fromParts(
        _sourcesFor(archive, <int>[descSig - 10, descSig, descSig + 3]),
      );
      try {
        final entries = await _readAllEntries(reader);
        expect(entries['stream.bin']!.length, 900);
        expect(entries['last.txt'], utf8.encode('tail'));
      } finally {
        await reader.close();
      }
    },
  );

  test('fromParts skips only a leading spanning marker', () async {
    final archive = await _writerArchive(deflateStream: true);
    const marker = <int>[0x50, 0x4B, 0x07, 0x08];

    // Marker split across four tiny parts with an empty part interleaved.
    final reader = ZipStreamReader.fromParts(<AsyncSource>[
      _PartSource(Uint8List.fromList(<int>[0x50])),
      _PartSource(Uint8List(0)),
      _PartSource(Uint8List.fromList(<int>[0x4B, 0x07])),
      _PartSource(Uint8List.fromList(<int>[0x08] + archive)),
    ]);
    try {
      expect((await _readAllEntries(reader)).length, 3);
    } finally {
      await reader.close();
    }

    // Single-part input with marker via fromParts succeeds, while the
    // single-source constructor keeps rejecting it.
    final withMarker = Uint8List.fromList(<int>[...marker, ...archive]);
    final singleViaParts = ZipStreamReader.fromParts(<AsyncSource>[
      _PartSource(withMarker),
    ]);
    try {
      expect((await _readAllEntries(singleViaParts)).length, 3);
    } finally {
      await singleViaParts.close();
    }
    final plainSingle = ZipStreamReader(_PartSource(withMarker));
    await expectLater(plainSingle.nextEntry(), throwsA(isA<ZipException>()));
    await plainSingle.close();
  });

  test('fromParts handles marker-only and all-empty streams as EOF', () async {
    final markerOnly = ZipStreamReader.fromParts(<AsyncSource>[
      _PartSource(Uint8List.fromList(<int>[0x50])),
      _PartSource(Uint8List.fromList(<int>[0x4B, 0x07, 0x08])),
    ]);
    try {
      expect(await markerOnly.nextEntry(), isNull);
    } finally {
      await markerOnly.close();
    }

    final emptyParts = <_PartSource>[
      _PartSource(Uint8List(0)),
      _PartSource(Uint8List(0)),
    ];
    final emptyReader = ZipStreamReader.fromParts(emptyParts);
    expect(await emptyReader.nextEntry(), isNull);
    expect(await emptyReader.nextEntry(), isNull);
    await emptyReader.close();
    expect(emptyParts.map((p) => p.closeCount), <int>[1, 1]);
  });

  test(
    'fromParts skips empty parts without premature EOF or truncation',
    () async {
      final archive = await _writerArchive(deflateStream: true);
      final sources = <_PartSource>[
        _PartSource(Uint8List(0)),
        _PartSource(Uint8List.sublistView(archive, 0, 10)),
        _PartSource(Uint8List(0)),
        _PartSource(Uint8List.sublistView(archive, 10, archive.length - 1)),
        _PartSource(Uint8List.sublistView(archive, archive.length - 1)),
        _PartSource(Uint8List(0)),
      ];
      final reader = ZipStreamReader.fromParts(sources, closeInput: false);
      expect((await _readAllEntries(reader)).length, 3);
      // Reaching end and exhausting parts does not close them on its own.
      expect(sources.map((s) => s.closeCount), everyElement(0));
      await reader.close();
      expect(sources.map((s) => s.closeCount), everyElement(0));
    },
  );

  test('fromParts throws StateError when a part returns zero bytes', () async {
    final archive = await _writerArchive(deflateStream: false);
    final zeroPart = _PartSource(archive)..returnZero = true;
    final other = _PartSource(archive);
    final reader = ZipStreamReader.fromParts(<AsyncSource>[zeroPart, other]);
    await expectLater(
      reader.nextEntry(),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'msg',
          'Source returned 0 bytes',
        ),
      ),
    );
    await reader.close();
    expect(zeroPart.closeCount, 1);
    expect(other.closeCount, 1);
  });

  test('fromParts rejects sources that misreport written byte count', () async {
    final archive = await _writerArchive(deflateStream: false);

    final prefixBad = _PartSource(archive)..mismatchAfterOffset = 0;
    final r1 = ZipStreamReader.fromParts(<AsyncSource>[prefixBad]);
    await expectLater(
      r1.nextEntry(),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'msg',
          'Source returned invalid byte count',
        ),
      ),
    );
    await r1.close();

    final bodyBad = _PartSource(archive, chunkSize: 3)
      ..mismatchAfterOffset = 10;
    final r2 = ZipStreamReader.fromParts(<AsyncSource>[bodyBad]);
    await expectLater(
      r2.nextEntry(),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'msg',
          'Source returned invalid byte count',
        ),
      ),
    );
    await r2.close();
  });

  test(
    'fromParts propagates read errors without closing parts until close',
    () async {
      final archive = await _writerArchive(deflateStream: false);
      final failError = StateError('custom part failure');
      // Part 1 fails after delivering 20 bytes, mid-local-header.
      final sources = _sourcesFor(archive, <int>[10]);
      sources[1]
        ..failAfterOffset = 5
        ..failError = failError;
      final reader = ZipStreamReader.fromParts(sources);
      await expectLater(reader.nextEntry(), throwsA(same(failError)));
      expect(sources.map((s) => s.closeCount), everyElement(0));
      await expectLater(reader.nextEntry(), throwsStateError);
      await reader.close();
      expect(sources.map((s) => s.closeCount), everyElement(1));
    },
  );

  test(
    'fromParts closeInput true closes all parts once and aggregates errors',
    () async {
      final e1 = StateError('close 1');
      final e2 = StateError('close 2');
      final p0 = _PartSource(Uint8List.fromList(<int>[0x50, 0x4B]))
        ..closeError = e1;
      final p1 = _PartSource(Uint8List(0))..closeError = e2;
      final p2 = _PartSource(Uint8List.fromList(<int>[0x07, 0x08]));
      final reader = ZipStreamReader.fromParts(<AsyncSource>[p0, p1, p2]);
      await expectLater(reader.close(), throwsA(same(e1)));
      expect(<_PartSource>[p0, p1, p2].map((p) => p.closeCount), <int>[
        1,
        1,
        1,
      ]);
      await expectLater(reader.close(), throwsA(same(e1)));
      expect(<_PartSource>[p0, p1, p2].map((p) => p.closeCount), <int>[
        1,
        1,
        1,
      ]);
    },
  );

  test(
    'fromParts stops at central directory without closing until close()',
    () async {
      final archive = await _writerArchive(deflateStream: false);
      final central = _findSig(archive, 0x02014B50);
      expect(central, greaterThan(0));
      // Split central directory signature itself across two parts.
      final sources = _sourcesFor(archive, <int>[central + 2]);
      final reader = ZipStreamReader.fromParts(sources);
      expect((await _readAllEntries(reader)).length, 3);
      expect(sources.map((s) => s.closeCount), everyElement(0));
      await reader.close();
      expect(sources.map((s) => s.closeCount), everyElement(1));
    },
  );

  test('fromParts decrypts encrypted entries split across parts', () async {
    final archive = await _writerArchive(
      deflateStream: true,
      perEntryEncryption: const <ZipEncryptionOptions?>[
        ZipEncryptionOptions(
          password: 'pw123',
          encryption: ZipEncryption.winZipAes256,
        ),
        ZipEncryptionOptions(
          password: 'pw123',
          encryption: ZipEncryption.zipCrypto,
        ),
      ],
    );
    // Remove central dir to test pure sequential EOF termination too.
    final central = _findSig(archive, 0x02014B50);
    final prefix = Uint8List.sublistView(archive, 0, central);

    final sources = <_PartSource>[
      _PartSource(Uint8List.sublistView(prefix, 0, 17), chunkSize: 5),
      _PartSource(Uint8List.sublistView(prefix, 17, 130), chunkSize: 11),
      _PartSource(Uint8List.sublistView(prefix, 130, 400), chunkSize: 23),
      _PartSource(Uint8List.sublistView(prefix, 400)),
    ];
    final reader = ZipStreamReader.fromParts(
      sources,
      password: 'pw123',
      closeInput: false,
    );
    try {
      final entries = await _readAllEntries(reader);
      expect(entries['known.txt'], utf8.encode('known-content-${'x' * 120}'));
      expect(entries['stream.bin']!.length, 900);
      expect(entries['last.txt'], utf8.encode('tail'));
      expect(sources.map((s) => s.closeCount), everyElement(0));
    } finally {
      await reader.close();
    }
    expect(sources.map((s) => s.closeCount), everyElement(0));

    final wrongReader = ZipStreamReader.fromParts(<AsyncSource>[
      _PartSource(archive, chunkSize: 7),
    ], password: 'wrong-password');
    await expectLater(
      _readAllEntries(wrongReader),
      throwsA(isA<ZipException>()),
    );
    await wrongReader.close();
  });
}

int _localDataOffsetOfSecond(Uint8List archive) {
  final secondLh = _findSig(archive, 0x04034B50, from: 1);
  final nameLen = archive[secondLh + 26] + archive[secondLh + 27] * 256;
  final extraLen = archive[secondLh + 28] + archive[secondLh + 29] * 256;
  return secondLh + 30 + nameLen + extraLen;
}

Future<int> _findDescSigNearEnd(Uint8List archive) async {
  final reader = await ZipReader.openBytes(archive);
  final second = (await reader.readEntries())[1];
  final dataStart = _localDataOffsetOfSecond(archive);
  return dataStart + second.compressedSize;
}
