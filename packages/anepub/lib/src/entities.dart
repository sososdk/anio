part of '../anepub.dart';

/// Type of a navigation item in the book's navigation tree.
enum EpubNavigationItemType {
  /// A text header without a target link.
  header,

  /// A navigation link to content.
  link,
}

/// A navigation link pointing to a content file and optional anchor.
class EpubNavigationItemLink {
  /// Creates a navigation link.
  EpubNavigationItemLink({
    required this.contentFileUrl,
    required this.contentFilePath,
    this.anchor,
  }) {
    if (!_isLocalPath(contentFileUrl)) {
      throw ArgumentError.value(
        contentFileUrl,
        'contentFileUrl',
        'must be a local EPUB path',
      );
    }
  }

  /// Creates a navigation link from [href] relative to [baseDirectoryPath].
  factory EpubNavigationItemLink.fromHref(
    String href,
    String baseDirectoryPath,
  ) {
    if (!_isLocalPath(href)) {
      throw ArgumentError.value(href, 'href', 'must be a local EPUB path');
    }
    final parsed = _parseHref(href);
    return EpubNavigationItemLink(
      contentFileUrl: parsed.path,
      contentFilePath: _combinePath(baseDirectoryPath, parsed.path),
      anchor: parsed.anchor,
    );
  }

  /// File path portion of the link URL (without anchor).
  final String contentFileUrl;

  /// Absolute file path within the EPUB archive.
  final String contentFilePath;

  /// Optional anchor fragment.
  final String? anchor;

  @override
  String toString() =>
      anchor == null ? contentFilePath : '$contentFilePath#$anchor';
}

/// An eager navigation item with loaded content file.
class EpubNavigationItem {
  /// Creates a navigation item.
  const EpubNavigationItem({
    required this.type,
    required this.title,
    this.link,
    this.contentFile,
    this.nestedItems = const [],
  });

  /// Item type.
  final EpubNavigationItemType type;

  /// Item title.
  final String title;

  /// Optional link.
  final EpubNavigationItemLink? link;

  /// Loaded content file referenced by [link], if any.
  final EpubLocalTextContentFile? contentFile;

  /// Nested child items.
  final List<EpubNavigationItem> nestedItems;

  @override
  String toString() =>
      'EpubNavigationItem(type: $type, title: $title, nested: ${nestedItems.length})';
}

/// A lazy navigation item with a content file reference.
class EpubNavigationItemRef {
  /// Creates a navigation item reference.
  const EpubNavigationItemRef({
    required this.type,
    required this.title,
    this.link,
    this.contentFileRef,
    this.nestedItems = const [],
  });

  /// Item type.
  final EpubNavigationItemType type;

  /// Item title.
  final String title;

  /// Optional link.
  final EpubNavigationItemLink? link;

  /// Reference to the content file referenced by [link], if any.
  final EpubLocalTextContentFileRef? contentFileRef;

  /// Nested child items.
  final List<EpubNavigationItemRef> nestedItems;

  @override
  String toString() =>
      'EpubNavigationItemRef(type: $type, title: $title, nested: ${nestedItems.length})';
}

/// An EPUB book with all content loaded into memory.
class EpubBook {
  /// Creates an eager EPUB book.
  EpubBook({
    required this.title,
    required this.author,
    List<String> authorList = const [],
    this.description,
    this.coverImage,
    List<EpubLocalTextContentFile> readingOrder = const [],
    List<EpubNavigationItem>? navigation,
    required this.schema,
    required this.content,
  }) : authorList = List<String>.unmodifiable(authorList),
       readingOrder = List<EpubLocalTextContentFile>.unmodifiable(readingOrder),
       navigation = navigation == null
           ? null
           : List<EpubNavigationItem>.unmodifiable(navigation);

  /// Book title (first `dc:title`, or empty).
  final String title;

  /// Comma-separated author names.
  final String author;

  /// Author names.
  final List<String> authorList;

  /// Book description (first `dc:description`), if any.
  final String? description;

  /// Cover image bytes, if a cover was detected and loaded.
  final Uint8List? coverImage;

  /// Text content files in spine reading order.
  final List<EpubLocalTextContentFile> readingOrder;

  /// Navigation tree, or `null` when no navigation document exists.
  final List<EpubNavigationItem>? navigation;

  /// Parsed schema.
  final EpubSchema schema;

  /// All loaded content files.
  final EpubContent content;

  @override
  String toString() => 'EpubBook(title: $title, authors: $authorList)';
}

/// A lazy EPUB book reference that holds an archive handle for on-demand reads.
class EpubBookRef implements AsyncCloseable {
  /// Creates a book reference (internal; used by [EpubReader]).
  EpubBookRef._({
    required this.title,
    required this.author,
    required List<String> authorList,
    this.description,
    required this.schema,
    required this.content,
    required this.options,
    required this._readCover,
    required this._readReadingOrder,
    required this._readNavigation,
    required this._closeArchive,
  }) : authorList = List<String>.unmodifiable(authorList);

  /// Book title (first `dc:title`, or empty).
  final String title;

  /// Comma-separated author names.
  final String author;

  /// Author names.
  final List<String> authorList;

  /// Book description (first `dc:description`), if any.
  final String? description;

  /// Parsed schema.
  final EpubSchema schema;

  /// Content file references.
  final EpubContentRef content;

  /// Reader options used to open the book.
  final EpubReaderOptions options;

  final Future<Uint8List?> Function() _readCover;
  final Future<List<EpubLocalTextContentFileRef>> Function() _readReadingOrder;
  final Future<List<EpubNavigationItemRef>?> Function() _readNavigation;
  final Future<void> Function() _closeArchive;

  bool _closed = false;
  Future<void>? _closeFuture;

  /// Whether this reference has been closed.
  bool get isClosed => _closed;

  /// Loads the cover image bytes, or returns `null` if no cover exists.
  Future<Uint8List?> readCover() {
    _checkOpen();
    return _readCover();
  }

  /// Returns text content file references in spine reading order.
  Future<List<EpubLocalTextContentFileRef>> getReadingOrder() {
    _checkOpen();
    return _readReadingOrder();
  }

  /// Builds the navigation tree, or returns `null` when no navigation exists.
  Future<List<EpubNavigationItemRef>?> getNavigation() {
    _checkOpen();
    return _readNavigation();
  }

  void _checkOpen() {
    if (_closed) throw StateError('EpubBookRef is closed');
  }

  /// Closes the underlying EPUB archive. Closing is idempotent.
  @override
  Future<void> close() => _closeFuture ??= _closeImpl();

  Future<void> _closeImpl() async {
    _closed = true;
    await _closeArchive();
  }
}
