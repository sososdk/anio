/// Low-level pure-Dart streaming DEFLATE (RFC 1951) engines and primitives.
///
/// Most callers should use the `Source`/`Sink` wrappers (`InflaterSource`,
/// `DeflaterSink`, `GzipSource`, `GzipSink` and their `Async*` counterparts)
/// exported from `package:anio/anio.dart` instead of driving these engines
/// directly. This entrypoint exposes the engine interfaces and pure-Dart
/// implementations so packages such as `anzip` can build codecs on top of them
/// without importing private `src/` paths.
library;

export 'src/compress/bit_io.dart';
export 'src/compress/compression_engine.dart';
export 'src/compress/deflate.dart';
export 'src/compress/huffman.dart';
export 'src/compress/huffman_builder.dart';
export 'src/compress/inflate.dart';
export 'src/compress/tables.dart';
