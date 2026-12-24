/// An error raised while reading or writing a ZIP archive.
final class ZipException implements Exception {
  /// Creates a ZIP error with [message] and optional context.
  ZipException(this.message, {this.entryName, this.offset, this.cause});

  /// Human-readable description of the failure.
  final String message;

  /// Name of the affected entry, when known.
  final String? entryName;

  /// Byte offset in the archive associated with the failure, when known.
  ///
  /// For multi-disk readers this is an offset in the concatenated logical
  /// byte stream of all parts.
  final int? offset;

  /// Underlying error, when this exception wraps another failure.
  final Object? cause;

  @override
  String toString() {
    final buffer = StringBuffer('ZipException: $message');
    if (entryName != null) buffer.write(' (entry: $entryName)');
    if (offset != null) buffer.write(' (offset: $offset)');
    if (cause != null) buffer.write(' (cause: $cause)');
    return buffer.toString();
  }
}
