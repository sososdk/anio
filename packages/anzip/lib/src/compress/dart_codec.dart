import 'compression_engine.dart';
import 'deflate.dart';
import 'inflate.dart';

/// Pure Dart compression codec using [DartInflateEngine] and
/// [DartDeflateEngine].
final class DartCompressionCodec implements CompressionCodec {
  /// Creates a pure Dart codec.
  const DartCompressionCodec();

  @override
  InflateEngine createInflater() => DartInflateEngine();

  @override
  DeflateEngine createDeflater(int level) => DartDeflateEngine(level);
}
