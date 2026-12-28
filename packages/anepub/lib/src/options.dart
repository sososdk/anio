part of '../anepub.dart';

/// Preset controlling EPUB reader strictness.
enum EpubReaderOptionsPreset {
  /// Throw on malformed or missing required structures (default).
  strict,

  /// Tolerate common EPUB 2/3 imperfections while still validating core data.
  relaxed,

  /// Ignore or skip as many schema/content errors as possible.
  ignoreAllErrors,
}

/// Callback used to download remote content files referenced by a manifest.
typedef EpubContentDownloader = Future<Uint8List> Function(Uri url);

/// Options for parsing `META-INF/container.xml`.
class ContainerFileReaderOptions {
  /// Creates container file reader options.
  const ContainerFileReaderOptions({
    this.ignoreMissingContainerFile = false,
    this.ignoreContainerFileIsNotValidXmlError = false,
    this.ignoreMissingPackageFilePathError = false,
  });

  /// Ignore a missing `META-INF/container.xml` file.
  final bool ignoreMissingContainerFile;

  /// Ignore invalid XML in `META-INF/container.xml`.
  final bool ignoreContainerFileIsNotValidXmlError;

  /// Ignore a missing rootfile `full-path` attribute.
  final bool ignoreMissingPackageFilePathError;
}

/// Options for parsing the OPF package document.
class PackageReaderOptions {
  /// Creates package reader options.
  const PackageReaderOptions({
    this.ignoreMissingPackageFile = false,
    this.ignorePackageFileIsNotValidXmlError = false,
    this.ignoreMissingPackageNode = false,
    this.fallbackEpubVersion,
    this.ignoreMissingMetadataNode = false,
    this.ignoreMissingManifestNode = false,
    this.ignoreMissingSpineNode = false,
    this.ignoreMissingToc = false,
    this.skipInvalidManifestItems = false,
    this.skipDuplicateManifestItemIds = false,
    this.skipDuplicateManifestHrefs = false,
    this.skipInvalidSpineItems = false,
    this.skipInvalidGuideReferences = false,
    this.skipInvalidCollections = false,
  });

  /// Ignore a missing package document.
  final bool ignoreMissingPackageFile;

  /// Ignore invalid XML in the package document.
  final bool ignorePackageFileIsNotValidXmlError;

  /// Ignore a missing `package` root element.
  final bool ignoreMissingPackageNode;

  /// Version to use when the package version attribute is missing or invalid.
  final EpubVersion? fallbackEpubVersion;

  /// Ignore a missing `metadata` element.
  final bool ignoreMissingMetadataNode;

  /// Ignore a missing `manifest` element.
  final bool ignoreMissingManifestNode;

  /// Ignore a missing `spine` element.
  final bool ignoreMissingSpineNode;

  /// Ignore a missing EPUB 2 spine `toc` attribute.
  final bool ignoreMissingToc;

  /// Skip manifest items missing required attributes.
  final bool skipInvalidManifestItems;

  /// Skip manifest items with duplicate IDs.
  final bool skipDuplicateManifestItemIds;

  /// Skip manifest items with duplicate hrefs.
  final bool skipDuplicateManifestHrefs;

  /// Skip invalid spine itemrefs.
  final bool skipInvalidSpineItems;

  /// Skip invalid guide references.
  final bool skipInvalidGuideReferences;

  /// Skip invalid EPUB 3 collections.
  final bool skipInvalidCollections;
}

/// Options for parsing OPF metadata.
class MetadataReaderOptions {
  /// Creates metadata reader options.
  const MetadataReaderOptions({
    this.skipLinksWithoutHrefs = false,
    this.ignoreLinkWithoutRelError = false,
  });

  /// Skip metadata `link` elements without an `href` attribute.
  final bool skipLinksWithoutHrefs;

  /// Ignore a missing `rel` attribute on metadata `link` elements.
  final bool ignoreLinkWithoutRelError;
}

/// Options for reading the OPF spine and reading order.
class SpineReaderOptions {
  /// Creates spine reader options.
  const SpineReaderOptions({
    this.ignoreMissingManifestItems = false,
    this.skipSpineItemsReferencingRemoteContent = false,
    this.ignoreMissingContentFiles = false,
    this.ignoreContentFileIsNotContentDocumentError = false,
  });

  /// Ignore spine itemrefs whose manifest item is missing.
  final bool ignoreMissingManifestItems;

  /// Skip spine itemrefs that reference remote resources.
  final bool skipSpineItemsReferencingRemoteContent;

  /// Ignore missing local content files.
  final bool ignoreMissingContentFiles;

  /// Ignore spine items that are not content documents (XHTML/SVG).
  final bool ignoreContentFileIsNotContentDocumentError;
}

/// Options for building the navigation tree.
class NavigationReaderOptions {
  /// Creates navigation reader options.
  const NavigationReaderOptions({
    this.allowEpub2NavigationItemsWithEmptyTitles = false,
    this.skipRemoteNavigationItems = false,
    this.skipNavigationItemsReferencingMissingContent = false,
    this.skipNavigationItemsReferencingNonContentDocuments = false,
  });

  /// Allow EPUB 2 navigation points without a navigation label.
  final bool allowEpub2NavigationItemsWithEmptyTitles;

  /// Skip navigation items whose href is a remote URL.
  final bool skipRemoteNavigationItems;

  /// Skip navigation items referencing content missing from the manifest.
  final bool skipNavigationItemsReferencingMissingContent;

  /// Skip navigation items referencing non-content-document files.
  final bool skipNavigationItemsReferencingNonContentDocuments;
}

/// Options for parsing EPUB 2 NCX documents.
class Epub2NcxReaderOptions {
  /// Creates EPUB 2 NCX reader options.
  const Epub2NcxReaderOptions({
    this.ignoreMissingTocManifestItemError = false,
    this.ignoreMissingTocFileError = false,
    this.ignoreTocFileIsTooLargeError = false,
    this.ignoreTocFileIsNotValidXmlError = false,
    this.ignoreMissingNcxElementError = false,
    this.ignoreMissingHeadElementError = false,
    this.ignoreMissingDocTitleElementError = false,
    this.ignoreMissingNavMapElementError = false,
    this.skipInvalidMetaElements = false,
    this.skipNavigationPointsWithMissingIds = false,
    this.allowNavigationPointsWithoutLabels = false,
    this.ignoreMissingContentForNavigationPoints = false,
    this.skipInvalidNavigationLabels = false,
    this.skipInvalidNavigationContent = false,
    this.replaceMissingPageTargetTypesWithUnknown = false,
    this.allowNavigationPageTargetsWithoutLabels = false,
    this.allowNavigationListsWithoutLabels = false,
    this.skipInvalidNavigationTargets = false,
    this.allowNavigationTargetsWithoutLabels = false,
  });

  /// Ignore a missing manifest item with the `toc` ID.
  final bool ignoreMissingTocManifestItemError;

  /// Ignore a missing NCX file.
  final bool ignoreMissingTocFileError;

  /// Ignore an oversized NCX file.
  final bool ignoreTocFileIsTooLargeError;

  /// Ignore invalid XML in the NCX file.
  final bool ignoreTocFileIsNotValidXmlError;

  /// Ignore a missing `ncx` element.
  final bool ignoreMissingNcxElementError;

  /// Ignore a missing `head` element.
  final bool ignoreMissingHeadElementError;

  /// Ignore a missing `docTitle` element.
  final bool ignoreMissingDocTitleElementError;

  /// Ignore a missing `navMap` element.
  final bool ignoreMissingNavMapElementError;

  /// Skip invalid `meta` elements.
  final bool skipInvalidMetaElements;

  /// Skip navigation points without an `id` attribute.
  final bool skipNavigationPointsWithMissingIds;

  /// Allow navigation points without navigation labels.
  final bool allowNavigationPointsWithoutLabels;

  /// Ignore navigation points missing their `content` element.
  final bool ignoreMissingContentForNavigationPoints;

  /// Skip invalid navigation labels.
  final bool skipInvalidNavigationLabels;

  /// Skip invalid navigation content elements.
  final bool skipInvalidNavigationContent;

  /// Use `unknown` when a page target type is missing.
  final bool replaceMissingPageTargetTypesWithUnknown;

  /// Allow page targets without labels.
  final bool allowNavigationPageTargetsWithoutLabels;

  /// Allow navigation lists without labels.
  final bool allowNavigationListsWithoutLabels;

  /// Skip invalid navigation targets.
  final bool skipInvalidNavigationTargets;

  /// Allow navigation targets without labels.
  final bool allowNavigationTargetsWithoutLabels;
}

/// Options for parsing EPUB 3 navigation documents.
class Epub3NavDocumentReaderOptions {
  /// Creates EPUB 3 navigation document reader options.
  const Epub3NavDocumentReaderOptions({
    this.ignoreMissingNavManifestItemError = false,
    this.ignoreMissingNavFileError = false,
    this.ignoreNavFileIsTooLargeError = false,
    this.ignoreNavFileIsNotValidXmlError = false,
    this.ignoreMissingHtmlElementError = false,
    this.ignoreMissingBodyElementError = false,
    this.skipNavsWithMissingOlElements = false,
    this.skipInvalidLiElements = false,
  });

  /// Ignore a missing manifest item with the `nav` property.
  final bool ignoreMissingNavManifestItemError;

  /// Ignore a missing navigation document file.
  final bool ignoreMissingNavFileError;

  /// Ignore an oversized navigation document file.
  final bool ignoreNavFileIsTooLargeError;

  /// Ignore invalid XML in the navigation document.
  final bool ignoreNavFileIsNotValidXmlError;

  /// Ignore a missing `html` element.
  final bool ignoreMissingHtmlElementError;

  /// Ignore a missing `body` element.
  final bool ignoreMissingBodyElementError;

  /// Skip `nav` elements missing an `ol` child.
  final bool skipNavsWithMissingOlElements;

  /// Skip invalid `li` elements.
  final bool skipInvalidLiElements;
}

/// Options for detecting the book cover.
class BookCoverReaderOptions {
  /// Creates cover reader options.
  const BookCoverReaderOptions({
    this.epub2MetadataIgnoreMissingContent = false,
    this.epub2MetadataIgnoreMissingManifestItem = false,
    this.epub2MetadataIgnoreMissingContentFile = false,
    this.epub3IgnoreMissingContentFile = false,
    this.ignoreRemoteContentFileError = false,
  });

  /// Ignore an EPUB 2 cover meta element without content.
  final bool epub2MetadataIgnoreMissingContent;

  /// Ignore a missing manifest item referenced by EPUB 2 cover metadata.
  final bool epub2MetadataIgnoreMissingManifestItem;

  /// Ignore a missing EPUB 2 cover content file.
  final bool epub2MetadataIgnoreMissingContentFile;

  /// Ignore a missing EPUB 3 cover content file.
  final bool epub3IgnoreMissingContentFile;

  /// Ignore remote cover content files.
  final bool ignoreRemoteContentFileError;
}

/// Options for building the content file collections.
class ContentReaderOptions {
  /// Creates content reader options.
  const ContentReaderOptions({
    this.ignoreMissingFileError = false,
    this.ignoreFileIsTooLargeError = false,
    this.ignoreRemoteEpub3NavigationFileError = false,
    this.skipItemsWithDuplicateHrefs = false,
    this.skipItemsWithDuplicateFilePaths = false,
    this.skipItemsWithDuplicateUrls = false,
  });

  /// Ignore missing content files.
  final bool ignoreMissingFileError;

  /// Ignore oversized content files.
  final bool ignoreFileIsTooLargeError;

  /// Ignore remote EPUB 3 navigation files.
  final bool ignoreRemoteEpub3NavigationFileError;

  /// Skip items with duplicate hrefs.
  final bool skipItemsWithDuplicateHrefs;

  /// Skip items with duplicate absolute file paths.
  final bool skipItemsWithDuplicateFilePaths;

  /// Skip remote items with duplicate URLs.
  final bool skipItemsWithDuplicateUrls;
}

/// Options for parsing SMIL media overlay documents.
class SmilReaderOptions {
  /// Creates SMIL reader options.
  const SmilReaderOptions({
    this.ignoreMissingSmilFileError = false,
    this.ignoreSmilFileIsTooLargeError = false,
    this.ignoreSmilFileIsNotValidXmlError = false,
    this.ignoreMissingSmilElementError = false,
    this.ignoreMissingSmilVersionError = false,
    this.ignoreUnsupportedSmilVersionError = false,
    this.ignoreMissingBodyElementError = false,
    this.ignoreBodyMissingSeqOrParElementsError = false,
    this.ignoreSeqMissingSeqOrParElementsError = false,
    this.skipParsWithoutTextElements = false,
    this.skipTextsWithoutSrcAttributes = false,
    this.skipAudiosWithoutSrcAttributes = false,
  });

  /// Ignore a missing SMIL file.
  final bool ignoreMissingSmilFileError;

  /// Ignore an oversized SMIL file.
  final bool ignoreSmilFileIsTooLargeError;

  /// Ignore invalid XML in a SMIL file.
  final bool ignoreSmilFileIsNotValidXmlError;

  /// Ignore a missing `smil` element.
  final bool ignoreMissingSmilElementError;

  /// Ignore a missing SMIL version.
  final bool ignoreMissingSmilVersionError;

  /// Ignore unsupported SMIL versions.
  final bool ignoreUnsupportedSmilVersionError;

  /// Ignore a missing `body` element.
  final bool ignoreMissingBodyElementError;

  /// Ignore a body missing both `seq` and `par` children.
  final bool ignoreBodyMissingSeqOrParElementsError;

  /// Ignore a `seq` missing both `seq` and `par` children.
  final bool ignoreSeqMissingSeqOrParElementsError;

  /// Skip `par` elements without a `text` child.
  final bool skipParsWithoutTextElements;

  /// Skip `text` elements without a `src` attribute.
  final bool skipTextsWithoutSrcAttributes;

  /// Skip `audio` elements without a `src` attribute.
  final bool skipAudiosWithoutSrcAttributes;
}

/// Options for parsing XML schema documents.
class XmlReaderOptions {
  /// Creates XML reader options.
  const XmlReaderOptions({this.skipXmlHeaders = false});

  /// Strip a leading XML declaration before parsing (for XML 1.1 headers).
  final bool skipXmlHeaders;
}

/// Options configuring EPUB reading behavior.
class EpubReaderOptions {
  /// Creates reader options (defaults match the strict preset).
  const EpubReaderOptions({
    this.packageReaderOptions = const PackageReaderOptions(),
    this.bookCoverReaderOptions = const BookCoverReaderOptions(),
    this.containerFileReaderOptions = const ContainerFileReaderOptions(),
    this.contentReaderOptions = const ContentReaderOptions(),
    this.epub2NcxReaderOptions = const Epub2NcxReaderOptions(),
    this.epub3NavDocumentReaderOptions = const Epub3NavDocumentReaderOptions(),
    this.metadataReaderOptions = const MetadataReaderOptions(),
    this.navigationReaderOptions = const NavigationReaderOptions(),
    this.smilReaderOptions = const SmilReaderOptions(),
    this.spineReaderOptions = const SpineReaderOptions(),
    this.xmlReaderOptions = const XmlReaderOptions(),
    this.remoteContentDownloader,
  });

  /// Creates options for [preset].
  factory EpubReaderOptions.withPreset(EpubReaderOptionsPreset preset) {
    switch (preset) {
      case EpubReaderOptionsPreset.strict:
        return const EpubReaderOptions();
      case EpubReaderOptionsPreset.relaxed:
        return const EpubReaderOptions(
          packageReaderOptions: PackageReaderOptions(
            fallbackEpubVersion: EpubVersion.epub2,
            ignoreMissingToc: true,
          ),
          bookCoverReaderOptions: BookCoverReaderOptions(
            epub2MetadataIgnoreMissingManifestItem: true,
          ),
          navigationReaderOptions: NavigationReaderOptions(
            skipNavigationItemsReferencingMissingContent: true,
            skipNavigationItemsReferencingNonContentDocuments: true,
          ),
          epub2NcxReaderOptions: Epub2NcxReaderOptions(
            skipNavigationPointsWithMissingIds: true,
          ),
        );
      case EpubReaderOptionsPreset.ignoreAllErrors:
        return const EpubReaderOptions(
          containerFileReaderOptions: ContainerFileReaderOptions(
            ignoreMissingContainerFile: true,
            ignoreContainerFileIsNotValidXmlError: true,
            ignoreMissingPackageFilePathError: true,
          ),
          packageReaderOptions: PackageReaderOptions(
            ignoreMissingPackageFile: true,
            ignorePackageFileIsNotValidXmlError: true,
            ignoreMissingPackageNode: true,
            fallbackEpubVersion: EpubVersion.epub2,
            ignoreMissingMetadataNode: true,
            ignoreMissingManifestNode: true,
            ignoreMissingSpineNode: true,
            ignoreMissingToc: true,
            skipInvalidManifestItems: true,
            skipDuplicateManifestItemIds: true,
            skipDuplicateManifestHrefs: true,
            skipInvalidSpineItems: true,
            skipInvalidGuideReferences: true,
            skipInvalidCollections: true,
          ),
          bookCoverReaderOptions: BookCoverReaderOptions(
            epub2MetadataIgnoreMissingContent: true,
            epub2MetadataIgnoreMissingManifestItem: true,
            epub2MetadataIgnoreMissingContentFile: true,
            epub3IgnoreMissingContentFile: true,
            ignoreRemoteContentFileError: true,
          ),
          contentReaderOptions: ContentReaderOptions(
            ignoreMissingFileError: true,
            ignoreFileIsTooLargeError: true,
            ignoreRemoteEpub3NavigationFileError: true,
            skipItemsWithDuplicateHrefs: true,
            skipItemsWithDuplicateFilePaths: true,
            skipItemsWithDuplicateUrls: true,
          ),
          epub2NcxReaderOptions: Epub2NcxReaderOptions(
            ignoreMissingTocManifestItemError: true,
            ignoreMissingTocFileError: true,
            ignoreTocFileIsTooLargeError: true,
            ignoreTocFileIsNotValidXmlError: true,
            ignoreMissingNcxElementError: true,
            ignoreMissingHeadElementError: true,
            ignoreMissingDocTitleElementError: true,
            ignoreMissingNavMapElementError: true,
            skipInvalidMetaElements: true,
            skipNavigationPointsWithMissingIds: true,
            allowNavigationPointsWithoutLabels: true,
            ignoreMissingContentForNavigationPoints: true,
            skipInvalidNavigationLabels: true,
            skipInvalidNavigationContent: true,
            replaceMissingPageTargetTypesWithUnknown: true,
            allowNavigationPageTargetsWithoutLabels: true,
            allowNavigationListsWithoutLabels: true,
            skipInvalidNavigationTargets: true,
            allowNavigationTargetsWithoutLabels: true,
          ),
          epub3NavDocumentReaderOptions: Epub3NavDocumentReaderOptions(
            ignoreMissingNavManifestItemError: true,
            ignoreMissingNavFileError: true,
            ignoreNavFileIsTooLargeError: true,
            ignoreNavFileIsNotValidXmlError: true,
            ignoreMissingHtmlElementError: true,
            ignoreMissingBodyElementError: true,
            skipNavsWithMissingOlElements: true,
            skipInvalidLiElements: true,
          ),
          metadataReaderOptions: MetadataReaderOptions(
            skipLinksWithoutHrefs: true,
            ignoreLinkWithoutRelError: true,
          ),
          navigationReaderOptions: NavigationReaderOptions(
            allowEpub2NavigationItemsWithEmptyTitles: true,
            skipRemoteNavigationItems: true,
            skipNavigationItemsReferencingMissingContent: true,
            skipNavigationItemsReferencingNonContentDocuments: true,
          ),
          smilReaderOptions: SmilReaderOptions(
            ignoreMissingSmilFileError: true,
            ignoreSmilFileIsTooLargeError: true,
            ignoreSmilFileIsNotValidXmlError: true,
            ignoreMissingSmilElementError: true,
            ignoreMissingSmilVersionError: true,
            ignoreUnsupportedSmilVersionError: true,
            ignoreMissingBodyElementError: true,
            ignoreBodyMissingSeqOrParElementsError: true,
            ignoreSeqMissingSeqOrParElementsError: true,
            skipParsWithoutTextElements: true,
            skipTextsWithoutSrcAttributes: true,
            skipAudiosWithoutSrcAttributes: true,
          ),
          spineReaderOptions: SpineReaderOptions(
            ignoreMissingManifestItems: true,
            skipSpineItemsReferencingRemoteContent: true,
            ignoreMissingContentFiles: true,
            ignoreContentFileIsNotContentDocumentError: true,
          ),
          xmlReaderOptions: XmlReaderOptions(skipXmlHeaders: true),
        );
    }
  }

  /// Options for parsing the OPF package document.
  final PackageReaderOptions packageReaderOptions;

  /// Options for detecting the cover image.
  final BookCoverReaderOptions bookCoverReaderOptions;

  /// Options for parsing `META-INF/container.xml`.
  final ContainerFileReaderOptions containerFileReaderOptions;

  /// Options for building content file collections.
  final ContentReaderOptions contentReaderOptions;

  /// Options for parsing EPUB 2 NCX documents.
  final Epub2NcxReaderOptions epub2NcxReaderOptions;

  /// Options for parsing EPUB 3 navigation documents.
  final Epub3NavDocumentReaderOptions epub3NavDocumentReaderOptions;

  /// Options for parsing OPF metadata.
  final MetadataReaderOptions metadataReaderOptions;

  /// Options for building navigation trees.
  final NavigationReaderOptions navigationReaderOptions;

  /// Options for parsing SMIL media overlays.
  final SmilReaderOptions smilReaderOptions;

  /// Options for reading the OPF spine and reading order.
  final SpineReaderOptions spineReaderOptions;

  /// Options for parsing XML documents.
  final XmlReaderOptions xmlReaderOptions;

  /// Optional callback to download remote manifest resources on demand.
  final EpubContentDownloader? remoteContentDownloader;
}
