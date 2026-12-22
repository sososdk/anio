part of '../../anfs.dart';

/// Scope helpers for working with a file as a buffered source or sink.
extension FileSystemScopeExtensions on FileSystem {
  /// Opens [file] as a buffered source, runs [action], and closes the source.
  ///
  /// The source is closed even when [action] throws. If [action] throws, its
  /// error is rethrown and any error from closing is ignored; otherwise an
  /// error from closing is rethrown.
  Future<T> read<T>(
    Path file,
    Future<T> Function(AsyncBufferedSource source) action,
  ) async {
    final source = (await this.source(file)).buffer();
    try {
      final result = await action(source);
      await source.close();
      return result;
    } catch (_) {
      try {
        await source.close();
      } catch (_) {
        // Ignore secondary close errors; the original error is rethrown.
      }
      rethrow;
    }
  }

  /// Opens [file] as a buffered sink, runs [action], and closes the sink.
  ///
  /// The sink is closed even when [action] throws; closing writes any bytes
  /// still buffered. If [action] throws, its error is rethrown and any error
  /// from closing is ignored; otherwise an error from closing is rethrown.
  Future<T> write<T>(
    Path file,
    Future<T> Function(AsyncBufferedSink sink) action,
  ) async {
    final sink = (await this.sink(file)).buffer();
    try {
      final result = await action(sink);
      await sink.close();
      return result;
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {
        // Ignore secondary close errors; the original error is rethrown.
      }
      rethrow;
    }
  }
}
