import 'dart:typed_data';

import 'package:anzip/anzip.dart';

final class MultiDiskFixture {
  MultiDiskFixture({
    required List<Uint8List> parts,
    required this.partStarts,
    required this.cdDisk,
    required this.cdOffsetInDisk,
    required this.cdSize,
    required this.entriesOnLastDisk,
    required this.totalEntries,
    required this.lastDisk,
    this.zip64OffsetInDisk,
    this.locatorOffsetInLast,
    this.eocdOffsetInLast,
  }) : parts = List<Uint8List>.unmodifiable(parts);

  final List<Uint8List> parts;
  final List<int> partStarts;
  final int cdDisk;
  final int cdOffsetInDisk;
  final int cdSize;
  final int entriesOnLastDisk;
  final int totalEntries;
  final int lastDisk;
  final int? zip64OffsetInDisk;
  final int? locatorOffsetInLast;
  final int? eocdOffsetInLast;

  List<Uint8List> copyParts() => [
    for (final part in parts) Uint8List.fromList(part),
  ];
}

final class _LocalPiece {
  _LocalPiece(this.bytes, {this.entryIndex, this.entryStart = false});

  final Uint8List bytes;
  final int? entryIndex;
  final bool entryStart;
}

final class _CentralPiece {
  _CentralPiece(this.originalIndex, this.part);

  final int originalIndex;
  final int part;
}

Future<MultiDiskFixture> buildMultiDiskZip({
  List<ZipEntryData>? entries,
  Uint8List? sourceArchive,
  required int partCount,
  Set<int> splitDataEntries = const <int>{},
  Map<int, List<int>> splitDataCutOffsets = const <int, List<int>>{},
  bool zip64 = false,
  bool spanningMarker = false,
  bool diskSentinels = false,
  bool eocdDiskSentinel = false,
  List<int>? chunkCuts,
  String? comment,
}) async {
  if (partCount < 1) {
    throw ArgumentError.value(partCount, 'partCount', 'must be positive');
  }
  if (entries == null && sourceArchive == null) {
    throw ArgumentError('entries or sourceArchive is required');
  }
  final archive =
      sourceArchive ??
      ZipEncoder(zip64: zip64, comment: comment).encodeBytes(entries!);
  final reader = await ZipReader.openBytes(archive);
  try {
    final entryList = List<ZipEntry>.of((await reader.readEntries()));
    final eocdIndex = _findEocd(archive);
    if (eocdIndex < 0) throw StateError('EOCD not found');
    final centralStart = _centralOffset(archive, eocdIndex);
    final commentLength = _u16(archive, eocdIndex + 20);
    final commentBytes = Uint8List.fromList(
      archive.sublist(eocdIndex + 22, eocdIndex + 22 + commentLength),
    );

    final centralRecords = <Uint8List>[];
    var centralCursor = centralStart;
    for (var i = 0; i < entryList.length; i++) {
      final nameLength = _u16(archive, centralCursor + 28);
      final extraLength = _u16(archive, centralCursor + 30);
      final entryCommentLength = _u16(archive, centralCursor + 32);
      final end =
          centralCursor + 46 + nameLength + extraLength + entryCommentLength;
      centralRecords.add(
        Uint8List.fromList(archive.sublist(centralCursor, end)),
      );
      centralCursor = end;
    }

    final sortedIndices = List<int>.generate(entryList.length, (i) => i)
      ..sort(
        (a, b) => entryList[a].localHeaderOffset.compareTo(
          entryList[b].localHeaderOffset,
        ),
      );
    final localEndByIndex = <int, int>{};
    for (var i = 0; i < sortedIndices.length; i++) {
      localEndByIndex[sortedIndices[i]] = i + 1 < sortedIndices.length
          ? entryList[sortedIndices[i + 1]].localHeaderOffset
          : centralStart;
    }

    final localPieces = <_LocalPiece>[];
    for (final originalIndex in sortedIndices) {
      final entry = entryList[originalIndex];
      final record = Uint8List.fromList(
        archive.sublist(
          entry.localHeaderOffset,
          localEndByIndex[originalIndex]!,
        ),
      );
      final headerLength = 30 + _u16(record, 26) + _u16(record, 28);
      final cutOffsets = splitDataCutOffsets[originalIndex];
      if (cutOffsets != null && cutOffsets.isNotEmpty) {
        var previous = 0;
        for (var i = 0; i < cutOffsets.length; i++) {
          final end = cutOffsets[i];
          if (end <= previous || end > entry.compressedSize) {
            throw ArgumentError(
              'splitDataCutOffsets must be strictly increasing within '
              'compressed data',
            );
          }
          final start = i == 0 ? 0 : headerLength + previous;
          localPieces.add(
            _LocalPiece(
              Uint8List.fromList(record.sublist(start, headerLength + end)),
              entryIndex: originalIndex,
              entryStart: i == 0,
            ),
          );
          previous = end;
        }
        if (previous < entry.compressedSize ||
            record.length > headerLength + previous) {
          localPieces.add(
            _LocalPiece(
              Uint8List.fromList(
                record.sublist(headerLength + previous, record.length),
              ),
              entryIndex: originalIndex,
            ),
          );
        }
      } else if (splitDataEntries.contains(originalIndex)) {
        if (entry.compressedSize < 2) {
          throw ArgumentError(
            'splitDataEntries needs at least 2 compressed bytes',
          );
        }
        final cut = headerLength + entry.compressedSize ~/ 2;
        localPieces.add(
          _LocalPiece(
            Uint8List.fromList(record.sublist(0, cut)),
            entryIndex: originalIndex,
            entryStart: true,
          ),
        );
        localPieces.add(
          _LocalPiece(
            Uint8List.fromList(record.sublist(cut)),
            entryIndex: originalIndex,
          ),
        );
      } else {
        localPieces.add(
          _LocalPiece(record, entryIndex: originalIndex, entryStart: true),
        );
      }
    }

    final centralPieces = <_CentralPiece>[];
    final totalPieces = localPieces.length + centralRecords.length;
    final cuts =
        chunkCuts ??
        List<int>.generate(
          partCount - 1,
          (i) => ((i + 1) * totalPieces) ~/ partCount,
        );
    if (cuts.length != partCount - 1) {
      throw ArgumentError('chunkCuts must contain partCount - 1 items');
    }
    for (var i = 0; i < cuts.length; i++) {
      if (cuts[i] <= (i == 0 ? 0 : cuts[i - 1]) || cuts[i] >= totalPieces) {
        throw ArgumentError(
          'chunkCuts must be strictly increasing within chunks',
        );
      }
    }

    final partBuilders = List<BytesBuilder>.generate(
      partCount,
      (_) => BytesBuilder(copy: false),
    );
    if (spanningMarker) _addU32(partBuilders[0], 0x08074B50);

    final entryDisk = List<int>.filled(entryList.length, -1);
    final entryOffset = List<int>.filled(entryList.length, -1);
    final centralParts = List<int>.filled(centralRecords.length, -1);
    var previousCut = 0;
    for (var part = 0; part < partCount; part++) {
      final endPiece = part < cuts.length ? cuts[part] : totalPieces;
      if (endPiece < previousCut || endPiece > totalPieces) {
        throw ArgumentError('Invalid chunkCuts');
      }
      for (
        var globalPiece = previousCut;
        globalPiece < endPiece;
        globalPiece++
      ) {
        if (globalPiece < localPieces.length) {
          final piece = localPieces[globalPiece];
          final builder = partBuilders[part];
          if (piece.entryStart && piece.entryIndex != null) {
            final originalIndex = piece.entryIndex!;
            entryDisk[originalIndex] = part;
            entryOffset[originalIndex] = builder.length;
          }
          builder.add(piece.bytes);
        } else {
          final centralIndex = globalPiece - localPieces.length;
          centralParts[centralIndex] = part;
          centralPieces.add(_CentralPiece(centralIndex, part));
        }
      }
      previousCut = endPiece;
    }

    final lastDisk = partCount - 1;
    var cdDisk = lastDisk;
    var cdOffsetInDisk = partBuilders[lastDisk].length;
    if (centralPieces.isNotEmpty) {
      cdDisk = centralPieces.first.part;
      cdOffsetInDisk = partBuilders[cdDisk].length;
    }
    final partCentralCounts = List<int>.filled(partCount, 0);
    var cdSize = 0;
    for (final centralPiece in centralPieces) {
      final originalIndex = centralPiece.originalIndex;
      final part = centralPiece.part;
      partCentralCounts[part]++;
      final bytes = _centralRecord(
        centralRecords[originalIndex],
        entryList[originalIndex],
        diskStart: entryDisk[originalIndex],
        offsetOnDisk: entryOffset[originalIndex],
        zip64Fields: zip64,
        diskSentinel: diskSentinels,
      );
      cdSize += bytes.length;
      partBuilders[part].add(bytes);
    }

    final entriesOnLast = partCentralCounts[lastDisk];
    final lastBuilder = partBuilders[lastDisk];
    int? zip64OffsetInLast;
    int? locatorOffsetInLast;
    int? eocdOffsetInLast;

    if (zip64) {
      zip64OffsetInLast = lastBuilder.length;
      _addU32(lastBuilder, 0x06064B50);
      _addU64(lastBuilder, 44);
      _addU16(lastBuilder, 45);
      _addU16(lastBuilder, 45);
      _addU32(lastBuilder, lastDisk);
      _addU32(lastBuilder, cdDisk);
      _addU64(lastBuilder, entriesOnLast);
      _addU64(lastBuilder, entryList.length);
      _addU64(lastBuilder, cdSize);
      _addU64(lastBuilder, cdOffsetInDisk);

      locatorOffsetInLast = lastBuilder.length;
      _addU32(lastBuilder, 0x07064B50);
      _addU32(lastBuilder, lastDisk);
      _addU64(lastBuilder, zip64OffsetInLast);
      _addU32(lastBuilder, partCount);
    }

    eocdOffsetInLast = lastBuilder.length;
    _addU32(lastBuilder, 0x06054B50);
    _addU16(lastBuilder, zip64 && eocdDiskSentinel ? 0xFFFF : lastDisk);
    _addU16(lastBuilder, zip64 && eocdDiskSentinel ? 0xFFFF : cdDisk);
    _addU16(lastBuilder, zip64 ? 0xFFFF : entriesOnLast);
    _addU16(lastBuilder, zip64 ? 0xFFFF : entryList.length);
    _addU32(lastBuilder, zip64 ? 0xFFFFFFFF : cdSize);
    _addU32(lastBuilder, zip64 ? 0xFFFFFFFF : cdOffsetInDisk);
    _addU16(lastBuilder, commentBytes.length);
    lastBuilder.add(commentBytes);

    final parts = [for (final builder in partBuilders) builder.toBytes()];
    final partStarts = <int>[];
    var total = 0;
    for (final part in parts) {
      partStarts.add(total);
      total += part.length;
    }

    return MultiDiskFixture(
      parts: parts,
      partStarts: partStarts,
      cdDisk: cdDisk,
      cdOffsetInDisk: cdOffsetInDisk,
      cdSize: cdSize,
      entriesOnLastDisk: entriesOnLast,
      totalEntries: entryList.length,
      lastDisk: lastDisk,
      zip64OffsetInDisk: zip64OffsetInLast,
      locatorOffsetInLast: locatorOffsetInLast,
      eocdOffsetInLast: eocdOffsetInLast,
    );
  } finally {
    reader.close();
  }
}

Uint8List _centralRecord(
  Uint8List raw,
  ZipEntry entry, {
  required int diskStart,
  required int offsetOnDisk,
  required bool zip64Fields,
  required bool diskSentinel,
}) {
  final nameLength = _u16(raw, 28);
  final extraLength = _u16(raw, 30);
  final commentLength = _u16(raw, 32);
  final nameBytes = Uint8List.sublistView(raw, 46, 46 + nameLength);
  final originalExtra = Uint8List.sublistView(
    raw,
    46 + nameLength,
    46 + nameLength + extraLength,
  );
  final commentBytes = Uint8List.sublistView(
    raw,
    46 + nameLength + extraLength,
    46 + nameLength + extraLength + commentLength,
  );
  final nonZipExtra = BytesBuilder(copy: false);
  var extraOffset = 0;
  while (extraOffset < originalExtra.length) {
    final id = _u16(originalExtra, extraOffset);
    final size = _u16(originalExtra, extraOffset + 2);
    if (id != 0x0001) {
      nonZipExtra.add(
        Uint8List.sublistView(
          originalExtra,
          extraOffset,
          extraOffset + 4 + size,
        ),
      );
    }
    extraOffset += 4 + size;
  }

  final outExtra = BytesBuilder(copy: false);
  final int uncompressed32;
  final int compressed32;
  final int offset32;
  if (zip64Fields || diskSentinel) {
    final zip64Payload = BytesBuilder(copy: false);
    if (zip64Fields) {
      uncompressed32 = 0xFFFFFFFF;
      compressed32 = 0xFFFFFFFF;
      offset32 = 0xFFFFFFFF;
      _addU64(zip64Payload, entry.uncompressedSize);
      _addU64(zip64Payload, entry.compressedSize);
      _addU64(zip64Payload, offsetOnDisk);
    } else {
      uncompressed32 = entry.uncompressedSize;
      compressed32 = entry.compressedSize;
      offset32 = offsetOnDisk;
    }
    if (diskSentinel) _addU32(zip64Payload, diskStart);
    final payloadBytes = zip64Payload.takeBytes();
    _addU16(outExtra, 0x0001);
    _addU16(outExtra, payloadBytes.length);
    outExtra.add(payloadBytes);
    outExtra.add(nonZipExtra.takeBytes());
  } else {
    uncompressed32 = _u32(raw, 24);
    compressed32 = _u32(raw, 20);
    offset32 = offsetOnDisk;
    outExtra.add(originalExtra);
  }
  final extraBytes = outExtra.takeBytes();

  final header = Uint8List(46);
  header.setRange(0, 46, raw.sublist(0, 46));
  _putU16(
    header,
    6,
    zip64Fields && _u16(header, 6) < 45 ? 45 : _u16(header, 6),
  );
  _putU32(header, 20, compressed32);
  _putU32(header, 24, uncompressed32);
  _putU16(header, 30, extraBytes.length);
  _putU16(header, 34, diskSentinel ? 0xFFFF : diskStart);
  _putU32(header, 42, offset32);

  final result = BytesBuilder(copy: false);
  result.add(header);
  result.add(nameBytes);
  result.add(extraBytes);
  result.add(commentBytes);
  return result.takeBytes();
}

int _u16(List<int> data, int offset) => data[offset] | (data[offset + 1] << 8);

int _u32(List<int> data, int offset) =>
    data[offset] |
    (data[offset + 1] << 8) |
    (data[offset + 2] << 16) |
    (data[offset + 3] << 24);

int _u64(List<int> data, int offset) =>
    _u32(data, offset) + _u32(data, offset + 4) * 0x100000000;

void _putU16(Uint8List data, int offset, int value) {
  data[offset] = value & 0xFF;
  data[offset + 1] = (value >>> 8) & 0xFF;
}

void _putU32(Uint8List data, int offset, int value) {
  data[offset] = value & 0xFF;
  data[offset + 1] = (value >>> 8) & 0xFF;
  data[offset + 2] = (value >>> 16) & 0xFF;
  data[offset + 3] = (value >>> 24) & 0xFF;
}

void _addU16(BytesBuilder builder, int value) {
  builder.addByte(value & 0xFF);
  builder.addByte((value >>> 8) & 0xFF);
}

void _addU32(BytesBuilder builder, int value) {
  builder.addByte(value & 0xFF);
  builder.addByte((value >>> 8) & 0xFF);
  builder.addByte((value >>> 16) & 0xFF);
  builder.addByte((value >>> 24) & 0xFF);
}

void _addU64(BytesBuilder builder, int value) {
  _addU32(builder, value % 0x100000000);
  _addU32(builder, value ~/ 0x100000000);
}

int _findEocd(Uint8List bytes) {
  for (var i = bytes.length - 22; i >= 0; i--) {
    if (_u32(bytes, i) == 0x06054B50 &&
        i + 22 + _u16(bytes, i + 20) == bytes.length) {
      return i;
    }
  }
  return -1;
}

int _centralOffset(Uint8List bytes, int eocdIndex) {
  final cd32 = _u32(bytes, eocdIndex + 16);
  if (cd32 != 0xFFFFFFFF) return cd32;
  final locator = eocdIndex - 20;
  final zip64Offset = _u64(bytes, locator + 8);
  return _u64(bytes, zip64Offset + 48);
}
