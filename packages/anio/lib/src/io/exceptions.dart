part of '../../anio.dart';

/// Thrown when the end of an input is reached before the requested bytes
/// could be read.
class EOFException implements Exception {
  /// Creates an [EOFException] with an optional [message].
  const EOFException([this.message]);

  /// A human-readable description of the error, or `null`.
  final String? message;

  @override
  String toString() =>
      message == null ? 'EOFException' : 'EOFException: $message';
}
