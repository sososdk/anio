import 'compression_engine.dart';
import 'codec_factory_pure.dart'
    if (dart.library.io) 'codec_factory_io.dart'
    as platform;

/// Creates the default raw DEFLATE codec for the current platform.
CompressionCodec createDefaultCompressionCodec() => platform.createCodec();
