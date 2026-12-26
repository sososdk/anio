import 'package:anio/compression.dart' show CompressionCodec;
import 'zlib_codec.dart';

/// Creates the default compression codec for platforms with `dart:io`.
CompressionCodec createCodec() => const ZlibCompressionCodec();
