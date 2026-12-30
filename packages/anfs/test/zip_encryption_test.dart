import 'dart:convert';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anfs/zip.dart';
import 'package:anio/anio.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:test/test.dart';

import 'src/encrypted_fixtures.dart';
import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';
import 'src/split_zip_builder.dart';

Future<void> _write(FileSystem fs, Path path, Uint8List bytes) =>
    fs.write(path, (sink) async {
      final buffer = Buffer()..writeBytes(bytes);
      await sink.write(buffer, bytes.length);
    });

void main() {
  ensureLocationStub();

  test('ZipFileSystem reads encrypted entries with password', () async {
    final fs = FileSystem.of(fs_memory.newFileSystemMemory());
    final aesPath = Path.parse('/aes.zip', context: fs.path);
    await _write(fs, aesPath, base64.decode(winZipAesFixtureBase64));

    final zipFs = await fs.openZip(aesPath, password: 'aes-password');
    expect(
      await zipFs.read(
        Path.parse('/aes192_store.txt', context: zipFs.path),
        (source) => source.readString(),
      ),
      'aes 192 stored payload' * 1000,
    );
    final metadata = await zipFs.metadata(
      Path.parse('/aes192_store.txt', context: zipFs.path),
    );
    expect(metadata.size, utf8.encode('aes 192 stored payload' * 1000).length);
    // Unencrypted sibling ignores password.
    expect(
      await zipFs.read(
        Path.parse('/plain.txt', context: zipFs.path),
        (source) => source.readString(),
      ),
      'unencrypted sibling',
    );
    await zipFs.close();

    final noPassword = await openZip(fs, aesPath);
    await expectLater(
      noPassword.source(
        Path.parse('/aes192_store.txt', context: noPassword.path),
      ),
      throwsA(isA<ZipException>()),
    );
    await noPassword.close();

    final wrongPassword = await openZip(fs, aesPath, password: 'wrong');
    await expectLater(
      wrongPassword.source(
        Path.parse('/aes192_store.txt', context: wrongPassword.path),
      ),
      throwsA(isA<ZipException>()),
    );
    await wrongPassword.close();
  });

  test('ZipCrypto and multi-part encrypted views work', () async {
    final fs = FileSystem.of(fs_memory.newFileSystemMemory());
    final zcPath = Path.parse('/zc.zip', context: fs.path);
    await _write(fs, zcPath, base64.decode(zipCryptoFixtureBase64));
    final zcFs = await openZip(fs, zcPath, password: 'zip-secret');
    expect(
      await zcFs.read(
        Path.parse('/zc_deflate.txt', context: zcFs.path),
        (source) => source.readString(),
      ),
      'zipcrypto deflated payload ' * 200,
    );
    await zcFs.close();

    final fixture = await buildMultiDiskZip(
      sourceArchive: base64.decode(zipCryptoFixtureBase64),
      partCount: 2,
      splitDataEntries: const <int>{0},
      chunkCuts: const <int>[1],
    );
    final paths = <Path>[];
    for (var i = 0; i < fixture.parts.length; i++) {
      final path = Path.parse('/split.z0${i + 1}', context: fs.path);
      await _write(fs, path, fixture.parts[i]);
      paths.add(path);
    }
    final splitFs = await fs.openZipParts(paths, password: 'zip-secret');
    expect(
      await splitFs.read(
        Path.parse('/zc_store.txt', context: splitFs.path),
        (source) => source.readString(),
      ),
      'zipcrypto stored payload' * 20,
    );
    await splitFs.close();
  });
}
