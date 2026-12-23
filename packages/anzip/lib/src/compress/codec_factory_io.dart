import 'compression_engine.dart';
import 'zlib_codec.dart';

/// Creates the default compression codec for platforms with `dart:io`.
CompressionCodec createCodec() => const ZlibCompressionCodec();
