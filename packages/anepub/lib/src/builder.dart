part of '../anepub.dart';

/// A chapter used with [EpubBookBuilder].
class EpubChapter {
  /// Creates a chapter.
  ///
  /// [content] is an XHTML body fragment; the writer wraps it in a complete
  /// XHTML document. [href] is a decoded literal path relative to the book
  /// content directory (`OEBPS`), for example `text/chapter 1.xhtml`; it may
  /// contain spaces or non-ASCII characters and must not be
  /// percent-encoded. When omitted a path such as `text/chapter_1.xhtml` is
  /// chosen. The writer percent-encodes hrefs when serializing OPF/navigation
  /// documents.
  EpubChapter({
    required this.title,
    required this.content,
    this.id,
    this.href,
    List<EpubChapter> children = const [],
    this.includeInNavigation = true,
  }) : children = List<EpubChapter>.unmodifiable(children);

  /// Chapter title (used for XHTML title and navigation).
  final String title;

  /// XHTML body fragment.
  final String content;

  /// Optional manifest/spine ID.
  final String? id;

  /// Optional decoded literal href relative to the content directory.
  ///
  /// Do not percent-encode this value; the writer encodes it when writing OPF,
  /// navigation, and NCX files.
  final String? href;

  /// Nested sub-chapters.
  final List<EpubChapter> children;

  /// Whether this chapter (and its subtree) is included in generated navigation.
  final bool includeInNavigation;
}

final class _BuilderResource {
  _BuilderResource({
    required this.path,
    required this.bytes,
    required this.mediaType,
    this.id,
  });

  final String path;
  final Uint8List bytes;
  final String mediaType;
  final String? id;
}

/// Builder for creating a new EPUB book (EPUB 2 or EPUB 3) for [EpubWriter].
class EpubBookBuilder {
  /// Creates a builder.
  EpubBookBuilder({
    this.version = EpubVersion.epub3,
    String? title,
    List<String> authors = const [],
    String? language,
    this._identifier,
    this._identifierScheme,
    this._publisher,
    this._description,
  }) : _language = language ?? 'en' {
    if (title != null) _titles.add(EpubMetadataTitle(title: title));
    for (final author in authors) {
      _creators.add(EpubMetadataCreator(creator: author));
    }
  }

  /// EPUB version to generate.
  final EpubVersion version;

  final List<EpubMetadataTitle> _titles = [];
  final List<EpubMetadataCreator> _creators = [];
  final List<EpubMetadataContributor> _contributors = [];
  final List<EpubMetadataSubject> _subjects = [];
  final List<EpubMetadataDate> _dates = [];
  final List<EpubMetadataMeta> _metaItems = [];
  final List<EpubMetadataLink> _links = [];
  String _language;
  String? _identifier;
  String? _identifierScheme;
  String? _publisher;
  String? _description;
  final List<EpubChapter> _chapters = [];
  final List<_BuilderResource> _resources = [];
  Uint8List? _coverBytes;
  String? _coverPath;
  String? _coverMediaType;

  /// Replaces the book title.
  void setTitle(String title) {
    _titles
      ..clear()
      ..add(EpubMetadataTitle(title: title));
  }

  /// Adds an additional title.
  void addTitle(String title) => _titles.add(EpubMetadataTitle(title: title));

  /// Adds an author.
  void addAuthor(String name, {String? role, String? fileAs}) {
    _creators.add(
      EpubMetadataCreator(creator: name, role: role, fileAs: fileAs),
    );
  }

  /// Adds a contributor.
  void addContributor(String name, {String? role, String? fileAs}) {
    _contributors.add(
      EpubMetadataContributor(contributor: name, role: role, fileAs: fileAs),
    );
  }

  /// Sets the book language (for example `en`).
  void setLanguage(String language) => _language = language;

  /// Sets the primary identifier (and optional scheme).
  void setIdentifier(String identifier, {String? scheme}) {
    _identifier = identifier;
    _identifierScheme = scheme;
  }

  /// Sets the publisher.
  void setPublisher(String publisher) => _publisher = publisher;

  /// Sets the description.
  void setDescription(String description) => _description = description;

  /// Adds a subject.
  void addSubject(String subject) =>
      _subjects.add(EpubMetadataSubject(subject: subject));

  /// Adds a date metadata item.
  void addDate(String date, {String? event}) =>
      _dates.add(EpubMetadataDate(date: date, event: event));

  /// Adds a generic metadata `meta` item.
  void addMeta({
    String? name,
    required String content,
    String? id,
    String? refines,
    String? property,
    String? scheme,
  }) {
    _metaItems.add(
      EpubMetadataMeta(
        name: name,
        content: content,
        id: id,
        refines: refines,
        property: property,
        scheme: scheme,
      ),
    );
  }

  /// Adds a metadata `link` item.
  void addLink({
    required String href,
    String? id,
    String? mediaType,
    List<EpubMetadataLinkProperty> properties = const [],
    String? refines,
    List<EpubMetadataLinkRelationship> relationships = const [],
    String? hrefLanguage,
  }) {
    _links.add(
      EpubMetadataLink(
        href: href,
        id: id,
        mediaType: mediaType,
        properties: properties,
        refines: refines,
        relationships: relationships,
        hrefLanguage: hrefLanguage,
      ),
    );
  }

  /// Adds a chapter (and its nested children).
  void addChapter(EpubChapter chapter) => _chapters.add(chapter);

  /// Adds a binary resource at [path] (a decoded literal path relative to the
  /// content directory; do not percent-encode it).
  void addResource(
    String path,
    List<int> bytes, {
    String? mediaType,
    String? id,
  }) {
    final normalized = _validateResourcePath(path);
    _resources.add(
      _BuilderResource(
        path: normalized,
        bytes: Uint8List.fromList(bytes),
        mediaType: mediaType ?? _mediaTypeFromPath(normalized),
        id: id,
      ),
    );
  }

  /// Adds a UTF-8 text resource at [path] (a decoded literal path relative to
  /// the content directory; do not percent-encode it).
  void addTextResource(
    String path,
    String text, {
    String? mediaType,
    String? id,
  }) {
    final normalized = _validateResourcePath(path);
    addResource(
      normalized,
      utf8.encode(text),
      mediaType: mediaType ?? _mediaTypeFromPath(normalized),
      id: id,
    );
  }

  /// Sets the cover image at [path] (a decoded literal path relative to the
  /// content directory; do not percent-encode it).
  void setCover(
    List<int> bytes, {
    String path = 'cover.jpg',
    String? mediaType,
  }) {
    final normalized = _validateResourcePath(path);
    _coverBytes = Uint8List.fromList(bytes);
    _coverPath = normalized;
    _coverMediaType = mediaType ?? _mediaTypeFromPath(normalized);
  }

  /// Builds the eager [EpubBook] model.
  EpubBook build() {
    if (_titles.isEmpty || _titles.first.title.trim().isEmpty) {
      throw const EpubWriteException('Book title is required.');
    }
    if (_language.trim().isEmpty) {
      throw const EpubWriteException('Book language is required.');
    }
    final identifier = _identifier?.trim();
    final effectiveIdentifier = identifier == null || identifier.isEmpty
        ? 'urn:uuid:${_randomUuid()}'
        : identifier;
    const contentDirectoryPath = 'OEBPS';
    final manifestItems = <EpubManifestItem>[];
    final usedIds = <String>{};
    for (final meta in _metaItems) {
      if (meta.id != null && meta.id!.isNotEmpty) usedIds.add(meta.id!);
    }
    for (final link in _links) {
      if (link.id != null && link.id!.isNotEmpty) usedIds.add(link.id!);
    }
    var identifierId = 'pub-id';
    var identifierSuffix = 1;
    while (!usedIds.add(identifierId)) {
      identifierId = 'pub-id-${identifierSuffix++}';
    }
    final usedHrefs = <String>{};
    final chapterFiles =
        <EpubChapter, ({String id, String href, String path})>{};
    var chapterIndex = 0;

    void assignChapters(List<EpubChapter> chapters) {
      for (final chapter in chapters) {
        chapterIndex++;
        final String id;
        final explicitId = chapter.id;
        if (explicitId != null) {
          id = explicitId;
          if (!usedIds.add(id)) {
            throw EpubWriteException('Duplicate chapter ID "$id".');
          }
        } else {
          var candidate = 'chapter-$chapterIndex';
          var suffix = 1;
          while (!usedIds.add(candidate)) {
            candidate = 'chapter-$chapterIndex-${suffix++}';
          }
          id = candidate;
        }
        final href = _validateResourcePath(
          chapter.href ?? 'text/chapter_$chapterIndex.xhtml',
        );
        if (!usedHrefs.add(href)) {
          throw EpubWriteException('Duplicate chapter href "$href".');
        }
        chapterFiles[chapter] = (
          id: id,
          href: href,
          path: _combinePath(contentDirectoryPath, href),
        );
        assignChapters(chapter.children);
      }
    }

    assignChapters(_chapters);

    final textFiles = <String, EpubLocalTextContentFile>{};
    final byteFiles = <String, EpubLocalByteContentFile>{};
    final htmlLocal = <EpubLocalTextContentFile>[];
    final cssLocal = <EpubLocalTextContentFile>[];
    final imagesLocal = <EpubLocalByteContentFile>[];
    final fontsLocal = <EpubLocalByteContentFile>[];
    final audioLocal = <EpubLocalByteContentFile>[];
    final allLocal = <EpubLocalContentFile>[];
    final readingOrder = <EpubLocalTextContentFile>[];

    for (final chapter in _flattenChapters(_chapters)) {
      final info = chapterFiles[chapter]!;
      final xhtml =
          '${_xmlDeclaration()}\n'
          '<!DOCTYPE html>\n'
          '<html xmlns="http://www.w3.org/1999/xhtml">'
          '<head><title>${_escapeXmlText(chapter.title)}</title></head>'
          '<body>${chapter.content}</body></html>';
      final file = EpubLocalTextContentFile(
        key: info.href,
        contentType: EpubContentType.xhtml11,
        contentMimeType: 'application/xhtml+xml',
        filePath: info.path,
        content: xhtml,
      );
      textFiles[info.path] = file;
      htmlLocal.add(file);
      allLocal.add(file);
      readingOrder.add(file);
      manifestItems.add(
        EpubManifestItem(
          id: info.id,
          href: info.href,
          mediaType: 'application/xhtml+xml',
        ),
      );
    }

    var generatedResourceId = 0;
    void addResourceItem(
      String path,
      Uint8List bytes,
      String mediaType, {
      String? id,
      List<EpubManifestProperty> properties = const [],
    }) {
      final normalized = _validateResourcePath(path);
      final fullPath = _combinePath(contentDirectoryPath, normalized);
      if (textFiles.containsKey(fullPath) || byteFiles.containsKey(fullPath)) {
        throw EpubWriteException('Duplicate resource path "$normalized".');
      }
      String itemId;
      if (id != null && id.isNotEmpty) {
        itemId = id;
        if (!usedIds.add(itemId)) {
          throw EpubWriteException('Duplicate manifest ID "$itemId".');
        }
      } else {
        do {
          generatedResourceId++;
          itemId = 'resource-$generatedResourceId';
        } while (!usedIds.add(itemId));
      }
      if (!usedHrefs.add(normalized)) {
        throw EpubWriteException('Duplicate resource href "$normalized".');
      }
      final contentType = _contentTypeFromMimeType(mediaType);
      if (_isTextContentType(contentType)) {
        final file = EpubLocalTextContentFile(
          key: normalized,
          contentType: contentType,
          contentMimeType: mediaType,
          filePath: fullPath,
          content: _decodeUtf8(bytes),
        );
        textFiles[fullPath] = file;
        allLocal.add(file);
        if (contentType == EpubContentType.css) cssLocal.add(file);
        if (contentType == EpubContentType.xhtml11) htmlLocal.add(file);
      } else {
        final file = EpubLocalByteContentFile(
          key: normalized,
          contentType: contentType,
          contentMimeType: mediaType,
          filePath: fullPath,
          content: bytes,
        );
        byteFiles[fullPath] = file;
        allLocal.add(file);
        if (_isImageContentType(contentType)) imagesLocal.add(file);
        if (_isFontContentType(contentType)) fontsLocal.add(file);
        if (_isAudioContentType(contentType)) audioLocal.add(file);
      }
      manifestItems.add(
        EpubManifestItem(
          id: itemId,
          href: normalized,
          mediaType: mediaType,
          properties: properties,
        ),
      );
    }

    for (final resource in _resources) {
      addResourceItem(
        resource.path,
        resource.bytes,
        resource.mediaType,
        id: resource.id,
      );
    }

    EpubLocalByteContentFile? coverFile;
    String? coverItemId;
    if (_coverBytes != null && _coverPath != null) {
      final coverPath = _validateResourcePath(_coverPath!);
      final coverMediaType = _coverMediaType ?? _mediaTypeFromPath(coverPath);
      var coverId = 'cover-image';
      var coverSuffix = 1;
      while (usedIds.contains(coverId)) {
        coverId = 'cover-image-${coverSuffix++}';
      }
      addResourceItem(
        coverPath,
        _coverBytes!,
        coverMediaType,
        id: coverId,
        properties: version.isEpub3
            ? const [EpubManifestProperty.coverImage]
            : const [],
      );
      coverItemId = coverId;
      coverFile = byteFiles[_combinePath(contentDirectoryPath, coverPath)];
    }

    final metaItems = <EpubMetadataMeta>[..._metaItems];
    if (version.isEpub2 && coverFile != null) {
      metaItems.add(EpubMetadataMeta(name: 'cover', content: coverItemId!));
    }

    final metadata = EpubMetadata(
      titles: List<EpubMetadataTitle>.unmodifiable(_titles),
      creators: List<EpubMetadataCreator>.unmodifiable(_creators),
      subjects: List<EpubMetadataSubject>.unmodifiable(_subjects),
      descriptions: _description == null
          ? const []
          : List<EpubMetadataDescription>.unmodifiable([
              EpubMetadataDescription(description: _description!),
            ]),
      publishers: _publisher == null
          ? const []
          : List<EpubMetadataPublisher>.unmodifiable([
              EpubMetadataPublisher(publisher: _publisher!),
            ]),
      contributors: List<EpubMetadataContributor>.unmodifiable(_contributors),
      dates: List<EpubMetadataDate>.unmodifiable(_dates),
      identifiers: List<EpubMetadataIdentifier>.unmodifiable([
        EpubMetadataIdentifier(
          identifier: effectiveIdentifier,
          id: identifierId,
          scheme: _identifierScheme,
        ),
      ]),
      languages: List<EpubMetadataLanguage>.unmodifiable([
        EpubMetadataLanguage(language: _language),
      ]),
      links: List<EpubMetadataLink>.unmodifiable(_links),
      metaItems: List<EpubMetadataMeta>.unmodifiable(metaItems),
    );

    final spineItems = <EpubSpineItemRef>[
      for (final chapter in _flattenChapters(_chapters))
        EpubSpineItemRef(idRef: chapterFiles[chapter]!.id),
    ];
    final package = EpubPackage(
      uniqueIdentifier: identifierId,
      epubVersion: version,
      metadata: metadata,
      manifest: EpubManifest(
        items: List<EpubManifestItem>.unmodifiable(manifestItems),
      ),
      spine: EpubSpine(
        toc: version.isEpub2 ? 'ncx' : null,
        items: List<EpubSpineItemRef>.unmodifiable(spineItems),
      ),
    );
    final schema = EpubSchema(
      package: package,
      packageFilePath: _combinePath(contentDirectoryPath, 'content.opf'),
      contentDirectoryPath: contentDirectoryPath,
    );
    final navigation = <EpubNavigationItem>[];
    void addNav(List<EpubChapter> chapters, List<EpubNavigationItem> target) {
      for (final chapter in chapters) {
        if (!chapter.includeInNavigation) continue;
        final info = chapterFiles[chapter]!;
        final nested = <EpubNavigationItem>[];
        addNav(chapter.children, nested);
        target.add(
          EpubNavigationItem(
            type: EpubNavigationItemType.link,
            title: chapter.title,
            link: EpubNavigationItemLink(
              contentFileUrl: info.href,
              contentFilePath: info.path,
            ),
            contentFile: readingOrder.firstWhere(
              (file) => file.filePath == info.path,
            ),
            nestedItems: List<EpubNavigationItem>.unmodifiable(nested),
          ),
        );
      }
    }

    addNav(_chapters, navigation);
    final content = EpubContent(
      cover: coverFile,
      html: EpubContentCollection(local: htmlLocal),
      css: EpubContentCollection(local: cssLocal),
      images: EpubContentCollection(local: imagesLocal),
      fonts: EpubContentCollection(local: fontsLocal),
      audio: EpubContentCollection(local: audioLocal),
      allFiles: EpubContentCollection(local: allLocal),
    );
    final authorList = _creators.map((creator) => creator.creator).toList();
    return EpubBook(
      title: _titles.first.title,
      author: authorList.join(', '),
      authorList: authorList,
      description: _description,
      coverImage: coverFile?.content,
      readingOrder: readingOrder,
      navigation: List<EpubNavigationItem>.unmodifiable(navigation),
      schema: schema,
      content: content,
    );
  }
}

List<EpubChapter> _flattenChapters(List<EpubChapter> chapters) {
  final result = <EpubChapter>[];
  for (final chapter in chapters) {
    result.add(chapter);
    result.addAll(_flattenChapters(chapter.children));
  }
  return result;
}

String _validateResourcePath(String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty) {
    throw ArgumentError.value(path, 'path', 'must not be empty');
  }
  if (trimmed.startsWith('/') ||
      trimmed.startsWith('\\') ||
      trimmed.contains('\\') ||
      trimmed.codeUnits.any(_isControlCodeUnit)) {
    throw ArgumentError.value(path, 'path', 'must be a relative POSIX path');
  }
  final segments = trimmed.split('/');
  if (segments.any((segment) => segment.isEmpty || segment == '..')) {
    throw ArgumentError.value(
      path,
      'path',
      'must not contain empty or .. segments',
    );
  }
  return _normalizeSegments(trimmed);
}

String _randomUuid() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int start, int end) => bytes
      .sublist(start, end)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}
