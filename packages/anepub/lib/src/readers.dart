part of '../anepub.dart';

/// Internal archive wrapper around an `anzip` [ZipReader].
final class _EpubArchive {
  _EpubArchive(this.zip, this.options);

  final ZipReader zip;
  final EpubReaderOptions options;

  Future<ZipEntry?> entry(String path) async {
    final exact = await zip.findEntry(path);
    if (exact != null) return exact;
    if (path.contains('%')) {
      final decoded = _tryDecodeFull(path);
      if (decoded != path) {
        final decodedEntry = await zip.findEntry(decoded);
        if (decodedEntry != null) return decodedEntry;
      }
    }
    final encoded = _tryEncodePath(path);
    if (encoded != path) return zip.findEntry(encoded);
    return null;
  }

  Future<Uint8List> readBytes(String path) async {
    try {
      final e = await entry(path);
      if (e == null) {
        throw EpubContentException('EPUB file "$path" not found in archive.');
      }
      final source = await zip.openRead(e);
      return await source.buffer().use((buffer) => buffer.readByteArray());
    } catch (error) {
      if (error is EpubException) rethrow;
      throw EpubContentException(
        'Failed to read EPUB file "$path": $error',
        cause: error,
      );
    }
  }

  Future<void> close() => zip.close();
}

/// Main entry point for opening and reading EPUB books.
final class EpubReader {
  const EpubReader._();

  /// Opens an EPUB book lazily from [bytes].
  ///
  /// The returned [EpubBookRef] owns the parsed archive and must be closed
  /// with [EpubBookRef.close] (or `use`). [bytes] must not be mutated while
  /// the reference is open.
  static Future<EpubBookRef> openBook(
    Uint8List bytes, {
    EpubReaderOptions options = const EpubReaderOptions(),
  }) async {
    final ZipReader zip;
    try {
      zip = await ZipReader.open(ZipRandomAccess.fromBytes(bytes));
    } catch (error) {
      throw EpubReaderException(
        'Invalid EPUB ZIP archive: $error',
        cause: error,
      );
    }
    return _openWithZip(zip, options);
  }

  /// Opens an EPUB book lazily from [bytes].
  static Future<EpubBookRef> openBookFromBytes(
    List<int> bytes, {
    EpubReaderOptions options = const EpubReaderOptions(),
  }) => openBook(
    bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
    options: options,
  );

  /// Opens an EPUB book lazily from a byte [stream].
  ///
  /// The stream is buffered in memory because EPUB archives require random
  /// access to their ZIP directory and entries.
  static Future<EpubBookRef> openBookFromStream(
    Stream<List<int>> stream, {
    EpubReaderOptions options = const EpubReaderOptions(),
  }) async {
    final bytes = await _collectBytes(stream);
    return openBook(bytes, options: options);
  }

  /// Opens an EPUB book lazily from an `anio` [AsyncSource].
  static Future<EpubBookRef> openBookFromSource(
    AsyncSource source, {
    EpubReaderOptions options = const EpubReaderOptions(),
  }) async {
    final bytes = await source.buffer().use((buffer) => buffer.readByteArray());
    return openBook(bytes, options: options);
  }

  /// Opens and fully loads an EPUB book from [bytes].
  static Future<EpubBook> readBook(
    Uint8List bytes, {
    EpubReaderOptions options = const EpubReaderOptions(),
  }) async {
    final ref = await openBook(bytes, options: options);
    return _readAndClose(ref);
  }

  /// Opens and fully loads an EPUB book from [bytes].
  static Future<EpubBook> readBookFromBytes(
    List<int> bytes, {
    EpubReaderOptions options = const EpubReaderOptions(),
  }) => readBook(
    bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
    options: options,
  );

  /// Opens and fully loads an EPUB book from a byte [stream].
  static Future<EpubBook> readBookFromStream(
    Stream<List<int>> stream, {
    EpubReaderOptions options = const EpubReaderOptions(),
  }) async {
    final bytes = await _collectBytes(stream);
    return readBook(bytes, options: options);
  }

  /// Opens and fully loads an EPUB book from an `anio` [AsyncSource].
  static Future<EpubBook> readBookFromSource(
    AsyncSource source, {
    EpubReaderOptions options = const EpubReaderOptions(),
  }) async {
    final bytes = await source.buffer().use((buffer) => buffer.readByteArray());
    return readBook(bytes, options: options);
  }
}

Future<Uint8List> _collectBytes(Stream<List<int>> stream) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (chunk.isNotEmpty) builder.add(chunk);
  }
  return builder.takeBytes();
}

Future<EpubBookRef> _openWithZip(
  ZipReader zip,
  EpubReaderOptions options,
) async {
  try {
    final archive = _EpubArchive(zip, options);
    final schema = await _readSchema(archive, options);
    final content = _buildContentRefs(archive, schema, options);
    final metadata = schema.package.metadata;
    final title = metadata.titles.isEmpty ? '' : metadata.titles.first.title;
    final authorList = metadata.creators
        .map((creator) => creator.creator)
        .toList(growable: false);
    final author = authorList.join(', ');
    final description = metadata.descriptions.isEmpty
        ? null
        : metadata.descriptions.first.description;
    final coverRef = content.cover;
    return EpubBookRef._(
      title: title,
      author: author,
      authorList: authorList,
      description: description,
      schema: schema,
      content: content,
      options: options,
      readCover: () async {
        if (coverRef == null) return null;
        return coverRef.readContentAsBytes();
      },
      readReadingOrder: () => _resolveReadingOrder(schema, content, options),
      readNavigation: () async => _buildNavigation(schema, content, options),
      closeArchive: archive.close,
    );
  } catch (error, stackTrace) {
    try {
      await zip.close();
    } catch (_) {}
    if (error is ZipException) {
      Error.throwWithStackTrace(
        EpubReaderException('Invalid EPUB ZIP archive: $error', cause: error),
        stackTrace,
      );
    }
    Error.throwWithStackTrace(error, stackTrace);
  }
}

Future<EpubBook> _readAndClose(EpubBookRef ref) async {
  EpubBook? book;
  Object? error;
  StackTrace? stackTrace;
  try {
    book = await _readEagerBook(ref);
  } catch (e, st) {
    error = e;
    stackTrace = st;
  }
  try {
    await ref.close();
  } catch (e, st) {
    error ??= e;
    stackTrace ??= st;
  }
  if (error != null) Error.throwWithStackTrace(error, stackTrace!);
  return book!;
}

Future<EpubSchema> _readSchema(
  _EpubArchive archive,
  EpubReaderOptions options,
) async {
  final packageFilePath = await _readPackageFilePath(archive, options);
  final package = await _readPackage(archive, packageFilePath, options);
  final contentDirectoryPath = _getDirectoryPath(packageFilePath ?? '');
  final ncx = await _readNcx(archive, package, contentDirectoryPath, options);
  final navDocument = await _readNavDocument(
    archive,
    package,
    contentDirectoryPath,
    options,
  );
  final mediaOverlays = await _readMediaOverlays(
    archive,
    package,
    contentDirectoryPath,
    options,
  );
  return EpubSchema(
    package: package,
    packageFilePath: packageFilePath ?? '',
    epub2Ncx: ncx,
    epub3NavDocument: navDocument,
    mediaOverlays: mediaOverlays,
    contentDirectoryPath: contentDirectoryPath,
  );
}

Future<String?> _readPackageFilePath(
  _EpubArchive archive,
  EpubReaderOptions options,
) async {
  const path = 'META-INF/container.xml';
  final containerOptions = options.containerFileReaderOptions;
  final entry = await archive.entry(path);
  if (entry == null) {
    if (containerOptions.ignoreMissingContainerFile) return null;
    throw const EpubContainerException(
      'EPUB parsing error: "META-INF/container.xml" not found.',
    );
  }
  final text = await _readSchemaText(archive, path, 'container');
  final XmlDocument document;
  try {
    document = _parseXml(
      text,
      skipXmlHeaders: options.xmlReaderOptions.skipXmlHeaders,
    );
  } catch (error) {
    if (containerOptions.ignoreContainerFileIsNotValidXmlError) return null;
    throw EpubContainerException(
      'EPUB parsing error: "META-INF/container.xml" is not valid XML: $error',
      cause: error,
    );
  }
  final rootFile = document.descendants
      .whereType<XmlElement>()
      .where((element) => _localName(element).toLowerCase() == 'rootfile')
      .firstOrNull;
  final fullPath = rootFile == null ? null : _attr(rootFile, 'full-path');
  if (fullPath == null || fullPath.trim().isEmpty) {
    if (containerOptions.ignoreMissingPackageFilePathError) return null;
    throw const EpubContainerException(
      'EPUB parsing error: root file path not found in container.xml.',
    );
  }
  return _tryDecodeFull(fullPath.trim());
}

Future<String> _readSchemaText(
  _EpubArchive archive,
  String path,
  String kind,
) async {
  try {
    return _decodeUtf8(await archive.readBytes(path));
  } on EpubContentException catch (error) {
    switch (kind) {
      case 'container':
        throw EpubContainerException(error.message, cause: error.cause);
      case 'package':
        throw EpubContainerException(error.message, cause: error.cause);
      case 'ncx':
        throw Epub2NcxException(error.message, cause: error.cause);
      case 'nav':
        throw Epub3NavException(error.message, cause: error.cause);
      default:
        throw EpubSmilException(error.message, cause: error.cause);
    }
  }
}

EpubPackage _emptyPackage(EpubReaderOptions options) {
  final fallback = options.packageReaderOptions.fallbackEpubVersion;
  return EpubPackage(
    epubVersion: fallback ?? EpubVersion.epub2,
    metadata: const EpubMetadata(),
    manifest: const EpubManifest(),
    spine: const EpubSpine(),
  );
}

Future<EpubPackage> _readPackage(
  _EpubArchive archive,
  String? packageFilePath,
  EpubReaderOptions options,
) async {
  final packageOptions = options.packageReaderOptions;
  if (packageFilePath == null || packageFilePath.isEmpty) {
    if (packageOptions.ignoreMissingPackageFile) {
      return _emptyPackage(options);
    }
    throw const EpubContainerException(
      'EPUB parsing error: package document path is missing.',
    );
  }
  final entry = await archive.entry(packageFilePath);
  if (entry == null) {
    if (packageOptions.ignoreMissingPackageFile) {
      return _emptyPackage(options);
    }
    throw EpubContainerException(
      'EPUB parsing error: package document "$packageFilePath" not found.',
    );
  }
  final text = await _readSchemaText(archive, packageFilePath, 'package');
  final XmlDocument document;
  try {
    document = _parseXml(
      text,
      skipXmlHeaders: options.xmlReaderOptions.skipXmlHeaders,
    );
  } catch (error) {
    if (packageOptions.ignorePackageFileIsNotValidXmlError) {
      return _emptyPackage(options);
    }
    throw EpubContainerException(
      'EPUB parsing error: package document is not valid XML: $error',
      cause: error,
    );
  }
  final packageElement = document.descendants
      .whereType<XmlElement>()
      .where((element) => _localName(element).toLowerCase() == 'package')
      .firstOrNull;
  if (packageElement == null) {
    if (packageOptions.ignoreMissingPackageNode) {
      return _emptyPackage(options);
    }
    throw const EpubPackageException(
      'EPUB parsing error: package element not found.',
    );
  }
  final versionString = _attr(packageElement, 'version');
  var version = EpubVersion.tryParse(versionString);
  if (version == null) {
    if (packageOptions.fallbackEpubVersion != null) {
      version = packageOptions.fallbackEpubVersion!;
    } else {
      throw EpubPackageException(
        'EPUB parsing error: missing or unsupported EPUB version '
        '"$versionString".',
      );
    }
  }
  final metadataElement = _firstChild(packageElement, 'metadata');
  final metadata = metadataElement == null
      ? (packageOptions.ignoreMissingMetadataNode
            ? const EpubMetadata()
            : throw const EpubPackageException(
                'EPUB parsing error: metadata element not found.',
              ))
      : _parseMetadata(metadataElement, options.metadataReaderOptions);
  final manifestElement = _firstChild(packageElement, 'manifest');
  final manifest = manifestElement == null
      ? (packageOptions.ignoreMissingManifestNode
            ? const EpubManifest()
            : throw const EpubPackageException(
                'EPUB parsing error: manifest element not found.',
              ))
      : _parseManifest(manifestElement, packageOptions);
  final spineElement = _firstChild(packageElement, 'spine');
  final spine = spineElement == null
      ? (packageOptions.ignoreMissingSpineNode
            ? const EpubSpine()
            : throw const EpubPackageException(
                'EPUB parsing error: spine element not found.',
              ))
      : _parseSpine(spineElement, version, packageOptions);
  final guideElement = _firstChild(packageElement, 'guide');
  final guide = guideElement == null
      ? null
      : _parseGuide(guideElement, packageOptions);
  final collections = <EpubCollection>[];
  for (final collectionElement in _children(packageElement, 'collection')) {
    final collection = _parseCollection(
      collectionElement,
      options.metadataReaderOptions,
      packageOptions,
    );
    if (collection != null) collections.add(collection);
  }
  return EpubPackage(
    uniqueIdentifier: _trimOrNull(_attr(packageElement, 'unique-identifier')),
    epubVersion: version,
    metadata: metadata,
    manifest: manifest,
    spine: spine,
    guide: guide,
    collections: List<EpubCollection>.unmodifiable(collections),
    id: _trimOrNull(_attr(packageElement, 'id')),
    textDirection: _parseOptionalDirection(packageElement),
    prefix: _trimOrNull(_attr(packageElement, 'prefix')),
    language: _trimOrNull(_attr(packageElement, 'lang')),
  );
}

EpubTextDirection? _parseOptionalDirection(XmlElement element) {
  final raw = _trimOrNull(_attr(element, 'dir'));
  if (raw == null) return null;
  return EpubTextDirection.parse(raw);
}

EpubMetadata _parseMetadata(
  XmlElement metadataElement,
  MetadataReaderOptions options,
) {
  final metaItems = <EpubMetadataMeta>[];
  for (final metaElement in _children(metadataElement, 'meta')) {
    final contentAttr = _attr(metaElement, 'content');
    final content = contentAttr ?? metaElement.innerText.trim();
    metaItems.add(
      EpubMetadataMeta(
        name: _trimOrNull(_attr(metaElement, 'name')),
        content: content,
        id: _trimOrNull(_attr(metaElement, 'id')),
        refines: _trimOrNull(_attr(metaElement, 'refines')),
        property: _trimOrNull(_attr(metaElement, 'property')),
        scheme: _trimOrNull(_attr(metaElement, 'scheme')),
        textDirection: _parseOptionalDirection(metaElement),
        language: _trimOrNull(_attr(metaElement, 'lang')),
      ),
    );
  }
  String? refined(String? id, String property) {
    if (id == null) return null;
    final target = '#$id';
    for (final meta in metaItems) {
      if (meta.refines == target &&
          (meta.property?.toLowerCase() == property.toLowerCase())) {
        return meta.content;
      }
    }
    return null;
  }

  final titles = <EpubMetadataTitle>[];
  final creators = <EpubMetadataCreator>[];
  final subjects = <EpubMetadataSubject>[];
  final descriptions = <EpubMetadataDescription>[];
  final publishers = <EpubMetadataPublisher>[];
  final contributors = <EpubMetadataContributor>[];
  final dates = <EpubMetadataDate>[];
  final types = <EpubMetadataType>[];
  final formats = <EpubMetadataFormat>[];
  final identifiers = <EpubMetadataIdentifier>[];
  final sources = <EpubMetadataSource>[];
  final languages = <EpubMetadataLanguage>[];
  final relations = <EpubMetadataRelation>[];
  final coverages = <EpubMetadataCoverage>[];
  final rights = <EpubMetadataRights>[];
  final links = <EpubMetadataLink>[];

  for (final element in metadataElement.childElements) {
    final name = _localName(element).toLowerCase();
    final id = _trimOrNull(_attr(element, 'id'));
    final dir = _parseOptionalDirection(element);
    final lang = _trimOrNull(_attr(element, 'lang'));
    final text = element.innerText.trim();
    switch (name) {
      case 'title':
        titles.add(
          EpubMetadataTitle(
            title: text,
            id: id,
            textDirection: dir,
            language: lang,
          ),
        );
      case 'creator':
        creators.add(
          EpubMetadataCreator(
            creator: text,
            id: id,
            fileAs:
                _trimOrNull(_attr(element, 'file-as')) ??
                refined(id, 'file-as'),
            role: _trimOrNull(_attr(element, 'role')) ?? refined(id, 'role'),
            textDirection: dir,
            language: lang,
          ),
        );
      case 'contributor':
        contributors.add(
          EpubMetadataContributor(
            contributor: text,
            id: id,
            fileAs:
                _trimOrNull(_attr(element, 'file-as')) ??
                refined(id, 'file-as'),
            role: _trimOrNull(_attr(element, 'role')) ?? refined(id, 'role'),
            textDirection: dir,
            language: lang,
          ),
        );
      case 'subject':
        subjects.add(
          EpubMetadataSubject(
            subject: text,
            id: id,
            textDirection: dir,
            language: lang,
          ),
        );
      case 'description':
        descriptions.add(
          EpubMetadataDescription(
            description: text,
            id: id,
            textDirection: dir,
            language: lang,
          ),
        );
      case 'publisher':
        publishers.add(
          EpubMetadataPublisher(
            publisher: text,
            id: id,
            textDirection: dir,
            language: lang,
          ),
        );
      case 'date':
        dates.add(
          EpubMetadataDate(
            date: text,
            id: id,
            event: _trimOrNull(_attr(element, 'event')) ?? refined(id, 'event'),
          ),
        );
      case 'type':
        types.add(EpubMetadataType(type: text, id: id));
      case 'format':
        formats.add(EpubMetadataFormat(format: text, id: id));
      case 'identifier':
        identifiers.add(
          EpubMetadataIdentifier(
            identifier: text,
            id: id,
            scheme:
                _trimOrNull(_attr(element, 'scheme')) ??
                refined(id, 'identifier-type'),
          ),
        );
      case 'source':
        sources.add(EpubMetadataSource(source: text, id: id));
      case 'language':
        languages.add(EpubMetadataLanguage(language: text, id: id));
      case 'relation':
        relations.add(
          EpubMetadataRelation(
            relation: text,
            id: id,
            textDirection: dir,
            language: lang,
          ),
        );
      case 'coverage':
        coverages.add(
          EpubMetadataCoverage(
            coverage: text,
            id: id,
            textDirection: dir,
            language: lang,
          ),
        );
      case 'rights':
        rights.add(
          EpubMetadataRights(
            rights: text,
            id: id,
            textDirection: dir,
            language: lang,
          ),
        );
      case 'link':
        final href = _trimOrNull(_attr(element, 'href'));
        if (href == null) {
          if (options.skipLinksWithoutHrefs) continue;
          throw const EpubPackageException(
            'EPUB parsing error: metadata link element is missing href.',
          );
        }
        final relAttr = _attr(element, 'rel');
        if (relAttr == null && !options.ignoreLinkWithoutRelError) {
          throw const EpubPackageException(
            'EPUB parsing error: metadata link element is missing rel.',
          );
        }
        links.add(
          EpubMetadataLink(
            href: href,
            id: id,
            mediaType: _trimOrNull(_attr(element, 'media-type')),
            properties: EpubMetadataLinkProperty.parseList(
              _attr(element, 'properties'),
            ),
            unknownProperties: _unknownTokens(
              _attr(element, 'properties'),
              (token) =>
                  EpubMetadataLinkProperty.parse(token) ==
                  EpubMetadataLinkProperty.unknown,
            ),
            refines: _trimOrNull(_attr(element, 'refines')),
            relationships: EpubMetadataLinkRelationship.parseList(relAttr),
            unknownRelationships: _unknownTokens(
              relAttr,
              (token) =>
                  EpubMetadataLinkRelationship.parse(token) ==
                  EpubMetadataLinkRelationship.unknown,
            ),
            hrefLanguage: _trimOrNull(_attr(element, 'hreflang')),
          ),
        );
    }
  }
  return EpubMetadata(
    titles: List<EpubMetadataTitle>.unmodifiable(titles),
    creators: List<EpubMetadataCreator>.unmodifiable(creators),
    subjects: List<EpubMetadataSubject>.unmodifiable(subjects),
    descriptions: List<EpubMetadataDescription>.unmodifiable(descriptions),
    publishers: List<EpubMetadataPublisher>.unmodifiable(publishers),
    contributors: List<EpubMetadataContributor>.unmodifiable(contributors),
    dates: List<EpubMetadataDate>.unmodifiable(dates),
    types: List<EpubMetadataType>.unmodifiable(types),
    formats: List<EpubMetadataFormat>.unmodifiable(formats),
    identifiers: List<EpubMetadataIdentifier>.unmodifiable(identifiers),
    sources: List<EpubMetadataSource>.unmodifiable(sources),
    languages: List<EpubMetadataLanguage>.unmodifiable(languages),
    relations: List<EpubMetadataRelation>.unmodifiable(relations),
    coverages: List<EpubMetadataCoverage>.unmodifiable(coverages),
    rights: List<EpubMetadataRights>.unmodifiable(rights),
    links: List<EpubMetadataLink>.unmodifiable(links),
    metaItems: List<EpubMetadataMeta>.unmodifiable(metaItems),
  );
}

EpubManifest _parseManifest(
  XmlElement manifestElement,
  PackageReaderOptions options,
) {
  final items = <EpubManifestItem>[];
  final ids = <String>{};
  final hrefs = <String>{};
  for (final itemElement in _children(manifestElement, 'item')) {
    final id = _trimOrNull(_attr(itemElement, 'id'));
    final rawHref = _trimOrNull(_attr(itemElement, 'href'));
    final mediaType = _trimOrNull(_attr(itemElement, 'media-type'));
    if (id == null || rawHref == null || mediaType == null) {
      if (options.skipInvalidManifestItems) continue;
      throw const EpubPackageException(
        'EPUB parsing error: manifest item is missing id, href, or '
        'media-type.',
      );
    }
    final href = _tryDecodeFull(rawHref);
    if (!ids.add(id)) {
      if (options.skipDuplicateManifestItemIds) continue;
      throw EpubPackageException(
        'Incorrect EPUB manifest: item with id = "$id" is not unique.',
      );
    }
    if (!hrefs.add(href)) {
      if (options.skipDuplicateManifestHrefs) continue;
      throw EpubPackageException(
        'Incorrect EPUB manifest: item with href = "$href" is not unique.',
      );
    }
    items.add(
      EpubManifestItem(
        id: id,
        href: href,
        rawHref: rawHref,
        mediaType: mediaType,
        mediaOverlay: _trimOrNull(_attr(itemElement, 'media-overlay')),
        requiredNamespace: _trimOrNull(
          _attr(itemElement, 'required-namespace'),
        ),
        requiredModules: _trimOrNull(_attr(itemElement, 'required-modules')),
        fallback: _trimOrNull(_attr(itemElement, 'fallback')),
        fallbackStyle: _trimOrNull(_attr(itemElement, 'fallback-style')),
        properties: EpubManifestProperty.parseList(
          _attr(itemElement, 'properties'),
        ),
        unknownProperties: _unknownTokens(
          _attr(itemElement, 'properties'),
          (token) =>
              EpubManifestProperty.parse(token) == EpubManifestProperty.unknown,
        ),
      ),
    );
  }
  return EpubManifest(
    id: _trimOrNull(_attr(manifestElement, 'id')),
    items: List<EpubManifestItem>.unmodifiable(items),
  );
}

EpubSpine _parseSpine(
  XmlElement spineElement,
  EpubVersion version,
  PackageReaderOptions options,
) {
  final toc = _trimOrNull(_attr(spineElement, 'toc'));
  if (version.isEpub2 && toc == null && !options.ignoreMissingToc) {
    throw const EpubPackageException('Incorrect EPUB spine: TOC is missing.');
  }
  final items = <EpubSpineItemRef>[];
  for (final itemRef in _children(spineElement, 'itemref')) {
    final idRef = _trimOrNull(_attr(itemRef, 'idref'));
    if (idRef == null) {
      if (options.skipInvalidSpineItems) continue;
      throw const EpubPackageException(
        'Incorrect EPUB spine: itemref is missing idref.',
      );
    }
    final linearAttr = _trimOrNull(_attr(itemRef, 'linear'));
    final isLinear = linearAttr == null || linearAttr.toLowerCase() != 'no';
    items.add(
      EpubSpineItemRef(
        id: _trimOrNull(_attr(itemRef, 'id')),
        idRef: idRef,
        isLinear: isLinear,
        properties: EpubSpineProperty.parseList(_attr(itemRef, 'properties')),
        unknownProperties: _unknownTokens(
          _attr(itemRef, 'properties'),
          (token) =>
              EpubSpineProperty.parse(token) == EpubSpineProperty.unknown,
        ),
      ),
    );
  }
  final directionAttr = _trimOrNull(
    _attr(spineElement, 'page-progression-direction'),
  );
  return EpubSpine(
    id: _trimOrNull(_attr(spineElement, 'id')),
    pageProgressionDirection: directionAttr == null
        ? null
        : EpubPageProgressionDirection.parse(directionAttr),
    toc: toc,
    items: List<EpubSpineItemRef>.unmodifiable(items),
  );
}

EpubGuide _parseGuide(XmlElement guideElement, PackageReaderOptions options) {
  final items = <EpubGuideReference>[];
  for (final reference in _children(guideElement, 'reference')) {
    final type = _trimOrNull(_attr(reference, 'type'));
    final rawHref = _trimOrNull(_attr(reference, 'href'));
    if (type == null || rawHref == null) {
      if (options.skipInvalidGuideReferences) continue;
      throw const EpubPackageException(
        'Incorrect EPUB guide: reference is missing type or href.',
      );
    }
    final decoded = _parseDecodedHref(rawHref);
    items.add(
      EpubGuideReference(
        type: type,
        title: _trimOrNull(_attr(reference, 'title')),
        href: _combineDecodedHref(decoded.path, decoded.anchor),
        rawHref: rawHref,
        hrefPath: decoded.path,
        anchor: decoded.anchor,
      ),
    );
  }
  return EpubGuide(items: List<EpubGuideReference>.unmodifiable(items));
}

EpubCollection? _parseCollection(
  XmlElement collectionElement,
  MetadataReaderOptions options,
  PackageReaderOptions packageOptions,
) {
  final role = _trimOrNull(_attr(collectionElement, 'role'));
  if (role == null) {
    if (packageOptions.skipInvalidCollections) return null;
    throw const EpubPackageException(
      'Incorrect EPUB collection: role attribute is missing.',
    );
  }
  final metadataElement = _firstChild(collectionElement, 'metadata');
  final metadata = metadataElement == null
      ? null
      : _parseMetadata(metadataElement, options);
  final links = <EpubMetadataLink>[];
  for (final linkElement in _children(collectionElement, 'link')) {
    final href = _trimOrNull(_attr(linkElement, 'href'));
    if (href == null) {
      if (options.skipLinksWithoutHrefs) continue;
      throw const EpubPackageException(
        'Incorrect EPUB collection: link is missing href.',
      );
    }
    final relAttr = _attr(linkElement, 'rel');
    if (relAttr == null && !options.ignoreLinkWithoutRelError) {
      throw const EpubPackageException(
        'Incorrect EPUB collection: link is missing rel.',
      );
    }
    links.add(
      EpubMetadataLink(
        href: href,
        id: _trimOrNull(_attr(linkElement, 'id')),
        mediaType: _trimOrNull(_attr(linkElement, 'media-type')),
        properties: EpubMetadataLinkProperty.parseList(
          _attr(linkElement, 'properties'),
        ),
        unknownProperties: _unknownTokens(
          _attr(linkElement, 'properties'),
          (token) =>
              EpubMetadataLinkProperty.parse(token) ==
              EpubMetadataLinkProperty.unknown,
        ),
        refines: _trimOrNull(_attr(linkElement, 'refines')),
        relationships: EpubMetadataLinkRelationship.parseList(relAttr),
        unknownRelationships: _unknownTokens(
          relAttr,
          (token) =>
              EpubMetadataLinkRelationship.parse(token) ==
              EpubMetadataLinkRelationship.unknown,
        ),
        hrefLanguage: _trimOrNull(_attr(linkElement, 'hreflang')),
      ),
    );
  }
  final nested = <EpubCollection>[];
  for (final child in _children(collectionElement, 'collection')) {
    final collection = _parseCollection(child, options, packageOptions);
    if (collection != null) nested.add(collection);
  }
  return EpubCollection(
    role: role,
    metadata: metadata,
    nestedCollections: List<EpubCollection>.unmodifiable(nested),
    links: List<EpubMetadataLink>.unmodifiable(links),
    id: _trimOrNull(_attr(collectionElement, 'id')),
    textDirection: _parseOptionalDirection(collectionElement),
    language: _trimOrNull(_attr(collectionElement, 'lang')),
  );
}

Future<Epub2Ncx?> _readNcx(
  _EpubArchive archive,
  EpubPackage package,
  String contentDirectoryPath,
  EpubReaderOptions options,
) async {
  final ncxOptions = options.epub2NcxReaderOptions;
  final tocId = package.spine.toc;
  if (tocId == null || tocId.isEmpty) return null;
  final manifestItem = package.manifest.items
      .where((item) => item.id.toLowerCase() == tocId.toLowerCase())
      .firstOrNull;
  if (manifestItem == null) {
    if (ncxOptions.ignoreMissingTocManifestItemError) return null;
    throw Epub2NcxException(
      'Incorrect EPUB 2 NCX: manifest item with id "$tocId" not found.',
    );
  }
  if (!_isLocalPath(manifestItem.href)) {
    if (ncxOptions.ignoreMissingTocFileError) return null;
    throw const Epub2NcxException(
      'Incorrect EPUB 2 NCX: NCX file cannot be a remote resource.',
    );
  }
  final filePath = _combinePath(contentDirectoryPath, manifestItem.href);
  final entry = await archive.entry(filePath);
  if (entry == null) {
    if (ncxOptions.ignoreMissingTocFileError) return null;
    throw Epub2NcxException(
      'Incorrect EPUB 2 NCX: file "$filePath" not found.',
    );
  }
  if (entry.uncompressedSize > 0x7FFFFFFF) {
    if (ncxOptions.ignoreTocFileIsTooLargeError) return null;
    throw Epub2NcxException(
      'Incorrect EPUB 2 NCX: file "$filePath" is larger than 2 GB.',
    );
  }
  final text = await _readSchemaText(archive, filePath, 'ncx');
  final XmlDocument document;
  try {
    document = _parseXml(
      text,
      skipXmlHeaders: options.xmlReaderOptions.skipXmlHeaders,
    );
  } catch (error) {
    if (ncxOptions.ignoreTocFileIsNotValidXmlError) return null;
    throw Epub2NcxException(
      'Incorrect EPUB 2 NCX: file "$filePath" is not valid XML: $error',
      cause: error,
    );
  }
  final ncxElement = document.descendants
      .whereType<XmlElement>()
      .where((e) => _localName(e).toLowerCase() == 'ncx')
      .firstOrNull;
  if (ncxElement == null) {
    if (ncxOptions.ignoreMissingNcxElementError) return null;
    throw const Epub2NcxException(
      'Incorrect EPUB 2 NCX: ncx element not found.',
    );
  }
  final headElement = _firstChild(ncxElement, 'head');
  if (headElement == null && !ncxOptions.ignoreMissingHeadElementError) {
    throw const Epub2NcxException(
      'Incorrect EPUB 2 NCX: head element not found.',
    );
  }
  final head = _parseNcxHead(headElement, ncxOptions);
  final docTitleElement = _firstChild(ncxElement, 'docTitle');
  String? docTitle;
  if (docTitleElement == null) {
    if (!ncxOptions.ignoreMissingDocTitleElementError) {
      throw const Epub2NcxException(
        'Incorrect EPUB 2 NCX: docTitle element not found.',
      );
    }
  } else {
    final textElement = _firstChild(docTitleElement, 'text');
    docTitle = textElement?.innerText.trim();
  }
  final docAuthors = <String>[];
  for (final authorElement in _children(ncxElement, 'docAuthor')) {
    final textElement = _firstChild(authorElement, 'text');
    if (textElement != null) docAuthors.add(textElement.innerText.trim());
  }
  final navMapElement = _firstChild(ncxElement, 'navMap');
  if (navMapElement == null && !ncxOptions.ignoreMissingNavMapElementError) {
    throw const Epub2NcxException(
      'Incorrect EPUB 2 NCX: navMap element not found.',
    );
  }
  final navPoints = <Epub2NcxNavigationPoint>[];
  if (navMapElement != null) {
    for (final pointElement in _children(navMapElement, 'navPoint')) {
      final point = _parseNcxNavPoint(pointElement, ncxOptions);
      if (point != null) navPoints.add(point);
    }
  }
  final pageListElement = _firstChild(ncxElement, 'pageList');
  Epub2NcxPageList? pageList;
  if (pageListElement != null) {
    final targets = <Epub2NcxPageTarget>[];
    for (final targetElement in _children(pageListElement, 'pageTarget')) {
      final target = _parseNcxPageTarget(targetElement, ncxOptions);
      if (target != null) targets.add(target);
    }
    pageList = Epub2NcxPageList(
      items: List<Epub2NcxPageTarget>.unmodifiable(targets),
    );
  }
  final navLists = <Epub2NcxNavigationList>[];
  for (final listElement in _children(ncxElement, 'navList')) {
    final list = _parseNcxNavList(listElement, ncxOptions);
    if (list != null) navLists.add(list);
  }
  return Epub2Ncx(
    filePath: filePath,
    head: head,
    docTitle: docTitle,
    docAuthors: List<String>.unmodifiable(docAuthors),
    navMap: Epub2NcxNavigationMap(
      items: List<Epub2NcxNavigationPoint>.unmodifiable(navPoints),
    ),
    pageList: pageList,
    navLists: List<Epub2NcxNavigationList>.unmodifiable(navLists),
  );
}

Epub2NcxHead _parseNcxHead(
  XmlElement? headElement,
  Epub2NcxReaderOptions options,
) {
  if (headElement == null) return const Epub2NcxHead();
  final metas = <Epub2NcxHeadMeta>[];
  for (final meta in _children(headElement, 'meta')) {
    final name = _trimOrNull(_attr(meta, 'name'));
    final content = _trimOrNull(_attr(meta, 'content'));
    if (name == null || content == null) {
      if (options.skipInvalidMetaElements) continue;
      throw const Epub2NcxException(
        'Incorrect EPUB 2 NCX: meta element is missing name or content.',
      );
    }
    metas.add(
      Epub2NcxHeadMeta(
        name: name,
        content: content,
        scheme: _trimOrNull(_attr(meta, 'scheme')),
      ),
    );
  }
  return Epub2NcxHead(metaItems: List<Epub2NcxHeadMeta>.unmodifiable(metas));
}

List<Epub2NcxNavigationLabel> _parseNcxLabels(
  XmlElement parent,
  Epub2NcxReaderOptions options,
  String owner,
) {
  final labels = <Epub2NcxNavigationLabel>[];
  for (final labelElement in _children(parent, 'navLabel')) {
    final textElement = _firstChild(labelElement, 'text');
    final text = textElement?.innerText.trim();
    if (text == null) {
      if (options.skipInvalidNavigationLabels) continue;
      throw Epub2NcxException(
        'Incorrect EPUB 2 NCX: navigation label of $owner is missing text.',
      );
    }
    labels.add(Epub2NcxNavigationLabel(text));
  }
  return labels;
}

Epub2NcxContent? _parseNcxContent(
  XmlElement parent,
  Epub2NcxReaderOptions options,
  String owner,
) {
  final contentElement = _firstChild(parent, 'content');
  if (contentElement == null) return null;
  final source = _trimOrNull(_attr(contentElement, 'src'));
  if (source == null) {
    if (options.skipInvalidNavigationContent) return null;
    throw Epub2NcxException(
      'Incorrect EPUB 2 NCX: content of $owner is missing src.',
    );
  }
  final decoded = _parseDecodedHref(source);
  return Epub2NcxContent(
    id: _trimOrNull(_attr(contentElement, 'id')),
    source: _combineDecodedHref(decoded.path, decoded.anchor),
    sourcePath: decoded.path,
    anchor: decoded.anchor,
  );
}

Epub2NcxNavigationPoint? _parseNcxNavPoint(
  XmlElement element,
  Epub2NcxReaderOptions options,
) {
  final id = _trimOrNull(_attr(element, 'id'));
  if (id == null) {
    if (options.skipNavigationPointsWithMissingIds) return null;
    throw const Epub2NcxException(
      'Incorrect EPUB 2 NCX: navigation point is missing id.',
    );
  }
  final labels = _parseNcxLabels(element, options, 'navigation point "$id"');
  if (labels.isEmpty && !options.allowNavigationPointsWithoutLabels) {
    throw Epub2NcxException(
      'Incorrect EPUB 2 NCX: navigation point "$id" has no navigation label.',
    );
  }
  final hasContentElement = _firstChild(element, 'content') != null;
  final content = _parseNcxContent(element, options, 'navigation point "$id"');
  if (content == null) {
    if (hasContentElement || options.ignoreMissingContentForNavigationPoints) {
      return null;
    }
    throw Epub2NcxException(
      'Incorrect EPUB 2 NCX: navigation point "$id" is missing content.',
    );
  }
  final children = <Epub2NcxNavigationPoint>[];
  for (final child in _children(element, 'navPoint')) {
    final point = _parseNcxNavPoint(child, options);
    if (point != null) children.add(point);
  }
  return Epub2NcxNavigationPoint(
    id: id,
    classAttribute: _trimOrNull(_attr(element, 'class')),
    playOrder: _trimOrNull(_attr(element, 'playOrder')),
    navigationLabels: List<Epub2NcxNavigationLabel>.unmodifiable(labels),
    content: content,
    childNavigationPoints: List<Epub2NcxNavigationPoint>.unmodifiable(children),
  );
}

Epub2NcxPageTarget? _parseNcxPageTarget(
  XmlElement element,
  Epub2NcxReaderOptions options,
) {
  final id = _trimOrNull(_attr(element, 'id'));
  final labels = _parseNcxLabels(element, options, 'page target');
  if (labels.isEmpty && !options.allowNavigationPageTargetsWithoutLabels) {
    throw const Epub2NcxException(
      'Incorrect EPUB 2 NCX: page target is missing a navigation label.',
    );
  }
  final content = _parseNcxContent(element, options, 'page target');
  final typeAttr = _attr(element, 'type');
  final Epub2NcxPageTargetType type;
  if (typeAttr == null) {
    if (!options.replaceMissingPageTargetTypesWithUnknown) {
      throw const Epub2NcxException(
        'Incorrect EPUB 2 NCX: page target type is missing.',
      );
    }
    type = Epub2NcxPageTargetType.unknown;
  } else {
    type = Epub2NcxPageTargetType.parse(typeAttr);
  }
  return Epub2NcxPageTarget(
    id: id,
    value: _trimOrNull(_attr(element, 'value')),
    type: type,
    classAttribute: _trimOrNull(_attr(element, 'class')),
    playOrder: _trimOrNull(_attr(element, 'playOrder')),
    navigationLabels: List<Epub2NcxNavigationLabel>.unmodifiable(labels),
    content: content,
  );
}

Epub2NcxNavigationList? _parseNcxNavList(
  XmlElement element,
  Epub2NcxReaderOptions options,
) {
  final labels = _parseNcxLabels(element, options, 'navigation list');
  if (labels.isEmpty && !options.allowNavigationListsWithoutLabels) {
    throw const Epub2NcxException(
      'Incorrect EPUB 2 NCX: navigation list is missing a label.',
    );
  }
  final targets = <Epub2NcxNavigationTarget>[];
  for (final targetElement in _children(element, 'navTarget')) {
    final target = _parseNcxNavTarget(targetElement, options);
    if (target != null) targets.add(target);
  }
  return Epub2NcxNavigationList(
    id: _trimOrNull(_attr(element, 'id')),
    classAttribute: _trimOrNull(_attr(element, 'class')),
    navigationLabels: List<Epub2NcxNavigationLabel>.unmodifiable(labels),
    navigationTargets: List<Epub2NcxNavigationTarget>.unmodifiable(targets),
  );
}

Epub2NcxNavigationTarget? _parseNcxNavTarget(
  XmlElement element,
  Epub2NcxReaderOptions options,
) {
  final id = _trimOrNull(_attr(element, 'id'));
  if (id == null) {
    if (options.skipInvalidNavigationTargets) return null;
    throw const Epub2NcxException(
      'Incorrect EPUB 2 NCX: navigation target is missing id.',
    );
  }
  final labels = _parseNcxLabels(element, options, 'navigation target');
  if (labels.isEmpty && !options.allowNavigationTargetsWithoutLabels) {
    throw const Epub2NcxException(
      'Incorrect EPUB 2 NCX: navigation target is missing a label.',
    );
  }
  final content = _parseNcxContent(element, options, 'navigation target');
  return Epub2NcxNavigationTarget(
    id: id,
    classAttribute: _trimOrNull(_attr(element, 'class')),
    value: _trimOrNull(_attr(element, 'value')),
    playOrder: _trimOrNull(_attr(element, 'playOrder')),
    navigationLabels: List<Epub2NcxNavigationLabel>.unmodifiable(labels),
    content: content,
  );
}

Future<Epub3NavDocument?> _readNavDocument(
  _EpubArchive archive,
  EpubPackage package,
  String contentDirectoryPath,
  EpubReaderOptions options,
) async {
  final navOptions = options.epub3NavDocumentReaderOptions;
  final navItem = package.manifest.items
      .where((item) => item.properties.contains(EpubManifestProperty.nav))
      .firstOrNull;
  if (navItem == null) {
    if (package.epubVersion.isEpub2) return null;
    if (navOptions.ignoreMissingNavManifestItemError) return null;
    throw const Epub3NavException(
      'Incorrect EPUB 3 navigation document: manifest item with nav '
      'property not found.',
    );
  }
  if (!_isLocalPath(navItem.href)) {
    if (navOptions.ignoreMissingNavFileError) return null;
    throw const Epub3NavException(
      'Incorrect EPUB 3 navigation document: file cannot be remote.',
    );
  }
  final filePath = _combinePath(contentDirectoryPath, navItem.href);
  final entry = await archive.entry(filePath);
  if (entry == null) {
    if (navOptions.ignoreMissingNavFileError) return null;
    throw Epub3NavException(
      'Incorrect EPUB 3 navigation document: file "$filePath" not found.',
    );
  }
  if (entry.uncompressedSize > 0x7FFFFFFF) {
    if (navOptions.ignoreNavFileIsTooLargeError) return null;
    throw Epub3NavException(
      'Incorrect EPUB 3 navigation document: file "$filePath" is larger '
      'than 2 GB.',
    );
  }
  final text = await _readSchemaText(archive, filePath, 'nav');
  final XmlDocument document;
  try {
    document = _parseXml(
      text,
      skipXmlHeaders: options.xmlReaderOptions.skipXmlHeaders,
    );
  } catch (error) {
    if (navOptions.ignoreNavFileIsNotValidXmlError) return null;
    throw Epub3NavException(
      'Incorrect EPUB 3 navigation document: file "$filePath" is not valid '
      'XML: $error',
      cause: error,
    );
  }
  final htmlElement = document.descendants
      .whereType<XmlElement>()
      .where((e) => _localName(e).toLowerCase() == 'html')
      .firstOrNull;
  if (htmlElement == null) {
    if (navOptions.ignoreMissingHtmlElementError) return null;
    throw const Epub3NavException(
      'Incorrect EPUB 3 navigation document: html element not found.',
    );
  }
  final bodyElement = _firstChild(htmlElement, 'body');
  if (bodyElement == null) {
    if (navOptions.ignoreMissingBodyElementError) return null;
    throw const Epub3NavException(
      'Incorrect EPUB 3 navigation document: body element not found.',
    );
  }
  final navs = <Epub3Nav>[];
  void collectNavs(XmlElement container) {
    for (final child in container.childElements) {
      if (_localName(child).toLowerCase() == 'nav') {
        final nav = _parseNavElement(child, navOptions);
        if (nav != null) navs.add(nav);
      } else {
        collectNavs(child);
      }
    }
  }

  collectNavs(bodyElement);
  return Epub3NavDocument(
    filePath: filePath,
    navs: List<Epub3Nav>.unmodifiable(navs),
  );
}

Epub3Nav? _parseNavElement(
  XmlElement navElement,
  Epub3NavDocumentReaderOptions options,
) {
  final typeAttr = _attr(navElement, 'type');
  if (typeAttr == null) return null;
  String? head;
  XmlElement? olElement;
  for (final child in navElement.childElements) {
    final local = _localName(child).toLowerCase();
    if (RegExp(r'^h[1-6]$').hasMatch(local)) {
      head = child.innerText.trim();
    } else if (local == 'ol') {
      olElement = child;
    }
  }
  if (olElement == null) {
    if (options.skipNavsWithMissingOlElements) return null;
    throw const Epub3NavException(
      'Incorrect EPUB 3 navigation document: nav element is missing ol.',
    );
  }
  return Epub3Nav(
    type: EpubStructuralSemanticsProperty.parse(typeAttr),
    isHidden: _attr(navElement, 'hidden') != null,
    head: head,
    ol: _parseNavOl(olElement, options),
  );
}

Epub3NavOl _parseNavOl(
  XmlElement olElement,
  Epub3NavDocumentReaderOptions options,
) {
  final lis = <Epub3NavLi>[];
  for (final liElement in _children(olElement, 'li')) {
    final anchorElement = _firstChild(liElement, 'a');
    final spanElement = _firstChild(liElement, 'span');
    final childOlElement = _firstChild(liElement, 'ol');
    if (anchorElement == null && spanElement == null) {
      if (options.skipInvalidLiElements) continue;
      throw const Epub3NavException(
        'Incorrect EPUB 3 navigation document: li element has no a or span.',
      );
    }
    Epub3NavAnchor? anchor;
    if (anchorElement != null) {
      final rawHref = _attr(anchorElement, 'href');
      final rawType = _attr(anchorElement, 'type');
      final decodedHref = rawHref == null ? null : _parseDecodedHref(rawHref);
      anchor = Epub3NavAnchor(
        href: decodedHref == null
            ? null
            : _combineDecodedHref(decodedHref.path, decodedHref.anchor),
        hrefPath: decodedHref?.path,
        anchor: decodedHref?.anchor,
        text: anchorElement.innerText.trim(),
        title: _attr(anchorElement, 'title'),
        alt: _attr(anchorElement, 'alt'),
        type: rawType == null
            ? null
            : EpubStructuralSemanticsProperty.parse(rawType),
      );
    }
    Epub3NavSpan? span;
    if (spanElement != null) {
      span = Epub3NavSpan(
        text: spanElement.innerText.trim(),
        title: _attr(spanElement, 'title'),
        alt: _attr(spanElement, 'alt'),
      );
    }
    final childOl = childOlElement == null
        ? null
        : _parseNavOl(childOlElement, options);
    lis.add(Epub3NavLi(anchor: anchor, span: span, childOl: childOl));
  }
  return Epub3NavOl(
    isHidden: _attr(olElement, 'hidden') != null,
    lis: List<Epub3NavLi>.unmodifiable(lis),
  );
}

Future<List<EpubSmil>> _readMediaOverlays(
  _EpubArchive archive,
  EpubPackage package,
  String contentDirectoryPath,
  EpubReaderOptions options,
) async {
  final overlays = <EpubSmil>[];
  for (final item in package.manifest.items) {
    if (_contentTypeFromMimeType(item.mediaType) != EpubContentType.smil) {
      continue;
    }
    if (!_isLocalPath(item.href)) continue;
    final filePath = _combinePath(contentDirectoryPath, item.href);
    final smil = await _readSmil(archive, filePath, options);
    if (smil != null) overlays.add(smil);
  }
  return List<EpubSmil>.unmodifiable(overlays);
}

Future<EpubSmil?> _readSmil(
  _EpubArchive archive,
  String filePath,
  EpubReaderOptions options,
) async {
  final smilOptions = options.smilReaderOptions;
  final entry = await archive.entry(filePath);
  if (entry == null) {
    if (smilOptions.ignoreMissingSmilFileError) return null;
    throw EpubSmilException('SMIL file "$filePath" not found.');
  }
  if (entry.uncompressedSize > 0x7FFFFFFF) {
    if (smilOptions.ignoreSmilFileIsTooLargeError) return null;
    throw EpubSmilException('SMIL file "$filePath" is larger than 2 GB.');
  }
  final text = await _readSchemaText(archive, filePath, 'smil');
  final XmlDocument document;
  try {
    document = _parseXml(
      text,
      skipXmlHeaders: options.xmlReaderOptions.skipXmlHeaders,
    );
  } catch (error) {
    if (smilOptions.ignoreSmilFileIsNotValidXmlError) return null;
    throw EpubSmilException(
      'SMIL file "$filePath" is not valid XML: $error',
      cause: error,
    );
  }
  final smilElement = document.descendants
      .whereType<XmlElement>()
      .where((e) => _localName(e).toLowerCase() == 'smil')
      .firstOrNull;
  if (smilElement == null) {
    if (smilOptions.ignoreMissingSmilElementError) return null;
    throw EpubSmilException('SMIL file "$filePath" is missing smil element.');
  }
  final versionAttr = _trimOrNull(_attr(smilElement, 'version'));
  EpubSmilVersion? version;
  if (versionAttr == null) {
    if (!smilOptions.ignoreMissingSmilVersionError) {
      throw EpubSmilException(
        'SMIL file "$filePath" is missing version attribute.',
      );
    }
    version = EpubSmilVersion.smil3;
  } else {
    version = EpubSmilVersion.tryParse(versionAttr);
    if (version == null) {
      if (!smilOptions.ignoreUnsupportedSmilVersionError) {
        throw EpubSmilException(
          'SMIL file "$filePath" has unsupported version "$versionAttr".',
        );
      }
      version = EpubSmilVersion.smil3;
    }
  }
  final headElement = _firstChild(smilElement, 'head');
  EpubSmilHead? head;
  if (headElement != null) {
    final metadataElement = _firstChild(headElement, 'metadata');
    EpubSmilMetadata? metadata;
    if (metadataElement != null) {
      metadata = EpubSmilMetadata(
        rawItems: List<String>.unmodifiable(
          metadataElement.childElements.map((e) => e.toXmlString()),
        ),
      );
    }
    head = EpubSmilHead(metadata: metadata);
  }
  final bodyElement = _firstChild(smilElement, 'body');
  if (bodyElement == null) {
    if (smilOptions.ignoreMissingBodyElementError) return null;
    throw EpubSmilException('SMIL file "$filePath" is missing body.');
  }
  final body = _parseSmilBody(bodyElement, smilOptions);
  return EpubSmil(
    id: _trimOrNull(_attr(smilElement, 'id')),
    version: version,
    epubPrefix: _trimOrNull(_attr(smilElement, 'prefix')),
    head: head,
    body: body,
  );
}

EpubSmilBody _parseSmilBody(XmlElement bodyElement, SmilReaderOptions options) {
  final seqs = <EpubSmilSeq>[];
  final pars = <EpubSmilPar>[];
  for (final child in bodyElement.childElements) {
    final local = _localName(child).toLowerCase();
    if (local == 'seq') {
      final seq = _parseSmilSeq(child, options);
      if (seq != null) seqs.add(seq);
    } else if (local == 'par') {
      final par = _parseSmilPar(child, options);
      if (par != null) pars.add(par);
    }
  }
  if (seqs.isEmpty &&
      pars.isEmpty &&
      !options.ignoreBodyMissingSeqOrParElementsError) {
    throw const EpubSmilException(
      'SMIL body must contain seq or par elements.',
    );
  }
  return EpubSmilBody(
    id: _trimOrNull(_attr(bodyElement, 'id')),
    epubTypes: EpubStructuralSemanticsProperty.parseList(
      _attr(bodyElement, 'type'),
    ),
    epubTextRef: _trimOrNull(_attr(bodyElement, 'textref')),
    seqs: List<EpubSmilSeq>.unmodifiable(seqs),
    pars: List<EpubSmilPar>.unmodifiable(pars),
  );
}

EpubSmilSeq? _parseSmilSeq(XmlElement seqElement, SmilReaderOptions options) {
  final seqs = <EpubSmilSeq>[];
  final pars = <EpubSmilPar>[];
  for (final child in seqElement.childElements) {
    final local = _localName(child).toLowerCase();
    if (local == 'seq') {
      final seq = _parseSmilSeq(child, options);
      if (seq != null) seqs.add(seq);
    } else if (local == 'par') {
      final par = _parseSmilPar(child, options);
      if (par != null) pars.add(par);
    }
  }
  if (seqs.isEmpty &&
      pars.isEmpty &&
      !options.ignoreSeqMissingSeqOrParElementsError) {
    throw const EpubSmilException('SMIL seq must contain seq or par elements.');
  }
  return EpubSmilSeq(
    id: _trimOrNull(_attr(seqElement, 'id')),
    epubTypes: EpubStructuralSemanticsProperty.parseList(
      _attr(seqElement, 'type'),
    ),
    epubTextRef: _trimOrNull(_attr(seqElement, 'textref')),
    seqs: List<EpubSmilSeq>.unmodifiable(seqs),
    pars: List<EpubSmilPar>.unmodifiable(pars),
  );
}

EpubSmilPar? _parseSmilPar(XmlElement parElement, SmilReaderOptions options) {
  EpubSmilText? text;
  EpubSmilAudio? audio;
  for (final child in parElement.childElements) {
    final local = _localName(child).toLowerCase();
    if (local == 'text') {
      final src = _trimOrNull(_attr(child, 'src'));
      if (src == null) {
        if (!options.skipTextsWithoutSrcAttributes) {
          throw const EpubSmilException('SMIL text is missing src attribute.');
        }
      } else {
        text = EpubSmilText(id: _trimOrNull(_attr(child, 'id')), src: src);
      }
    } else if (local == 'audio') {
      final src = _trimOrNull(_attr(child, 'src'));
      if (src == null) {
        if (!options.skipAudiosWithoutSrcAttributes) {
          throw const EpubSmilException('SMIL audio is missing src attribute.');
        }
      } else {
        audio = EpubSmilAudio(
          id: _trimOrNull(_attr(child, 'id')),
          src: src,
          clipBegin: _trimOrNull(_attr(child, 'clipBegin')),
          clipEnd: _trimOrNull(_attr(child, 'clipEnd')),
        );
      }
    }
  }
  if (text == null) {
    if (options.skipParsWithoutTextElements) return null;
    throw const EpubSmilException('SMIL par is missing text element.');
  }
  return EpubSmilPar(
    id: _trimOrNull(_attr(parElement, 'id')),
    epubTypes: EpubStructuralSemanticsProperty.parseList(
      _attr(parElement, 'type'),
    ),
    text: text,
    audio: audio,
  );
}

EpubContentRef _buildContentRefs(
  _EpubArchive archive,
  EpubSchema schema,
  EpubReaderOptions options,
) {
  final contentOptions = options.contentReaderOptions;
  final contentDirectoryPath = schema.contentDirectoryPath;
  final htmlLocal = <EpubLocalTextContentFileRef>[];
  final htmlRemote = <EpubRemoteTextContentFileRef>[];
  final cssLocal = <EpubLocalTextContentFileRef>[];
  final cssRemote = <EpubRemoteTextContentFileRef>[];
  final imagesLocal = <EpubLocalByteContentFileRef>[];
  final imagesRemote = <EpubRemoteByteContentFileRef>[];
  final fontsLocal = <EpubLocalByteContentFileRef>[];
  final fontsRemote = <EpubRemoteByteContentFileRef>[];
  final audioLocal = <EpubLocalByteContentFileRef>[];
  final audioRemote = <EpubRemoteByteContentFileRef>[];
  final allLocal = <EpubLocalContentFileRef>[];
  final allRemote = <EpubRemoteContentFileRef>[];
  EpubLocalTextContentFileRef? navigationHtmlFile;

  for (final item in schema.package.manifest.items) {
    final href = item.href;
    final local = _isLocalPath(href);
    final remoteUrl = item.rawHref != null && !_isLocalPath(item.rawHref!)
        ? item.rawHref!
        : href;
    final contentType = _contentTypeFromMimeType(item.mediaType);
    final isText = _isTextContentType(contentType);
    final isNav = item.properties.contains(EpubManifestProperty.nav);
    if (local) {
      final filePath = _combinePath(contentDirectoryPath, href);
      Future<Uint8List> loader() async {
        try {
          final entry = await archive.entry(filePath);
          if (entry == null) {
            if (contentOptions.ignoreMissingFileError) return Uint8List(0);
            throw EpubContentException(
              'EPUB parsing error: file "$filePath" was not found in the '
              'EPUB file.',
            );
          }
          if (entry.uncompressedSize > 0x7FFFFFFF) {
            if (contentOptions.ignoreFileIsTooLargeError) return Uint8List(0);
            throw EpubContentException(
              'EPUB parsing error: file "$filePath" is larger than 2 GB.',
            );
          }
          final source = await archive.zip.openRead(entry);
          return await source.buffer().use((buffer) => buffer.readByteArray());
        } catch (error) {
          if (error is EpubException) rethrow;
          throw EpubContentException(
            'Failed to read EPUB content file "$filePath": $error',
            cause: error,
          );
        }
      }

      if (isText) {
        final ref = EpubLocalTextContentFileRef(
          key: href,
          contentType: contentType,
          contentMimeType: item.mediaType,
          filePath: filePath,
          loader: loader,
        );
        allLocal.add(ref);
        switch (contentType) {
          case EpubContentType.xhtml11:
            htmlLocal.add(ref);
            if (isNav && navigationHtmlFile == null) {
              navigationHtmlFile = ref;
            }
          case EpubContentType.css:
            cssLocal.add(ref);
          default:
            break;
        }
      } else {
        final ref = EpubLocalByteContentFileRef(
          key: href,
          contentType: contentType,
          contentMimeType: item.mediaType,
          filePath: filePath,
          loader: loader,
        );
        allLocal.add(ref);
        _addBinaryRef(
          ref,
          contentType,
          imagesLocal: imagesLocal,
          fontsLocal: fontsLocal,
          audioLocal: audioLocal,
        );
      }
    } else {
      if (isText) {
        final ref = EpubRemoteTextContentFileRef(
          key: href,
          contentType: contentType,
          contentMimeType: item.mediaType,
          url: remoteUrl,
          downloader: options.remoteContentDownloader,
        );
        allRemote.add(ref);
        if (contentType == EpubContentType.xhtml11) {
          if (isNav && !contentOptions.ignoreRemoteEpub3NavigationFileError) {
            throw EpubPackageException(
              'Incorrect EPUB manifest: EPUB 3 navigation document "$href" '
              'cannot be a remote resource.',
            );
          }
          htmlRemote.add(ref);
        } else if (contentType == EpubContentType.css) {
          cssRemote.add(ref);
        }
      } else {
        final ref = EpubRemoteByteContentFileRef(
          key: href,
          contentType: contentType,
          contentMimeType: item.mediaType,
          url: remoteUrl,
          downloader: options.remoteContentDownloader,
        );
        allRemote.add(ref);
        _addBinaryRemoteRef(
          ref,
          contentType,
          imagesRemote: imagesRemote,
          fontsRemote: fontsRemote,
          audioRemote: audioRemote,
        );
      }
    }
  }

  final base = EpubContentRef(
    navigationHtmlFile: navigationHtmlFile,
    html: EpubContentCollectionRef(
      local: htmlLocal,
      remote: htmlRemote,
      contentReaderOptions: contentOptions,
    ),
    css: EpubContentCollectionRef(
      local: cssLocal,
      remote: cssRemote,
      contentReaderOptions: contentOptions,
    ),
    images: EpubContentCollectionRef(
      local: imagesLocal,
      remote: imagesRemote,
      contentReaderOptions: contentOptions,
    ),
    fonts: EpubContentCollectionRef(
      local: fontsLocal,
      remote: fontsRemote,
      contentReaderOptions: contentOptions,
    ),
    audio: EpubContentCollectionRef(
      local: audioLocal,
      remote: audioRemote,
      contentReaderOptions: contentOptions,
    ),
    allFiles: EpubContentCollectionRef(
      local: allLocal,
      remote: allRemote,
      contentReaderOptions: contentOptions,
    ),
  );
  final cover = _findCover(schema, base, options.bookCoverReaderOptions);
  return EpubContentRef(
    cover: cover,
    navigationHtmlFile: base.navigationHtmlFile,
    html: base.html,
    css: base.css,
    images: base.images,
    fonts: base.fonts,
    audio: base.audio,
    allFiles: base.allFiles,
  );
}

void _addBinaryRef(
  EpubLocalByteContentFileRef ref,
  EpubContentType contentType, {
  required List<EpubLocalByteContentFileRef> imagesLocal,
  required List<EpubLocalByteContentFileRef> fontsLocal,
  required List<EpubLocalByteContentFileRef> audioLocal,
}) {
  if (contentType == EpubContentType.imageGif ||
      contentType == EpubContentType.imageJpeg ||
      contentType == EpubContentType.imagePng ||
      contentType == EpubContentType.imageSvg ||
      contentType == EpubContentType.imageWebp ||
      contentType == EpubContentType.imageBmp) {
    imagesLocal.add(ref);
  } else if (contentType == EpubContentType.fontTrueType ||
      contentType == EpubContentType.fontOpenType ||
      contentType == EpubContentType.fontSfnt ||
      contentType == EpubContentType.fontWoff ||
      contentType == EpubContentType.fontWoff2) {
    fontsLocal.add(ref);
  } else if (contentType == EpubContentType.audioMp3 ||
      contentType == EpubContentType.audioMp4 ||
      contentType == EpubContentType.audioOgg) {
    audioLocal.add(ref);
  }
}

void _addBinaryRemoteRef(
  EpubRemoteByteContentFileRef ref,
  EpubContentType contentType, {
  required List<EpubRemoteByteContentFileRef> imagesRemote,
  required List<EpubRemoteByteContentFileRef> fontsRemote,
  required List<EpubRemoteByteContentFileRef> audioRemote,
}) {
  if (contentType == EpubContentType.imageGif ||
      contentType == EpubContentType.imageJpeg ||
      contentType == EpubContentType.imagePng ||
      contentType == EpubContentType.imageSvg ||
      contentType == EpubContentType.imageWebp ||
      contentType == EpubContentType.imageBmp) {
    imagesRemote.add(ref);
  } else if (contentType == EpubContentType.fontTrueType ||
      contentType == EpubContentType.fontOpenType ||
      contentType == EpubContentType.fontSfnt ||
      contentType == EpubContentType.fontWoff ||
      contentType == EpubContentType.fontWoff2) {
    fontsRemote.add(ref);
  } else if (contentType == EpubContentType.audioMp3 ||
      contentType == EpubContentType.audioMp4 ||
      contentType == EpubContentType.audioOgg) {
    audioRemote.add(ref);
  }
}

EpubLocalByteContentFileRef? _findCover(
  EpubSchema schema,
  EpubContentRef content,
  BookCoverReaderOptions options,
) {
  if (schema.package.epubVersion.isEpub3) {
    final epub3 = _findEpub3Cover(schema, content, options);
    if (epub3 != null) return epub3;
  }
  return _findEpub2Cover(schema, content, options);
}

EpubLocalByteContentFileRef? _findEpub3Cover(
  EpubSchema schema,
  EpubContentRef content,
  BookCoverReaderOptions options,
) {
  final item = schema.package.manifest.items
      .where(
        (item) => item.properties.contains(EpubManifestProperty.coverImage),
      )
      .firstOrNull;
  if (item == null) return null;
  final result = _lookupCoverImage(
    content.images,
    item.href,
    schema.contentDirectoryPath,
    options,
    remoteUrl: item.rawHref,
  );
  if (result.ref == null && !result.isRemote) {
    if (options.epub3IgnoreMissingContentFile) return null;
    throw EpubPackageException(
      'Incorrect EPUB manifest: item with href = "${item.href}" is missing.',
    );
  }
  return result.ref;
}

EpubLocalByteContentFileRef? _findEpub2Cover(
  EpubSchema schema,
  EpubContentRef content,
  BookCoverReaderOptions options,
) {
  final metaItems = schema.package.metadata.metaItems;
  final coverMeta = metaItems
      .where((meta) => (meta.name?.toLowerCase() == 'cover'))
      .firstOrNull;
  if (coverMeta != null) {
    final id = coverMeta.content.trim();
    if (id.isEmpty) {
      if (!options.epub2MetadataIgnoreMissingContent) {
        throw const EpubPackageException(
          'Incorrect EPUB metadata: cover item content is missing.',
        );
      }
    } else {
      final manifestItem = schema.package.manifest.items
          .where((item) => item.id.toLowerCase() == id.toLowerCase())
          .firstOrNull;
      if (manifestItem == null) {
        if (!options.epub2MetadataIgnoreMissingManifestItem) {
          throw EpubPackageException(
            'Incorrect EPUB manifest: item with ID = "$id" referenced in '
            'EPUB 2 cover metadata is missing.',
          );
        }
      } else {
        final result = _lookupCoverImage(
          content.images,
          manifestItem.href,
          schema.contentDirectoryPath,
          options,
          remoteUrl: manifestItem.rawHref,
        );
        if (result.ref != null) return result.ref;
        if (!result.isRemote &&
            !options.epub2MetadataIgnoreMissingContentFile) {
          throw EpubPackageException(
            'Incorrect EPUB manifest: item with href = '
            '"${manifestItem.href}" is missing.',
          );
        }
      }
    }
  }
  final guide = schema.package.guide;
  if (guide != null) {
    for (final reference in guide.items) {
      if (reference.type.toLowerCase() != 'cover') continue;
      final result = _lookupCoverImage(
        content.images,
        reference.href,
        schema.contentDirectoryPath,
        options,
        path: reference.hrefPath,
        remoteUrl: reference.rawHref,
      );
      if (result.ref != null) return result.ref;
    }
  }
  return null;
}

({EpubLocalByteContentFileRef? ref, bool isRemote}) _lookupCoverImage(
  EpubContentCollectionRef<
    EpubLocalByteContentFileRef,
    EpubRemoteByteContentFileRef
  >
  images,
  String href,
  String contentDirectoryPath,
  BookCoverReaderOptions options, {
  String? path,
  String? remoteUrl,
}) {
  final remoteHref = remoteUrl ?? href;
  if (images.findRemoteFileRefByUrl(remoteHref) != null ||
      images.findRemoteFileRefByUrl(href) != null) {
    if (options.ignoreRemoteContentFileError) {
      return (ref: null, isRemote: true);
    }
    throw EpubPackageException(
      'Incorrect EPUB manifest: EPUB cover image "$remoteHref" cannot be a '
      'remote resource.',
    );
  }
  final byKey = images.findLocalFileRefByKey(href);
  if (byKey != null) return (ref: byKey, isRemote: false);
  final parsedPath = path ?? _parseHref(href).path;
  if (parsedPath.isNotEmpty) {
    final filePath = _combinePath(contentDirectoryPath, parsedPath);
    final byPath = images.findLocalFileRefByFilePath(filePath);
    if (byPath != null) return (ref: byPath, isRemote: false);
  }
  return (ref: null, isRemote: false);
}

Future<List<EpubLocalTextContentFileRef>> _resolveReadingOrder(
  EpubSchema schema,
  EpubContentRef content,
  EpubReaderOptions options,
) async {
  final spineOptions = options.spineReaderOptions;
  final result = <EpubLocalTextContentFileRef>[];
  for (final itemRef in schema.package.spine.items) {
    final manifestItem = schema.package.manifest.items
        .where((item) => item.id == itemRef.idRef)
        .firstOrNull;
    if (manifestItem == null) {
      if (spineOptions.ignoreMissingManifestItems) continue;
      throw EpubPackageException(
        'Incorrect EPUB spine: item with idRef "${itemRef.idRef}" not found '
        'in manifest.',
      );
    }
    if (!_isLocalPath(manifestItem.href)) {
      if (spineOptions.skipSpineItemsReferencingRemoteContent) continue;
      throw EpubPackageException(
        'Incorrect EPUB spine: item "${manifestItem.id}" references remote '
        'content.',
      );
    }
    final ref = content.allFiles.findLocalFileRefByKey(manifestItem.href);
    if (ref == null) {
      if (spineOptions.ignoreMissingContentFiles) continue;
      throw EpubPackageException(
        'Incorrect EPUB spine: content file "${manifestItem.href}" not found '
        'in manifest.',
      );
    }
    if (!_isContentDocumentType(ref.contentType)) {
      if (spineOptions.ignoreContentFileIsNotContentDocumentError) continue;
      throw EpubPackageException(
        'Incorrect EPUB spine: "${manifestItem.href}" is not a content '
        'document.',
      );
    }
    if (ref is EpubLocalTextContentFileRef) {
      result.add(ref);
    } else if (ref is EpubLocalByteContentFileRef) {
      result.add(ref.asEpubLocalTextContentFileRef());
    }
  }
  return List<EpubLocalTextContentFileRef>.unmodifiable(result);
}

List<EpubNavigationItemRef>? _buildNavigation(
  EpubSchema schema,
  EpubContentRef content,
  EpubReaderOptions options,
) {
  if (schema.package.epubVersion.isEpub2) {
    final ncx = schema.epub2Ncx;
    if (ncx == null) return null;
    return _epub2NavigationItems(
      ncx.navMap.items,
      _getDirectoryPath(ncx.filePath),
      content,
      options,
    );
  }
  final navDocument = schema.epub3NavDocument;
  if (navDocument == null) return null;
  final toc = navDocument.navs
      .where((nav) => nav.type == EpubStructuralSemanticsProperty.toc)
      .firstOrNull;
  if (toc == null) return const <EpubNavigationItemRef>[];
  final baseDir = _getDirectoryPath(navDocument.filePath);
  final nested = _epub3NavigationItems(toc.ol, baseDir, content, options);
  final head = toc.head;
  if (head != null) {
    return List<EpubNavigationItemRef>.unmodifiable([
      EpubNavigationItemRef(
        type: EpubNavigationItemType.header,
        title: head,
        nestedItems: nested,
      ),
    ]);
  }
  return List<EpubNavigationItemRef>.unmodifiable(nested);
}

List<EpubNavigationItemRef> _epub2NavigationItems(
  List<Epub2NcxNavigationPoint> points,
  String baseDirectoryPath,
  EpubContentRef content,
  EpubReaderOptions options,
) {
  final navOptions = options.navigationReaderOptions;
  final result = <EpubNavigationItemRef>[];
  for (final point in points) {
    String title;
    if (point.navigationLabels.isNotEmpty) {
      title = point.navigationLabels.first.text;
    } else if (navOptions.allowEpub2NavigationItemsWithEmptyTitles) {
      title = '';
    } else {
      throw Epub2NcxException(
        'Incorrect EPUB 2 NCX: navigation point "${point.id}" has no label.',
      );
    }
    final source = point.content.source;
    if (!_isLocalPath(source)) {
      if (navOptions.skipRemoteNavigationItems) continue;
      throw Epub2NcxException(
        'Incorrect EPUB 2 NCX: content source "$source" cannot be remote.',
      );
    }
    final sourcePath = point.content.sourcePath;
    final link = sourcePath != null
        ? EpubNavigationItemLink(
            contentFileUrl: sourcePath,
            contentFilePath: _combinePath(baseDirectoryPath, sourcePath),
            anchor: point.content.anchor,
          )
        : EpubNavigationItemLink.fromHref(source, baseDirectoryPath);
    final ref = content.allFiles.findLocalFileRefByFilePath(
      link.contentFilePath,
    );
    if (ref == null) {
      if (navOptions.skipNavigationItemsReferencingMissingContent) continue;
      throw Epub2NcxException(
        'Incorrect EPUB 2 NCX: content source "$source" not found in manifest.',
      );
    }
    if (!_isContentDocumentType(ref.contentType)) {
      if (navOptions.skipNavigationItemsReferencingNonContentDocuments) {
        continue;
      }
      throw Epub2NcxException(
        'Incorrect EPUB 2 NCX: content source "$source" is not a content '
        'document.',
      );
    }
    final textRef = ref is EpubLocalTextContentFileRef
        ? ref
        : (ref as EpubLocalByteContentFileRef).asEpubLocalTextContentFileRef();
    final nested = _epub2NavigationItems(
      point.childNavigationPoints,
      baseDirectoryPath,
      content,
      options,
    );
    result.add(
      EpubNavigationItemRef(
        type: EpubNavigationItemType.link,
        title: title,
        link: link,
        contentFileRef: textRef,
        nestedItems: List<EpubNavigationItemRef>.unmodifiable(nested),
      ),
    );
  }
  return result;
}

List<EpubNavigationItemRef> _epub3NavigationItems(
  Epub3NavOl ol,
  String baseDirectoryPath,
  EpubContentRef content,
  EpubReaderOptions options,
) {
  final navOptions = options.navigationReaderOptions;
  final result = <EpubNavigationItemRef>[];
  for (final li in ol.lis) {
    final anchor = li.anchor;
    final span = li.span;
    final nested = li.childOl == null
        ? const <EpubNavigationItemRef>[]
        : _epub3NavigationItems(
            li.childOl!,
            baseDirectoryPath,
            content,
            options,
          );
    if (anchor != null) {
      final title = _firstNonEmpty([anchor.text, anchor.title, anchor.alt]);
      final href = anchor.href;
      if (href != null) {
        if (!_isLocalPath(href)) {
          if (navOptions.skipRemoteNavigationItems) continue;
          throw Epub3NavException(
            'Incorrect EPUB 3 navigation document: anchor href "$href" '
            'cannot be remote.',
          );
        }
        final hrefPath = anchor.hrefPath;
        final link = hrefPath != null
            ? EpubNavigationItemLink(
                contentFileUrl: hrefPath,
                contentFilePath: _combinePath(baseDirectoryPath, hrefPath),
                anchor: anchor.anchor,
              )
            : EpubNavigationItemLink.fromHref(href, baseDirectoryPath);
        final ref = content.allFiles.findLocalFileRefByFilePath(
          link.contentFilePath,
        );
        if (ref == null) {
          if (navOptions.skipNavigationItemsReferencingMissingContent) {
            continue;
          }
          throw Epub3NavException(
            'Incorrect EPUB 3 navigation document: target for anchor href '
            '"$href" not found in manifest.',
          );
        }
        if (!_isContentDocumentType(ref.contentType)) {
          if (navOptions.skipNavigationItemsReferencingNonContentDocuments) {
            continue;
          }
          throw Epub3NavException(
            'Incorrect EPUB 3 navigation document: target for anchor href '
            '"$href" is not a content document.',
          );
        }
        final textRef = ref is EpubLocalTextContentFileRef
            ? ref
            : (ref as EpubLocalByteContentFileRef)
                  .asEpubLocalTextContentFileRef();
        result.add(
          EpubNavigationItemRef(
            type: EpubNavigationItemType.link,
            title: title,
            link: link,
            contentFileRef: textRef,
            nestedItems: List<EpubNavigationItemRef>.unmodifiable(nested),
          ),
        );
      } else {
        result.add(
          EpubNavigationItemRef(
            type: EpubNavigationItemType.header,
            title: title,
            nestedItems: List<EpubNavigationItemRef>.unmodifiable(nested),
          ),
        );
      }
    } else if (span != null) {
      final title = _firstNonEmpty([span.text, span.title, span.alt]);
      result.add(
        EpubNavigationItemRef(
          type: EpubNavigationItemType.header,
          title: title,
          nestedItems: List<EpubNavigationItemRef>.unmodifiable(nested),
        ),
      );
    }
  }
  return result;
}

String _firstNonEmpty(List<String?> values) {
  for (final value in values) {
    if (value != null && value.isNotEmpty) return value;
  }
  return '';
}

Future<EpubBook> _readEagerBook(EpubBookRef ref) async {
  final contentRef = ref.content;
  final localFiles = <String, EpubLocalContentFile>{};
  final htmlLocal = <EpubLocalTextContentFile>[];
  final cssLocal = <EpubLocalTextContentFile>[];
  final imagesLocal = <EpubLocalByteContentFile>[];
  final fontsLocal = <EpubLocalByteContentFile>[];
  final audioLocal = <EpubLocalByteContentFile>[];
  final allLocal = <EpubLocalContentFile>[];
  final htmlRemote = <EpubRemoteTextContentFile>[];
  final cssRemote = <EpubRemoteTextContentFile>[];
  final imagesRemote = <EpubRemoteByteContentFile>[];
  final fontsRemote = <EpubRemoteByteContentFile>[];
  final audioRemote = <EpubRemoteByteContentFile>[];
  final allRemote = <EpubRemoteContentFile>[];

  for (final refFile in contentRef.allFiles.local) {
    final bytes = await refFile.readContentAsBytes();
    if (refFile is EpubLocalTextContentFileRef) {
      final file = EpubLocalTextContentFile(
        key: refFile.key,
        contentType: refFile.contentType,
        contentMimeType: refFile.contentMimeType,
        filePath: refFile.filePath,
        content: _decodeUtf8(bytes),
      );
      localFiles[file.key] = file;
      allLocal.add(file);
      if (file.contentType == EpubContentType.xhtml11) {
        htmlLocal.add(file);
      } else if (file.contentType == EpubContentType.css) {
        cssLocal.add(file);
      }
    } else if (refFile is EpubLocalByteContentFileRef) {
      final file = EpubLocalByteContentFile(
        key: refFile.key,
        contentType: refFile.contentType,
        contentMimeType: refFile.contentMimeType,
        filePath: refFile.filePath,
        content: bytes,
      );
      localFiles[file.key] = file;
      allLocal.add(file);
      if (_isImageContentType(file.contentType)) {
        imagesLocal.add(file);
      } else if (_isFontContentType(file.contentType)) {
        fontsLocal.add(file);
      } else if (_isAudioContentType(file.contentType)) {
        audioLocal.add(file);
      }
    }
  }

  for (final remoteRef in contentRef.allFiles.remote) {
    final download = ref.options.remoteContentDownloader != null;
    final bytes = download ? await remoteRef.readContentAsBytes() : null;
    if (remoteRef is EpubRemoteTextContentFileRef) {
      final file = EpubRemoteTextContentFile(
        key: remoteRef.key,
        contentType: remoteRef.contentType,
        contentMimeType: remoteRef.contentMimeType,
        url: remoteRef.url,
        content: bytes == null ? null : _decodeUtf8(bytes),
      );
      allRemote.add(file);
      if (file.contentType == EpubContentType.xhtml11) {
        htmlRemote.add(file);
      } else if (file.contentType == EpubContentType.css) {
        cssRemote.add(file);
      }
    } else if (remoteRef is EpubRemoteByteContentFileRef) {
      final file = EpubRemoteByteContentFile(
        key: remoteRef.key,
        contentType: remoteRef.contentType,
        contentMimeType: remoteRef.contentMimeType,
        url: remoteRef.url,
        content: bytes,
      );
      allRemote.add(file);
      if (_isImageContentType(file.contentType)) {
        imagesRemote.add(file);
      } else if (_isFontContentType(file.contentType)) {
        fontsRemote.add(file);
      } else if (_isAudioContentType(file.contentType)) {
        audioRemote.add(file);
      }
    }
  }

  final coverKey = contentRef.cover?.key;
  final navKey = contentRef.navigationHtmlFile?.key;
  final coverFile = coverKey == null
      ? null
      : localFiles[coverKey] as EpubLocalByteContentFile?;
  final navFile = navKey == null
      ? null
      : localFiles[navKey] as EpubLocalTextContentFile?;
  final content = EpubContent(
    cover: coverFile,
    navigationHtmlFile: navFile,
    html: EpubContentCollection(
      local: htmlLocal,
      remote: htmlRemote,
      contentReaderOptions: ref.options.contentReaderOptions,
    ),
    css: EpubContentCollection(
      local: cssLocal,
      remote: cssRemote,
      contentReaderOptions: ref.options.contentReaderOptions,
    ),
    images: EpubContentCollection(
      local: imagesLocal,
      remote: imagesRemote,
      contentReaderOptions: ref.options.contentReaderOptions,
    ),
    fonts: EpubContentCollection(
      local: fontsLocal,
      remote: fontsRemote,
      contentReaderOptions: ref.options.contentReaderOptions,
    ),
    audio: EpubContentCollection(
      local: audioLocal,
      remote: audioRemote,
      contentReaderOptions: ref.options.contentReaderOptions,
    ),
    allFiles: EpubContentCollection(
      local: allLocal,
      remote: allRemote,
      contentReaderOptions: ref.options.contentReaderOptions,
    ),
  );

  final orderRefs = await ref.getReadingOrder();
  final readingOrder = <EpubLocalTextContentFile>[];
  for (final orderRef in orderRefs) {
    final existing = localFiles[orderRef.key];
    if (existing is EpubLocalTextContentFile) {
      readingOrder.add(existing);
    } else {
      final bytes = await orderRef.readContentAsBytes();
      final file = EpubLocalTextContentFile(
        key: orderRef.key,
        contentType: orderRef.contentType,
        contentMimeType: orderRef.contentMimeType,
        filePath: orderRef.filePath,
        content: _decodeUtf8(bytes),
      );
      localFiles[file.key] = file;
      readingOrder.add(file);
    }
  }

  final navRefs = await ref.getNavigation();
  List<EpubNavigationItem>? navigation;
  if (navRefs != null) {
    navigation = _convertNavigationItems(navRefs, localFiles);
  }
  return EpubBook(
    title: ref.title,
    author: ref.author,
    authorList: ref.authorList,
    description: ref.description,
    coverImage: coverFile?.content,
    readingOrder: List<EpubLocalTextContentFile>.unmodifiable(readingOrder),
    navigation: navigation,
    schema: ref.schema,
    content: content,
  );
}

bool _isImageContentType(EpubContentType type) =>
    type == EpubContentType.imageGif ||
    type == EpubContentType.imageJpeg ||
    type == EpubContentType.imagePng ||
    type == EpubContentType.imageSvg ||
    type == EpubContentType.imageWebp ||
    type == EpubContentType.imageBmp;

bool _isFontContentType(EpubContentType type) =>
    type == EpubContentType.fontTrueType ||
    type == EpubContentType.fontOpenType ||
    type == EpubContentType.fontSfnt ||
    type == EpubContentType.fontWoff ||
    type == EpubContentType.fontWoff2;

bool _isAudioContentType(EpubContentType type) =>
    type == EpubContentType.audioMp3 ||
    type == EpubContentType.audioMp4 ||
    type == EpubContentType.audioOgg;

List<EpubNavigationItem> _convertNavigationItems(
  List<EpubNavigationItemRef> refs,
  Map<String, EpubLocalContentFile> localFiles,
) {
  final result = <EpubNavigationItem>[];
  for (final ref in refs) {
    EpubLocalTextContentFile? contentFile;
    final contentRef = ref.contentFileRef;
    if (contentRef != null) {
      final file = localFiles[contentRef.key];
      if (file is EpubLocalTextContentFile) contentFile = file;
    }
    result.add(
      EpubNavigationItem(
        type: ref.type,
        title: ref.title,
        link: ref.link,
        contentFile: contentFile,
        nestedItems: List<EpubNavigationItem>.unmodifiable(
          _convertNavigationItems(ref.nestedItems, localFiles),
        ),
      ),
    );
  }
  return result;
}
