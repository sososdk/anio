import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

final class _CollectingSink implements AsyncSink {
  final BytesBuilder _builder = BytesBuilder(copy: false);
  bool flushed = false;
  bool closed = false;
  Object? failOnWrite;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (failOnWrite != null) throw failOnWrite!;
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

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.bytes);

  final Uint8List bytes;
  int _offset = 0;

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    if (_offset >= bytes.length) return -1;
    final remaining = bytes.length - _offset;
    var count = byteCount < 7 ? byteCount : 7;
    if (count > remaining) count = remaining;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {}
}

final class _RawEntry {
  const _RawEntry(this.name, this.data, {this.externalAttributes = 0x81A40000});

  final String name;
  final List<int> data;
  final int externalAttributes;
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

void _writeU16(BytesBuilder out, int value) {
  out.addByte(value & 0xFF);
  out.addByte((value >>> 8) & 0xFF);
}

void _writeU32(BytesBuilder out, int value) {
  out.addByte(value & 0xFF);
  out.addByte((value >>> 8) & 0xFF);
  out.addByte((value >>> 16) & 0xFF);
  out.addByte((value >>> 24) & 0xFF);
}

Uint8List _rawStoredZip(List<_RawEntry> entries) {
  final out = BytesBuilder(copy: false);
  final offsets = <int>[];
  for (final entry in entries) {
    final name = utf8.encode(entry.name);
    final crc = _crc32(entry.data);
    offsets.add(out.length);
    _writeU32(out, 0x04034B50);
    _writeU16(out, 20);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU32(out, crc);
    _writeU32(out, entry.data.length);
    _writeU32(out, entry.data.length);
    _writeU16(out, name.length);
    _writeU16(out, 0);
    out.add(name);
    out.add(entry.data);
  }
  final centralOffset = out.length;
  for (var i = 0; i < entries.length; i++) {
    final entry = entries[i];
    final name = utf8.encode(entry.name);
    final crc = _crc32(entry.data);
    _writeU32(out, 0x02014B50);
    _writeU16(out, 0x031E);
    _writeU16(out, 20);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU32(out, crc);
    _writeU32(out, entry.data.length);
    _writeU32(out, entry.data.length);
    _writeU16(out, name.length);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU16(out, 0);
    _writeU32(out, entry.externalAttributes);
    _writeU32(out, offsets[i]);
    out.add(name);
  }
  final centralSize = out.length - centralOffset;
  _writeU32(out, 0x06054B50);
  _writeU16(out, 0);
  _writeU16(out, 0);
  _writeU16(out, entries.length);
  _writeU16(out, entries.length);
  _writeU32(out, centralSize);
  _writeU32(out, centralOffset);
  _writeU16(out, 0);
  return out.takeBytes();
}

int _findSignature(Uint8List bytes, int signature) {
  for (var i = 0; i + 4 <= bytes.length; i++) {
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

void main() {
  const extra = <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB];

  test(
    'rewrites archive preserving metadata and supports add/remove/comment',
    () async {
      final original = ZipEncoder(comment: 'old comment').encodeBytes([
        ZipEntryData.bytes(
          'keep.txt',
          utf8.encode('keep content'),
          lastModified: DateTime(2024, 1, 2, 3, 4, 6),
          comment: 'keep comment',
          extra: extra,
          externalAttributes: 0x81A00000,
        ),
        ZipEntryData.bytes(
          'remove.txt',
          utf8.encode('remove content'),
          compression: ZipCompression.store,
        ),
        ZipEntryData.directory(
          'empty-dir',
          lastModified: DateTime(2021, 9, 10, 11, 12, 14),
          extra: extra,
        ),
        ZipEntryData.symlink('link', 'target/path', comment: 'symlink comment'),
      ]);
      final reader = await ZipReader.openBytes(original);
      final sink = _CollectingSink();
      final rewriter = ZipRewriter(reader, sink, comment: 'new comment');
      await rewriter.copyAll(where: (entry) => entry.name != 'remove.txt');
      await rewriter.addBytes(
        'added.txt',
        utf8.encode('added content'),
        extra: extra,
        externalAttributes: 0x81A00000,
        lastModified: DateTime(2023, 5, 6, 7, 8, 10),
      );
      await rewriter.addSource(
        'stream.txt',
        _ChunkedSource(utf8.encode('stream content')),
      );
      await rewriter.addDirectory('new-dir');
      await rewriter.addSymlink('new-link', 'target2');
      await rewriter.close();
      await rewriter.close();
      expect(rewriter.isClosed, isTrue);

      // The source reader remains owned by the caller.
      expect(
        await reader.readBytes((await reader.findEntry('keep.txt'))!),
        utf8.encode('keep content'),
      );
      await reader.close();

      final result = await ZipReader.openBytes(sink.takeBytes());
      expect(result.comment, 'new comment');
      expect((await result.readEntries()).map((e) => e.name), [
        'keep.txt',
        'empty-dir/',
        'link',
        'added.txt',
        'stream.txt',
        'new-dir/',
        'new-link',
      ]);
      final keep = (await result.findEntry('keep.txt'))!;
      expect(keep.comment, 'keep comment');
      expect(keep.lastModified, DateTime(2024, 1, 2, 3, 4, 6));
      expect(keep.extra, extra);
      expect(keep.externalAttributes, 0x81A00000);
      expect(keep.compression, ZipCompression.deflate);
      expect(await result.readBytes(keep), utf8.encode('keep content'));

      final emptyDir = (await result.findEntry('empty-dir/'))!;
      expect(emptyDir.isDirectory, isTrue);
      expect(emptyDir.lastModified, DateTime(2021, 9, 10, 11, 12, 14));
      expect(emptyDir.extra, extra);
      expect(emptyDir.externalAttributes, 0x41ED0010);

      final link = (await result.findEntry('link'))!;
      expect(link.isSymlink, isTrue);
      expect(link.comment, 'symlink comment');
      expect(link.externalAttributes, 0xA1FF0000);
      expect(await result.readBytes(link), utf8.encode('target/path'));

      final added = (await result.findEntry('added.txt'))!;
      expect(added.extra, extra);
      expect(added.externalAttributes, 0x81A00000);
      expect(added.lastModified, DateTime(2023, 5, 6, 7, 8, 10));
      expect(await result.readBytes(added), utf8.encode('added content'));
      expect(
        await result.readBytes((await result.findEntry('stream.txt'))!),
        utf8.encode('stream content'),
      );
      expect((await result.findEntry('new-dir/'))!.isDirectory, isTrue);
      expect((await result.findEntry('new-link'))!.isSymlink, isTrue);
      expect(
        await result.readBytes((await result.findEntry('new-link'))!),
        utf8.encode('target2'),
      );
      expect((await result.findEntry('remove.txt')), isNull);
    },
  );

  test('copyEntry supports name and compression overrides', () async {
    final original = ZipEncoder().encodeBytes([
      ZipEntryData.bytes(
        'stored.txt',
        utf8.encode('stored data'),
        compression: ZipCompression.store,
      ),
    ]);
    final reader = await ZipReader.openBytes(original);
    final sink = _CollectingSink();
    final rewriter = ZipRewriter(reader, sink);
    final entry = (await reader.readEntries()).single;
    await rewriter.copyEntry(
      entry,
      name: 'renamed.txt',
      compression: ZipCompression.deflate,
    );
    await rewriter.close();
    final result = await ZipReader.openBytes(sink.takeBytes());
    final renamed = (await result.findEntry('renamed.txt'))!;
    expect(renamed.compression, ZipCompression.deflate);
    expect(await result.readBytes(renamed), utf8.encode('stored data'));
    expect((await result.findEntry('stored.txt')), isNull);
    final sourceEntry = (await reader.readEntries()).single;
    await reader.close();

    final otherReader = await ZipReader.openBytes(original);
    final otherRewriter = ZipRewriter(otherReader, _CollectingSink());
    await expectLater(
      otherRewriter.copyEntry(sourceEntry),
      throwsA(isA<ArgumentError>()),
    );
    await otherRewriter.close();
    await otherReader.close();
  });

  test('strips old ZIP64 extra and preserves user extra', () async {
    final original = ZipEncoder(zip64: true).encodeBytes([
      ZipEntryData.bytes('a.txt', utf8.encode('zip64 data'), extra: extra),
    ]);
    final reader = await ZipReader.openBytes(original);
    expect((await reader.readEntries()).single.extra.length, 20 + extra.length);

    final sink = _CollectingSink();
    final rewriter = ZipRewriter(reader, sink);
    await rewriter.copyAll();
    await rewriter.close();
    final result = await ZipReader.openBytes(sink.takeBytes());
    final entry = (await result.readEntries()).single;
    expect(entry.isZip64, isFalse);
    expect(entry.extra, extra);
    expect(await result.readBytes(entry), utf8.encode('zip64 data'));

    final zip64Sink = _CollectingSink();
    final zip64Rewriter = ZipRewriter(reader, zip64Sink, zip64: true);
    await zip64Rewriter.copyAll();
    await zip64Rewriter.close();
    final zip64Result = await ZipReader.openBytes(zip64Sink.takeBytes());
    final zip64Entry = (await zip64Result.readEntries()).single;
    expect(zip64Entry.isZip64, isTrue);
    expect(zip64Entry.extra.length, 20 + extra.length);
    expect(zip64Entry.extra.sublist(20), extra);
    expect(await zip64Result.readBytes(zip64Entry), utf8.encode('zip64 data'));
    await reader.close();
  });

  test(
    'copyAll keeps first duplicate name and skips later duplicates',
    () async {
      final original = _rawStoredZip(const [
        _RawEntry('dup.txt', [1, 2, 3]),
        _RawEntry('keep.txt', [7]),
        _RawEntry('dup.txt', [4, 5, 6]),
      ]);
      final reader = await ZipReader.openBytes(original);
      final sink = _CollectingSink();
      final rewriter = ZipRewriter(reader, sink);
      await rewriter.copyAll();
      await rewriter.close();
      final result = await ZipReader.openBytes(sink.takeBytes());
      expect((await result.readEntries()).map((e) => e.name), [
        'dup.txt',
        'keep.txt',
      ]);
      expect(await result.readBytes((await result.findEntry('dup.txt'))!), [
        1,
        2,
        3,
      ]);
      await reader.close();
    },
  );

  test(
    'copyAll deduplicates attribute directories with the same name',
    () async {
      final original = _rawStoredZip(const [
        _RawEntry('d', [], externalAttributes: 0x41ED0010),
        _RawEntry('d', [1, 2, 3]),
      ]);
      final reader = await ZipReader.openBytes(original);
      expect((await reader.readEntries()).first.isDirectory, isTrue);
      expect((await reader.readEntries()).first.name, 'd');
      final sink = _CollectingSink();
      final rewriter = ZipRewriter(reader, sink);
      await rewriter.copyAll();
      await rewriter.close();
      final result = await ZipReader.openBytes(sink.takeBytes());
      expect((await result.readEntries()).length, 1);
      final entry = (await result.readEntries()).single;
      expect(entry.name, 'd');
      expect(entry.isDirectory, isTrue);
      expect(entry.externalAttributes, 0x41ED0010);
      expect(entry.uncompressedSize, 0);
      await reader.close();
    },
  );

  test('preserves Store compression and rejects closed readers', () async {
    final original = ZipEncoder().encodeBytes([
      ZipEntryData.bytes(
        'stored.txt',
        utf8.encode('stored data'),
        compression: ZipCompression.store,
      ),
    ]);
    final reader = await ZipReader.openBytes(original);
    final sink = _CollectingSink();
    final rewriter = ZipRewriter(reader, sink);
    await rewriter.copyAll();
    await rewriter.close();
    final result = await ZipReader.openBytes(sink.takeBytes());
    final stored = (await result.readEntries()).single;
    expect(stored.compression, ZipCompression.store);
    expect(await result.readBytes(stored), utf8.encode('stored data'));
    await reader.close();

    final closedReader = await ZipReader.openBytes(original);
    final closedRewriter = ZipRewriter(closedReader, _CollectingSink());
    final closedEntry = (await closedReader.readEntries()).single;
    await closedReader.close();
    await expectLater(closedRewriter.copyAll(), throwsStateError);
    await expectLater(closedRewriter.copyEntry(closedEntry), throwsStateError);
    await closedRewriter.close();
  });

  test('propagates where callback errors', () async {
    final original = ZipEncoder().encodeBytes([
      ZipEntryData.bytes('a.txt', const <int>[1]),
    ]);
    final reader = await ZipReader.openBytes(original);
    final rewriter = ZipRewriter(reader, _CollectingSink());
    final marker = StateError('where failed');
    await expectLater(
      rewriter.copyAll(where: (_) => throw marker),
      throwsA(same(marker)),
    );
    await rewriter.close();
    await reader.close();
  });

  test('rejects encrypted and unsupported compression entries', () async {
    final encrypted = ZipEncoder().encodeBytes([
      ZipEntryData.bytes('secret.txt', utf8.encode('secret')),
    ]);
    final local = _findSignature(encrypted, 0x04034B50);
    final central = _findSignature(encrypted, 0x02014B50);
    _writeUint16(encrypted, local + 6, 1);
    _writeUint16(encrypted, central + 8, 1);
    final encryptedReader = await ZipReader.openBytes(encrypted);
    final encryptedRewriter = ZipRewriter(encryptedReader, _CollectingSink());
    await expectLater(
      encryptedRewriter.copyAll(),
      throwsA(isA<ZipException>()),
    );
    await encryptedRewriter.close();
    await encryptedReader.close();

    final unsupported = ZipEncoder().encodeBytes([
      ZipEntryData.bytes('unknown.bin', const <int>[1, 2, 3]),
    ]);
    final local2 = _findSignature(unsupported, 0x04034B50);
    final central2 = _findSignature(unsupported, 0x02014B50);
    _writeUint16(unsupported, local2 + 8, 12);
    _writeUint16(unsupported, central2 + 10, 12);
    final unsupportedReader = await ZipReader.openBytes(unsupported);
    final unsupportedRewriter = ZipRewriter(
      unsupportedReader,
      _CollectingSink(),
    );
    await expectLater(
      unsupportedRewriter.copyAll(),
      throwsA(isA<ZipException>()),
    );
    await unsupportedRewriter.close();
    await unsupportedReader.close();

    final badDirectory = ZipEncoder().encodeBytes([
      ZipEntryData.directory('bad-dir'),
    ]);
    final dirLocal = _findSignature(badDirectory, 0x04034B50);
    final dirCentral = _findSignature(badDirectory, 0x02014B50);
    _writeUint16(badDirectory, dirLocal + 8, 12);
    _writeUint16(badDirectory, dirCentral + 10, 12);
    final dirReader = await ZipReader.openBytes(badDirectory);
    final dirRewriter = ZipRewriter(dirReader, _CollectingSink());
    await expectLater(dirRewriter.copyAll(), throwsA(isA<ZipException>()));
    await dirRewriter.close();
    await dirReader.close();
  });

  test(
    'propagates writer failure and preserves original error on close',
    () async {
      final original = ZipEncoder().encodeBytes([
        ZipEntryData.bytes('a.txt', utf8.encode('data')),
      ]);
      final reader = await ZipReader.openBytes(original);
      final sink = _CollectingSink()..failOnWrite = StateError('disk full');
      final rewriter = ZipRewriter(reader, sink);
      final error = await rewriter.copyAll().then<Object?>(
        (_) => null,
        onError: (Object e) => e,
      );
      expect(error, isA<StateError>());
      await expectLater(rewriter.close(), throwsA(same(error)));
      expect(sink.closed, isTrue);
      await reader.close();
    },
  );

  test('rejects operations after close', () async {
    final original = ZipEncoder().encodeBytes([
      ZipEntryData.bytes('a.txt', utf8.encode('data')),
    ]);
    final reader = await ZipReader.openBytes(original);
    final rewriter = ZipRewriter(reader, _CollectingSink());
    await rewriter.close();
    expect(() => rewriter.addBytes('b.txt', const <int>[1]), throwsStateError);
    await expectLater(rewriter.copyAll(), throwsStateError);
    await reader.close();
  });
}
