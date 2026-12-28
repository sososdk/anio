part of '../anepub.dart';

/// Parsed content of all EPUB schema files for a book.
class EpubSchema {
  /// Creates an EPUB schema.
  const EpubSchema({
    required this.package,
    required this.packageFilePath,
    this.epub2Ncx,
    this.epub3NavDocument,
    this.mediaOverlays = const [],
    required this.contentDirectoryPath,
  });

  /// Parsed OPF package.
  final EpubPackage package;

  /// Absolute path of the OPF package document in the EPUB archive.
  final String packageFilePath;

  /// Parsed EPUB 2 NCX document, if present.
  final Epub2Ncx? epub2Ncx;

  /// Parsed EPUB 3 navigation document, if present.
  final Epub3NavDocument? epub3NavDocument;

  /// Parsed SMIL media overlay documents.
  final List<EpubSmil> mediaOverlays;

  /// Directory path of the OPF package, used as the base for manifest hrefs.
  final String contentDirectoryPath;
}
