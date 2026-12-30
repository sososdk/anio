/// Pure Dart ZIP archive reader and writer integrated with `anio`.
///
/// Supports Store and Deflate compression, ZIP64, UTF-8 and CP437 names,
/// random-access entry reads (including multi-disk parts and ZipCrypto / WinZip
/// AES decryption), sequential non-seekable stream reads (including decryption),
/// streaming writes and rewrites (including per-entry ZipCrypto / WinZip AES
/// encryption), and CRC32 verification.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anio/compression.dart';

import 'src/compress/codec_factory.dart';
import 'src/crc32.dart';
import 'src/zip/aes_ctr_counter.dart';
import 'src/zip/zip_exception.dart';
import 'src/zip/zip_format_encoding.dart';

import 'package:pointycastle/api.dart' show KeyParameter;
import 'package:pointycastle/block/aes.dart' show AESEngine;
import 'package:pointycastle/digests/sha1.dart' show SHA1Digest;
import 'package:pointycastle/key_derivators/api.dart' show Pbkdf2Parameters;
import 'package:pointycastle/key_derivators/pbkdf2.dart'
    show PBKDF2KeyDerivator;
import 'package:pointycastle/macs/hmac.dart' show HMac;

export 'src/zip/zip_exception.dart' show ZipException;

part 'src/zip/zip_types.dart';
part 'src/zip/zip_text.dart';
part 'src/zip/zip_random_access.dart';
part 'src/zip/zip_format.dart';
part 'src/zip/zip_directory.dart';
part 'src/zip/zip_central_directory.dart';
part 'src/zip/zip_reader.dart';
part 'src/zip/zip_entry_source.dart';
part 'src/zip/zip_crypto.dart';
part 'src/zip/zip_stream_reader.dart';
part 'src/zip/zip_writer.dart';
part 'src/zip/zip_encoder.dart';
part 'src/zip/zip_rewriter.dart';
