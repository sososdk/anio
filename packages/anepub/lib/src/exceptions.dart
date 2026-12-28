part of '../anepub.dart';

/// Base class for all exceptions thrown by this package.
class EpubException implements Exception {
  /// Creates an exception with [message] and optional [cause].
  const EpubException(this.message, {this.cause});

  /// Human-readable error message.
  final String message;

  /// Underlying error, when available.
  final Object? cause;

  @override
  String toString() {
    final buffer = StringBuffer(runtimeType.toString());
    if (message.isNotEmpty) buffer.write(': $message');
    if (cause != null) buffer.write(' ($cause)');
    return buffer.toString();
  }
}

/// Base class for exceptions thrown while reading an EPUB.
class EpubReaderException extends EpubException {
  /// Creates a reader exception.
  const EpubReaderException(super.message, {super.cause});
}

/// Base class for exceptions thrown while writing an EPUB.
class EpubWriterException extends EpubException {
  /// Creates a writer exception.
  const EpubWriterException(super.message, {super.cause});
}

/// The schema file associated with a schema parsing error.
enum EpubSchemaFileType {
  /// Unknown schema file type.
  unknown,

  /// `META-INF/container.xml`.
  metaInfContainer,

  /// OPF package document.
  opfPackage,

  /// EPUB 2 NCX navigation document.
  epub2Ncx,

  /// EPUB 3 navigation document.
  epub3NavDocument,

  /// SMIL media overlay document.
  smil,
}

/// Base class for schema parsing errors.
class EpubSchemaException extends EpubReaderException {
  /// Creates a schema exception.
  const EpubSchemaException(
    super.message, {
    this.schemaFileType = EpubSchemaFileType.unknown,
    super.cause,
  });

  /// The schema file type that caused the error.
  final EpubSchemaFileType schemaFileType;
}

/// Error in the OCF container file (`META-INF/container.xml`).
class EpubContainerException extends EpubSchemaException {
  /// Creates a container exception.
  const EpubContainerException(super.message, {super.cause})
    : super(schemaFileType: EpubSchemaFileType.metaInfContainer);
}

/// Error in the OPF package document.
class EpubPackageException extends EpubSchemaException {
  /// Creates a package exception.
  const EpubPackageException(super.message, {super.cause})
    : super(schemaFileType: EpubSchemaFileType.opfPackage);
}

/// Error in an EPUB 2 NCX document.
class Epub2NcxException extends EpubSchemaException {
  /// Creates an NCX exception.
  const Epub2NcxException(super.message, {super.cause})
    : super(schemaFileType: EpubSchemaFileType.epub2Ncx);
}

/// Error in an EPUB 3 navigation document.
class Epub3NavException extends EpubSchemaException {
  /// Creates an EPUB 3 navigation exception.
  const Epub3NavException(super.message, {super.cause})
    : super(schemaFileType: EpubSchemaFileType.epub3NavDocument);
}

/// Error in a SMIL media overlay document.
class EpubSmilException extends EpubSchemaException {
  /// Creates a SMIL exception.
  const EpubSmilException(super.message, {super.cause})
    : super(schemaFileType: EpubSchemaFileType.smil);
}

/// Error while loading EPUB content files.
class EpubContentException extends EpubReaderException {
  /// Creates a content exception.
  const EpubContentException(super.message, {super.cause});
}

/// Error looking up a content file in a content collection.
class EpubContentCollectionException extends EpubReaderException {
  /// Creates a content collection exception.
  const EpubContentCollectionException(super.message, {super.cause});
}

/// Error looking up a content file reference in a content collection.
class EpubContentCollectionRefException extends EpubReaderException {
  /// Creates a content collection reference exception.
  const EpubContentCollectionRefException(super.message, {super.cause});
}

/// Error while validating or writing an EPUB.
class EpubWriteException extends EpubWriterException {
  /// Creates a write exception.
  const EpubWriteException(super.message, {super.cause});
}
