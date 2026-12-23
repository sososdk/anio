/// Pure Dart ZIP archive reader and writer integrated with `anio`.
///
/// Supports Store and Deflate compression, ZIP64, UTF-8 and CP437 names,
/// random-access entry reads (including multi-disk parts), sequential
/// non-seekable stream reads, streaming writes and rewrites, and CRC32 verification.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anio/anio.dart';

import 'src/compress/codec_factory.dart';
import 'src/compress/compression_engine.dart';
import 'src/compress/inflate.dart';
import 'src/crc32.dart';

part 'src/zip/zip_types.dart';
part 'src/zip/zip_text.dart';
part 'src/zip/zip_random_access.dart';
part 'src/zip/zip_format.dart';
part 'src/zip/zip_directory.dart';
part 'src/zip/zip_reader.dart';
part 'src/zip/zip_entry_source.dart';
part 'src/zip/zip_stream_reader.dart';
part 'src/zip/zip_writer.dart';
part 'src/zip/zip_encoder.dart';
part 'src/zip/zip_rewriter.dart';
