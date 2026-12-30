import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:anzip/src/crc32.dart';
import 'package:test/test.dart';

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.bytes, {this.chunkSize = 7});

  final Uint8List bytes;
  final int chunkSize;
  int _offset = 0;
  bool closed = false;
  int? failAfterBytes;
  int get offset => _offset;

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

final class _ZeroSource implements AsyncSource {
  @override
  Future<int> read(Buffer sink, int byteCount) async => 0;

  @override
  Future<void> close() async {}
}

Future<Uint8List> readAll(ZipStreamEntry entry) async {
  final output = Buffer();
  while (true) {
    final count = await entry.read(output, 997);
    if (count == -1) break;
  }
  return output.readByteArray();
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

int _readUint16(Uint8List bytes, int offset) {
  return bytes[offset] + (bytes[offset + 1] << 8);
}

void _writeUint32(Uint8List bytes, int offset, int value) {
  bytes[offset] = value & 0xFF;
  bytes[offset + 1] = (value >>> 8) & 0xFF;
  bytes[offset + 2] = (value >>> 16) & 0xFF;
  bytes[offset + 3] = (value >>> 24) & 0xFF;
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

Uint8List _streamPrefix(Uint8List archive) {
  final central = _findSignature(archive, 0x02014B50);
  expect(central, greaterThan(0));
  return Uint8List.sublistView(archive, 0, central);
}

int _localDataOffset(Uint8List archive, int localOffset) {
  return localOffset +
      30 +
      _readUint16(archive, localOffset + 26) +
      _readUint16(archive, localOffset + 28);
}

Future<Uint8List> _streamedDescriptorArchive(List<int> data) async {
  final sink = _StreamSink();
  final writer = ZipWriter(sink);
  await writer.addSource(
    'stream.txt',
    _ChunkedSource(Uint8List.fromList(data)),
  );
  await writer.close();
  return _streamPrefix(sink.takeBytes());
}

Uint8List _rawStoredArchive({
  required String name,
  required List<int> data,
  int flags = 0,
  int method = 0,
  int? crc32,
  int? compressedSize,
  int? uncompressedSize,
  int extraLength = 0,
}) {
  final nameBytes = utf8.encode(name);
  final size = data.length;
  final header = BytesBuilder(copy: false);
  void u16(int value) {
    header.addByte(value & 0xFF);
    header.addByte((value >>> 8) & 0xFF);
  }

  void u32(int value) {
    u16(value & 0xFFFF);
    u16((value >>> 16) & 0xFFFF);
  }

  u32(0x04034B50);
  u16(20);
  u16(flags);
  u16(method);
  u16(0);
  u16(0);
  u32(crc32 ?? 0);
  u32(compressedSize ?? size);
  u32(uncompressedSize ?? size);
  u16(nameBytes.length);
  u16(extraLength);
  header.add(nameBytes);
  header.add(Uint8List(extraLength));
  header.add(data);
  return header.takeBytes();
}

void main() {
  test('reads a sequential archive produced by ZipEncoder', () async {
    final archive = ZipEncoder().encodeBytes([
      ZipEntryData.bytes('a.txt', utf8.encode('abc')),
      ZipEntryData.bytes(
        'data.bin',
        Uint8List.fromList(List<int>.generate(5000, (i) => i & 0xFF)),
        compression: ZipCompression.store,
      ),
      ZipEntryData.directory('empty'),
      ZipEntryData.bytes('café/文件.txt', utf8.encode('unicode')),
    ]);

    for (final chunkSize in const [1, 2, 7, 16384]) {
      final source = _ChunkedSource(archive, chunkSize: chunkSize);
      final reader = ZipStreamReader(source);
      final names = <String>[];
      try {
        while (true) {
          final entry = await reader.nextEntry();
          if (entry == null) break;
          names.add(entry.name);
          if (entry.name == 'a.txt') {
            expect(entry.isDirectory, isFalse);
            expect(entry.compression, ZipCompression.deflate);
            expect(entry.hasDataDescriptor, isFalse);
            expect(entry.crc32, isNotNull);
            expect(await readAll(entry), utf8.encode('abc'));
          } else if (entry.name == 'data.bin') {
            expect(entry.compression, ZipCompression.store);
            expect(
              await readAll(entry),
              List<int>.generate(5000, (i) => i & 0xFF),
            );
          } else if (entry.name == 'empty/') {
            expect(entry.isDirectory, isTrue);
            expect(await readAll(entry), isEmpty);
          } else {
            expect(await readAll(entry), utf8.encode('unicode'));
          }
        }
        expect(names, ['a.txt', 'data.bin', 'empty/', 'café/文件.txt']);
        await expectLater(reader.nextEntry(), completion(isNull));
        expect(source.closed, isFalse);
      } finally {
        await reader.close();
      }
      expect(source.closed, isTrue);
    }
  });

  test('reads streamed entries and verifies data descriptors', () async {
    final sink = _StreamSink();
    final writer = ZipWriter(sink);
    final streamed = Uint8List.fromList(
      List<int>.generate(50000, (i) => (i * 13) & 0xFF),
    );
    await writer.addBytes('known.txt', utf8.encode('known bytes'));
    await writer.addSource('streamed.bin', _ChunkedSource(streamed));
    await writer.addDirectory('dir/');
    await writer.close();

    final source = _ChunkedSource(sink.takeBytes(), chunkSize: 31);
    final reader = ZipStreamReader(source);
    try {
      final known = await reader.nextEntry();
      expect(known, isNotNull);
      expect(known!.hasDataDescriptor, isFalse);
      expect(known.crc32, isNotNull);
      expect(await readAll(known), utf8.encode('known bytes'));

      final streamedEntry = await reader.nextEntry();
      expect(streamedEntry, isNotNull);
      expect(streamedEntry!.hasDataDescriptor, isTrue);
      expect(streamedEntry.isZip64, isFalse);
      expect(streamedEntry.crc32, isNull);
      expect(streamedEntry.compressedSize, isNull);
      expect(streamedEntry.uncompressedSize, isNull);
      expect(await readAll(streamedEntry), streamed);
      expect(streamedEntry.crc32, isNotNull);
      expect(streamedEntry.compressedSize, greaterThan(0));
      expect(streamedEntry.uncompressedSize, streamed.length);

      final directory = await reader.nextEntry();
      expect(directory, isNotNull);
      expect(directory!.isDirectory, isTrue);
      expect(await readAll(directory), isEmpty);

      await expectLater(reader.nextEntry(), completion(isNull));
    } finally {
      await reader.close();
    }
  });

  test('reads local ZIP64 fields and 64-bit descriptors', () async {
    final sink = _StreamSink();
    final writer = ZipWriter(sink, zip64: true);
    final data = Uint8List.fromList(
      List<int>.generate(10000, (i) => (i * 7) & 0xFF),
    );
    await writer.addSource('zip64.bin', _ChunkedSource(data));
    await writer.close();

    final reader = ZipStreamReader(_ChunkedSource(sink.takeBytes()));
    try {
      final entry = await reader.nextEntry();
      expect(entry, isNotNull);
      expect(entry!.isZip64, isTrue);
      expect(entry.hasDataDescriptor, isTrue);
      expect(entry.crc32, isNull);
      expect(await readAll(entry), data);
      expect(entry.compressedSize, greaterThan(0));
      expect(entry.uncompressedSize, data.length);
      await expectLater(reader.nextEntry(), completion(isNull));
    } finally {
      await reader.close();
    }
  });

  test('reads data descriptors without the optional signature', () async {
    final sink = _StreamSink();
    final writer = ZipWriter(sink, zip64: true);
    await writer.addSource(
      'unsigned.bin',
      _ChunkedSource(utf8.encode('unsigned descriptor')),
    );
    await writer.close();
    final archive = sink.takeBytes();
    final signature = _findSignature(archive, 0x08074B50);
    expect(signature, greaterThan(0));
    final unsigned = _withoutBytes(archive, signature, 4);

    final reader = ZipStreamReader(_ChunkedSource(unsigned, chunkSize: 3));
    try {
      final entry = await reader.nextEntry();
      expect(entry, isNotNull);
      expect(await readAll(entry!), utf8.encode('unsigned descriptor'));
      expect(entry.compressedSize, greaterThan(0));
      expect(entry.uncompressedSize, utf8.encode('unsigned descriptor').length);
      await expectLater(reader.nextEntry(), completion(isNull));
    } finally {
      await reader.close();
    }
  });

  test('skips entries without verifying CRC or descriptor values', () async {
    final sink = _StreamSink();
    final writer = ZipWriter(sink);
    await writer.addBytes(
      'stored.txt',
      utf8.encode('stored content'),
      compression: ZipCompression.store,
    );
    await writer.addSource(
      'streamed.txt',
      _ChunkedSource(utf8.encode('streamed content')),
    );
    await writer.addBytes('last.txt', utf8.encode('last'));
    await writer.close();
    final archive = Uint8List.fromList(sink.takeBytes());

    // Corrupt the local CRC of the stored entry and the descriptor CRC of the
    // streamed entry. Sequential skipping must ignore both values.
    final storedLocal = _findSignature(archive, 0x04034B50);
    _writeUint32(archive, storedLocal + 14, 0x11223344);
    final descriptor = _findSignature(archive, 0x08074B50);
    _writeUint32(archive, descriptor + 4, 0x55667788);

    final reader = ZipStreamReader(_ChunkedSource(archive));
    try {
      final stored = await reader.nextEntry();
      expect(stored, isNotNull);
      await stored!.close();
      final streamed = await reader.nextEntry();
      expect(streamed, isNotNull);
      await streamed!.close();
      final last = await reader.nextEntry();
      expect(last, isNotNull);
      expect(await readAll(last!), utf8.encode('last'));
      await expectLater(reader.nextEntry(), completion(isNull));
    } finally {
      await reader.close();
    }
  });

  test('supports closeInput false and empty input', () async {
    final source = _ChunkedSource(Uint8List(0));
    final reader = ZipStreamReader(source, closeInput: false);
    await expectLater(reader.nextEntry(), completion(isNull));
    await reader.close();
    expect(source.closed, isFalse);
    await source.close();
    expect(source.closed, isTrue);
    await reader.close();
  });

  test('rejects invalid signatures and truncation', () async {
    final invalid = Uint8List.fromList([1, 2, 3, 4]);
    final reader = ZipStreamReader(_ChunkedSource(invalid));
    await expectLater(reader.nextEntry(), throwsA(isA<ZipException>()));
    await reader.close();

    final truncated = Uint8List.fromList([0x50, 0x4B, 3]);
    final truncatedReader = ZipStreamReader(_ChunkedSource(truncated));
    await expectLater(
      truncatedReader.nextEntry(),
      throwsA(isA<ZipException>()),
    );
    await truncatedReader.close();

    final descriptorSignature = Uint8List.fromList([0x50, 0x4B, 0x07, 0x08]);
    final descriptorReader = ZipStreamReader(
      _ChunkedSource(descriptorSignature),
    );
    await expectLater(
      descriptorReader.nextEntry(),
      throwsA(isA<ZipException>()),
    );
    await descriptorReader.close();

    final eocdOnly = BytesBuilder(copy: false);
    void u16(int value) {
      eocdOnly.addByte(value & 0xFF);
      eocdOnly.addByte((value >>> 8) & 0xFF);
    }

    void u32(int value) {
      u16(value & 0xFFFF);
      u16((value >>> 16) & 0xFFFF);
    }

    u32(0x06054B50);
    u16(0);
    u16(0);
    u16(0);
    u16(0);
    u32(0);
    u32(0);
    u16(0);
    final eocdReader = ZipStreamReader(_ChunkedSource(eocdOnly.takeBytes()));
    await expectLater(eocdReader.nextEntry(), completion(isNull));
    await eocdReader.close();
  });

  test('rejects unsupported and unauthenticated encryption headers', () async {
    final encrypted = _rawStoredArchive(
      name: 'encrypted.txt',
      data: utf8.encode('secret'),
      flags: 0x0001,
      method: 8,
    );
    final encryptedReader = ZipStreamReader(_ChunkedSource(encrypted));
    await expectLater(
      encryptedReader.nextEntry(),
      throwsA(isA<ZipException>()),
    );
    await encryptedReader.close();

    final strong = _rawStoredArchive(
      name: 'strong.txt',
      data: utf8.encode('secret'),
      flags: 0x0040,
    );
    final strongReader = ZipStreamReader(_ChunkedSource(strong));
    await expectLater(strongReader.nextEntry(), throwsA(isA<ZipException>()));
    await strongReader.close();

    final unknown = _rawStoredArchive(
      name: 'unknown.bin',
      data: const <int>[1, 2, 3],
      method: 12,
    );
    final unknownReader = ZipStreamReader(_ChunkedSource(unknown));
    await expectLater(unknownReader.nextEntry(), throwsA(isA<ZipException>()));
    await unknownReader.close();
  });

  test('reads ZipWriter encrypted Store descriptors with password', () async {
    const payload = 'encrypted stored descriptor content';
    for (final encryption in const <ZipEncryption>[
      ZipEncryption.zipCrypto,
      ZipEncryption.winZipAes128,
      ZipEncryption.winZipAes192,
      ZipEncryption.winZipAes256,
    ]) {
      for (final chunkSize in const <int>[1, 7, 16384]) {
        final sink = _StreamSink();
        final writer = ZipWriter(sink);
        await writer.addSource(
          'encrypted-stored.bin',
          _ChunkedSource(utf8.encode(payload)),
          compression: ZipCompression.store,
          encryption: ZipEncryptionOptions(
            password: 'store-pw',
            encryption: encryption,
          ),
        );
        await writer.addBytes('after.txt', utf8.encode('after'));
        await writer.close();
        final reader = ZipStreamReader(
          _ChunkedSource(sink.takeBytes(), chunkSize: chunkSize),
          password: 'store-pw',
        );
        try {
          final entry = await reader.nextEntry();
          expect(entry, isNotNull);
          expect(entry!.name, 'encrypted-stored.bin');
          expect(entry.compression, ZipCompression.store);
          expect(entry.hasDataDescriptor, isTrue);
          expect(entry.isEncrypted, isTrue);
          expect(await readAll(entry), utf8.encode(payload));
          expect(entry.uncompressedSize, payload.length);
          expect(entry.compressedSize, isNotNull);
          final after = await reader.nextEntry();
          expect(after!.name, 'after.txt');
          expect(await readAll(after), utf8.encode('after'));
          expect(await reader.nextEntry(), isNull);
        } finally {
          await reader.close();
        }
      }
    }
  });

  test('verifies CRC and detects size or data errors', () async {
    final archive = _rawStoredArchive(
      name: 'bad-crc.txt',
      data: utf8.encode('stored data'),
      crc32: 0x12345678,
    );
    final reader = ZipStreamReader(_ChunkedSource(archive));
    final entry = await reader.nextEntry();
    expect(entry, isNotNull);
    await expectLater(readAll(entry!), throwsA(isA<ZipException>()));
    await reader.close();

    final truncated = _rawStoredArchive(
      name: 'truncated.txt',
      data: utf8.encode('abc'),
      compressedSize: 10,
      uncompressedSize: 10,
    );
    final truncatedReader = ZipStreamReader(_ChunkedSource(truncated));
    final truncatedEntry = await truncatedReader.nextEntry();
    await expectLater(readAll(truncatedEntry!), throwsA(isA<ZipException>()));
    await truncatedReader.close();

    final descriptorArchive = await _streamedDescriptorArchive(
      utf8.encode('stream data'),
    );
    final descriptorOffset = _findSignature(descriptorArchive, 0x08074B50);
    _writeUint32(descriptorArchive, descriptorOffset + 4, 0x11223344);
    final descriptorReader = ZipStreamReader(_ChunkedSource(descriptorArchive));
    final descriptorEntry = await descriptorReader.nextEntry();
    await expectLater(readAll(descriptorEntry!), throwsA(isA<ZipException>()));
    await descriptorReader.close();
  });

  test('verifies descriptor sizes and known-size deflate boundaries', () async {
    final data = utf8.encode('descriptor size verification');
    final descriptorArchive = await _streamedDescriptorArchive(data);
    final descriptorOffset = _findSignature(descriptorArchive, 0x08074B50);
    _writeUint32(descriptorArchive, descriptorOffset + 8, 12345);
    final compressedReader = ZipStreamReader(_ChunkedSource(descriptorArchive));
    final compressedEntry = await compressedReader.nextEntry();
    await expectLater(readAll(compressedEntry!), throwsA(isA<ZipException>()));
    await compressedReader.close();

    final uncompressedArchive = await _streamedDescriptorArchive(data);
    final uncompressedOffset = _findSignature(uncompressedArchive, 0x08074B50);
    _writeUint32(uncompressedArchive, uncompressedOffset + 12, 12345);
    final uncompressedReader = ZipStreamReader(
      _ChunkedSource(uncompressedArchive),
    );
    final uncompressedEntry = await uncompressedReader.nextEntry();
    await expectLater(
      readAll(uncompressedEntry!),
      throwsA(isA<ZipException>()),
    );
    await uncompressedReader.close();

    final truncatedDescriptor = await _streamedDescriptorArchive(data);
    final truncated = _withoutBytes(
      truncatedDescriptor,
      truncatedDescriptor.length - 4,
      4,
    );
    final truncatedReader = ZipStreamReader(_ChunkedSource(truncated));
    final truncatedEntry = await truncatedReader.nextEntry();
    await expectLater(readAll(truncatedEntry!), throwsA(isA<ZipException>()));
    await truncatedReader.close();

    final archive = ZipEncoder().encodeBytes([
      ZipEntryData.bytes(
        'deflate.txt',
        Uint8List.fromList(List<int>.generate(5000, (i) => i & 0xFF)),
      ),
    ]);
    final reference = await ZipReader.openBytes(archive);
    final entry = (await reference.findEntry('deflate.txt'))!;
    final dataOffset = _localDataOffset(archive, entry.localHeaderOffset);
    final truncatedDeflate = Uint8List.sublistView(archive, 0, dataOffset + 2);
    await reference.close();
    final deflateReader = ZipStreamReader(_ChunkedSource(truncatedDeflate));
    final deflateEntry = await deflateReader.nextEntry();
    await expectLater(readAll(deflateEntry!), throwsA(isA<ZipException>()));
    await deflateReader.close();

    final oversized = Uint8List.fromList(archive);
    final local = _findSignature(oversized, 0x04034B50);
    _writeUint32(oversized, local + 18, 10);
    final oversizedReader = ZipStreamReader(_ChunkedSource(oversized));
    final oversizedEntry = await oversizedReader.nextEntry();
    await expectLater(readAll(oversizedEntry!), throwsA(isA<ZipException>()));
    await oversizedReader.close();
  });

  test('skips partially read known-size and descriptor entries', () async {
    final sink = _StreamSink();
    final writer = ZipWriter(sink);
    await writer.addBytes(
      'stored.txt',
      utf8.encode('stored data'),
      compression: ZipCompression.store,
    );
    await writer.addSource(
      'streamed.txt',
      _ChunkedSource(utf8.encode('streamed data')),
    );
    await writer.addBytes(
      'last.txt',
      utf8.encode('last'),
      compression: ZipCompression.store,
    );
    await writer.close();
    final archive = Uint8List.fromList(sink.takeBytes());
    final reader = ZipStreamReader(_ChunkedSource(archive));

    final stored = await reader.nextEntry();
    expect(stored, isNotNull);
    final storedBuffer = Buffer();
    expect(await stored!.read(storedBuffer, 3), 3);
    await stored.close();
    final streamed = await reader.nextEntry();
    expect(streamed, isNotNull);
    expect(await streamed!.read(Buffer(), 2), 2);
    await streamed.close();
    final last = await reader.nextEntry();
    expect(last, isNotNull);
    expect(await readAll(last!), utf8.encode('last'));
    await expectLater(reader.nextEntry(), completion(isNull));
    await reader.close();
  });

  test('closes without draining an active entry', () async {
    final archive = ZipEncoder().encodeBytes([
      ZipEntryData.bytes('a.txt', utf8.encode('first')),
      ZipEntryData.bytes('b.txt', utf8.encode('second')),
    ]);
    final source = _ChunkedSource(archive);
    final reader = ZipStreamReader(source);
    final entry = await reader.nextEntry();
    expect(entry, isNotNull);
    expect(await entry!.read(Buffer(), 2), 2);
    await reader.close();
    expect(source.closed, isTrue);
    expect(entry.isClosed, isTrue);
    await expectLater(entry.read(Buffer(), 1), throwsStateError);
    await expectLater(reader.nextEntry(), throwsStateError);
  });

  test('verifies descriptor when the final content byte is read', () async {
    final data = utf8.encode('descriptor verified without an EOF read');
    final sink = _StreamSink();
    final writer = ZipWriter(sink);
    await writer.addSource('exact.bin', _ChunkedSource(data));
    await writer.close();
    final reader = ZipStreamReader(
      _ChunkedSource(sink.takeBytes(), chunkSize: 16384),
    );
    final entry = await reader.nextEntry();
    expect(entry, isNotNull);
    final output = await entry!.buffer().readByteArray(byteCount: data.length);
    expect(output, data);
    expect(entry.crc32, isNotNull);
    expect(entry.compressedSize, greaterThan(0));
    expect(entry.uncompressedSize, data.length);
    await reader.close();
  });

  test('verifies the 32768-byte inflater output boundary', () async {
    final data = Uint8List.fromList(
      List<int>.generate(32768, (i) => (i * 11) & 0xFF),
    );
    final sink = _StreamSink();
    final writer = ZipWriter(sink);
    await writer.addSource(
      'boundary.bin',
      _ChunkedSource(data, chunkSize: 997),
    );
    await writer.close();
    final archive = Uint8List.fromList(sink.takeBytes());
    final descriptorOffset = _findSignature(archive, 0x08074B50);
    expect(descriptorOffset, greaterThan(0));

    final reader = ZipStreamReader(_ChunkedSource(archive, chunkSize: 16384));
    final entry = await reader.nextEntry();
    expect(entry, isNotNull);
    final output = await entry!.buffer().readByteArray(byteCount: data.length);
    expect(output, data);
    expect(entry.crc32, isNotNull);
    expect(entry.compressedSize, greaterThan(0));
    expect(entry.uncompressedSize, data.length);
    await expectLater(reader.nextEntry(), completion(isNull));
    await reader.close();

    _writeUint32(archive, descriptorOffset + 4, 0x11223344);
    final corruptReader = ZipStreamReader(
      _ChunkedSource(archive, chunkSize: 16384),
    );
    final corruptEntry = await corruptReader.nextEntry();
    await expectLater(
      corruptEntry!.buffer().readByteArray(byteCount: data.length),
      throwsA(isA<ZipException>()),
    );
    await corruptReader.close();
  });

  test('does not read past requested bytes for store entries', () async {
    final data = Uint8List.fromList(
      List<int>.generate(32768, (i) => (i * 3) & 0xFF),
    );
    final archive = _rawStoredArchive(
      name: 'stored.bin',
      data: data,
      crc32: Crc32.compute(data),
    );
    final localOffset = _findSignature(archive, 0x04034B50);
    final dataOffset = _localDataOffset(archive, localOffset);
    final sourceLimit = dataOffset + 16384;
    final source = _ChunkedSource(archive, chunkSize: 997)
      ..failAfterBytes = sourceLimit;
    final reader = ZipStreamReader(source);
    final entry = await reader.nextEntry();
    expect(entry, isNotNull);
    final buffer = Buffer();
    expect(await entry!.read(buffer, 16384), 16384);
    expect(buffer.readByteArray(), Uint8List.sublistView(data, 0, 16384));
    expect(source.offset, sourceLimit);
    await expectLater(entry.read(buffer, 1), throwsStateError);
    await reader.close();
    expect(source.closed, isTrue);
  });

  test('propagates source failures and keeps close available', () async {
    final archive = _rawStoredArchive(
      name: 'a.txt',
      data: Uint8List.fromList(List<int>.generate(100, (i) => i)),
    );
    final source = _ChunkedSource(archive, chunkSize: 7)..failAfterBytes = 20;
    final reader = ZipStreamReader(source);
    await expectLater(reader.nextEntry(), throwsStateError);
    await expectLater(reader.nextEntry(), throwsStateError);
    await reader.close();
    expect(source.closed, isTrue);
    await expectLater(reader.nextEntry(), throwsStateError);
  });

  test('propagates a zero-byte source read', () async {
    final reader = ZipStreamReader(_ZeroSource());
    await expectLater(reader.nextEntry(), throwsStateError);
    await reader.close();
  });

  test('validates entry read lifecycle', () async {
    final archive = ZipEncoder().encodeBytes([
      ZipEntryData.bytes('first.txt', utf8.encode('first')),
      ZipEntryData.bytes('second.txt', utf8.encode('second')),
    ]);
    final reader = ZipStreamReader(_ChunkedSource(archive));
    final first = await reader.nextEntry();
    expect(first, isNotNull);
    await expectLater(first!.read(Buffer(), -1), throwsRangeError);
    expect(await first.read(Buffer(), 0), 0);
    await first.close();
    await first.close();
    expect(first.isClosed, isTrue);
    await expectLater(first.read(Buffer(), 1), throwsStateError);

    final second = await reader.nextEntry();
    expect(second, isNotNull);
    expect(await readAll(second!), utf8.encode('second'));
    await expectLater(second.read(Buffer(), 1), completion(-1));
    await reader.close();
    expect(reader.isClosed, isTrue);
    await expectLater(reader.nextEntry(), throwsStateError);
    await reader.close();
  });
}

final class _StreamSink implements AsyncSink {
  final BytesBuilder _builder = BytesBuilder(copy: false);
  bool flushed = false;
  bool closed = false;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    _builder.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  Future<void> flush() async {
    flushed = true;
  }

  @override
  Future<void> close() async {
    closed = true;
  }

  Uint8List takeBytes() => _builder.takeBytes();
}
