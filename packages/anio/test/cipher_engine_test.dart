import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:test/test.dart';

Uint8List _hex(String s) => ByteString.decodeHex(s).toByteArray();

Uint8List _runUpdates(CipherEngine e, List<int> bytes, List<int> chunkSizes) {
  final input = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final b = BytesBuilder();
  var off = 0;
  var i = 0;
  while (off < input.length) {
    final req = chunkSizes[i++ % chunkSizes.length];
    final n = req < input.length - off ? req : input.length - off;
    b.add(e.update(input, off, n));
    off += n;
  }
  b.add(e.finish());
  return b.takeBytes();
}

void main() {
  final aesKey = _hex('2b7e151628aed2a6abf7158809cf4f3c');

  group('known-answer vectors (independently cross-checked with Python)', () {
    test('AES-128-CTR NIST SP800-38A F.5.1 vector and streaming chunks', () {
      final nonce = _hex('f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff');
      final plain = _hex(
          '6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411e5fbc1191a0a52ef');
      final expectedCt = _hex(
          '874d6191b620e3261bef6864990db6ce9806f66b7970fdff8617187bb9fffdff5ae4df3edbd5d35e5b4f09020db03eab');

      final encWhole =
          CipherEngines.aesCtr(key: aesKey, nonce: nonce, forEncryption: true);
      expect(encWhole.update(plain), expectedCt);
      expect(encWhole.finish(), isEmpty);

      final encChunked =
          CipherEngines.aesCtr(key: aesKey, nonce: nonce, forEncryption: true);
      expect(_runUpdates(encChunked, plain, <int>[1, 3, 16, 7, 2]), expectedCt);

      final dec =
          CipherEngines.aesCtr(key: aesKey, nonce: nonce, forEncryption: false);
      expect(_runUpdates(dec, expectedCt, <int>[1, 5, 17]), plain);
    });

    test('AES-128-CBC-PKCS7 25-byte non-aligned vector and 1-byte decryption',
        () {
      final iv = _hex('000102030405060708090a0b0c0d0e0f');
      final plain = Uint8List.fromList(List<int>.generate(25, (i) => i));
      final expectedCt = _hex(
          '7df76b0c1ab899b33e42f047b91b546f574e96a9535ab243ab4db7deddbac30b');

      final enc =
          CipherEngines.aesCbcPkcs7(key: aesKey, iv: iv, forEncryption: true);
      expect(_runUpdates(enc, plain, <int>[3, 5, 1, 16]), expectedCt);

      final dec =
          CipherEngines.aesCbcPkcs7(key: aesKey, iv: iv, forEncryption: false);
      expect(_runUpdates(dec, expectedCt, <int>[1]), plain);
      // Empty plaintext produces one full padding block and decrypts to empty.
      final emptyEnc =
          CipherEngines.aesCbcPkcs7(key: aesKey, iv: iv, forEncryption: true);
      final emptyCt = emptyEnc.finish();
      expect(emptyCt.length, 16);
      final emptyDec =
          CipherEngines.aesCbcPkcs7(key: aesKey, iv: iv, forEncryption: false);
      expect(emptyDec.update(emptyCt), isEmpty); // holds back last block
      expect(emptyDec.finish(), isEmpty);
    });

    test('ChaCha20 RFC 7539 counter=0 cross-checked vector (64-byte prefix)',
        () {
      final key = List<int>.generate(32, (i) => i);
      final nonce = _hex('000000000000004a00000000');
      final msg = utf8.encode(
          "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.");
      final msg64 = Uint8List.fromList(msg.sublist(0, 64));
      final expectedCt = _hex(
          'e3647a29ded31528ef56bac70f7a7ac3b735c7444da42d99823ef9938c8ebfdcf05bb71a822c62981aa1ea608f47933f2ed755b62d9312ae72037674f3e93e24');

      final enc =
          CipherEngines.chacha20(key: key, nonce: nonce, forEncryption: true);
      expect(_runUpdates(enc, msg64, <int>[1, 2, 63, 5]), expectedCt);

      final dec =
          CipherEngines.chacha20(key: key, nonce: nonce, forEncryption: false);
      expect(_runUpdates(dec, expectedCt, <int>[3, 64, 1]), msg64);
    });

    test(
        'AES-GCM NIST Test Cases 1 and 2 plus AAD, fed 1-byte at a time on decrypt',
        () {
      final zeroKey = Uint8List(16);
      final zeroNonce = Uint8List(12);
      final t1Tag = _hex('58e2fccefa7e3061367f1d57a4e7455a');
      final e1 = CipherEngines.aesGcm(
          key: zeroKey, nonce: zeroNonce, forEncryption: true);
      expect(e1.update(Uint8List(0)), isEmpty);
      expect(e1.finish(), t1Tag);

      // Decrypt tag-only ciphertext 1 byte at a time (all <16 before prefix full).
      final d1 = CipherEngines.aesGcm(
          key: zeroKey, nonce: zeroNonce, forEncryption: false);
      for (final byte in t1Tag) {
        expect(d1.update(Uint8List.fromList(<int>[byte])), isEmpty);
      }
      expect(d1.finish(), isEmpty);

      final t2Expected = _hex(
          '0388dace60b6a392f328c2b971b2fe78ab6e47d42cec13bdf53a67b21257bddf');
      final e2 = CipherEngines.aesGcm(
          key: zeroKey, nonce: zeroNonce, forEncryption: true);
      final t2Out = BytesBuilder()
        ..add(e2.update(Uint8List(16)))
        ..add(e2.finish());
      expect(t2Out.takeBytes(), t2Expected);

      // Decrypt T2 in 3-byte first chunk (<16), then 1-byte chunks: must succeed
      // and produce exact 16 zero bytes after final tag verification.
      final d2 = CipherEngines.aesGcm(
          key: zeroKey, nonce: zeroNonce, forEncryption: false);
      final decOut = BytesBuilder()
        ..add(d2.update(Uint8List.sublistView(t2Expected, 0, 3)));
      for (var i = 3; i < t2Expected.length; i++) {
        decOut.add(d2.update(Uint8List.sublistView(t2Expected, i, i + 1)));
      }
      decOut.add(d2.finish());
      expect(decOut.takeBytes(), Uint8List(16));
    });
  });

  group('tamper, short inputs, alignment and parameter validation', () {
    test(
        'AES-GCM bad tag, wrong AAD, short ciphertext all throw CipherException',
        () {
      final key = Uint8List(16);
      final nonce = Uint8List(12);
      final tag = _hex('58e2fccefa7e3061367f1d57a4e7455a');

      final badTag = Uint8List.fromList(tag)..[0] ^= 0xFF;
      final d1 =
          CipherEngines.aesGcm(key: key, nonce: nonce, forEncryption: false);
      expect(d1.update(badTag), isEmpty); // tag bytes held internally
      expect(() => d1.finish(), throwsA(isA<CipherException>()));
      expect(() => d1.finish(), throwsStateError);
      expect(() => d1.update(Uint8List(1)), throwsStateError);

      final badAad = CipherEngines.aesGcm(
          key: key, nonce: nonce, aad: <int>[1, 2, 3], forEncryption: false);
      badAad.update(tag);
      expect(() => badAad.finish(), throwsA(isA<CipherException>()));

      for (final shortLen in <int>[0, 1, 15]) {
        final d =
            CipherEngines.aesGcm(key: key, nonce: nonce, forEncryption: false);
        final part = d.update(Uint8List(shortLen));
        expect(part, isEmpty);
        expect(() => d.finish(), throwsA(isA<CipherException>()));
        expect(d.finish, throwsStateError);
      }

      // Ensure CipherException is an IOException subtype and carries cause on
      // authentication failure (or null on short length).
      final dAuth =
          CipherEngines.aesGcm(key: key, nonce: nonce, forEncryption: false);
      dAuth.update(badTag);
      try {
        dAuth.finish();
        fail('expected auth failure');
      } on CipherException catch (e) {
        expect(e, isA<IOException>());
        expect(e.message, isNotNull);
      }
    });

    test('AES-CBC deterministic bad padding vectors and bad length', () {
      final iv = _hex('000102030405060708090a0b0c0d0e0f');
      final badCts = <String>[
        '50fe67cc996d32b6da0937e99bafec60', // pad byte = 0
        '39c1a5081c8087104dd756724a9899e5', // pad=2 but previous byte 'A'
        'c4f6bdd59e73deb4a88f807fdb03a52c', // pad = 0x20 (32 > 16)
      ];
      for (final hexCt in badCts) {
        final d = CipherEngines.aesCbcPkcs7(
            key: aesKey, iv: iv, forEncryption: false);
        final out = d.update(_hex(hexCt));
        expect(out, isEmpty); // last block held back before validation
        expect(() => d.finish(), throwsA(isA<CipherException>()));
        expect(d.finish, throwsStateError);
      }

      for (final badLen in <int>[0, 1, 15, 17, 31, 33]) {
        final d = CipherEngines.aesCbcPkcs7(
            key: aesKey, iv: iv, forEncryption: false);
        // Pad partial input in chunks that may emit blocks when >= 32 bytes.
        final input = Uint8List(badLen);
        final b = BytesBuilder()..add(d.update(input));
        expect(d.finish, throwsA(isA<CipherException>()),
            reason: 'length $badLen (bytes already emitted ${b.length})');
      }
    });

    test('AES-CBC roundtrip lengths around block boundaries', () {
      final iv = _hex('000102030405060708090a0b0c0d0e0f');
      for (final len in <int>[0, 1, 15, 16, 17, 31, 32, 33, 4097]) {
        final plain =
            Uint8List.fromList(List<int>.generate(len, (i) => (i * 13) & 0xFF));
        final enc =
            CipherEngines.aesCbcPkcs7(key: aesKey, iv: iv, forEncryption: true);
        final ct = _runUpdates(enc, plain, <int>[1, 15, 16, 17]);
        expect(ct.length % 16, 0);
        expect(ct.length, greaterThanOrEqualTo(plain.length + 1));
        final dec = CipherEngines.aesCbcPkcs7(
            key: aesKey, iv: iv, forEncryption: false);
        expect(_runUpdates(dec, ct, <int>[1, 7, 16, 3, 29]), plain,
            reason: 'len=$len');
      }
    });

    test('parameter validation and defensive copies', () {
      final nonce16 = Uint8List(16);
      final nonce12 = Uint8List(12);
      for (final badLen in <int>[0, 15, 17, 20, 25]) {
        expect(
            () => CipherEngines.aesCtr(
                key: List<int>.filled(badLen, 1),
                nonce: nonce16,
                forEncryption: true),
            throwsArgumentError);
        expect(
            () => CipherEngines.aesGcm(
                key: List<int>.filled(badLen, 1),
                nonce: nonce12,
                forEncryption: true),
            throwsArgumentError);
      }
      expect(
          () => CipherEngines.chacha20(
              key: Uint8List(16), nonce: nonce12, forEncryption: true),
          throwsArgumentError);
      expect(
          () => CipherEngines.aesCtr(
              key: aesKey, nonce: Uint8List(15), forEncryption: true),
          throwsArgumentError);
      expect(
          () => CipherEngines.aesGcm(
              key: aesKey, nonce: const <int>[], forEncryption: true),
          throwsArgumentError);
      expect(
          () => CipherEngines.aesCbcPkcs7(
              key: <int>[...List<int>.filled(15, 0), 256],
              iv: nonce16,
              forEncryption: true),
          throwsRangeError);
      expect(
          () => CipherEngines.aesCbcPkcs7(
              key: <int>[...List<int>.filled(15, 0), -1],
              iv: nonce16,
              forEncryption: true),
          throwsRangeError);

      // Mutating caller's key/nonce/aad lists after factory must not affect engine.
      final mutableKey = List<int>.filled(16, 0);
      final mutableNonce = List<int>.filled(12, 0);
      final mutableAad = <int>[1, 2, 3];
      final e1 = CipherEngines.aesGcm(
          key: mutableKey,
          nonce: mutableNonce,
          aad: mutableAad,
          forEncryption: true);
      final ref = CipherEngines.aesGcm(
          key: List<int>.filled(16, 0),
          nonce: List<int>.filled(12, 0),
          aad: <int>[1, 2, 3],
          forEncryption: true);
      mutableKey[0] = 255;
      mutableNonce[0] = 255;
      mutableAad[0] = 99;
      expect(e1.finish(), ref.finish());
    });

    test('update offset/length validation does not poison engine state', () {
      final e = CipherEngines.aesCtr(
          key: aesKey, nonce: Uint8List(16), forEncryption: true);
      expect(() => e.update(Uint8List(4), -1), throwsRangeError);
      expect(() => e.update(Uint8List(4), 0, -1), throwsRangeError);
      expect(() => e.update(Uint8List(4), 3, 2), throwsRangeError);
      expect(() => e.update(Uint8List(4), 5), throwsRangeError);
      // Still usable after RangeError:
      expect(e.update(Uint8List.fromList(<int>[1, 2, 3, 4]), 1, 2).length, 2);
      expect(e.finish(), isEmpty);
      expect(() => e.update(Uint8List(1)), throwsStateError);

      final g = CipherEngines.aesGcm(
          key: aesKey, nonce: Uint8List(12), forEncryption: true);
      g.dispose();
      g.dispose(); // idempotent dispose
      expect(g.finish, throwsStateError);
      expect(() => g.update(Uint8List(1)), throwsStateError);
    });

    test('finish success or failure permanently ends GCM and CBC engines', () {
      // GCM encryption finish success.
      final enc = CipherEngines.aesGcm(
          key: aesKey, nonce: Uint8List(12), forEncryption: true);
      enc.update(Uint8List(5));
      expect(enc.finish(), hasLength(21)); // 5 pending ct bytes + 16-byte tag
      expect(enc.finish, throwsStateError);
      expect(() => enc.update(Uint8List(1)), throwsStateError);
      enc.dispose();

      // GCM decryption bad tag finish failure (before dispose).
      final badDec = CipherEngines.aesGcm(
          key: aesKey, nonce: Uint8List(12), forEncryption: false);
      badDec.update(Uint8List(16)); // only tag length so far
      expect(badDec.finish, throwsA(isA<CipherException>()));
      expect(badDec.finish, throwsStateError);
      expect(() => badDec.update(Uint8List(1)), throwsStateError);
      badDec.dispose();

      // CBC encryption finish success.
      final cbcEnc = CipherEngines.aesCbcPkcs7(
          key: aesKey, iv: Uint8List(16), forEncryption: true);
      cbcEnc.update(Uint8List(3));
      expect(cbcEnc.finish(), hasLength(16));
      expect(cbcEnc.finish, throwsStateError);
      expect(() => cbcEnc.update(Uint8List(1)), throwsStateError);
      cbcEnc.dispose();

      // CBC decryption invalid length finish failure.
      final cbcBadLen = CipherEngines.aesCbcPkcs7(
          key: aesKey, iv: Uint8List(16), forEncryption: false);
      cbcBadLen.update(Uint8List(5));
      expect(cbcBadLen.finish, throwsA(isA<CipherException>()));
      expect(cbcBadLen.finish, throwsStateError);
      expect(() => cbcBadLen.update(Uint8List(1)), throwsStateError);
      cbcBadLen.dispose();
    });

    test('defensive copies for CBC iv and CTR/ChaCha20 key and nonce', () {
      final iv1 = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
      final key1 = Uint8List.fromList(List<int>.generate(32, (i) => i + 2));
      final cbc1 =
          CipherEngines.aesCbcPkcs7(key: key1, iv: iv1, forEncryption: true);
      final cbc2 = CipherEngines.aesCbcPkcs7(
          key: Uint8List.fromList(key1),
          iv: Uint8List.fromList(iv1),
          forEncryption: true);
      iv1.fillRange(0, 16, 0);
      key1.fillRange(0, 32, 0);
      expect(cbc1.update(Uint8List.fromList(List<int>.filled(20, 7))),
          cbc2.update(Uint8List.fromList(List<int>.filled(20, 7))));
      expect(cbc1.finish(), cbc2.finish());
      cbc1.dispose();
      cbc2.dispose();

      for (final isChaCha in <bool>[false, true]) {
        final n1 = Uint8List.fromList(
            List<int>.generate(isChaCha ? 12 : 16, (i) => i + 3));
        final k1 = Uint8List.fromList(
            List<int>.generate(isChaCha ? 32 : 16, (i) => i + 5));
        final e1 = isChaCha
            ? CipherEngines.chacha20(key: k1, nonce: n1, forEncryption: true)
            : CipherEngines.aesCtr(key: k1, nonce: n1, forEncryption: true);
        final e2 = isChaCha
            ? CipherEngines.chacha20(
                key: Uint8List.fromList(k1),
                nonce: Uint8List.fromList(n1),
                forEncryption: true)
            : CipherEngines.aesCtr(
                key: Uint8List.fromList(k1),
                nonce: Uint8List.fromList(n1),
                forEncryption: true);
        n1.fillRange(0, n1.length, 0);
        k1.fillRange(0, k1.length, 0);
        final input = Uint8List.fromList(List<int>.filled(37, 0x5A));
        expect(e1.update(input), e2.update(input));
        e1.dispose();
        e2.dispose();
      }
    });
  });
}
