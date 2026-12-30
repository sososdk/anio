part of '../anepub.dart';

/// Type of an EPUB 2 NCX page target.
enum Epub2NcxPageTargetType {
  /// Front matter pages.
  front,

  /// Body matter pages.
  normal,

  /// Special section pages.
  special,

  /// Unknown or unsupported type.
  unknown;

  /// Parses a page target type value.
  static Epub2NcxPageTargetType parse(String? value) {
    switch (value?.trim().toLowerCase()) {
      case 'front':
        return Epub2NcxPageTargetType.front;
      case 'normal':
        return Epub2NcxPageTargetType.normal;
      case 'special':
        return Epub2NcxPageTargetType.special;
      default:
        return Epub2NcxPageTargetType.unknown;
    }
  }

  /// Returns the NCX token.
  String get token => switch (this) {
    Epub2NcxPageTargetType.front => 'front',
    Epub2NcxPageTargetType.normal => 'normal',
    Epub2NcxPageTargetType.special => 'special',
    Epub2NcxPageTargetType.unknown => 'unknown',
  };
}

/// A `meta` element in the NCX head.
class Epub2NcxHeadMeta {
  /// Creates an NCX head meta element.
  const Epub2NcxHeadMeta({
    required this.name,
    required this.content,
    this.scheme,
  });

  /// Meta name.
  final String name;

  /// Meta content.
  final String content;

  /// Optional scheme.
  final String? scheme;
}

/// The `head` element of an EPUB 2 NCX document.
class Epub2NcxHead {
  /// Creates an NCX head.
  const Epub2NcxHead({this.metaItems = const []});

  /// Head meta items.
  final List<Epub2NcxHeadMeta> metaItems;
}

/// A `content` element in an EPUB 2 NCX document.
class Epub2NcxContent {
  /// Creates NCX content.
  const Epub2NcxContent({
    this.id,
    required this.source,
    this.sourcePath,
    this.anchor,
  });

  /// Optional content ID.
  final String? id;

  /// Target source (decoded href, optionally with fragment).
  final String source;

  /// Decoded target path without fragment, when parsed from an NCX document.
  final String? sourcePath;

  /// Decoded fragment identifier without leading `#`, when present.
  final String? anchor;
}

/// A `navLabel` in an EPUB 2 NCX document.
class Epub2NcxNavigationLabel {
  /// Creates a navigation label.
  const Epub2NcxNavigationLabel(this.text);

  /// Label text.
  final String text;
}

/// A `navPoint` in an EPUB 2 NCX navigation map.
class Epub2NcxNavigationPoint {
  /// Creates a navigation point.
  const Epub2NcxNavigationPoint({
    required this.id,
    this.classAttribute,
    this.playOrder,
    this.navigationLabels = const [],
    required this.content,
    this.childNavigationPoints = const [],
  });

  /// Navigation point ID.
  final String id;

  /// Optional `class` attribute.
  final String? classAttribute;

  /// Optional play order.
  final String? playOrder;

  /// Navigation labels.
  final List<Epub2NcxNavigationLabel> navigationLabels;

  /// Target content.
  final Epub2NcxContent content;

  /// Nested navigation points.
  final List<Epub2NcxNavigationPoint> childNavigationPoints;
}

/// The `navMap` of an EPUB 2 NCX document.
class Epub2NcxNavigationMap {
  /// Creates a navigation map.
  const Epub2NcxNavigationMap({this.items = const []});

  /// Top-level navigation points.
  final List<Epub2NcxNavigationPoint> items;
}

/// A `navTarget` in an EPUB 2 NCX navigation list.
class Epub2NcxNavigationTarget {
  /// Creates a navigation target.
  const Epub2NcxNavigationTarget({
    this.id,
    this.classAttribute,
    this.value,
    this.playOrder,
    this.navigationLabels = const [],
    this.content,
  });

  /// Optional target ID.
  final String? id;

  /// Optional `class` attribute.
  final String? classAttribute;

  /// Optional value.
  final String? value;

  /// Optional play order.
  final String? playOrder;

  /// Navigation labels.
  final List<Epub2NcxNavigationLabel> navigationLabels;

  /// Optional target content.
  final Epub2NcxContent? content;
}

/// A `pageTarget` in an EPUB 2 NCX page list.
class Epub2NcxPageTarget {
  /// Creates a page target.
  const Epub2NcxPageTarget({
    this.id,
    this.value,
    this.type = Epub2NcxPageTargetType.unknown,
    this.classAttribute,
    this.playOrder,
    this.navigationLabels = const [],
    this.content,
  });

  /// Optional target ID.
  final String? id;

  /// Optional page value.
  final String? value;

  /// Page target type.
  final Epub2NcxPageTargetType type;

  /// Optional `class` attribute.
  final String? classAttribute;

  /// Optional play order.
  final String? playOrder;

  /// Navigation labels.
  final List<Epub2NcxNavigationLabel> navigationLabels;

  /// Optional target content.
  final Epub2NcxContent? content;
}

/// The `pageList` of an EPUB 2 NCX document.
class Epub2NcxPageList {
  /// Creates a page list.
  const Epub2NcxPageList({this.items = const []});

  /// Page targets.
  final List<Epub2NcxPageTarget> items;
}

/// A `navList` in an EPUB 2 NCX document.
class Epub2NcxNavigationList {
  /// Creates a navigation list.
  const Epub2NcxNavigationList({
    this.id,
    this.classAttribute,
    this.navigationLabels = const [],
    this.navigationTargets = const [],
  });

  /// Optional navigation list ID.
  final String? id;

  /// Optional `class` attribute.
  final String? classAttribute;

  /// Navigation labels.
  final List<Epub2NcxNavigationLabel> navigationLabels;

  /// Navigation targets.
  final List<Epub2NcxNavigationTarget> navigationTargets;
}

/// Parsed EPUB 2 NCX document.
class Epub2Ncx {
  /// Creates an NCX document.
  const Epub2Ncx({
    required this.filePath,
    required this.head,
    this.docTitle,
    this.docAuthors = const [],
    required this.navMap,
    this.pageList,
    this.navLists = const [],
  });

  /// Absolute path of the NCX file within the EPUB archive.
  final String filePath;

  /// NCX head.
  final Epub2NcxHead head;

  /// Document title.
  final String? docTitle;

  /// Document authors.
  final List<String> docAuthors;

  /// Navigation map.
  final Epub2NcxNavigationMap navMap;

  /// Optional page list.
  final Epub2NcxPageList? pageList;

  /// Navigation lists.
  final List<Epub2NcxNavigationList> navLists;
}
