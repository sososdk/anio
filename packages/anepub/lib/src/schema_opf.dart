part of '../anepub.dart';

/// EPUB specification version of a package.
enum EpubVersion {
  /// EPUB 2 (2.0 or 2.0.1).
  epub2('2'),

  /// EPUB 3 (3.0, 3.0.1, 3.2, or 3.3).
  epub3('3'),

  /// Deprecated EPUB 3.1.
  epub31('3.1');

  const EpubVersion(this.versionString);

  /// Canonical version string written to `package@version`.
  final String versionString;

  /// Whether this is EPUB 2.
  bool get isEpub2 => this == EpubVersion.epub2;

  /// Whether this is any EPUB 3 version.
  bool get isEpub3 => this != EpubVersion.epub2;

  /// Parses a package version string, returning `null` if unsupported.
  static EpubVersion? tryParse(String? value) {
    final v = value?.trim();
    switch (v) {
      case '2':
      case '2.0':
      case '2.0.1':
        return EpubVersion.epub2;
      case '3':
      case '3.0':
      case '3.0.1':
      case '3.2':
      case '3.3':
        return EpubVersion.epub3;
      case '3.1':
        return EpubVersion.epub31;
      default:
        return null;
    }
  }
}

/// Text direction value used by package/metadata elements.
enum EpubTextDirection {
  /// Left-to-right.
  ltr,

  /// Right-to-left.
  rtl,

  /// Determined by the Unicode bidi algorithm.
  auto,

  /// Unknown or unsupported direction.
  unknown;

  /// Parses a direction attribute value.
  static EpubTextDirection parse(String? value) {
    switch (value?.trim().toLowerCase()) {
      case 'ltr':
        return EpubTextDirection.ltr;
      case 'rtl':
        return EpubTextDirection.rtl;
      case 'auto':
        return EpubTextDirection.auto;
      default:
        return EpubTextDirection.unknown;
    }
  }
}

/// Page progression direction of the spine.
enum EpubPageProgressionDirection {
  /// Default direction based on language.
  defaultDirection,

  /// Left-to-right.
  ltr,

  /// Right-to-left.
  rtl,

  /// Unknown or unsupported direction.
  unknown;

  /// Parses a page-progression-direction value.
  static EpubPageProgressionDirection parse(String? value) {
    switch (value?.trim().toLowerCase()) {
      case 'default':
        return EpubPageProgressionDirection.defaultDirection;
      case 'ltr':
        return EpubPageProgressionDirection.ltr;
      case 'rtl':
        return EpubPageProgressionDirection.rtl;
      default:
        return EpubPageProgressionDirection.unknown;
    }
  }
}

/// Property declared on an OPF manifest item.
enum EpubManifestProperty {
  /// `cover-image`.
  coverImage,

  /// `mathml`.
  mathml,

  /// `nav`.
  nav,

  /// `remote-resources`.
  remoteResources,

  /// `scripted`.
  scripted,

  /// `svg`.
  svg,

  /// Unknown property.
  unknown;

  /// Parses a whitespace-separated property list.
  static List<EpubManifestProperty> parseList(String? value) {
    if (value == null || value.trim().isEmpty) return const [];
    return value
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .map(parse)
        .toList(growable: false);
  }

  /// Parses a single manifest property.
  static EpubManifestProperty parse(String value) {
    switch (value.trim().toLowerCase()) {
      case 'cover-image':
        return EpubManifestProperty.coverImage;
      case 'mathml':
        return EpubManifestProperty.mathml;
      case 'nav':
        return EpubManifestProperty.nav;
      case 'remote-resources':
        return EpubManifestProperty.remoteResources;
      case 'scripted':
        return EpubManifestProperty.scripted;
      case 'svg':
        return EpubManifestProperty.svg;
      default:
        return EpubManifestProperty.unknown;
    }
  }

  /// Returns the EPUB property token.
  String get token => switch (this) {
    EpubManifestProperty.coverImage => 'cover-image',
    EpubManifestProperty.mathml => 'mathml',
    EpubManifestProperty.nav => 'nav',
    EpubManifestProperty.remoteResources => 'remote-resources',
    EpubManifestProperty.scripted => 'scripted',
    EpubManifestProperty.svg => 'svg',
    EpubManifestProperty.unknown => '',
  };
}

/// Property declared on an OPF spine itemref.
enum EpubSpineProperty {
  /// `rendition:layout-pre-paginated`.
  layoutPrePaginated,

  /// `rendition:layout-reflowable`.
  layoutReflowable,

  /// `rendition:orientation-auto`.
  orientationAuto,

  /// `rendition:orientation-landscape`.
  orientationLandscape,

  /// `rendition:orientation-portrait`.
  orientationPortrait,

  /// `rendition:spread-auto`.
  spreadAuto,

  /// `rendition:spread-both`.
  spreadBoth,

  /// `rendition:spread-landscape`.
  spreadLandscape,

  /// `rendition:spread-none`.
  spreadNone,

  /// `rendition:page-spread-center`.
  pageSpreadCenter,

  /// `page-spread-left` / `rendition:page-spread-left`.
  pageSpreadLeft,

  /// `page-spread-right` / `rendition:page-spread-right`.
  pageSpreadRight,

  /// `rendition:flow-paginated`.
  flowPaginated,

  /// `rendition:flow-scrolled-continuous`.
  flowScrolledContinuous,

  /// `rendition:flow-scrolled-doc`.
  flowScrolledDoc,

  /// `rendition:flow-auto`.
  flowAuto,

  /// `rendition:align-x-center`.
  alignXCenter,

  /// Unknown property.
  unknown;

  /// Parses a whitespace-separated property list.
  static List<EpubSpineProperty> parseList(String? value) {
    if (value == null || value.trim().isEmpty) return const [];
    return value
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .map(parse)
        .toList(growable: false);
  }

  /// Parses a single spine property.
  static EpubSpineProperty parse(String value) {
    switch (value.trim().toLowerCase()) {
      case 'rendition:layout-pre-paginated':
        return EpubSpineProperty.layoutPrePaginated;
      case 'rendition:layout-reflowable':
        return EpubSpineProperty.layoutReflowable;
      case 'rendition:orientation-auto':
        return EpubSpineProperty.orientationAuto;
      case 'rendition:orientation-landscape':
        return EpubSpineProperty.orientationLandscape;
      case 'rendition:orientation-portrait':
        return EpubSpineProperty.orientationPortrait;
      case 'rendition:spread-auto':
        return EpubSpineProperty.spreadAuto;
      case 'rendition:spread-both':
        return EpubSpineProperty.spreadBoth;
      case 'rendition:spread-landscape':
        return EpubSpineProperty.spreadLandscape;
      case 'rendition:spread-none':
        return EpubSpineProperty.spreadNone;
      case 'rendition:page-spread-center':
        return EpubSpineProperty.pageSpreadCenter;
      case 'rendition:page-spread-left':
      case 'page-spread-left':
        return EpubSpineProperty.pageSpreadLeft;
      case 'rendition:page-spread-right':
      case 'page-spread-right':
        return EpubSpineProperty.pageSpreadRight;
      case 'rendition:flow-paginated':
        return EpubSpineProperty.flowPaginated;
      case 'rendition:flow-scrolled-continuous':
        return EpubSpineProperty.flowScrolledContinuous;
      case 'rendition:flow-scrolled-doc':
        return EpubSpineProperty.flowScrolledDoc;
      case 'rendition:flow-auto':
        return EpubSpineProperty.flowAuto;
      case 'rendition:align-x-center':
        return EpubSpineProperty.alignXCenter;
      default:
        return EpubSpineProperty.unknown;
    }
  }

  /// Returns the EPUB property token.
  String get token => switch (this) {
    EpubSpineProperty.layoutPrePaginated => 'rendition:layout-pre-paginated',
    EpubSpineProperty.layoutReflowable => 'rendition:layout-reflowable',
    EpubSpineProperty.orientationAuto => 'rendition:orientation-auto',
    EpubSpineProperty.orientationLandscape => 'rendition:orientation-landscape',
    EpubSpineProperty.orientationPortrait => 'rendition:orientation-portrait',
    EpubSpineProperty.spreadAuto => 'rendition:spread-auto',
    EpubSpineProperty.spreadBoth => 'rendition:spread-both',
    EpubSpineProperty.spreadLandscape => 'rendition:spread-landscape',
    EpubSpineProperty.spreadNone => 'rendition:spread-none',
    EpubSpineProperty.pageSpreadCenter => 'rendition:page-spread-center',
    EpubSpineProperty.pageSpreadLeft => 'page-spread-left',
    EpubSpineProperty.pageSpreadRight => 'page-spread-right',
    EpubSpineProperty.flowPaginated => 'rendition:flow-paginated',
    EpubSpineProperty.flowScrolledContinuous =>
      'rendition:flow-scrolled-continuous',
    EpubSpineProperty.flowScrolledDoc => 'rendition:flow-scrolled-doc',
    EpubSpineProperty.flowAuto => 'rendition:flow-auto',
    EpubSpineProperty.alignXCenter => 'rendition:align-x-center',
    EpubSpineProperty.unknown => '',
  };
}

/// Property of an OPF metadata `link` element.
enum EpubMetadataLinkProperty {
  /// `onix`.
  onix,

  /// Unknown link property.
  unknown;

  /// Parses a whitespace-separated property list.
  static List<EpubMetadataLinkProperty> parseList(String? value) {
    if (value == null || value.trim().isEmpty) return const [];
    return value
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .map(parse)
        .toList(growable: false);
  }

  /// Parses a single link property.
  static EpubMetadataLinkProperty parse(String value) =>
      value.trim().toLowerCase() == 'onix'
      ? EpubMetadataLinkProperty.onix
      : EpubMetadataLinkProperty.unknown;

  /// Returns the EPUB property token.
  String get token => this == EpubMetadataLinkProperty.onix ? 'onix' : '';
}

/// Relationship of an OPF metadata `link` element.
enum EpubMetadataLinkRelationship {
  /// `alternate`.
  alternate,

  /// `marc21xml-record`.
  marc21xmlRecord,

  /// `mods-record`.
  modsRecord,

  /// `onix-record`.
  onixRecord,

  /// `record`.
  record,

  /// `voicing`.
  voicing,

  /// `xml-signature`.
  xmlSignature,

  /// `xmp-record`.
  xmpRecord,

  /// Unknown relationship.
  unknown;

  /// Parses a whitespace-separated relationship list.
  static List<EpubMetadataLinkRelationship> parseList(String? value) {
    if (value == null || value.trim().isEmpty) return const [];
    return value
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .map(parse)
        .toList(growable: false);
  }

  /// Parses a single relationship.
  static EpubMetadataLinkRelationship parse(String value) {
    switch (value.trim().toLowerCase()) {
      case 'alternate':
        return EpubMetadataLinkRelationship.alternate;
      case 'marc21xml-record':
        return EpubMetadataLinkRelationship.marc21xmlRecord;
      case 'mods-record':
        return EpubMetadataLinkRelationship.modsRecord;
      case 'onix-record':
        return EpubMetadataLinkRelationship.onixRecord;
      case 'record':
        return EpubMetadataLinkRelationship.record;
      case 'voicing':
        return EpubMetadataLinkRelationship.voicing;
      case 'xml-signature':
        return EpubMetadataLinkRelationship.xmlSignature;
      case 'xmp-record':
        return EpubMetadataLinkRelationship.xmpRecord;
      default:
        return EpubMetadataLinkRelationship.unknown;
    }
  }

  /// Returns the EPUB relationship token.
  String get token => switch (this) {
    EpubMetadataLinkRelationship.alternate => 'alternate',
    EpubMetadataLinkRelationship.marc21xmlRecord => 'marc21xml-record',
    EpubMetadataLinkRelationship.modsRecord => 'mods-record',
    EpubMetadataLinkRelationship.onixRecord => 'onix-record',
    EpubMetadataLinkRelationship.record => 'record',
    EpubMetadataLinkRelationship.voicing => 'voicing',
    EpubMetadataLinkRelationship.xmlSignature => 'xml-signature',
    EpubMetadataLinkRelationship.xmpRecord => 'xmp-record',
    EpubMetadataLinkRelationship.unknown => '',
  };
}

/// An OPF metadata `dc:title` element.
class EpubMetadataTitle {
  /// Creates a title metadata item.
  const EpubMetadataTitle({
    required this.title,
    this.id,
    this.textDirection,
    this.language,
  });

  /// Title text.
  final String title;

  /// Optional `id` attribute.
  final String? id;

  /// Optional text direction.
  final EpubTextDirection? textDirection;

  /// Optional language.
  final String? language;
}

/// An OPF metadata `dc:creator` element.
class EpubMetadataCreator {
  /// Creates a creator metadata item.
  const EpubMetadataCreator({
    required this.creator,
    this.id,
    this.fileAs,
    this.role,
    this.textDirection,
    this.language,
  });

  /// Creator name.
  final String creator;

  /// Optional `id` attribute.
  final String? id;

  /// Optional `file-as` refinement.
  final String? fileAs;

  /// Optional `role` refinement.
  final String? role;

  /// Optional text direction.
  final EpubTextDirection? textDirection;

  /// Optional language.
  final String? language;
}

/// An OPF metadata `dc:contributor` element.
class EpubMetadataContributor {
  /// Creates a contributor metadata item.
  const EpubMetadataContributor({
    required this.contributor,
    this.id,
    this.fileAs,
    this.role,
    this.textDirection,
    this.language,
  });

  /// Contributor name.
  final String contributor;

  /// Optional `id` attribute.
  final String? id;

  /// Optional `file-as` refinement.
  final String? fileAs;

  /// Optional `role` refinement.
  final String? role;

  /// Optional text direction.
  final EpubTextDirection? textDirection;

  /// Optional language.
  final String? language;
}

/// An OPF metadata `dc:subject` element.
class EpubMetadataSubject {
  /// Creates a subject metadata item.
  const EpubMetadataSubject({
    required this.subject,
    this.id,
    this.textDirection,
    this.language,
  });

  /// Subject text.
  final String subject;

  /// Optional `id` attribute.
  final String? id;

  /// Optional text direction.
  final EpubTextDirection? textDirection;

  /// Optional language.
  final String? language;
}

/// An OPF metadata `dc:description` element.
class EpubMetadataDescription {
  /// Creates a description metadata item.
  const EpubMetadataDescription({
    required this.description,
    this.id,
    this.textDirection,
    this.language,
  });

  /// Description text.
  final String description;

  /// Optional `id` attribute.
  final String? id;

  /// Optional text direction.
  final EpubTextDirection? textDirection;

  /// Optional language.
  final String? language;
}

/// An OPF metadata `dc:publisher` element.
class EpubMetadataPublisher {
  /// Creates a publisher metadata item.
  const EpubMetadataPublisher({
    required this.publisher,
    this.id,
    this.textDirection,
    this.language,
  });

  /// Publisher text.
  final String publisher;

  /// Optional `id` attribute.
  final String? id;

  /// Optional text direction.
  final EpubTextDirection? textDirection;

  /// Optional language.
  final String? language;
}

/// An OPF metadata `dc:date` element.
class EpubMetadataDate {
  /// Creates a date metadata item.
  const EpubMetadataDate({required this.date, this.id, this.event});

  /// Date text.
  final String date;

  /// Optional `id` attribute.
  final String? id;

  /// Optional event refinement.
  final String? event;
}

/// An OPF metadata `dc:type` element.
class EpubMetadataType {
  /// Creates a type metadata item.
  const EpubMetadataType({required this.type, this.id});

  /// Type text.
  final String type;

  /// Optional `id` attribute.
  final String? id;
}

/// An OPF metadata `dc:format` element.
class EpubMetadataFormat {
  /// Creates a format metadata item.
  const EpubMetadataFormat({required this.format, this.id});

  /// Format text.
  final String format;

  /// Optional `id` attribute.
  final String? id;
}

/// An OPF metadata `dc:identifier` element.
class EpubMetadataIdentifier {
  /// Creates an identifier metadata item.
  const EpubMetadataIdentifier({
    required this.identifier,
    this.id,
    this.scheme,
  });

  /// Identifier text.
  final String identifier;

  /// Optional `id` attribute.
  final String? id;

  /// Optional `scheme` attribute or refinement.
  final String? scheme;
}

/// An OPF metadata `dc:source` element.
class EpubMetadataSource {
  /// Creates a source metadata item.
  const EpubMetadataSource({required this.source, this.id});

  /// Source text.
  final String source;

  /// Optional `id` attribute.
  final String? id;
}

/// An OPF metadata `dc:language` element.
class EpubMetadataLanguage {
  /// Creates a language metadata item.
  const EpubMetadataLanguage({required this.language, this.id});

  /// Language code.
  final String language;

  /// Optional `id` attribute.
  final String? id;
}

/// An OPF metadata `dc:relation` element.
class EpubMetadataRelation {
  /// Creates a relation metadata item.
  const EpubMetadataRelation({
    required this.relation,
    this.id,
    this.textDirection,
    this.language,
  });

  /// Relation text.
  final String relation;

  /// Optional `id` attribute.
  final String? id;

  /// Optional text direction.
  final EpubTextDirection? textDirection;

  /// Optional language.
  final String? language;
}

/// An OPF metadata `dc:coverage` element.
class EpubMetadataCoverage {
  /// Creates a coverage metadata item.
  const EpubMetadataCoverage({
    required this.coverage,
    this.id,
    this.textDirection,
    this.language,
  });

  /// Coverage text.
  final String coverage;

  /// Optional `id` attribute.
  final String? id;

  /// Optional text direction.
  final EpubTextDirection? textDirection;

  /// Optional language.
  final String? language;
}

/// An OPF metadata `dc:rights` element.
class EpubMetadataRights {
  /// Creates a rights metadata item.
  const EpubMetadataRights({
    required this.rights,
    this.id,
    this.textDirection,
    this.language,
  });

  /// Rights text.
  final String rights;

  /// Optional `id` attribute.
  final String? id;

  /// Optional text direction.
  final EpubTextDirection? textDirection;

  /// Optional language.
  final String? language;
}

/// An OPF metadata `link` element.
class EpubMetadataLink {
  /// Creates a metadata link.
  const EpubMetadataLink({
    required this.href,
    this.id,
    this.mediaType,
    this.properties = const [],
    this.unknownProperties = const [],
    this.refines,
    this.relationships = const [],
    this.unknownRelationships = const [],
    this.hrefLanguage,
  });

  /// Link target href.
  final String href;

  /// Optional `id` attribute.
  final String? id;

  /// Optional `media-type` attribute.
  final String? mediaType;

  /// Optional link properties.
  final List<EpubMetadataLinkProperty> properties;

  /// Unrecognized raw tokens from `properties` preserved from parsing.
  final List<String> unknownProperties;

  /// Optional `refines` attribute.
  final String? refines;

  /// Link relationships.
  final List<EpubMetadataLinkRelationship> relationships;

  /// Unrecognized raw tokens from `rel` preserved from parsing.
  final List<String> unknownRelationships;

  /// Optional `hreflang` attribute.
  final String? hrefLanguage;
}

/// An OPF metadata `meta` element.
class EpubMetadataMeta {
  /// Creates a metadata meta element.
  const EpubMetadataMeta({
    this.name,
    required this.content,
    this.id,
    this.refines,
    this.property,
    this.scheme,
    this.textDirection,
    this.language,
  });

  /// Optional `name` attribute (EPUB 2).
  final String? name;

  /// Meta content text.
  final String content;

  /// Optional `id` attribute.
  final String? id;

  /// Optional `refines` attribute (EPUB 3).
  final String? refines;

  /// Optional `property` attribute (EPUB 3).
  final String? property;

  /// Optional `scheme` attribute (EPUB 2).
  final String? scheme;

  /// Optional text direction.
  final EpubTextDirection? textDirection;

  /// Optional language.
  final String? language;
}

/// Parsed OPF metadata.
class EpubMetadata {
  /// Creates OPF metadata.
  const EpubMetadata({
    this.titles = const [],
    this.creators = const [],
    this.subjects = const [],
    this.descriptions = const [],
    this.publishers = const [],
    this.contributors = const [],
    this.dates = const [],
    this.types = const [],
    this.formats = const [],
    this.identifiers = const [],
    this.sources = const [],
    this.languages = const [],
    this.relations = const [],
    this.coverages = const [],
    this.rights = const [],
    this.links = const [],
    this.metaItems = const [],
  });

  /// `dc:title` items.
  final List<EpubMetadataTitle> titles;

  /// `dc:creator` items.
  final List<EpubMetadataCreator> creators;

  /// `dc:subject` items.
  final List<EpubMetadataSubject> subjects;

  /// `dc:description` items.
  final List<EpubMetadataDescription> descriptions;

  /// `dc:publisher` items.
  final List<EpubMetadataPublisher> publishers;

  /// `dc:contributor` items.
  final List<EpubMetadataContributor> contributors;

  /// `dc:date` items.
  final List<EpubMetadataDate> dates;

  /// `dc:type` items.
  final List<EpubMetadataType> types;

  /// `dc:format` items.
  final List<EpubMetadataFormat> formats;

  /// `dc:identifier` items.
  final List<EpubMetadataIdentifier> identifiers;

  /// `dc:source` items.
  final List<EpubMetadataSource> sources;

  /// `dc:language` items.
  final List<EpubMetadataLanguage> languages;

  /// `dc:relation` items.
  final List<EpubMetadataRelation> relations;

  /// `dc:coverage` items.
  final List<EpubMetadataCoverage> coverages;

  /// `dc:rights` items.
  final List<EpubMetadataRights> rights;

  /// Metadata `link` items.
  final List<EpubMetadataLink> links;

  /// Metadata `meta` items.
  final List<EpubMetadataMeta> metaItems;
}

/// An item in the OPF manifest.
class EpubManifestItem {
  /// Creates a manifest item.
  const EpubManifestItem({
    required this.id,
    required this.href,
    required this.mediaType,
    this.rawHref,
    this.mediaOverlay,
    this.requiredNamespace,
    this.requiredModules,
    this.fallback,
    this.fallbackStyle,
    this.properties = const [],
    this.unknownProperties = const [],
  });

  /// Unique manifest item ID.
  final String id;

  /// Manifest item href.
  final String href;

  /// Original raw `href` attribute when parsed from OPF, if available.
  ///
  /// Used to preserve the exact remote URI when writing; local hrefs are
  /// re-encoded from [href].
  final String? rawHref;

  /// MIME media type.
  final String mediaType;

  /// Optional media overlay manifest item ID.
  final String? mediaOverlay;

  /// Optional EPUB 2 required namespace.
  final String? requiredNamespace;

  /// Optional EPUB 2 required modules.
  final String? requiredModules;

  /// Optional fallback manifest item ID.
  final String? fallback;

  /// Optional fallback style ID.
  final String? fallbackStyle;

  /// Parsed manifest properties.
  final List<EpubManifestProperty> properties;

  /// Unrecognized raw tokens from `properties` preserved from parsing.
  final List<String> unknownProperties;
}

/// The OPF manifest.
class EpubManifest {
  /// Creates a manifest.
  const EpubManifest({this.id, this.items = const []});

  /// Optional manifest `id` attribute.
  final String? id;

  /// Manifest items.
  final List<EpubManifestItem> items;
}

/// An itemref in the OPF spine.
class EpubSpineItemRef {
  /// Creates a spine itemref.
  const EpubSpineItemRef({
    this.id,
    required this.idRef,
    this.isLinear = true,
    this.properties = const [],
    this.unknownProperties = const [],
  });

  /// Optional `id` attribute.
  final String? id;

  /// Referenced manifest item ID.
  final String idRef;

  /// Whether the item contributes to the primary reading order.
  final bool isLinear;

  /// Parsed spine properties.
  final List<EpubSpineProperty> properties;

  /// Unrecognized raw tokens from `properties` preserved from parsing.
  final List<String> unknownProperties;
}

/// The OPF spine.
class EpubSpine {
  /// Creates a spine.
  const EpubSpine({
    this.id,
    this.pageProgressionDirection,
    this.toc,
    this.items = const [],
  });

  /// Optional spine `id` attribute.
  final String? id;

  /// Optional page progression direction.
  final EpubPageProgressionDirection? pageProgressionDirection;

  /// Optional EPUB 2 NCX manifest item ID.
  final String? toc;

  /// Spine itemrefs.
  final List<EpubSpineItemRef> items;
}

/// A reference in the EPUB 2 guide.
class EpubGuideReference {
  /// Creates a guide reference.
  const EpubGuideReference({
    required this.type,
    this.title,
    required this.href,
    this.rawHref,
    this.hrefPath,
    this.anchor,
  });

  /// Guide reference type (for example `cover`).
  final String type;

  /// Optional title.
  final String? title;

  /// Target href (decoded path and fragment when parsed).
  final String href;

  /// Original raw `href` attribute when parsed from OPF, if available.
  ///
  /// Used to preserve the exact remote URI when writing; local hrefs are
  /// re-encoded from [hrefPath] and [anchor].
  final String? rawHref;

  /// Decoded target path without fragment, when parsed from OPF.
  final String? hrefPath;

  /// Decoded fragment identifier without leading `#`, when present.
  final String? anchor;
}

/// The EPUB 2 guide.
class EpubGuide {
  /// Creates a guide.
  const EpubGuide({this.items = const []});

  /// Guide references.
  final List<EpubGuideReference> items;
}

/// An EPUB 3 collection element.
class EpubCollection {
  /// Creates a collection.
  const EpubCollection({
    required this.role,
    this.metadata,
    this.nestedCollections = const [],
    this.links = const [],
    this.id,
    this.textDirection,
    this.language,
  });

  /// Collection role.
  final String role;

  /// Optional collection metadata.
  final EpubMetadata? metadata;

  /// Nested collections.
  final List<EpubCollection> nestedCollections;

  /// Collection metadata links.
  final List<EpubMetadataLink> links;

  /// Optional collection ID.
  final String? id;

  /// Optional text direction.
  final EpubTextDirection? textDirection;

  /// Optional language.
  final String? language;
}

/// Parsed OPF package document.
class EpubPackage {
  /// Creates an OPF package.
  const EpubPackage({
    this.uniqueIdentifier,
    required this.epubVersion,
    required this.metadata,
    required this.manifest,
    required this.spine,
    this.guide,
    this.collections = const [],
    this.id,
    this.textDirection,
    this.prefix,
    this.language,
  });

  /// `unique-identifier` ID referencing the primary identifier.
  final String? uniqueIdentifier;

  /// EPUB version.
  final EpubVersion epubVersion;

  /// Package metadata.
  final EpubMetadata metadata;

  /// Package manifest.
  final EpubManifest manifest;

  /// Package spine.
  final EpubSpine spine;

  /// Optional EPUB 2 guide.
  final EpubGuide? guide;

  /// EPUB 3 collections.
  final List<EpubCollection> collections;

  /// Optional package `id` attribute.
  final String? id;

  /// Optional package text direction.
  final EpubTextDirection? textDirection;

  /// Optional package `prefix` attribute.
  final String? prefix;

  /// Optional package language.
  final String? language;
}
