part of '../../anio.dart';

/// An input/output boundary failure.
class IOException implements Exception {
  /// Creates an [IOException] with an optional [message].
  const IOException([this.message]);

  /// A human-readable description of the error, or `null`.
  final String? message;

  @override
  String toString() =>
      message == null ? 'IOException' : 'IOException: $message';
}

/// Thrown when the end of an input is reached before the requested bytes
/// could be read.
class EOFException extends IOException {
  /// Creates an [EOFException] with an optional [message].
  const EOFException([super.message]);

  @override
  String toString() =>
      message == null ? 'EOFException' : 'EOFException: $message';
}
