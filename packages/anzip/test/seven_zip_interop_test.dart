import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

// Generated with 7-Zip 26.06 (Linux x64 7zz):
//   printf 'Hello from 7-Zip data descriptor stream!\n' > hello.txt
//   python -c 'open("data.bin","wb").write(bytes(range(256)))'
//   7zz a -tzip -an -so -mm=Deflate -- hello.txt data.bin > seven_zip_stream.zip
// 7-Zip writes both entries with general-purpose bit 3 and signed data
// descriptors (PK\x07\x08). 7-Zip 26.06 cannot stream Store entries to stdout
// (`-mm=Copy -so` returns E_NOTIMPL), so this fixture covers 7-Zip's signed
// descriptor/Deflate interoperability; Store descriptor fixtures are covered
// by the writer/Python tests.
final Uint8List _sevenZipStream = base64.decode(
  'UEsDBBQACAAIACw1mF0AAAAAAAAAAAAAAAAIAAAAZGF0YS5iaW4BAAH//gABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4fICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj9AQUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVpbXF1eX2BhYmNkZWZnaGlqa2xtbm9wcXJzdHV2d3h5ent8fX5/gIGCg4SFhoeIiYqLjI2Oj5CRkpOUlZaXmJmam5ydnp+goaKjpKWmp6ipqqusra6vsLGys7S1tre4ubq7vL2+v8DBwsPExcbHyMnKy8zNzs/Q0dLT1NXW19jZ2tvc3d7f4OHi4+Tl5ufo6err7O3u7/Dx8vP09fb3+Pn6+/z9/v9QSwcIc4wFKQUBAAAAAQAAUEsDBBQACAAIACw1mF0AAAAAAAAAAAAAAAAJAAAAaGVsbG8udHh0ASkA1v9IZWxsbyBmcm9tIDctWmlwIGRhdGEgZGVzY3JpcHRvciBzdHJlYW0hClBLBwhuwmF6LgAAACkAAABQSwECPwMUAAgACAAsNZhdc4wFKQUBAAAAAQAACAAkAAAAAAAAACCA/4EAAAAAZGF0YS5iaW4KACAAAAAAAAEAGAC39qTKcZPdAQAAAAAAAAAAAAAAAAAAAABQSwECPwMUAAgACAAsNZhdbsJhei4AAAApAAAACQAkAAAAAAAAACCA/4E7AQAAaGVsbG8udHh0CgAgAAAAAAABABgAWLqkynGT3QEAAAAAAAAAAAAAAAAAAAAAUEsFBgAAAAACAAIAtQAAAKABAAAAAA==',
);

final Uint8List _dataBin = Uint8List.fromList(
  List<int>.generate(256, (i) => i),
);
final Uint8List _helloTxt = utf8.encode(
  'Hello from 7-Zip data descriptor stream!\n',
);

final class _ChunkedSource implements AsyncSource {
  _ChunkedSource(this.bytes, {this.chunkSize = 5});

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

Future<Uint8List> _readEntry(ZipStreamEntry entry, {int chunkSize = 37}) async {
  final output = Buffer();
  while (true) {
    final count = await entry.read(output, chunkSize);
    if (count == -1) break;
  }
  return output.readByteArray();
}

void main() {
  test('reads 7-Zip Deflate data-descriptor archive sequentially', () async {
    for (final chunkSize in <int>[1, 7, 50, 4096]) {
      final reader = ZipStreamReader(
        _ChunkedSource(_sevenZipStream, chunkSize: chunkSize),
      );
      try {
        final names = <String>[];
        while (true) {
          final entry = await reader.nextEntry();
          if (entry == null) break;
          names.add(entry.name);
          expect(entry.hasDataDescriptor, isTrue);
          expect(entry.compression, ZipCompression.deflate);
          final data = await _readEntry(entry);
          expect(entry.crc32, isNotNull);
          expect(entry.compressedSize, isNotNull);
          expect(entry.uncompressedSize, data.length);
          if (entry.name == 'data.bin') {
            expect(data, _dataBin);
          } else {
            expect(entry.name, 'hello.txt');
            expect(data, _helloTxt);
          }
        }
        expect(names, <String>['data.bin', 'hello.txt']);
      } finally {
        await reader.close();
      }
    }
  });

  test(
    'reads 7-Zip Deflate data-descriptor archive as split byte parts',
    () async {
      // Cuts deliberately split the first signed descriptor (signature at 299,
      // descriptor ends at 315) and the second descriptor (starts at 400).
      for (final cuts in <List<int>>[
        <int>[300, 401],
        <int>[1, 299, 400, 500],
        <int>[100, 200, 300, 400, 500, 600],
      ]) {
        final parts = <_ChunkedSource>[];
        var start = 0;
        for (final cut in [...cuts, _sevenZipStream.length]) {
          parts.add(
            _ChunkedSource(
              Uint8List.sublistView(_sevenZipStream, start, cut),
              chunkSize: 3,
            ),
          );
          start = cut;
        }
        final reader = ZipStreamReader.fromParts(parts);
        try {
          final first = await reader.nextEntry();
          expect(first!.name, 'data.bin');
          expect(first.hasDataDescriptor, isTrue);
          expect(await _readEntry(first), _dataBin);
          final second = await reader.nextEntry();
          expect(second!.name, 'hello.txt');
          expect(await _readEntry(second), _helloTxt);
          expect(await reader.nextEntry(), isNull);
        } finally {
          await reader.close();
        }
        for (final part in parts) {
          expect(part.closed, isTrue);
        }
      }
    },
  );

  test('random-access ZipReader also reads the 7-Zip archive', () async {
    final reader = await ZipReader.openBytes(_sevenZipStream);
    try {
      expect((await reader.readEntries()).map((e) => e.name), <String>[
        'data.bin',
        'hello.txt',
      ]);
      expect(
        await reader.readBytes((await reader.findEntry('data.bin'))!),
        _dataBin,
      );
      expect(
        await reader.readBytes((await reader.findEntry('hello.txt'))!),
        _helloTxt,
      );
    } finally {
      await reader.close();
    }
  });
}
