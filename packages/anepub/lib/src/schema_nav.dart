part of '../anepub.dart';

/// A structural semantics property used by EPUB 3 navigation and SMIL.
///
/// Unlike a closed enum this preserves unknown values while providing
/// constants for common EPUB structural semantics tokens.
final class EpubStructuralSemanticsProperty {
  const EpubStructuralSemanticsProperty._(this.value);

  /// Raw property token (lower-case).
  final String value;

  /// Parses a property token.
  static EpubStructuralSemanticsProperty parse(String value) {
    final normalized = value.trim().toLowerCase();
    return _knownProperties[normalized] ??
        EpubStructuralSemanticsProperty._(normalized);
  }

  /// `toc`.
  static const EpubStructuralSemanticsProperty toc =
      EpubStructuralSemanticsProperty._('toc');

  /// `landmarks`.
  static const EpubStructuralSemanticsProperty landmarks =
      EpubStructuralSemanticsProperty._('landmarks');

  /// `page-list`.
  static const EpubStructuralSemanticsProperty pageList =
      EpubStructuralSemanticsProperty._('page-list');

  /// `cover`.
  static const EpubStructuralSemanticsProperty cover =
      EpubStructuralSemanticsProperty._('cover');

  /// `titlepage`.
  static const EpubStructuralSemanticsProperty titlepage =
      EpubStructuralSemanticsProperty._('titlepage');

  /// `frontmatter`.
  static const EpubStructuralSemanticsProperty frontmatter =
      EpubStructuralSemanticsProperty._('frontmatter');

  /// `bodymatter`.
  static const EpubStructuralSemanticsProperty bodymatter =
      EpubStructuralSemanticsProperty._('bodymatter');

  /// `backmatter`.
  static const EpubStructuralSemanticsProperty backmatter =
      EpubStructuralSemanticsProperty._('backmatter');

  /// `chapter`.
  static const EpubStructuralSemanticsProperty chapter =
      EpubStructuralSemanticsProperty._('chapter');

  /// `part`.
  static const EpubStructuralSemanticsProperty part =
      EpubStructuralSemanticsProperty._('part');

  /// `appendix`.
  static const EpubStructuralSemanticsProperty appendix =
      EpubStructuralSemanticsProperty._('appendix');

  /// `bibliography`.
  static const EpubStructuralSemanticsProperty bibliography =
      EpubStructuralSemanticsProperty._('bibliography');

  /// `glossary`.
  static const EpubStructuralSemanticsProperty glossary =
      EpubStructuralSemanticsProperty._('glossary');

  /// `index`.
  static const EpubStructuralSemanticsProperty index =
      EpubStructuralSemanticsProperty._('index');

  /// `colophon`.
  static const EpubStructuralSemanticsProperty colophon =
      EpubStructuralSemanticsProperty._('colophon');

  /// `dedication`.
  static const EpubStructuralSemanticsProperty dedication =
      EpubStructuralSemanticsProperty._('dedication');

  /// `epigraph`.
  static const EpubStructuralSemanticsProperty epigraph =
      EpubStructuralSemanticsProperty._('epigraph');

  /// `foreword`.
  static const EpubStructuralSemanticsProperty foreword =
      EpubStructuralSemanticsProperty._('foreword');

  /// `preface`.
  static const EpubStructuralSemanticsProperty preface =
      EpubStructuralSemanticsProperty._('preface');

  /// `acknowledgments`.
  static const EpubStructuralSemanticsProperty acknowledgments =
      EpubStructuralSemanticsProperty._('acknowledgments');

  /// `introduction`.
  static const EpubStructuralSemanticsProperty introduction =
      EpubStructuralSemanticsProperty._('introduction');

  /// `prologue`.
  static const EpubStructuralSemanticsProperty prologue =
      EpubStructuralSemanticsProperty._('prologue');

  /// `epilogue`.
  static const EpubStructuralSemanticsProperty epilogue =
      EpubStructuralSemanticsProperty._('epilogue');

  /// `afterword`.
  static const EpubStructuralSemanticsProperty afterword =
      EpubStructuralSemanticsProperty._('afterword');

  /// `conclusion`.
  static const EpubStructuralSemanticsProperty conclusion =
      EpubStructuralSemanticsProperty._('conclusion');

  /// `footnotes`.
  static const EpubStructuralSemanticsProperty footnotes =
      EpubStructuralSemanticsProperty._('footnotes');

  /// `endnotes`.
  static const EpubStructuralSemanticsProperty endnotes =
      EpubStructuralSemanticsProperty._('endnotes');

  /// `rearnotes`.
  static const EpubStructuralSemanticsProperty rearnotes =
      EpubStructuralSemanticsProperty._('rearnotes');

  /// `footnote`.
  static const EpubStructuralSemanticsProperty footnote =
      EpubStructuralSemanticsProperty._('footnote');

  /// `endnote`.
  static const EpubStructuralSemanticsProperty endnote =
      EpubStructuralSemanticsProperty._('endnote');

  /// `note`.
  static const EpubStructuralSemanticsProperty note =
      EpubStructuralSemanticsProperty._('note');

  /// `aside`.
  static const EpubStructuralSemanticsProperty aside =
      EpubStructuralSemanticsProperty._('aside');

  /// `figure`.
  static const EpubStructuralSemanticsProperty figure =
      EpubStructuralSemanticsProperty._('figure');

  /// `table`.
  static const EpubStructuralSemanticsProperty table =
      EpubStructuralSemanticsProperty._('table');

  /// `list`.
  static const EpubStructuralSemanticsProperty list =
      EpubStructuralSemanticsProperty._('list');

  /// `list-item`.
  static const EpubStructuralSemanticsProperty listItem =
      EpubStructuralSemanticsProperty._('list-item');

  /// `pagebreak`.
  static const EpubStructuralSemanticsProperty pagebreak =
      EpubStructuralSemanticsProperty._('pagebreak');

  static final Map<String, EpubStructuralSemanticsProperty> _knownProperties =
      <String, EpubStructuralSemanticsProperty>{
        'toc': toc,
        'landmarks': landmarks,
        'page-list': pageList,
        'cover': cover,
        'titlepage': titlepage,
        'frontmatter': frontmatter,
        'bodymatter': bodymatter,
        'backmatter': backmatter,
        'chapter': chapter,
        'part': part,
        'appendix': appendix,
        'bibliography': bibliography,
        'glossary': glossary,
        'index': index,
        'colophon': colophon,
        'dedication': dedication,
        'epigraph': epigraph,
        'foreword': foreword,
        'preface': preface,
        'acknowledgments': acknowledgments,
        'introduction': introduction,
        'prologue': prologue,
        'epilogue': epilogue,
        'afterword': afterword,
        'conclusion': conclusion,
        'footnotes': footnotes,
        'endnotes': endnotes,
        'rearnotes': rearnotes,
        'footnote': footnote,
        'endnote': endnote,
        'note': note,
        'aside': aside,
        'figure': figure,
        'table': table,
        'list': list,
        'list-item': listItem,
        'pagebreak': pagebreak,
      };

  /// Parses a whitespace-separated list of semantics tokens.
  static List<EpubStructuralSemanticsProperty> parseList(String? value) {
    if (value == null || value.trim().isEmpty) return const [];
    return value
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .map(parse)
        .toList(growable: false);
  }

  @override
  bool operator ==(Object other) =>
      other is EpubStructuralSemanticsProperty && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}

/// A navigation link (`a`) in an EPUB 3 navigation document.
class Epub3NavAnchor {
  /// Creates a navigation anchor.
  const Epub3NavAnchor({
    this.href,
    this.hrefPath,
    this.anchor,
    required this.text,
    this.title,
    this.alt,
    this.type,
  });

  /// Target href (decoded path and fragment when parsed).
  final String? href;

  /// Decoded target path without fragment, when parsed from a nav document.
  final String? hrefPath;

  /// Decoded fragment identifier without leading `#`, when present.
  final String? anchor;

  /// Anchor text.
  final String text;

  /// Optional `title` attribute.
  final String? title;

  /// Optional `alt` attribute.
  final String? alt;

  /// Optional `epub:type` structural semantics.
  final EpubStructuralSemanticsProperty? type;
}

/// A navigation header (`span`) in an EPUB 3 navigation document.
class Epub3NavSpan {
  /// Creates a navigation span.
  const Epub3NavSpan({required this.text, this.title, this.alt});

  /// Span text.
  final String text;

  /// Optional `title` attribute.
  final String? title;

  /// Optional `alt` attribute.
  final String? alt;
}

/// A navigation list item (`li`) in an EPUB 3 navigation document.
class Epub3NavLi {
  /// Creates a navigation list item.
  const Epub3NavLi({this.anchor, this.span, this.childOl});

  /// Optional anchor child.
  final Epub3NavAnchor? anchor;

  /// Optional span child.
  final Epub3NavSpan? span;

  /// Optional nested ordered list.
  final Epub3NavOl? childOl;
}

/// An ordered list (`ol`) in an EPUB 3 navigation document.
class Epub3NavOl {
  /// Creates a navigation ordered list.
  const Epub3NavOl({this.isHidden = false, this.lis = const []});

  /// Whether the list is hidden.
  final bool isHidden;

  /// List items.
  final List<Epub3NavLi> lis;
}

/// A navigation section (`nav`) in an EPUB 3 navigation document.
class Epub3Nav {
  /// Creates a navigation section.
  const Epub3Nav({
    this.type,
    this.isHidden = false,
    this.head,
    required this.ol,
  });

  /// Optional navigation type (for example [EpubStructuralSemanticsProperty.toc]).
  final EpubStructuralSemanticsProperty? type;

  /// Whether the navigation section is hidden.
  final bool isHidden;

  /// Optional heading text before the list.
  final String? head;

  /// Top-level ordered list.
  final Epub3NavOl ol;
}

/// Parsed EPUB 3 navigation document.
class Epub3NavDocument {
  /// Creates an EPUB 3 navigation document.
  const Epub3NavDocument({required this.filePath, this.navs = const []});

  /// Absolute path of the navigation document within the EPUB archive.
  final String filePath;

  /// Navigation sections.
  final List<Epub3Nav> navs;
}
