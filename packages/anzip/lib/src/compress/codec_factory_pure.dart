import 'package:anio/compression.dart' show CompressionCodec;
import 'dart_codec.dart';

/// Creates the default compression codec for platforms without `dart:io`.
CompressionCodec createCodec() => const DartCompressionCodec();
