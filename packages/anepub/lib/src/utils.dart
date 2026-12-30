part of '../anepub.dart';

/// Returns the local name of [element] (namespace prefix stripped).
String _localName(XmlElement element) => element.name.local;

/// Finds the first attribute of [element] whose local name matches [name].
String? _attr(XmlElement element, String name) {
  final lower = name.toLowerCase();
  for (final attribute in element.attributes) {
    if (attribute.name.local.toLowerCase() == lower) return attribute.value;
  }
  return null;
}

/// Returns direct child elements of [element] with local name [name].
Iterable<XmlElement> _children(XmlElement element, String name) {
  final lower = name.toLowerCase();
  return element.childElements.where(
    (child) => child.name.local.toLowerCase() == lower,
  );
}

/// Returns the first direct child element with local name [name].
XmlElement? _firstChild(XmlElement element, String name) {
  for (final child in element.childElements) {
    if (child.name.local.toLowerCase() == name.toLowerCase()) return child;
  }
  return null;
}

/// Parses [text] as an XML document.
XmlDocument _parseXml(String text, {required bool skipXmlHeaders}) {
  var value = text;
  if (value.startsWith('\uFEFF')) value = value.substring(1);
  if (skipXmlHeaders) {
    final match = RegExp(r'^\s*<\?xml\b[\s\S]*?\?>').firstMatch(value);
    if (match != null) value = value.substring(match.end).trimLeft();
  }
  return XmlDocument.parse(value);
}

/// Whether [href] is a local archive path (not a remote URL).
bool _isLocalPath(String href) =>
    !href.contains('://') && !href.startsWith('//');

/// Returns the directory portion of [filePath].
String _getDirectoryPath(String filePath) {
  final index = filePath.lastIndexOf('/');
  return index == -1 ? '' : filePath.substring(0, index);
}

String _removeRepeatingSlashes(String path) {
  var result = path;
  while (result.contains('//')) {
    result = result.replaceAll('//', '/');
  }
  return result;
}

/// Combines [directory] and [fileName], resolving `.` and `..` segments.
String _combinePath(String directory, String fileName) {
  final dir = _removeRepeatingSlashes(directory);
  final name = _removeRepeatingSlashes(fileName);
  if (dir.isEmpty) return _normalizeSegments(name);
  if (name.isEmpty) return _normalizeSegments(dir);
  return _normalizeSegments('$dir/$name');
}

String _normalizeSegments(String path) {
  final parts = <String>[];
  for (final segment in path.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (parts.isNotEmpty) parts.removeLast();
      continue;
    }
    parts.add(segment);
  }
  return parts.join('/');
}

/// Decodes percent-encoded path text, returning the original on failure.
String _tryDecodeFull(String value) {
  try {
    return Uri.decodeFull(value);
  } catch (_) {
    return value;
  }
}

/// Percent-encodes path text for archive lookup, returning the original on
/// failure.
String _tryEncodePath(String value) {
  try {
    return value.split('/').map(Uri.encodeComponent).join('/');
  } catch (_) {
    return value;
  }
}

({String path, String? anchor}) _parseDecodedHref(String raw) {
  final split = _parseHref(raw);
  return (
    path: _tryDecodeFull(split.path),
    anchor: split.anchor == null ? null : _tryDecodeFull(split.anchor!),
  );
}

String _combineDecodedHref(String path, String? anchor) =>
    anchor == null ? path : '$path#$anchor';

List<String> _unknownTokens(
  String? value,
  bool Function(String token) isUnknown,
) {
  if (value == null || value.trim().isEmpty) return const [];
  return value
      .split(RegExp(r'\s+'))
      .where((token) => token.isNotEmpty && isUnknown(token))
      .toList(growable: false);
}

/// Splits a href into path and optional anchor without decoding.
({String path, String? anchor}) _parseHref(String href) {
  final hash = href.indexOf('#');
  if (hash == -1) {
    return (path: href, anchor: null);
  }
  final rawAnchor = href.substring(hash + 1);
  return (
    path: href.substring(0, hash),
    anchor: rawAnchor.isEmpty ? null : rawAnchor,
  );
}

/// Maps a media type to [EpubContentType].
EpubContentType _contentTypeFromMimeType(String mediaType) {
  var base = mediaType.trim().toLowerCase();
  final semicolon = base.indexOf(';');
  if (semicolon != -1) base = base.substring(0, semicolon).trim();
  switch (base) {
    case 'application/xhtml+xml':
      return EpubContentType.xhtml11;
    case 'application/x-dtbook+xml':
      return EpubContentType.dtbook;
    case 'application/x-dtbncx+xml':
      return EpubContentType.dtbookNcx;
    case 'text/x-oeb1-document':
      return EpubContentType.oeb1Document;
    case 'application/xml':
    case 'text/xml':
      return EpubContentType.xml;
    case 'text/css':
      return EpubContentType.css;
    case 'text/x-oeb1-css':
      return EpubContentType.oeb1Css;
    case 'application/javascript':
    case 'application/ecmascript':
    case 'text/javascript':
      return EpubContentType.script;
    case 'image/gif':
      return EpubContentType.imageGif;
    case 'image/jpeg':
    case 'image/jpg':
      return EpubContentType.imageJpeg;
    case 'image/png':
      return EpubContentType.imagePng;
    case 'image/svg+xml':
      return EpubContentType.imageSvg;
    case 'image/webp':
      return EpubContentType.imageWebp;
    case 'image/bmp':
      return EpubContentType.imageBmp;
    case 'font/truetype':
    case 'font/ttf':
    case 'application/x-font-truetype':
      return EpubContentType.fontTrueType;
    case 'font/opentype':
    case 'font/otf':
    case 'application/vnd.ms-opentype':
      return EpubContentType.fontOpenType;
    case 'font/sfnt':
    case 'application/font-sfnt':
      return EpubContentType.fontSfnt;
    case 'font/woff':
    case 'application/font-woff':
      return EpubContentType.fontWoff;
    case 'font/woff2':
      return EpubContentType.fontWoff2;
    case 'application/smil+xml':
      return EpubContentType.smil;
    case 'audio/mpeg':
      return EpubContentType.audioMp3;
    case 'audio/mp4':
      return EpubContentType.audioMp4;
    case 'audio/ogg':
      return EpubContentType.audioOgg;
    default:
      return EpubContentType.other;
  }
}

/// Whether [contentType] is stored as text content.
bool _isTextContentType(EpubContentType contentType) => switch (contentType) {
  EpubContentType.xhtml11 ||
  EpubContentType.dtbook ||
  EpubContentType.dtbookNcx ||
  EpubContentType.oeb1Document ||
  EpubContentType.xml ||
  EpubContentType.css ||
  EpubContentType.oeb1Css ||
  EpubContentType.script ||
  EpubContentType.smil => true,
  _ => false,
};

/// Whether [contentType] is an EPUB content document type.
bool _isContentDocumentType(EpubContentType contentType) =>
    contentType == EpubContentType.xhtml11 ||
    contentType == EpubContentType.imageSvg;

/// Guesses a media type from a file extension.
String _mediaTypeFromPath(String path) {
  final dot = path.lastIndexOf('.');
  final extension = dot == -1 ? '' : path.substring(dot + 1).toLowerCase();
  switch (extension) {
    case 'xhtml':
    case 'html':
    case 'htm':
      return 'application/xhtml+xml';
    case 'css':
      return 'text/css';
    case 'js':
      return 'text/javascript';
    case 'xml':
      return 'application/xml';
    case 'ncx':
      return 'application/x-dtbncx+xml';
    case 'smil':
      return 'application/smil+xml';
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'gif':
      return 'image/gif';
    case 'svg':
      return 'image/svg+xml';
    case 'webp':
      return 'image/webp';
    case 'bmp':
      return 'image/bmp';
    case 'ttf':
      return 'font/ttf';
    case 'otf':
      return 'font/otf';
    case 'woff':
      return 'font/woff';
    case 'woff2':
      return 'font/woff2';
    case 'mp3':
      return 'audio/mpeg';
    case 'mp4':
      return 'audio/mp4';
    case 'ogg':
      return 'audio/ogg';
    default:
      return 'application/octet-stream';
  }
}

String _escapeXmlText(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String _escapeXmlAttribute(String value) =>
    _escapeXmlText(value).replaceAll('"', '&quot;').replaceAll("'", '&apos;');

String _xmlDeclaration() => '<?xml version="1.0" encoding="UTF-8"?>';

String? _trimOrNull(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}
