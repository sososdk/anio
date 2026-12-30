part of '../anepub.dart';

/// Options for writing an EPUB archive.
class EpubWriteOptions {
  /// Creates write options.
  const EpubWriteOptions({this.zip64 = false, this.compressionLevel = 6});

  /// Force ZIP64 structures for every entry.
  final bool zip64;

  /// Deflate compression level (`0..9`).
  final int compressionLevel;
}

final class _WriteEntry {
  _WriteEntry(this.name, this.data, this.compression, this.compressionLevel);

  final String name;
  final Uint8List data;
  final ZipCompression compression;
  final int compressionLevel;
}

/// Writes eager [EpubBook] models as valid EPUB 2 or EPUB 3 archives.
final class EpubWriter {
  const EpubWriter._();

  /// Writes [book] to an in-memory EPUB byte array.
  static Future<Uint8List> writeBook(
    EpubBook book, {
    EpubWriteOptions options = const EpubWriteOptions(),
  }) async {
    final entries = _buildEntries(book, options);
    return ZipEncoder(zip64: options.zip64).encodeBytes([
      for (final entry in entries)
        ZipEntryData.bytes(
          entry.name,
          entry.data,
          compression: entry.compression,
          compressionLevel: entry.compressionLevel,
        ),
    ]);
  }

  /// Writes [book] to [sink] as a ZIP stream and closes [sink].
  static Future<void> writeBookToSink(
    EpubBook book,
    AsyncSink sink, {
    EpubWriteOptions options = const EpubWriteOptions(),
  }) async {
    final entries = _buildEntries(book, options);
    final writer = ZipWriter(
      sink,
      zip64: options.zip64,
      compressionLevel: options.compressionLevel,
    );
    try {
      for (final entry in entries) {
        await writer.addBytes(
          entry.name,
          entry.data,
          compression: entry.compression,
          compressionLevel: entry.compressionLevel,
        );
      }
      await writer.close();
    } catch (_) {
      try {
        await writer.close();
      } catch (_) {}
      rethrow;
    }
  }
}

List<_WriteEntry> _buildEntries(EpubBook book, EpubWriteOptions options) {
  if (options.compressionLevel < 0 || options.compressionLevel > 9) {
    throw RangeError.range(options.compressionLevel, 0, 9, 'compressionLevel');
  }
  final package = book.schema.package;
  final metadata = package.metadata;
  if (metadata.titles.isEmpty || metadata.titles.first.title.trim().isEmpty) {
    throw const EpubWriteException('Book title is required.');
  }
  if (metadata.languages.isEmpty ||
      metadata.languages.first.language.trim().isEmpty) {
    throw const EpubWriteException('Book language is required.');
  }
  if (metadata.identifiers.isEmpty ||
      metadata.identifiers.first.identifier.trim().isEmpty) {
    throw const EpubWriteException('Book identifier is required.');
  }
  final version = package.epubVersion;
  final contentDir = _normalizeDirectory(book.schema.contentDirectoryPath);
  final opfPath = _joinArchivePath(contentDir, 'content.opf');

  final files = <String, Uint8List>{};
  final fileObjects = <String, EpubLocalContentFile>{};
  void addFile(EpubLocalContentFile file) {
    final path = _validateArchivePath(file.filePath);
    if (files.containsKey(path)) return;
    files[path] = file is EpubLocalTextContentFile
        ? Uint8List.fromList(utf8.encode(file.content))
        : (file as EpubLocalByteContentFile).content;
    fileObjects[path] = file;
  }

  for (final file in book.content.allFiles.local) {
    addFile(file);
  }
  final cover = book.content.cover;
  if (cover != null) addFile(cover);
  final navFile = book.content.navigationHtmlFile;
  if (navFile != null) addFile(navFile);
  for (final file in book.content.html.local) {
    addFile(file);
  }
  for (final file in book.content.css.local) {
    addFile(file);
  }
  for (final file in book.content.images.local) {
    addFile(file);
  }
  for (final file in book.content.fonts.local) {
    addFile(file);
  }
  for (final file in book.content.audio.local) {
    addFile(file);
  }

  const reservedPaths = {'mimetype', 'META-INF/container.xml'};
  for (final path in files.keys) {
    if (reservedPaths.contains(path) || path == opfPath) {
      throw EpubWriteException('Content file path "$path" is reserved.');
    }
  }

  final manifestItems = <EpubManifestItem>[...package.manifest.items];
  final documentIds = <String>{
    for (final item in manifestItems) item.id,
    for (final itemRef in package.spine.items)
      if (itemRef.id != null) itemRef.id!,
    if (package.id != null) package.id!,
    if (package.manifest.id != null) package.manifest.id!,
    if (package.spine.id != null) package.spine.id!,
  };
  void collectMetadataIds(EpubMetadata target) {
    void addAllIds(Iterable<String?> ids) {
      for (final id in ids) {
        if (id != null) documentIds.add(id);
      }
    }

    addAllIds(target.titles.map((item) => item.id));
    addAllIds(target.creators.map((item) => item.id));
    addAllIds(target.contributors.map((item) => item.id));
    addAllIds(target.subjects.map((item) => item.id));
    addAllIds(target.descriptions.map((item) => item.id));
    addAllIds(target.publishers.map((item) => item.id));
    addAllIds(target.dates.map((item) => item.id));
    addAllIds(target.types.map((item) => item.id));
    addAllIds(target.formats.map((item) => item.id));
    addAllIds(target.identifiers.map((item) => item.id));
    addAllIds(target.sources.map((item) => item.id));
    addAllIds(target.languages.map((item) => item.id));
    addAllIds(target.relations.map((item) => item.id));
    addAllIds(target.coverages.map((item) => item.id));
    addAllIds(target.rights.map((item) => item.id));
    addAllIds(target.metaItems.map((item) => item.id));
    addAllIds(target.links.map((item) => item.id));
  }

  void collectCollectionIds(EpubCollection collection) {
    if (collection.id != null) documentIds.add(collection.id!);
    if (collection.metadata != null) collectMetadataIds(collection.metadata!);
    for (final link in collection.links) {
      if (link.id != null) documentIds.add(link.id!);
    }
    for (final child in collection.nestedCollections) {
      collectCollectionIds(child);
    }
  }

  collectMetadataIds(metadata);
  for (final collection in package.collections) {
    collectCollectionIds(collection);
  }
  final usedIds = documentIds;
  final usedHrefs = <String>{
    for (final item in manifestItems) item.href,
    for (final path in files.keys) _relativePath(contentDir, path),
  };

  String uniqueId(String base) {
    var candidate = base;
    var index = 1;
    while (!usedIds.add(candidate)) {
      candidate = '$base-${index++}';
    }
    return candidate;
  }

  String uniqueHref(String base) {
    var candidate = base;
    var index = 1;
    while (!usedHrefs.add(candidate)) {
      final dot = base.lastIndexOf('.');
      candidate = dot == -1
          ? '$base-${index++}'
          : '${base.substring(0, dot)}-${index++}${base.substring(dot)}';
    }
    return candidate;
  }

  final existingNav = manifestItems
      .where(
        (item) =>
            item.properties.contains(EpubManifestProperty.nav) &&
            _isLocalPath(item.href),
      )
      .firstOrNull;
  final existingNcx = manifestItems
      .where(
        (item) =>
            _isLocalPath(item.href) &&
            (_contentTypeFromMimeType(item.mediaType) ==
                    EpubContentType.dtbookNcx ||
                (package.spine.toc != null && item.id == package.spine.toc)),
      )
      .firstOrNull;
  final navId = existingNav?.id ?? uniqueId('nav');
  final navHref = existingNav?.href ?? uniqueHref('nav.xhtml');
  final ncxId = existingNcx?.id ?? uniqueId('ncx');
  final ncxHref = existingNcx?.href ?? uniqueHref('toc.ncx');

  manifestItems.removeWhere((item) {
    if (version.isEpub3) {
      return item.properties.contains(EpubManifestProperty.nav);
    }
    return _contentTypeFromMimeType(item.mediaType) ==
            EpubContentType.dtbookNcx ||
        (package.spine.toc != null && item.id == package.spine.toc);
  });

  final navPath = _joinArchivePath(contentDir, navHref);
  final ncxPath = _joinArchivePath(contentDir, ncxHref);
  final generatedPaths = <String>{
    if (version.isEpub3) navPath,
    if (version.isEpub2) ncxPath,
  };
  for (final path in generatedPaths) {
    if (path == opfPath ||
        path == 'mimetype' ||
        path == 'META-INF/container.xml') {
      throw EpubWriteException(
        'Generated navigation file path "$path" conflicts with a reserved '
        'file.',
      );
    }
  }

  for (final item in manifestItems) {
    if (!_isLocalPath(item.href)) continue;
    final path = _joinArchivePath(contentDir, item.href);
    if (!files.containsKey(path) && !generatedPaths.contains(path)) {
      throw EpubWriteException(
        'Content file "${item.href}" is missing from book.content.',
      );
    }
  }

  final manifestPaths = <String>{
    for (final item in manifestItems)
      if (_isLocalPath(item.href)) _joinArchivePath(contentDir, item.href),
  };
  var extraIndex = 0;
  for (final entry in files.entries) {
    if (generatedPaths.contains(entry.key)) continue;
    if (manifestPaths.contains(entry.key)) continue;
    final file = fileObjects[entry.key]!;
    final href = _relativePath(contentDir, entry.key);
    usedHrefs.add(href);
    final id = uniqueId('item-${++extraIndex}');
    manifestItems.add(
      EpubManifestItem(id: id, href: href, mediaType: file.contentMimeType),
    );
    manifestPaths.add(entry.key);
  }

  if (version.isEpub3) {
    final navProperties = <EpubManifestProperty>[
      ...?existingNav?.properties.where(
        (property) => property != EpubManifestProperty.nav,
      ),
      EpubManifestProperty.nav,
    ];
    manifestItems.add(
      EpubManifestItem(
        id: navId,
        href: navHref,
        mediaType: 'application/xhtml+xml',
        properties: List<EpubManifestProperty>.unmodifiable(navProperties),
        unknownProperties: existingNav?.unknownProperties ?? const [],
      ),
    );
  } else {
    manifestItems.add(
      EpubManifestItem(
        id: ncxId,
        href: ncxHref,
        mediaType: 'application/x-dtbncx+xml',
        unknownProperties: existingNcx?.unknownProperties ?? const [],
      ),
    );
  }

  var coverItemId = 'cover-image';
  if (cover != null) {
    final coverPath = _validateArchivePath(cover.filePath);
    final coverHref = _relativePath(contentDir, coverPath);
    final existing = manifestItems
        .where((item) => _isLocalPath(item.href) && item.href == coverHref)
        .firstOrNull;
    if (existing != null) {
      coverItemId = existing.id;
      if (version.isEpub3 &&
          !existing.properties.contains(EpubManifestProperty.coverImage)) {
        final index = manifestItems.indexOf(existing);
        manifestItems[index] = EpubManifestItem(
          id: existing.id,
          href: existing.href,
          rawHref: existing.rawHref,
          mediaType: existing.mediaType,
          mediaOverlay: existing.mediaOverlay,
          requiredNamespace: existing.requiredNamespace,
          requiredModules: existing.requiredModules,
          fallback: existing.fallback,
          fallbackStyle: existing.fallbackStyle,
          properties: List<EpubManifestProperty>.unmodifiable([
            ...existing.properties,
            EpubManifestProperty.coverImage,
          ]),
          unknownProperties: existing.unknownProperties,
        );
      }
    } else {
      coverItemId = uniqueId('cover-image');
      manifestItems.add(
        EpubManifestItem(
          id: coverItemId,
          href: coverHref,
          mediaType: cover.contentMimeType,
          properties: version.isEpub3
              ? const [EpubManifestProperty.coverImage]
              : const [],
        ),
      );
    }
  }

  final spineItems = <EpubSpineItemRef>[];
  if (package.spine.items.isNotEmpty) {
    spineItems.addAll(package.spine.items);
  } else if (book.readingOrder.isNotEmpty) {
    for (final file in book.readingOrder) {
      final path = _validateArchivePath(file.filePath);
      final href = _relativePath(contentDir, path);
      final manifestItem = manifestItems
          .where((item) => _isLocalPath(item.href) && item.href == href)
          .firstOrNull;
      if (manifestItem == null) {
        throw EpubWriteException(
          'Reading order file "${file.filePath}" is not in the manifest.',
        );
      }
      spineItems.add(EpubSpineItemRef(idRef: manifestItem.id));
    }
  }
  if (spineItems.isEmpty) {
    throw const EpubWriteException(
      'EPUB spine must contain at least one item.',
    );
  }
  final manifestIds = {for (final item in manifestItems) item.id};
  for (final itemRef in spineItems) {
    if (!manifestIds.contains(itemRef.idRef)) {
      throw EpubWriteException(
        'Spine item references missing manifest item "${itemRef.idRef}".',
      );
    }
  }

  for (final itemRef in spineItems) {
    if (itemRef.id != null) documentIds.add(itemRef.id!);
  }

  final primaryIdentifierId = _primaryIdentifierId(package, documentIds);
  final navBytes = version.isEpub3
      ? Uint8List.fromList(
          utf8.encode(_buildNavXhtml(book, navPath, contentDir)),
        )
      : null;
  final ncxBytes = version.isEpub2
      ? Uint8List.fromList(utf8.encode(_buildNcxXml(book, ncxPath, contentDir)))
      : null;
  if (version.isEpub3 && navBytes != null) files[navPath] = navBytes;
  if (version.isEpub2 && ncxBytes != null) files[ncxPath] = ncxBytes;

  final metadataXml = _buildMetadataXml(
    metadata,
    version,
    primaryIdentifierId,
    cover != null ? coverItemId : null,
    documentIds,
  );
  final manifestXml = _buildManifestXml(manifestItems);
  final spineToc = version.isEpub2
      ? ncxId
      : (package.spine.toc != null && manifestIds.contains(package.spine.toc)
            ? package.spine.toc
            : null);
  final spineXml = _buildSpineXml(spineItems);
  final guideXml = package.guide == null || package.guide!.items.isEmpty
      ? ''
      : _buildGuideXml(package.guide!);
  final collectionsXml = package.collections.isEmpty
      ? ''
      : package.collections
            .map(
              (collection) =>
                  _buildCollectionXml(collection, version, documentIds),
            )
            .join();
  final packageDirection =
      package.textDirection == null ||
          package.textDirection == EpubTextDirection.unknown
      ? ''
      : ' dir="${package.textDirection!.name}"';
  final opfXml =
      '${_xmlDeclaration()}\n'
      '<package xmlns="http://www.idpf.org/2007/opf" '
      'xmlns:dc="http://purl.org/dc/elements/1.1/" '
      'xmlns:epub="http://www.idpf.org/2007/ops" '
      'version="${_packageVersionString(version)}"'
      '${package.uniqueIdentifier == null && primaryIdentifierId == null ? '' : ' unique-identifier="${_escapeXmlAttribute(primaryIdentifierId ?? package.uniqueIdentifier!)}"'}'
      '${package.id == null ? '' : ' id="${_escapeXmlAttribute(package.id!)}"'}'
      '$packageDirection'
      '${package.prefix == null ? '' : ' prefix="${_escapeXmlAttribute(package.prefix!)}"'}'
      '${package.language == null ? '' : ' xml:lang="${_escapeXmlAttribute(package.language!)}"'}>\n'
      '  <metadata>\n$metadataXml  </metadata>\n'
      '  <manifest${package.manifest.id == null ? '' : ' id="${_escapeXmlAttribute(package.manifest.id!)}"'}>\n$manifestXml  </manifest>\n'
      '  <spine${package.spine.id == null ? '' : ' id="${_escapeXmlAttribute(package.spine.id!)}"'}'
      '${package.spine.pageProgressionDirection == null || package.spine.pageProgressionDirection == EpubPageProgressionDirection.unknown ? '' : ' page-progression-direction="${_pageProgressionToken(package.spine.pageProgressionDirection!)}"'}'
      '${spineToc == null ? '' : ' toc="${_escapeXmlAttribute(spineToc)}"'}>\n'
      '$spineXml  </spine>\n'
      '$guideXml$collectionsXml'
      '</package>';

  final containerXml =
      '${_xmlDeclaration()}\n'
      '<container version="1.0" '
      'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
      '<rootfiles><rootfile full-path="${_escapeXmlAttribute(_encodePath(opfPath))}" '
      'media-type="application/oebps-package+xml"/></rootfiles></container>';

  final entries = <_WriteEntry>[
    _WriteEntry(
      'mimetype',
      Uint8List.fromList(utf8.encode('application/epub+zip')),
      ZipCompression.store,
      0,
    ),
    _WriteEntry(
      'META-INF/container.xml',
      Uint8List.fromList(utf8.encode(containerXml)),
      ZipCompression.deflate,
      options.compressionLevel,
    ),
    _WriteEntry(
      opfPath,
      Uint8List.fromList(utf8.encode(opfXml)),
      ZipCompression.deflate,
      options.compressionLevel,
    ),
  ];
  final contentPaths = files.keys.toList()..sort();
  for (final path in contentPaths) {
    if (path == opfPath) continue;
    entries.add(
      _WriteEntry(
        path,
        files[path]!,
        ZipCompression.deflate,
        options.compressionLevel,
      ),
    );
  }
  return entries;
}

String _normalizeDirectory(String path) {
  var normalized = _removeRepeatingSlashes(path.trim());
  while (normalized.startsWith('/')) {
    normalized = normalized.substring(1);
  }
  while (normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  if (normalized.isEmpty) return '';
  return _validateArchivePath(normalized);
}

String _validateArchivePath(String path) {
  final normalized = _removeRepeatingSlashes(path.trim());
  if (normalized.isEmpty ||
      normalized.startsWith('/') ||
      normalized.contains('\\') ||
      normalized.codeUnits.any(_isControlCodeUnit)) {
    throw EpubWriteException('Invalid archive path "$path".');
  }
  for (final segment in normalized.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw EpubWriteException('Invalid archive path "$path".');
    }
  }
  return normalized;
}

bool _isControlCodeUnit(int codeUnit) => codeUnit < 0x20 || codeUnit == 0x7f;

String _encodePath(String path) => _tryEncodePath(path);

String _encodePathWithAnchor(String path, String? anchor) {
  final encodedPath = _encodePath(path);
  if (anchor == null) return encodedPath;
  try {
    return '$encodedPath#${Uri.encodeComponent(anchor)}';
  } catch (_) {
    return '$encodedPath#$anchor';
  }
}

String _encodeManifestHref(EpubManifestItem item) {
  if (_isLocalPath(item.href)) return _encodePath(item.href);
  final raw = item.rawHref;
  return raw != null && !_isLocalPath(raw) ? raw : item.href;
}

String _encodeGuideHref(EpubGuideReference reference) {
  if (!_isLocalPath(reference.href)) {
    final raw = reference.rawHref;
    return raw != null && !_isLocalPath(raw) ? raw : reference.href;
  }
  if (reference.hrefPath != null) {
    return _encodePathWithAnchor(reference.hrefPath!, reference.anchor);
  }
  final split = _parseHref(reference.href);
  return _encodePathWithAnchor(split.path, split.anchor);
}

String _joinTokens(Iterable<String> tokens) =>
    tokens.where((token) => token.isNotEmpty).join(' ');

String _joinArchivePath(String directory, String relative) {
  if (directory.isEmpty) return relative;
  if (relative.isEmpty) return directory;
  return _combinePath(directory, relative);
}

String _relativePath(String fromDir, String targetPath) {
  final fromParts = fromDir.isEmpty ? <String>[] : fromDir.split('/');
  final targetParts = targetPath.split('/');
  var common = 0;
  while (common < fromParts.length &&
      common < targetParts.length &&
      fromParts[common] == targetParts[common]) {
    common++;
  }
  final parts = <String>[
    for (var i = common; i < fromParts.length; i++) '..',
    for (var i = common; i < targetParts.length; i++) targetParts[i],
  ];
  return parts.join('/');
}

String? _primaryIdentifierId(EpubPackage package, Set<String> documentIds) {
  final ids = package.metadata.identifiers
      .map((identifier) => identifier.id)
      .whereType<String>()
      .toList();
  if (package.uniqueIdentifier != null &&
      ids.contains(package.uniqueIdentifier)) {
    return package.uniqueIdentifier;
  }
  if (ids.isNotEmpty) return ids.first;
  if (package.uniqueIdentifier != null) {
    final base = package.uniqueIdentifier!;
    if (documentIds.add(base)) return base;
    var candidate = base;
    var index = 1;
    while (documentIds.contains(candidate)) {
      candidate = '$base-${index++}';
    }
    documentIds.add(candidate);
    return candidate;
  }
  if (package.metadata.identifiers.isNotEmpty) {
    var candidate = 'pub-id';
    var index = 1;
    while (documentIds.contains(candidate)) {
      candidate = 'pub-id-${index++}';
    }
    documentIds.add(candidate);
    return candidate;
  }
  return null;
}

String _packageVersionString(EpubVersion version) => switch (version) {
  EpubVersion.epub2 => '2.0',
  EpubVersion.epub3 => '3.0',
  EpubVersion.epub31 => '3.1',
};

String _pageProgressionToken(EpubPageProgressionDirection direction) =>
    switch (direction) {
      EpubPageProgressionDirection.ltr => 'ltr',
      EpubPageProgressionDirection.rtl => 'rtl',
      EpubPageProgressionDirection.defaultDirection => 'default',
      EpubPageProgressionDirection.unknown => 'default',
    };

String _buildMetadataXml(
  EpubMetadata metadata,
  EpubVersion version,
  String? primaryIdentifierId,
  String? coverItemId,
  Set<String> usedIds,
) {
  final buffer = StringBuffer();
  String uniqueMetadataId(String base) {
    if (usedIds.add(base)) return base;
    var candidate = base;
    var index = 1;
    while (!usedIds.add(candidate)) {
      candidate = '$base-${index++}';
    }
    return candidate;
  }

  final explicitPrimary =
      primaryIdentifierId != null &&
      metadata.identifiers.any(
        (identifier) => identifier.id == primaryIdentifierId,
      );
  final generatedRefinements = <String>{};
  String refinementKey(String refines, String property, String content) =>
      '${refines.trim()}|${property.trim().toLowerCase()}|${content.trim()}';
  void addGeneratedRefinement(String id, String property, String content) {
    generatedRefinements.add(refinementKey('#$id', property, content));
  }

  String attrs(String? id, EpubTextDirection? dir, String? lang) {
    final b = StringBuffer();
    if (id != null) b.write(' id="${_escapeXmlAttribute(id)}"');
    if (dir != null && dir != EpubTextDirection.unknown) {
      b.write(' dir="${dir.name}"');
    }
    if (lang != null) b.write(' xml:lang="${_escapeXmlAttribute(lang)}"');
    return b.toString();
  }

  for (final item in metadata.titles) {
    buffer.write(
      '    <dc:title${attrs(item.id, item.textDirection, item.language)}>'
      '${_escapeXmlText(item.title)}</dc:title>\n',
    );
  }
  var creatorIndex = 0;
  for (final item in metadata.creators) {
    creatorIndex++;
    final id =
        item.id ??
        (!version.isEpub2 && (item.fileAs != null || item.role != null)
            ? uniqueMetadataId('creator-$creatorIndex')
            : null);
    final legacyAttrs = version.isEpub2
        ? '${item.fileAs == null ? '' : ' file-as="${_escapeXmlAttribute(item.fileAs!)}"'}'
              '${item.role == null ? '' : ' role="${_escapeXmlAttribute(item.role!)}"'}'
        : '';
    buffer.write(
      '    <dc:creator${attrs(id, item.textDirection, item.language)}'
      '$legacyAttrs>${_escapeXmlText(item.creator)}</dc:creator>\n',
    );
    if (!version.isEpub2 && id != null && item.fileAs != null) {
      addGeneratedRefinement(id, 'file-as', item.fileAs!);
      buffer.write(
        '    <meta refines="#${_escapeXmlAttribute(id)}" '
        'property="file-as">${_escapeXmlText(item.fileAs!)}</meta>\n',
      );
    }
    if (!version.isEpub2 && id != null && item.role != null) {
      addGeneratedRefinement(id, 'role', item.role!);
      buffer.write(
        '    <meta refines="#${_escapeXmlAttribute(id)}" '
        'property="role" scheme="marc:relators">'
        '${_escapeXmlText(item.role!)}</meta>\n',
      );
    }
  }
  var contributorIndex = 0;
  for (final item in metadata.contributors) {
    contributorIndex++;
    final id =
        item.id ??
        (!version.isEpub2 && (item.fileAs != null || item.role != null)
            ? uniqueMetadataId('contributor-$contributorIndex')
            : null);
    final legacyAttrs = version.isEpub2
        ? '${item.fileAs == null ? '' : ' file-as="${_escapeXmlAttribute(item.fileAs!)}"'}'
              '${item.role == null ? '' : ' role="${_escapeXmlAttribute(item.role!)}"'}'
        : '';
    buffer.write(
      '    <dc:contributor${attrs(id, item.textDirection, item.language)}'
      '$legacyAttrs>${_escapeXmlText(item.contributor)}</dc:contributor>\n',
    );
    if (!version.isEpub2 && id != null && item.fileAs != null) {
      addGeneratedRefinement(id, 'file-as', item.fileAs!);
      buffer.write(
        '    <meta refines="#${_escapeXmlAttribute(id)}" '
        'property="file-as">${_escapeXmlText(item.fileAs!)}</meta>\n',
      );
    }
    if (!version.isEpub2 && id != null && item.role != null) {
      addGeneratedRefinement(id, 'role', item.role!);
      buffer.write(
        '    <meta refines="#${_escapeXmlAttribute(id)}" '
        'property="role" scheme="marc:relators">'
        '${_escapeXmlText(item.role!)}</meta>\n',
      );
    }
  }
  for (final item in metadata.subjects) {
    buffer.write(
      '    <dc:subject${attrs(item.id, item.textDirection, item.language)}>'
      '${_escapeXmlText(item.subject)}</dc:subject>\n',
    );
  }
  for (final item in metadata.descriptions) {
    buffer.write(
      '    <dc:description${attrs(item.id, item.textDirection, item.language)}>'
      '${_escapeXmlText(item.description)}</dc:description>\n',
    );
  }
  for (final item in metadata.publishers) {
    buffer.write(
      '    <dc:publisher${attrs(item.id, item.textDirection, item.language)}>'
      '${_escapeXmlText(item.publisher)}</dc:publisher>\n',
    );
  }
  var dateIndex = 0;
  for (final item in metadata.dates) {
    dateIndex++;
    final id =
        item.id ??
        (!version.isEpub2 && item.event != null
            ? uniqueMetadataId('date-$dateIndex')
            : null);
    final eventAttr = version.isEpub2 && item.event != null
        ? ' event="${_escapeXmlAttribute(item.event!)}"'
        : '';
    buffer.write(
      '    <dc:date${attrs(id, null, null)}$eventAttr>'
      '${_escapeXmlText(item.date)}</dc:date>\n',
    );
    if (!version.isEpub2 && id != null && item.event != null) {
      addGeneratedRefinement(id, 'event', item.event!);
      buffer.write(
        '    <meta refines="#${_escapeXmlAttribute(id)}" '
        'property="event">${_escapeXmlText(item.event!)}</meta>\n',
      );
    }
  }
  for (final item in metadata.types) {
    buffer.write(
      '    <dc:type${attrs(item.id, null, null)}>'
      '${_escapeXmlText(item.type)}</dc:type>\n',
    );
  }
  for (final item in metadata.formats) {
    buffer.write(
      '    <dc:format${attrs(item.id, null, null)}>'
      '${_escapeXmlText(item.format)}</dc:format>\n',
    );
  }
  var primaryAssigned = false;
  var identifierIndex = 0;
  for (final item in metadata.identifiers) {
    identifierIndex++;
    final usePrimary =
        item.id == null &&
        !explicitPrimary &&
        !primaryAssigned &&
        primaryIdentifierId != null;
    final id =
        item.id ??
        (usePrimary ? primaryIdentifierId : null) ??
        (!version.isEpub2 && item.scheme != null
            ? uniqueMetadataId('identifier-$identifierIndex')
            : null);
    if (usePrimary) primaryAssigned = true;
    final idAttr = id == null ? '' : ' id="${_escapeXmlAttribute(id)}"';
    final schemeAttr = version.isEpub2 && item.scheme != null
        ? ' scheme="${_escapeXmlAttribute(item.scheme!)}"'
        : '';
    buffer.write(
      '    <dc:identifier$idAttr$schemeAttr>'
      '${_escapeXmlText(item.identifier)}</dc:identifier>\n',
    );
    if (!version.isEpub2 && id != null && item.scheme != null) {
      addGeneratedRefinement(id, 'identifier-type', item.scheme!);
      buffer.write(
        '    <meta refines="#${_escapeXmlAttribute(id)}" '
        'property="identifier-type">${_escapeXmlText(item.scheme!)}</meta>\n',
      );
    }
  }
  for (final item in metadata.sources) {
    buffer.write(
      '    <dc:source${attrs(item.id, null, null)}>'
      '${_escapeXmlText(item.source)}</dc:source>\n',
    );
  }
  for (final item in metadata.languages) {
    buffer.write(
      '    <dc:language${attrs(item.id, null, null)}>'
      '${_escapeXmlText(item.language)}</dc:language>\n',
    );
  }
  for (final item in metadata.relations) {
    buffer.write(
      '    <dc:relation${attrs(item.id, item.textDirection, item.language)}>'
      '${_escapeXmlText(item.relation)}</dc:relation>\n',
    );
  }
  for (final item in metadata.coverages) {
    buffer.write(
      '    <dc:coverage${attrs(item.id, item.textDirection, item.language)}>'
      '${_escapeXmlText(item.coverage)}</dc:coverage>\n',
    );
  }
  for (final item in metadata.rights) {
    buffer.write(
      '    <dc:rights${attrs(item.id, item.textDirection, item.language)}>'
      '${_escapeXmlText(item.rights)}</dc:rights>\n',
    );
  }
  var hasCoverMeta = false;
  for (final meta in metadata.metaItems) {
    if (meta.name == null && meta.refines != null) {
      if (version.isEpub2) continue;
      final property = meta.property;
      if (property != null &&
          generatedRefinements.contains(
            refinementKey(meta.refines!, property, meta.content),
          )) {
        continue;
      }
    }
    final isCoverMeta = meta.name?.toLowerCase() == 'cover';
    if (isCoverMeta) hasCoverMeta = true;
    if (meta.name != null) {
      final content = isCoverMeta && version.isEpub2 && coverItemId != null
          ? coverItemId
          : meta.content;
      buffer.write(
        '    <meta${attrs(meta.id, meta.textDirection, meta.language)}'
        ' name="${_escapeXmlAttribute(meta.name!)}"'
        '${content.isEmpty ? '' : ' content="${_escapeXmlAttribute(content)}"'}'
        '${meta.scheme == null ? '' : ' scheme="${_escapeXmlAttribute(meta.scheme!)}"'}'
        '/>\n',
      );
    } else {
      final property = meta.property ?? '';
      buffer.write(
        '    <meta${attrs(meta.id, meta.textDirection, meta.language)}'
        '${property.isEmpty ? '' : ' property="${_escapeXmlAttribute(property)}"'}'
        '${meta.refines == null ? '' : ' refines="${_escapeXmlAttribute(meta.refines!)}"'}'
        '${meta.scheme == null ? '' : ' scheme="${_escapeXmlAttribute(meta.scheme!)}"'}'
        '>${_escapeXmlText(meta.content)}</meta>\n',
      );
    }
  }
  if (version.isEpub2 && coverItemId != null && !hasCoverMeta) {
    buffer.write(
      '    <meta name="cover" content="${_escapeXmlAttribute(coverItemId)}"/>\n',
    );
  }
  for (final link in metadata.links) {
    final rel = _joinTokens([
      ...link.relationships.map((relationship) => relationship.token),
      ...link.unknownRelationships,
    ]);
    final properties = _joinTokens([
      ...link.properties.map((property) => property.token),
      ...link.unknownProperties,
    ]);
    buffer.write(
      '    <link href="${_escapeXmlAttribute(link.href)}"'
      '${link.id == null ? '' : ' id="${_escapeXmlAttribute(link.id!)}"'}'
      '${link.mediaType == null ? '' : ' media-type="${_escapeXmlAttribute(link.mediaType!)}"'}'
      '${properties.isEmpty ? '' : ' properties="${_escapeXmlAttribute(properties)}"'}'
      '${link.refines == null ? '' : ' refines="${_escapeXmlAttribute(link.refines!)}"'}'
      '${rel.isEmpty ? '' : ' rel="${_escapeXmlAttribute(rel)}"'}'
      '${link.hrefLanguage == null ? '' : ' hreflang="${_escapeXmlAttribute(link.hrefLanguage!)}"'}'
      '/>\n',
    );
  }
  return buffer.toString();
}

String _buildManifestXml(List<EpubManifestItem> items) {
  final buffer = StringBuffer();
  for (final item in items) {
    final properties = _joinTokens([
      ...item.properties.map((property) => property.token),
      ...item.unknownProperties,
    ]);
    buffer.write(
      '    <item id="${_escapeXmlAttribute(item.id)}" '
      'href="${_escapeXmlAttribute(_encodeManifestHref(item))}" '
      'media-type="${_escapeXmlAttribute(item.mediaType)}"'
      '${item.mediaOverlay == null ? '' : ' media-overlay="${_escapeXmlAttribute(item.mediaOverlay!)}"'}'
      '${item.requiredNamespace == null ? '' : ' required-namespace="${_escapeXmlAttribute(item.requiredNamespace!)}"'}'
      '${item.requiredModules == null ? '' : ' required-modules="${_escapeXmlAttribute(item.requiredModules!)}"'}'
      '${item.fallback == null ? '' : ' fallback="${_escapeXmlAttribute(item.fallback!)}"'}'
      '${item.fallbackStyle == null ? '' : ' fallback-style="${_escapeXmlAttribute(item.fallbackStyle!)}"'}'
      '${properties.isEmpty ? '' : ' properties="${_escapeXmlAttribute(properties)}"'}'
      '/>\n',
    );
  }
  return buffer.toString();
}

String _buildSpineXml(List<EpubSpineItemRef> items) {
  final buffer = StringBuffer();
  for (final item in items) {
    final properties = _joinTokens([
      ...item.properties.map((property) => property.token),
      ...item.unknownProperties,
    ]);
    buffer.write(
      '    <itemref${item.id == null ? '' : ' id="${_escapeXmlAttribute(item.id!)}"'} '
      'idref="${_escapeXmlAttribute(item.idRef)}"'
      '${item.isLinear ? '' : ' linear="no"'}'
      '${properties.isEmpty ? '' : ' properties="${_escapeXmlAttribute(properties)}"'}'
      '/>\n',
    );
  }
  return buffer.toString();
}

String _buildGuideXml(EpubGuide guide) {
  final buffer = StringBuffer('  <guide>\n');
  for (final item in guide.items) {
    buffer.write(
      '    <reference type="${_escapeXmlAttribute(item.type)}"'
      '${item.title == null ? '' : ' title="${_escapeXmlAttribute(item.title!)}"'} '
      'href="${_escapeXmlAttribute(_encodeGuideHref(item))}"/>\n',
    );
  }
  buffer.write('  </guide>\n');
  return buffer.toString();
}

String _buildCollectionXml(
  EpubCollection collection,
  EpubVersion version,
  Set<String> usedIds,
) {
  final buffer = StringBuffer();
  final direction =
      collection.textDirection == null ||
          collection.textDirection == EpubTextDirection.unknown
      ? ''
      : ' dir="${collection.textDirection!.name}"';
  buffer.write(
    '  <collection role="${_escapeXmlAttribute(collection.role)}"'
    '${collection.id == null ? '' : ' id="${_escapeXmlAttribute(collection.id!)}"'}'
    '$direction'
    '${collection.language == null ? '' : ' xml:lang="${_escapeXmlAttribute(collection.language!)}"'}>\n',
  );
  if (collection.metadata != null) {
    buffer.write('    <metadata>\n');
    buffer.write(
      _buildMetadataXml(collection.metadata!, version, null, null, usedIds),
    );
    buffer.write('    </metadata>\n');
  }
  for (final link in collection.links) {
    final rel = _joinTokens([
      ...link.relationships.map((relationship) => relationship.token),
      ...link.unknownRelationships,
    ]);
    final properties = _joinTokens([
      ...link.properties.map((property) => property.token),
      ...link.unknownProperties,
    ]);
    buffer.write(
      '    <link href="${_escapeXmlAttribute(link.href)}"'
      '${link.id == null ? '' : ' id="${_escapeXmlAttribute(link.id!)}"'}'
      '${link.mediaType == null ? '' : ' media-type="${_escapeXmlAttribute(link.mediaType!)}"'}'
      '${properties.isEmpty ? '' : ' properties="${_escapeXmlAttribute(properties)}"'}'
      '${link.refines == null ? '' : ' refines="${_escapeXmlAttribute(link.refines!)}"'}'
      '${rel.isEmpty ? '' : ' rel="${_escapeXmlAttribute(rel)}"'}'
      '${link.hrefLanguage == null ? '' : ' hreflang="${_escapeXmlAttribute(link.hrefLanguage!)}"'}'
      '/>\n',
    );
  }
  for (final nested in collection.nestedCollections) {
    buffer.write(_buildCollectionXml(nested, version, usedIds));
  }
  buffer.write('  </collection>\n');
  return buffer.toString();
}

String _buildNavXhtml(EpubBook book, String navPath, String contentDir) {
  final navDir = _getDirectoryPath(navPath);
  final language = book.schema.package.metadata.languages.isEmpty
      ? 'en'
      : book.schema.package.metadata.languages.first.language;
  final navigation = book.navigation ?? const <EpubNavigationItem>[];
  var heading = 'Contents';
  var topLevel = navigation;
  if (navigation.length == 1 &&
      navigation.single.type == EpubNavigationItemType.header &&
      navigation.single.link == null) {
    heading = navigation.single.title;
    topLevel = navigation.single.nestedItems;
  }
  final buffer = StringBuffer()
    ..write('${_xmlDeclaration()}\n<!DOCTYPE html>\n')
    ..write(
      '<html xmlns="http://www.w3.org/1999/xhtml" '
      'xmlns:epub="http://www.idpf.org/2007/ops" '
      'xml:lang="${_escapeXmlAttribute(language)}">\n',
    )
    ..write('  <head><title>${_escapeXmlText(book.title)}</title></head>\n')
    ..write('  <body>\n')
    ..write('    <nav epub:type="toc" id="toc">\n')
    ..write('      <h1>${_escapeXmlText(heading)}</h1>\n');
  void writeOl(List<EpubNavigationItem> items, String indent) {
    buffer.write('$indent<ol>\n');
    for (final item in items) {
      buffer.write('$indent  <li>');
      if (item.type == EpubNavigationItemType.link && item.link != null) {
        final link = item.link!;
        final target = link.contentFilePath.isNotEmpty
            ? link.contentFilePath
            : _joinArchivePath(contentDir, link.contentFileUrl);
        final href = _relativePath(navDir, target);
        final hrefWithAnchor = _encodePathWithAnchor(href, link.anchor);
        buffer.write(
          '<a href="${_escapeXmlAttribute(hrefWithAnchor)}">'
          '${_escapeXmlText(item.title)}</a>',
        );
      } else {
        buffer.write('<span>${_escapeXmlText(item.title)}</span>');
      }
      if (item.nestedItems.isNotEmpty) {
        buffer.write('\n');
        writeOl(item.nestedItems, '$indent    ');
        buffer.write('$indent  ');
      }
      buffer.write('</li>\n');
    }
    buffer.write('$indent</ol>\n');
  }

  writeOl(topLevel, '      ');
  buffer
    ..write('    </nav>\n')
    ..write('  </body>\n')
    ..write('</html>\n');
  return buffer.toString();
}

String _buildNcxXml(EpubBook book, String ncxPath, String contentDir) {
  final ncxDir = _getDirectoryPath(ncxPath);
  final package = book.schema.package;
  final identifier = package.uniqueIdentifier == null
      ? (package.metadata.identifiers.isEmpty
            ? ''
            : package.metadata.identifiers.first.identifier)
      : package.metadata.identifiers
                .where((item) => item.id == package.uniqueIdentifier)
                .firstOrNull
                ?.identifier ??
            package.metadata.identifiers.firstOrNull?.identifier ??
            '';
  var playOrder = 0;
  var maxDepth = 1;
  String? srcFor(EpubNavigationItemLink? link) {
    if (link == null) return null;
    final target = link.contentFilePath.isNotEmpty
        ? link.contentFilePath
        : _joinArchivePath(contentDir, link.contentFileUrl);
    final href = _relativePath(ncxDir, target);
    return _encodePathWithAnchor(href, link.anchor);
  }

  final buffer = StringBuffer()
    ..write('${_xmlDeclaration()}\n')
    ..write(
      '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">\n',
    )
    ..write('  <head>\n')
    ..write(
      '    <meta name="dtb:uid" content="${_escapeXmlAttribute(identifier)}"/>\n',
    )
    ..write('    <meta name="dtb:depth" content="1"/>\n')
    ..write('    <meta name="dtb:totalPageCount" content="0"/>\n')
    ..write('    <meta name="dtb:maxPageNumber" content="0"/>\n')
    ..write('  </head>\n')
    ..write(
      '  <docTitle><text>${_escapeXmlText(book.title)}</text></docTitle>\n',
    )
    ..write('  <navMap>\n');

  void writePoints(List<EpubNavigationItem> items, int depth) {
    for (final item in items) {
      final src = srcFor(item.link);
      if (src == null) {
        writePoints(item.nestedItems, depth);
        continue;
      }
      if (depth > maxDepth) maxDepth = depth;
      playOrder++;
      final id = 'navPoint-$playOrder';
      buffer
        ..write(
          '    <navPoint id="$id" playOrder="$playOrder" '
          'style="depth$depth">\n',
        )
        ..write(
          '      <navLabel><text>${_escapeXmlText(item.title)}</text></navLabel>\n',
        )
        ..write('      <content src="${_escapeXmlAttribute(src)}"/>\n');
      writePoints(item.nestedItems, depth + 1);
      buffer.write('    </navPoint>\n');
    }
  }

  writePoints(book.navigation ?? const [], 1);
  buffer
    ..write('  </navMap>\n')
    ..write('</ncx>\n');
  final result = buffer.toString();
  return result.replaceFirst(
    '<meta name="dtb:depth" content="1"/>',
    '<meta name="dtb:depth" content="$maxDepth"/>',
  );
}
