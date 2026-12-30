import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:anzip/src/crc32.dart';
import 'package:test/test.dart';

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.bytes, {this.chunkSize = 4096});

  final Uint8List bytes;
  final int chunkSize;
  int _offset = 0;
  bool closed = false;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (closed) throw StateError('closed');
    if (_offset >= bytes.length) return -1;
    var count = byteCount < chunkSize ? byteCount : chunkSize;
    final remaining = bytes.length - _offset;
    if (count > remaining) count = remaining;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

final class _PausingSource implements AsyncSource {
  _PausingSource(this.bytes, {this.maxChunk = 4});

  final Uint8List bytes;
  final int maxChunk;
  int _offset = 0;
  bool closed = false;
  final Completer<void> _pause = Completer<void>();

  void unpause() {
    if (!_pause.isCompleted) _pause.complete();
  }

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (closed) throw StateError('closed');
    if (_offset >= bytes.length) {
      await _pause.future;
      if (closed) throw StateError('closed');
      return -1;
    }
    var count = byteCount < maxChunk ? byteCount : maxChunk;
    final remaining = bytes.length - _offset;
    if (count > remaining) count = remaining;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {
    closed = true;
    unpause();
  }
}

final class _MemSink implements AsyncSink {
  final BytesBuilder _b = BytesBuilder(copy: false);

  @override
  Future<void> write(Buffer source, int byteCount) async {
    _b.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}

  Uint8List bytes() => _b.toBytes();
}

int _u16(List<int> b, int o) => b[o] | (b[o + 1] << 8);

int _u32(List<int> b, int o) =>
    b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);

void _putU16(List<int> b, int o, int v) {
  b[o] = v & 0xFF;
  b[o + 1] = (v >>> 8) & 0xFF;
}

void _putU32(List<int> b, int o, int v) {
  _putU16(b, o, v & 0xFFFF);
  _putU16(b, o + 2, (v >>> 16) & 0xFFFF);
}

List<int> _u32Bytes(int v) => <int>[
  v & 0xFF,
  (v >>> 8) & 0xFF,
  (v >>> 16) & 0xFF,
  (v >>> 24) & 0xFF,
];

Future<Uint8List> _readAll(ZipStreamEntry entry, {int byteCount = 997}) async {
  final out = Buffer();
  while (true) {
    final n = await entry.read(out, byteCount);
    if (n == -1) break;
  }
  return out.readByteArray();
}

Future<Uint8List> _writerStoreArchive(
  List<int> data, {
  bool zip64 = false,
  ZipEncryptionOptions? encryption,
  String name = 'entry.bin',
  String tailName = 'tail.txt',
}) async {
  final sink = _MemSink();
  final writer = ZipWriter(sink, zip64: zip64);
  await writer.addSource(
    name,
    _ChunkedSource(Uint8List.fromList(data), chunkSize: 257),
    compression: ZipCompression.store,
    encryption: encryption,
  );
  await writer.addBytes(tailName, utf8.encode('after-$name'));
  await writer.close();
  return sink.bytes();
}

Future<int> _firstDescriptorOffset(Uint8List archive) async {
  final reader = await ZipReader.openBytes(archive);
  try {
    final entry = (await reader.readEntries()).first;
    final lh = entry.localHeaderOffset;
    final dataStart = lh + 30 + _u16(archive, lh + 26) + _u16(archive, lh + 28);
    final offset = dataStart + entry.compressedSize;
    expect(_u32(archive, offset), 0x08074B50, reason: 'writer signed desc');
    return offset;
  } finally {
    await reader.close();
  }
}

Uint8List _removeBytes(Uint8List bytes, int offset, int count) {
  final out = Uint8List(bytes.length - count);
  out.setRange(0, offset, bytes);
  out.setRange(offset, out.length, bytes.sublist(offset + count));
  return out;
}

Future<Uint8List> _withoutDescriptorSignature(Uint8List archive) async {
  final offset = await _firstDescriptorOffset(archive);
  return _removeBytes(archive, offset, 4);
}

/// Converts a ZipWriter AE-2 Store descriptor archive into an AE-1 archive by
/// setting local AES version to 1 and descriptor CRC to the plaintext CRC
/// (encryption, salt/verifier, HMAC tag and sizes are unchanged).
Future<Uint8List> _asAes1(
  Uint8List archive, {
  required Uint8List plainData,
  required bool signedDescriptor,
}) async {
  final descOffset = await _firstDescriptorOffset(archive);
  var copy = Uint8List.fromList(archive);
  final lh = 0; // writer emits local headers sequentially from offset 0.
  final nameLen = _u16(copy, lh + 26);
  final extraLen = _u16(copy, lh + 28);
  var extraOffset = lh + 30 + nameLen;
  final extraEnd = extraOffset + extraLen;
  var found = false;
  while (extraOffset + 4 <= extraEnd) {
    final id = _u16(copy, extraOffset);
    final size = _u16(copy, extraOffset + 2);
    if (id == 0x9901) {
      _putU16(copy, extraOffset + 4, 1); // AES version AE-1
      found = true;
      break;
    }
    extraOffset += 4 + size;
  }
  expect(found, isTrue, reason: 'AES extra present');
  expect(nameLen, greaterThan(0));
  if (!signedDescriptor) {
    copy = _removeBytes(copy, descOffset, 4);
  }
  final crcOffset = signedDescriptor ? descOffset + 4 : descOffset;
  _putU32(copy, crcOffset, Crc32.compute(plainData));
  return copy;
}

Uint8List _rawUnsigned32Archive(List<int> data) {
  final name = utf8.encode('u.bin');
  final b = BytesBuilder(copy: false);
  void u16(int v) {
    b.addByte(v & 0xFF);
    b.addByte((v >>> 8) & 0xFF);
  }

  b.add(const <int>[0x50, 0x4B, 0x03, 0x04]);
  u16(20); // version
  u16(0x0008); // flags: data descriptor
  u16(0); // method: store
  u16(0); // mod time
  u16(0); // mod date
  b.add(_u32Bytes(0)); // local crc
  b.add(_u32Bytes(0)); // local csize
  b.add(_u32Bytes(0)); // local usize
  u16(name.length);
  u16(0);
  b.add(name);
  b.add(data);
  b.add(_u32Bytes(Crc32.compute(data)));
  final size = data.length;
  b.add(_u32Bytes(size));
  b.add(_u32Bytes(size));
  return b.toBytes();
}

List<int> _patternData(int length) =>
    List<int>.generate(length, (i) => (i * 73 + (i >> 4)) & 0xFF);

Future<void> _expectStreamFailure(
  Uint8List bytes, {
  String? password,
  int chunkSize = 7,
}) async {
  final r = ZipStreamReader(
    _ChunkedSource(bytes, chunkSize: chunkSize),
    password: password,
  );
  try {
    await expectLater(() async {
      while (true) {
        final e = await r.nextEntry();
        if (e == null) break;
        await _readAll(e);
      }
    }(), throwsA(isA<ZipException>()));
  } finally {
    await r.close();
  }
}

void main() {
  test(
    'unsigned plain Store descriptors roundtrip in 32-bit and ZIP64',
    () async {
      final lengths = <int>[0, 1, 19, 300, 40000];
      for (final zip64 in <bool>[false, true]) {
        for (final length in lengths) {
          if (zip64 && length == 40000) continue; // covered for 32-bit above
          final data = List<int>.from(_patternData(length));
          if (length > 0) {
            // Embed fake signatures and 0xFF runs to exercise filtering.
            data.insertAll(0, const <int>[0x50, 0x4B, 0x07, 0x08, 1, 2, 3, 4]);
            data.insertAll(0, List<int>.filled(32, 0xFF));
          }
          final signed = await _writerStoreArchive(
            data,
            zip64: zip64,
            name: 'u$length.bin',
          );
          final unsigned = await _withoutDescriptorSignature(signed);
          for (final chunkSize in <int>[1, 3, 17, 16384]) {
            final r = ZipStreamReader(
              _ChunkedSource(unsigned, chunkSize: chunkSize),
            );
            try {
              final e = await r.nextEntry();
              expect(e, isNotNull);
              expect(e!.hasDataDescriptor, isTrue);
              expect(e.compression, ZipCompression.store);
              expect(e.isEncrypted, isFalse);
              expect(
                await _readAll(e),
                data,
                reason: 'z$zip64 len$length c$chunkSize',
              );
              expect(e.crc32, Crc32.compute(data));
              expect(e.uncompressedSize, data.length);
              expect(e.compressedSize, data.length);
              final tail = await r.nextEntry();
              expect(tail, isNotNull);
              expect(await _readAll(tail!), utf8.encode('after-u$length.bin'));
              expect(await r.nextEntry(), isNull);
            } finally {
              await r.close();
            }
          }
        }
      }

      // Raw 32-bit unsigned descriptor with no trailing archive at all.
      final rawData = utf8.encode('bare unsigned entry');
      final raw = _rawUnsigned32Archive(rawData);
      final rr = ZipStreamReader(_ChunkedSource(raw, chunkSize: 2));
      try {
        expect(await _readAll((await rr.nextEntry())!), rawData);
        expect(await rr.nextEntry(), isNull);
      } finally {
        await rr.close();
      }
    },
  );

  test('unsigned CRC signature collision without signed match throws', () async {
    final data = _patternData(24);
    final size = data.length;
    final raw = _rawUnsigned32Archive(data);
    final descOffset = raw.length - 12; // unsigned descriptor is last 12 bytes
    // Words: [sig] [S] [S] [trailing != S]. Signed layout reads csize=S and
    // usize=trailing (mismatch), whereas unsigned layout reads S and S (match).
    final rebuilt = Uint8List.fromList(
      raw.sublist(0, descOffset) +
          _u32Bytes(0x08074B50) +
          _u32Bytes(size) +
          _u32Bytes(size) +
          _u32Bytes(0x11223344),
    );
    final throwsCollision = throwsA(
      isA<ZipException>().having(
        (e) => e.message,
        'message',
        contains('collides'),
      ),
    );

    final r1 = ZipStreamReader(_ChunkedSource(rebuilt, chunkSize: 5));
    try {
      await expectLater(_readAll((await r1.nextEntry())!), throwsCollision);
    } finally {
      await r1.close();
    }

    final r2 = ZipStreamReader(_ChunkedSource(rebuilt, chunkSize: 5));
    try {
      expect(await r2.nextEntry(), isNotNull);
      await expectLater(r2.nextEntry(), throwsCollision);
    } finally {
      await r2.close();
    }
  });

  test('signed layout takes priority when both size layouts match', () async {
    final data = _patternData(24);
    final size = data.length;
    final raw = _rawUnsigned32Archive(data);
    final descOffset = raw.length - 12;
    // Both signed size fields (words 2 and 3) equal S and unsigned size fields
    // (words 1 and 2) equal S. Signed interpretation is selected.
    final bothMatch = Uint8List.fromList(
      raw.sublist(0, descOffset) +
          _u32Bytes(0x08074B50) +
          _u32Bytes(size) +
          _u32Bytes(size) +
          _u32Bytes(size),
    );

    // Skip does not check CRC, so it consumes the 16-byte signed interpretation
    // and reaches the clean EOF after those 16 bytes.
    final rSkip = ZipStreamReader(_ChunkedSource(bothMatch, chunkSize: 4));
    try {
      expect(await rSkip.nextEntry(), isNotNull);
      expect(await rSkip.nextEntry(), isNull);
    } finally {
      await rSkip.close();
    }

    // Read checks CRC: signed crc field is S, not the plaintext CRC.
    final rRead = ZipStreamReader(_ChunkedSource(bothMatch, chunkSize: 4));
    try {
      await expectLater(
        _readAll((await rRead.nextEntry())!),
        throwsA(isA<ZipException>()),
      );
    } finally {
      await rRead.close();
    }

    // The empty variant ([sig, 0, 0, 0]) is byte-identical to a valid signed
    // empty Store descriptor and must remain readable.
    final emptySigned = Uint8List.fromList(
      _rawUnsigned32Archive(const <int>[]).sublist(0, 30 + 5) +
          _u32Bytes(0x08074B50) +
          _u32Bytes(0) +
          _u32Bytes(0) +
          _u32Bytes(0),
    );
    final rEmpty = ZipStreamReader(_ChunkedSource(emptySigned, chunkSize: 3));
    try {
      final e = (await rEmpty.nextEntry())!;
      expect(await _readAll(e), isEmpty);
      expect(e.crc32, 0);
      expect(await rEmpty.nextEntry(), isNull);
    } finally {
      await rEmpty.close();
    }
  });

  test(
    'complete buffered descriptors resolve without extra byte or EOF',
    () async {
      final emptyPlain = await _writerStoreArchive(
        const <int>[],
        name: 's.bin',
      );
      final smallPlain = await _writerStoreArchive(<int>[7, 9], name: 's.bin');
      final emptyZipCrypto = await _writerStoreArchive(
        const <int>[],
        encryption: const ZipEncryptionOptions(
          password: 'pw',
          encryption: ZipEncryption.zipCrypto,
        ),
        name: 's.bin',
      );
      final smallAes = await _writerStoreArchive(
        <int>[7, 9],
        encryption: const ZipEncryptionOptions(password: 'pw'),
        name: 's.bin',
      );

      final cases =
          <({Uint8List bytes, String? password, List<int> expected})>[];
      final off0 = await _firstDescriptorOffset(emptyPlain);
      cases.add((
        bytes: emptyPlain.sublist(0, off0 + 16),
        password: null,
        expected: const <int>[],
      ));
      final off1 = await _firstDescriptorOffset(smallPlain);
      final unsignedSmall = await _withoutDescriptorSignature(smallPlain);
      cases.add((
        bytes: unsignedSmall.sublist(0, off1 + 12),
        password: null,
        expected: <int>[7, 9],
      ));
      final off2 = await _firstDescriptorOffset(emptyZipCrypto);
      final unsignedEmptyZc = await _withoutDescriptorSignature(emptyZipCrypto);
      cases.add((
        bytes: unsignedEmptyZc.sublist(0, off2 + 12),
        password: 'pw',
        expected: const <int>[],
      ));
      final off3 = await _firstDescriptorOffset(smallAes);
      final unsignedSmallAes = await _withoutDescriptorSignature(smallAes);
      cases.add((
        bytes: unsignedSmallAes.sublist(0, off3 + 12),
        password: 'pw',
        expected: <int>[7, 9],
      ));

      for (final c in cases) {
        final source = _PausingSource(c.bytes, maxChunk: 4);
        final r = ZipStreamReader(source, password: c.password);
        Uint8List? resultData;
        final readFuture = () async {
          final e = await r.nextEntry();
          resultData = await _readAll(e!);
        }();
        final outcome = await Future.any<String>(<Future<String>>[
          readFuture.then((_) => 'done'),
          Future<void>.delayed(
            const Duration(seconds: 1),
          ).then((_) => 'paused'),
        ]);
        source.unpause();
        try {
          await readFuture;
        } catch (_) {
          // Ignore errors surfaced only after unpausing in cleanup.
        }
        try {
          await r.close();
        } catch (_) {}
        expect(outcome, 'done');
        expect(resultData, c.expected);
        expect(source.closed, isTrue);
      }
    },
  );

  test(
    'unsigned plain skip ignores CRC errors and handles partial read',
    () async {
      final data = _patternData(5000);
      final unsigned = await _withoutDescriptorSignature(
        await _writerStoreArchive(data, name: 'first'),
      );
      // Corrupt one payload byte: read fails CRC, skip must still find next entry.
      final dataOffset = 30 + 'first'.length;
      final corrupt = Uint8List.fromList(unsigned);
      corrupt[dataOffset + 20] ^= 0x5A;

      final r = ZipStreamReader(_ChunkedSource(unsigned, chunkSize: 13));
      try {
        final e1 = await r.nextEntry();
        expect(e1!.name, 'first');
        final partial = Buffer();
        await e1.read(partial, 123);
        final e2 = await r.nextEntry();
        expect(e2!.name, 'tail.txt');
        expect(await _readAll(e2), utf8.encode('after-first'));
        expect(await r.nextEntry(), isNull);
      } finally {
        await r.close();
      }

      // Reading the corrupted unsigned entry (rather than skipping) fails CRC.
      await _expectStreamFailure(corrupt, chunkSize: 13);

      final rSkip = ZipStreamReader(_ChunkedSource(corrupt, chunkSize: 19));
      try {
        expect(await rSkip.nextEntry(), isNotNull);
        final tail = await rSkip
            .nextEntry(); // skips corrupted entry without CRC
        expect(tail!.name, 'tail.txt');
        expect(await _readAll(tail), utf8.encode('after-first'));
      } finally {
        await rSkip.close();
      }

      // Truncated unsigned descriptor fails on skip.
      final descOffset = await _firstDescriptorOffset(
        await _writerStoreArchive(data, name: 'first'),
      );
      final unsignedOffsetArchive = await _withoutDescriptorSignature(
        await _writerStoreArchive(data, name: 'first'),
      );
      final unsignedDescStart = descOffset;
      expect(unsignedOffsetArchive.length, greaterThan(unsignedDescStart + 12));
      // Cut inside the 12-byte unsigned descriptor by taking stream prefix and
      // removing bytes after descOffset + 5.
      final cut = unsignedOffsetArchive.sublist(0, unsignedDescStart + 5);
      final rTruncRead = ZipStreamReader(_ChunkedSource(cut, chunkSize: 4));
      try {
        await expectLater(
          _readAll((await rTruncRead.nextEntry())!),
          throwsA(isA<ZipException>()),
        );
      } finally {
        await rTruncRead.close();
      }
      final rTruncSkip = ZipStreamReader(_ChunkedSource(cut, chunkSize: 4));
      try {
        expect(await rTruncSkip.nextEntry(), isNotNull);
        await expectLater(rTruncSkip.nextEntry(), throwsA(isA<ZipException>()));
      } finally {
        await rTruncSkip.close();
      }
    },
  );

  test(
    'encrypted Store descriptors roundtrip ZipCrypto and AES signed/unsigned',
    () async {
      const password = 'enc-store-pw';
      const encryptions = <ZipEncryptionOptions>[
        ZipEncryptionOptions(
          password: password,
          encryption: ZipEncryption.zipCrypto,
        ),
        ZipEncryptionOptions(
          password: password,
          encryption: ZipEncryption.winZipAes128,
        ),
        ZipEncryptionOptions(
          password: password,
          encryption: ZipEncryption.winZipAes192,
        ),
        ZipEncryptionOptions(
          password: password,
          encryption: ZipEncryption.winZipAes256,
        ),
      ];
      for (final enc in encryptions) {
        for (final signed in <bool>[true, false]) {
          for (final length in <int>[0, 1, 55, 5000]) {
            final data = _patternData(length);
            var archive = await _writerStoreArchive(
              data,
              encryption: enc,
              name: 'enc.bin',
            );
            if (!signed) archive = await _withoutDescriptorSignature(archive);
            for (final chunkSize in <int>[1, 7, 64, 16384]) {
              final r = ZipStreamReader(
                _ChunkedSource(archive, chunkSize: chunkSize),
                password: password,
              );
              try {
                final e = await r.nextEntry();
                expect(
                  e,
                  isNotNull,
                  reason: '${enc.encryption} s$signed l$length',
                );
                expect(e!.isEncrypted, isTrue);
                expect(e.compression, ZipCompression.store);
                expect(e.hasDataDescriptor, isTrue);
                expect(
                  await _readAll(e),
                  data,
                  reason: '${enc.encryption} s$signed l$length c$chunkSize',
                );
                expect(e.uncompressedSize, data.length);
                expect(e.compressedSize, isNotNull);
                if (enc.encryption == ZipEncryption.zipCrypto) {
                  expect(e.crc32, Crc32.compute(data));
                } else {
                  expect(e.crc32, 0); // AE-2 writes zero CRC field.
                }
                final tail = await r.nextEntry();
                expect(tail, isNotNull);
                expect(await _readAll(tail!), utf8.encode('after-enc.bin'));
                expect(await r.nextEntry(), isNull);
              } finally {
                await r.close();
              }
            }
          }
        }
      }

      // ZIP64 encrypted Store descriptors (signed and unsigned).
      for (final enc in encryptions.sublist(0, 2)) {
        final data = _patternData(1200);
        final base = await _writerStoreArchive(
          data,
          zip64: true,
          encryption: enc,
        );
        for (final signed in <bool>[true, false]) {
          final archive = signed
              ? base
              : await _withoutDescriptorSignature(base);
          final r = ZipStreamReader(
            _ChunkedSource(archive, chunkSize: 5),
            password: password,
          );
          try {
            final e = await r.nextEntry();
            expect(e!.isZip64, isTrue);
            expect(await _readAll(e), data);
            expect(
              e.compressedSize,
              data.length +
                  (enc.encryption == ZipEncryption.zipCrypto ? 12 : 20),
            );
            expect(
              await _readAll((await r.nextEntry())!),
              utf8.encode('after-entry.bin'),
            );
          } finally {
            await r.close();
          }
        }
      }
    },
  );

  test(
    'AE-1 encrypted Store descriptors verify CRC and HMAC (signed/unsigned)',
    () async {
      final data = Uint8List.fromList(_patternData(900));
      for (final strength in const <ZipEncryption>[
        ZipEncryption.winZipAes128,
        ZipEncryption.winZipAes192,
        ZipEncryption.winZipAes256,
      ]) {
        final base = await _writerStoreArchive(
          data,
          encryption: ZipEncryptionOptions(
            password: 'ae1-pw',
            encryption: strength,
          ),
          name: 'ae1.bin',
        );
        for (final signed in <bool>[true, false]) {
          final archive = await _asAes1(
            base,
            plainData: data,
            signedDescriptor: signed,
          );
          for (final chunkSize in <int>[1, 11, 4096]) {
            final r = ZipStreamReader(
              _ChunkedSource(archive, chunkSize: chunkSize),
              password: 'ae1-pw',
            );
            try {
              final e = await r.nextEntry();
              expect(e!.compression, ZipCompression.store);
              expect(await _readAll(e), data);
              expect(e.crc32, Crc32.compute(data));
              expect(
                await _readAll((await r.nextEntry())!),
                utf8.encode('after-ae1.bin'),
              );
            } finally {
              await r.close();
            }
          }

          // Tampered descriptor CRC fails AE-1 CRC check.
          final originalDesc = await _firstDescriptorOffset(base);
          final badCrc = Uint8List.fromList(archive);
          // Signed CRC is at originalDesc+4; unsigned removal of the 4-byte
          // signature shifts the CRC field to originalDesc.
          final crcPos = signed ? originalDesc + 4 : originalDesc;
          badCrc[crcPos] ^= 0x40;
          await _expectStreamFailure(badCrc, password: 'ae1-pw', chunkSize: 13);

          // Tampered last byte of the AES tag immediately before the descriptor.
          final badTag = Uint8List.fromList(archive);
          badTag[originalDesc - 1] ^= 0x20;
          await _expectStreamFailure(badTag, password: 'ae1-pw', chunkSize: 17);
        }
      }
    },
  );

  test(
    'encrypted Store descriptor skip ignores bad tag/CRC and supports partial read',
    () async {
      for (final enc in const <ZipEncryption>[
        ZipEncryption.zipCrypto,
        ZipEncryption.winZipAes256,
      ]) {
        for (final signed in <bool>[true, false]) {
          final data = _patternData(6000);
          var archive = await _writerStoreArchive(
            data,
            encryption: ZipEncryptionOptions(password: 'pw', encryption: enc),
            name: 'skip.bin',
          );
          final originalDesc = await _firstDescriptorOffset(archive);
          final cleanArchive = Uint8List.fromList(archive);
          // Flip tag (AES) or last ciphertext byte (ZipCrypto) before descriptor.
          archive[originalDesc - 1] ^= 0x33;
          if (!signed) archive = await _withoutDescriptorSignature(archive);

          // Full skip.
          final rSkip = ZipStreamReader(
            _ChunkedSource(archive, chunkSize: 23),
            password: 'pw',
          );
          try {
            final e1 = await rSkip.nextEntry();
            expect(e1!.name, 'skip.bin');
            final e2 = await rSkip.nextEntry();
            expect(e2!.name, 'tail.txt');
            expect(await _readAll(e2), utf8.encode('after-skip.bin'));
            expect(await rSkip.nextEntry(), isNull);
          } finally {
            await rSkip.close();
          }

          // Partial read then skip on a clean archive.
          final partialArchive = signed
              ? cleanArchive
              : await _withoutDescriptorSignature(cleanArchive);
          final rPartial = ZipStreamReader(
            _ChunkedSource(partialArchive, chunkSize: 17),
            password: 'pw',
          );
          try {
            final e1 = (await rPartial.nextEntry())!;
            final partial = Buffer();
            await e1.read(partial, 333);
            expect(partial.length, 333);
            final tail = await rPartial.nextEntry();
            expect(tail!.name, 'tail.txt');
            expect(await _readAll(tail), utf8.encode('after-skip.bin'));
          } finally {
            await rPartial.close();
          }
        }
      }
    },
  );

  test(
    'encrypted Store descriptors reject wrong password and bad tag on read',
    () async {
      for (final enc in const <ZipEncryption>[
        ZipEncryption.zipCrypto,
        ZipEncryption.winZipAes128,
        ZipEncryption.winZipAes256,
      ]) {
        final archive = await _writerStoreArchive(
          _patternData(700),
          encryption: ZipEncryptionOptions(
            password: 'right-pw',
            encryption: enc,
          ),
        );
        await _expectStreamFailure(
          archive,
          password: 'wrong-pw',
          chunkSize: 19,
        );

        final badTag = Uint8List.fromList(archive);
        final descOffset = await _firstDescriptorOffset(archive);
        if (enc == ZipEncryption.zipCrypto) {
          // Flip a ciphertext byte so ZipCrypto CRC fails.
          badTag[30 + 'entry.bin'.length + 12 + 10] ^= 0x11;
        } else {
          badTag[descOffset - 2] ^= 0x11; // inside 10-byte auth tag
        }
        await _expectStreamFailure(badTag, password: 'right-pw', chunkSize: 23);
      }
    },
  );

  test(
    'partial read before large unsigned and encrypted Store entries skips cleanly',
    () async {
      final data = _patternData(40000);
      final plainUnsigned = await _withoutDescriptorSignature(
        await _writerStoreArchive(data, name: 'big'),
      );
      final zipCryptoUnsigned = await _withoutDescriptorSignature(
        await _writerStoreArchive(
          data,
          encryption: const ZipEncryptionOptions(
            password: 'pw',
            encryption: ZipEncryption.zipCrypto,
          ),
          name: 'big',
        ),
      );
      final aesUnsigned = await _withoutDescriptorSignature(
        await _writerStoreArchive(
          data,
          encryption: const ZipEncryptionOptions(password: 'pw'),
          name: 'big',
        ),
      );
      for (final archive in <Uint8List>[
        plainUnsigned,
        zipCryptoUnsigned,
        aesUnsigned,
      ]) {
        for (final closeFirst in <bool>[false, true]) {
          final r = ZipStreamReader(
            _ChunkedSource(archive, chunkSize: 11),
            password: 'pw',
          );
          try {
            final e1 = (await r.nextEntry())!;
            final partial = Buffer();
            await e1.read(partial, 333);
            expect(partial.length, 333);
            if (closeFirst) await e1.close();
            final tail = await r.nextEntry();
            expect(tail!.name, 'tail.txt');
            expect(await _readAll(tail), utf8.encode('after-big'));
            expect(await r.nextEntry(), isNull);
          } finally {
            await r.close();
          }
        }
      }
    },
  );

  test('fromParts cuts across encrypted Store tags and descriptors', () async {
    for (final signed in <bool>[true, false]) {
      final data = _patternData(700);
      var archive = await _writerStoreArchive(
        data,
        encryption: const ZipEncryptionOptions(password: 'pw'),
        name: 'parts.bin',
      );
      final descOffset = await _firstDescriptorOffset(archive);
      if (!signed) archive = await _withoutDescriptorSignature(archive);
      for (var cut = descOffset - 24; cut <= descOffset + 30; cut += 3) {
        final part1 = _ChunkedSource(archive.sublist(0, cut), chunkSize: 31);
        final part2 = _ChunkedSource(archive.sublist(cut), chunkSize: 29);
        final r = ZipStreamReader.fromParts(<AsyncSource>[
          part1,
          part2,
        ], password: 'pw');
        try {
          final e = (await r.nextEntry())!;
          expect(await _readAll(e), data, reason: 's$signed cut$cut');
          expect(
            await _readAll((await r.nextEntry())!),
            utf8.encode('after-parts.bin'),
          );
        } finally {
          await r.close();
        }
      }
    }
  });
}
