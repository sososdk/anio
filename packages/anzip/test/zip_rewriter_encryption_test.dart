import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:test/test.dart';

import 'src/encrypted_fixtures.dart';

final class _CollectingSink implements AsyncSink {
  final BytesBuilder _builder = BytesBuilder(copy: false);
  bool closed = false;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    _builder.add(source.readByteArray(byteCount: byteCount));
  }

  @override
  Future<void> flush() async {}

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
    var count = byteCount < 11 ? byteCount : 11;
    final remaining = bytes.length - _offset;
    if (count > remaining) count = remaining;
    sink.writeBytes(Uint8List.sublistView(bytes, _offset, _offset + count));
    _offset += count;
    return count;
  }

  @override
  Future<void> close() async {}
}

int _countExtraId(Uint8List extra, int targetId) {
  var offset = 0;
  var count = 0;
  while (offset + 4 <= extra.length) {
    final id = extra[offset] | (extra[offset + 1] << 8);
    final size = extra[offset + 2] | (extra[offset + 3] << 8);
    if (offset + 4 + size > extra.length) return count;
    if (id == targetId) count++;
    offset += 4 + size;
  }
  return count;
}

Uint8List _decode(String value) => base64.decode(value);

void main() {
  const userExtra = <int>[0x34, 0x12, 0x02, 0x00, 0xAA, 0xBB];

  Uint8List buildSource() {
    return ZipEncoder(comment: 'source comment').encodeBytes([
      ZipEntryData.bytes(
        'plain.txt',
        utf8.encode('plain content'),
        extra: userExtra,
      ),
      ZipEntryData.bytes(
        'zipcrypto.bin',
        utf8.encode('zipcrypto content'),
        compression: ZipCompression.store,
        extra: userExtra,
        encryption: const ZipEncryptionOptions(
          password: 'old-secret',
          encryption: ZipEncryption.zipCrypto,
        ),
      ),
      ZipEntryData.bytes(
        'aes.bin',
        utf8.encode('aes content' * 50),
        extra: userExtra,
        encryption: const ZipEncryptionOptions(
          password: 'old-secret',
          encryption: ZipEncryption.winZipAes192,
        ),
      ),
      ZipEntryData.directory('dir', extra: userExtra),
      ZipEntryData.symlink(
        'link.txt',
        'plain.txt',
        encryption: const ZipEncryptionOptions(
          password: 'old-secret',
          encryption: ZipEncryption.zipCrypto,
        ),
      ),
    ]);
  }

  test('rewrites encrypted source entries to plaintext', () async {
    final source = buildSource();
    final reader = await ZipReader.openBytes(source);
    final sink = _CollectingSink();
    final rewriter = ZipRewriter(
      reader,
      sink,
      sourcePassword: 'old-secret',
      comment: reader.comment,
    );
    try {
      await rewriter.copyAll();
      await rewriter.close();
    } finally {
      await reader.close();
    }

    final output = await ZipReader.openBytes(sink.takeBytes());
    try {
      expect(output.comment, 'source comment');
      for (final name in <String>[
        'plain.txt',
        'zipcrypto.bin',
        'aes.bin',
        'dir/',
        'link.txt',
      ]) {
        final entry = (await output.findEntry(name))!;
        expect(entry.isEncrypted, isFalse, reason: name);
        expect(_countExtraId(entry.extra, 0x9901), 0, reason: name);
      }
      expect(
        await output.readBytes((await output.findEntry('plain.txt'))!),
        utf8.encode('plain content'),
      );
      expect(
        await output.readBytes((await output.findEntry('zipcrypto.bin'))!),
        utf8.encode('zipcrypto content'),
      );
      expect(
        await output.readBytes((await output.findEntry('aes.bin'))!),
        utf8.encode('aes content' * 50),
      );
      expect(
        await output.readBytes((await output.findEntry('link.txt'))!),
        utf8.encode('plain.txt'),
      );
      expect((await output.findEntry('dir/'))!.isDirectory, isTrue);
      // User extras are preserved while managed extras are stripped.
      expect((await output.findEntry('aes.bin'))!.extra, userExtra);
    } finally {
      await output.close();
    }
  });

  test('re-encrypts copied and newly added entries per call', () async {
    final source = buildSource();
    final reader = await ZipReader.openBytes(source);
    final sink = _CollectingSink();
    const target = ZipEncryptionOptions(
      password: 'new-secret',
      encryption: ZipEncryption.winZipAes256,
    );
    const zipTarget = ZipEncryptionOptions(
      password: 'zip-new',
      encryption: ZipEncryption.zipCrypto,
    );
    final rewriter = ZipRewriter(reader, sink, sourcePassword: 'old-secret');
    try {
      await rewriter.copyAll(encryption: target);
      await rewriter.addBytes(
        'added-aes.txt',
        utf8.encode('added aes'),
        encryption: target,
      );
      await rewriter.addBytes('added-plain.txt', utf8.encode('added plain'));
      await rewriter.addSource(
        'added-source.bin',
        _ChunkedSource(utf8.encode('added source content' * 100)),
        encryption: target,
      );
      await rewriter.addBytes(
        'added-zip.txt',
        utf8.encode('added zip'),
        encryption: zipTarget,
      );
      await rewriter.addSymlink(
        'added-link.txt',
        'added-plain.txt',
        encryption: target,
      );
      await rewriter.addDirectory('newdir');
      await rewriter.close();
    } finally {
      await reader.close();
    }

    final output = await ZipReader.openBytes(sink.takeBytes());
    try {
      for (final name in <String>['zipcrypto.bin', 'aes.bin', 'link.txt']) {
        final entry = (await output.findEntry(name))!;
        expect(entry.isEncrypted, isTrue, reason: name);
        expect(entry.compressionMethod, 99, reason: name);
        expect(entry.flags & 0x0001, 0x0001, reason: name);
        expect(_countExtraId(entry.extra, 0x9901), 1, reason: name);
        if (name == 'link.txt') {
          expect(entry.extra.length, 11, reason: name);
        } else {
          expect(entry.extra.length, 11 + userExtra.length, reason: name);
          expect(entry.extra.sublist(11), userExtra, reason: name);
        }
      }
      expect(
        await output.readBytes(
          (await output.findEntry('zipcrypto.bin'))!,
          password: 'new-secret',
        ),
        utf8.encode('zipcrypto content'),
      );
      expect(
        await output.readBytes(
          (await output.findEntry('aes.bin'))!,
          password: 'new-secret',
        ),
        utf8.encode('aes content' * 50),
      );
      await expectLater(
        output.readBytes(
          (await output.findEntry('aes.bin'))!,
          password: 'old-secret',
        ),
        throwsA(isA<ZipException>()),
      );
      expect(
        await output.readBytes(
          (await output.findEntry('added-aes.txt'))!,
          password: 'new-secret',
        ),
        utf8.encode('added aes'),
      );
      expect(
        await output.readBytes((await output.findEntry('added-plain.txt'))!),
        utf8.encode('added plain'),
      );
      expect(
        await output.readBytes(
          (await output.findEntry('added-source.bin'))!,
          password: 'new-secret',
        ),
        utf8.encode('added source content' * 100),
      );
      expect(
        await output.readBytes(
          (await output.findEntry('added-zip.txt'))!,
          password: 'zip-new',
        ),
        utf8.encode('added zip'),
      );
      expect(
        await output.readBytes(
          (await output.findEntry('added-link.txt'))!,
          password: 'new-secret',
        ),
        utf8.encode('added-plain.txt'),
      );
      expect((await output.findEntry('added-link.txt'))!.isSymlink, isTrue);
      expect((await output.findEntry('dir/'))!.isEncrypted, isFalse);
      expect((await output.findEntry('newdir/'))!.isEncrypted, isFalse);
      expect((await output.findEntry('newdir/'))!.isDirectory, isTrue);
    } finally {
      await output.close();
    }
  });

  test('handles per-entry mixed copyEntry encryption', () async {
    final source = buildSource();
    final reader = await ZipReader.openBytes(source);
    final sink = _CollectingSink();
    final rewriter = ZipRewriter(reader, sink, sourcePassword: 'old-secret');
    const target = ZipEncryptionOptions(password: 'mixed-secret');
    try {
      await rewriter.copyEntry(
        (await reader.findEntry('aes.bin'))!,
        encryption: target,
      );
      await rewriter.copyEntry((await reader.findEntry('zipcrypto.bin'))!);
      await rewriter.addBytes('public.txt', utf8.encode('public'));
      await rewriter.close();
    } finally {
      await reader.close();
    }
    final output = await ZipReader.openBytes(sink.takeBytes());
    try {
      expect((await output.findEntry('aes.bin'))!.isEncrypted, isTrue);
      expect((await output.findEntry('zipcrypto.bin'))!.isEncrypted, isFalse);
      expect((await output.findEntry('public.txt'))!.isEncrypted, isFalse);
      expect(
        await output.readBytes(
          (await output.findEntry('aes.bin'))!,
          password: 'mixed-secret',
        ),
        utf8.encode('aes content' * 50),
      );
      expect(
        await output.readBytes((await output.findEntry('zipcrypto.bin'))!),
        utf8.encode('zipcrypto content'),
      );
    } finally {
      await output.close();
    }
  });

  test('rejects missing or wrong source passwords', () async {
    final source = buildSource();
    final missingReader = await ZipReader.openBytes(source);
    final missingRewriter = ZipRewriter(missingReader, _CollectingSink());
    await expectLater(missingRewriter.copyAll(), throwsA(isA<ZipException>()));
    await missingRewriter.close();
    await missingReader.close();

    final wrongReader = await ZipReader.openBytes(source);
    final wrongRewriter = ZipRewriter(
      wrongReader,
      _CollectingSink(),
      sourcePassword: 'wrong-password',
    );
    await expectLater(wrongRewriter.copyAll(), throwsA(isA<ZipException>()));
    await wrongRewriter.close();
    await wrongReader.close();
  });

  test('writes ZIP64 encrypted output with source password', () async {
    final source = ZipEncoder().encodeBytes([
      ZipEntryData.bytes(
        'source.bin',
        utf8.encode('zip64 rewriter content' * 40),
        encryption: const ZipEncryptionOptions(password: 'old-secret'),
      ),
    ]);
    final reader = await ZipReader.openBytes(source);
    final sink = _CollectingSink();
    final rewriter = ZipRewriter(
      reader,
      sink,
      sourcePassword: 'old-secret',
      zip64: true,
    );
    try {
      await rewriter.copyAll(
        encryption: const ZipEncryptionOptions(password: 'new-secret'),
      );
      await rewriter.close();
    } finally {
      await reader.close();
    }
    final output = await ZipReader.openBytes(sink.takeBytes());
    try {
      expect(output.isZip64, isTrue);
      final entry = (await output.findEntry('source.bin'))!;
      expect(entry.isZip64, isTrue);
      expect(entry.isEncrypted, isTrue);
      expect(entry.compressionMethod, 99);
      expect(
        await output.readBytes(entry, password: 'new-secret'),
        utf8.encode('zip64 rewriter content' * 40),
      );
    } finally {
      await output.close();
    }
  });

  test(
    'propagates late source authentication failure through writer state',
    () async {
      // This fixture's verifier matches wrong-1013 but HMAC is for aes-password.
      final reader = await ZipReader.openBytes(_decode(winZipAesFixtureBase64));
      final sink = _CollectingSink();
      final rewriter = ZipRewriter(reader, sink, sourcePassword: 'wrong-1013');
      try {
        await expectLater(
          rewriter.copyEntry(
            (await reader.findEntry('aes_verifier_collision.txt'))!,
          ),
          throwsA(
            isA<ZipException>().having(
              (e) => e.message,
              'message',
              'Encrypted entry authentication failed',
            ),
          ),
        );
        await expectLater(rewriter.close(), throwsA(isA<ZipException>()));
      } finally {
        await reader.close();
      }
      expect(sink.closed, isTrue);
    },
  );
}
