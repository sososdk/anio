part of '../anepub.dart';

/// Location of a content file.
enum EpubContentLocation {
  /// File stored inside the EPUB archive.
  local,

  /// Resource referenced by a remote URL.
  remote,
}

/// Whether a content file is loaded as text or bytes.
enum EpubContentFileType {
  /// Text content (XHTML, CSS, XML, etc.).
  text,

  /// Binary content (images, fonts, audio, etc.).
  byte,
}

/// Type of an EPUB content file derived from its MIME type.
enum EpubContentType {
  /// `application/xhtml+xml`.
  xhtml11,

  /// `application/x-dtbook+xml`.
  dtbook,

  /// `application/x-dtbncx+xml`.
  dtbookNcx,

  /// `text/x-oeb1-document`.
  oeb1Document,

  /// `application/xml` / `text/xml`.
  xml,

  /// `text/css`.
  css,

  /// `text/x-oeb1-css`.
  oeb1Css,

  /// JavaScript / ECMAScript.
  script,

  /// GIF image.
  imageGif,

  /// JPEG image.
  imageJpeg,

  /// PNG image.
  imagePng,

  /// SVG image.
  imageSvg,

  /// WebP image.
  imageWebp,

  /// BMP image.
  imageBmp,

  /// TrueType font.
  fontTrueType,

  /// OpenType font.
  fontOpenType,

  /// SFNT font.
  fontSfnt,

  /// WOFF font.
  fontWoff,

  /// WOFF2 font.
  fontWoff2,

  /// SMIL media overlay.
  smil,

  /// MP3 audio.
  audioMp3,

  /// MP4 audio.
  audioMp4,

  /// OGG audio.
  audioOgg,

  /// Any other MIME type.
  other,
}

/// Base class for a loaded EPUB content file.
abstract class EpubContentFile {
  /// Creates a content file.
  const EpubContentFile({
    required this.key,
    required this.contentType,
    required this.contentMimeType,
  });

  /// Manifest href key.
  final String key;

  /// Content type derived from the MIME type.
  final EpubContentType contentType;

  /// MIME media type.
  final String contentMimeType;

  /// Whether the file is local or remote.
  EpubContentLocation get contentLocation;

  /// Whether the file content is text or bytes.
  EpubContentFileType get contentFileType;
}

/// Base class for a local (archive) content file.
abstract class EpubLocalContentFile extends EpubContentFile {
  /// Creates a local content file.
  const EpubLocalContentFile({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required this.filePath,
  });

  /// Absolute path within the EPUB archive.
  final String filePath;

  @override
  EpubContentLocation get contentLocation => EpubContentLocation.local;
}

/// A loaded local text content file.
class EpubLocalTextContentFile extends EpubLocalContentFile {
  /// Creates a local text content file.
  const EpubLocalTextContentFile({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required super.filePath,
    required this.content,
  });

  /// Text content.
  final String content;

  @override
  EpubContentFileType get contentFileType => EpubContentFileType.text;
}

/// A loaded local binary content file.
class EpubLocalByteContentFile extends EpubLocalContentFile {
  /// Creates a local binary content file.
  const EpubLocalByteContentFile({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required super.filePath,
    required this.content,
  });

  /// Binary content.
  final Uint8List content;

  @override
  EpubContentFileType get contentFileType => EpubContentFileType.byte;
}

/// Base class for a remote content file.
abstract class EpubRemoteContentFile extends EpubContentFile {
  /// Creates a remote content file.
  const EpubRemoteContentFile({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required this.url,
  });

  /// Remote URL.
  final String url;

  @override
  EpubContentLocation get contentLocation => EpubContentLocation.remote;
}

/// A loaded remote text content file.
class EpubRemoteTextContentFile extends EpubRemoteContentFile {
  /// Creates a remote text content file.
  const EpubRemoteTextContentFile({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required super.url,
    this.content,
  });

  /// Downloaded text content, when available.
  final String? content;

  @override
  EpubContentFileType get contentFileType => EpubContentFileType.text;
}

/// A loaded remote binary content file.
class EpubRemoteByteContentFile extends EpubRemoteContentFile {
  /// Creates a remote binary content file.
  const EpubRemoteByteContentFile({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required super.url,
    this.content,
  });

  /// Downloaded binary content, when available.
  final Uint8List? content;

  @override
  EpubContentFileType get contentFileType => EpubContentFileType.byte;
}

/// Base class for a lazy EPUB content file reference.
abstract class EpubContentFileRef {
  /// Creates a content file reference.
  const EpubContentFileRef({
    required this.key,
    required this.contentType,
    required this.contentMimeType,
  });

  /// Manifest href key.
  final String key;

  /// Content type derived from the MIME type.
  final EpubContentType contentType;

  /// MIME media type.
  final String contentMimeType;

  /// Whether the file is local or remote.
  EpubContentLocation get contentLocation;

  /// Whether the file content is text or bytes.
  EpubContentFileType get contentFileType;

  /// Reads the content as raw bytes.
  Future<Uint8List> readContentAsBytes();

  /// Reads the content as a UTF-8 string.
  Future<String> readContentAsText();
}

/// Base class for a lazy local content file reference.
abstract class EpubLocalContentFileRef extends EpubContentFileRef {
  /// Creates a local content file reference.
  const EpubLocalContentFileRef({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required this.filePath,
    required this._loader,
  });

  /// Absolute path within the EPUB archive.
  final String filePath;

  final Future<Uint8List> Function() _loader;

  @override
  EpubContentLocation get contentLocation => EpubContentLocation.local;

  @override
  Future<Uint8List> readContentAsBytes() => _loader();

  @override
  Future<String> readContentAsText() async =>
      _decodeUtf8(await readContentAsBytes());
}

/// A lazy reference to a local text content file.
class EpubLocalTextContentFileRef extends EpubLocalContentFileRef {
  /// Creates a local text content file reference.
  const EpubLocalTextContentFileRef({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required super.filePath,
    required super.loader,
  });

  @override
  EpubContentFileType get contentFileType => EpubContentFileType.text;

  /// Reads the content as text.
  Future<String> readContent() => readContentAsText();

  /// Creates a byte content reference for the same file.
  EpubLocalByteContentFileRef asEpubLocalByteContentFileRef() =>
      EpubLocalByteContentFileRef(
        key: key,
        contentType: contentType,
        contentMimeType: contentMimeType,
        filePath: filePath,
        loader: _loader,
      );
}

/// A lazy reference to a local binary content file.
class EpubLocalByteContentFileRef extends EpubLocalContentFileRef {
  /// Creates a local binary content file reference.
  const EpubLocalByteContentFileRef({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required super.filePath,
    required super.loader,
  });

  @override
  EpubContentFileType get contentFileType => EpubContentFileType.byte;

  /// Creates a text content reference for the same file.
  EpubLocalTextContentFileRef asEpubLocalTextContentFileRef() =>
      EpubLocalTextContentFileRef(
        key: key,
        contentType: contentType,
        contentMimeType: contentMimeType,
        filePath: filePath,
        loader: _loader,
      );
}

/// Base class for a lazy remote content file reference.
abstract class EpubRemoteContentFileRef extends EpubContentFileRef {
  /// Creates a remote content file reference.
  const EpubRemoteContentFileRef({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required this.url,
    this.downloader,
  });

  /// Remote URL.
  final String url;

  /// Optional downloader callback.
  final EpubContentDownloader? downloader;

  @override
  EpubContentLocation get contentLocation => EpubContentLocation.remote;

  @override
  Future<Uint8List> readContentAsBytes() async {
    final callback = downloader;
    if (callback == null) {
      throw EpubContentException(
        'Remote content downloader is not configured for "$url".',
      );
    }
    try {
      return await callback(Uri.parse(url));
    } catch (error) {
      if (error is EpubException) rethrow;
      throw EpubContentException(
        'Failed to download remote content "$url": $error',
        cause: error,
      );
    }
  }

  @override
  Future<String> readContentAsText() async =>
      _decodeUtf8(await readContentAsBytes());
}

/// A lazy reference to a remote text content file.
class EpubRemoteTextContentFileRef extends EpubRemoteContentFileRef {
  /// Creates a remote text content file reference.
  const EpubRemoteTextContentFileRef({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required super.url,
    super.downloader,
  });

  @override
  EpubContentFileType get contentFileType => EpubContentFileType.text;

  /// Reads the content as text.
  Future<String> readContent() => readContentAsText();
}

/// A lazy reference to a remote binary content file.
class EpubRemoteByteContentFileRef extends EpubRemoteContentFileRef {
  /// Creates a remote binary content file reference.
  const EpubRemoteByteContentFileRef({
    required super.key,
    required super.contentType,
    required super.contentMimeType,
    required super.url,
    super.downloader,
  });

  @override
  EpubContentFileType get contentFileType => EpubContentFileType.byte;
}

String _decodeUtf8(Uint8List bytes) {
  final decoded = utf8.decode(bytes, allowMalformed: true);
  return decoded.startsWith('\uFEFF') ? decoded.substring(1) : decoded;
}

/// Collection of local and remote loaded content files.
class EpubContentCollection<
  TLocal extends EpubLocalContentFile,
  TRemote extends EpubRemoteContentFile
> {
  /// Creates a content collection.
  ///
  /// Throws [EpubPackageException] when duplicate local keys, local file
  /// paths, or remote URLs are found unless the corresponding skip flag in
  /// [contentReaderOptions] is enabled.
  factory EpubContentCollection({
    List<TLocal> local = const [],
    List<TRemote> remote = const [],
    ContentReaderOptions contentReaderOptions = const ContentReaderOptions(),
  }) {
    final localByKey = <String, TLocal>{};
    final localByFilePath = <String, TLocal>{};
    final filteredLocal = <TLocal>[];
    for (final file in local) {
      if (localByKey.containsKey(file.key)) {
        if (contentReaderOptions.skipItemsWithDuplicateHrefs) continue;
        throw EpubPackageException(
          'Incorrect EPUB manifest: item with href = "${file.key}" is not '
          'unique.',
        );
      }
      if (localByFilePath.containsKey(file.filePath)) {
        if (contentReaderOptions.skipItemsWithDuplicateFilePaths) continue;
        throw EpubPackageException(
          'Incorrect EPUB manifest: item with absolute file path = '
          '"${file.filePath}" is not unique.',
        );
      }
      filteredLocal.add(file);
      localByKey[file.key] = file;
      localByFilePath[file.filePath] = file;
    }
    final remoteByUrl = <String, TRemote>{};
    final filteredRemote = <TRemote>[];
    for (final file in remote) {
      if (remoteByUrl.containsKey(file.url)) {
        if (contentReaderOptions.skipItemsWithDuplicateUrls) continue;
        throw EpubPackageException(
          'Incorrect EPUB manifest: item with href = "${file.url}" is not '
          'unique.',
        );
      }
      filteredRemote.add(file);
      remoteByUrl[file.url] = file;
    }
    return EpubContentCollection._(
      List<TLocal>.unmodifiable(filteredLocal),
      List<TRemote>.unmodifiable(filteredRemote),
      localByKey,
      localByFilePath,
      remoteByUrl,
    );
  }

  EpubContentCollection._(
    this.local,
    this.remote,
    this._localByKey,
    this._localByFilePath,
    this._remoteByUrl,
  );

  /// Local content files.
  final List<TLocal> local;

  /// Remote content files.
  final List<TRemote> remote;

  final Map<String, TLocal> _localByKey;
  final Map<String, TLocal> _localByFilePath;
  final Map<String, TRemote> _remoteByUrl;

  /// Whether a local file with [key] exists.
  bool containsLocalFileWithKey(String key) => _localByKey.containsKey(key);

  /// Returns the local file with [key] or throws.
  TLocal getLocalFileByKey(String key) {
    final file = _localByKey[key];
    if (file == null) {
      throw EpubContentCollectionException(
        'Local content file with key "$key" does not exist.',
      );
    }
    return file;
  }

  /// Returns the local file with [key], or `null`.
  TLocal? findLocalFileByKey(String key) => _localByKey[key];

  /// Whether a local file with [filePath] exists.
  bool containsLocalFileWithFilePath(String filePath) =>
      _localByFilePath.containsKey(filePath);

  /// Returns the local file with [filePath] or throws.
  TLocal getLocalFileByFilePath(String filePath) {
    final file = _localByFilePath[filePath];
    if (file == null) {
      throw EpubContentCollectionException(
        'Local content file with path "$filePath" does not exist.',
      );
    }
    return file;
  }

  /// Returns the local file with [filePath], or `null`.
  TLocal? findLocalFileByFilePath(String filePath) =>
      _localByFilePath[filePath];

  /// Whether a remote file with [url] exists.
  bool containsRemoteFileWithUrl(String url) => _remoteByUrl.containsKey(url);

  /// Returns the remote file with [url] or throws.
  TRemote getRemoteFileByUrl(String url) {
    final file = _remoteByUrl[url];
    if (file == null) {
      throw EpubContentCollectionException(
        'Remote content file with URL "$url" does not exist.',
      );
    }
    return file;
  }

  /// Returns the remote file with [url], or `null`.
  TRemote? findRemoteFileByUrl(String url) => _remoteByUrl[url];
}

/// Collection of local and remote content file references.
class EpubContentCollectionRef<
  TLocalRef extends EpubLocalContentFileRef,
  TRemoteRef extends EpubRemoteContentFileRef
> {
  /// Creates a content file reference collection.
  ///
  /// Throws [EpubPackageException] when duplicate local keys, local file
  /// paths, or remote URLs are found unless the corresponding skip flag in
  /// [contentReaderOptions] is enabled.
  factory EpubContentCollectionRef({
    List<TLocalRef> local = const [],
    List<TRemoteRef> remote = const [],
    ContentReaderOptions contentReaderOptions = const ContentReaderOptions(),
  }) {
    final localByKey = <String, TLocalRef>{};
    final localByFilePath = <String, TLocalRef>{};
    final filteredLocal = <TLocalRef>[];
    for (final ref in local) {
      if (localByKey.containsKey(ref.key)) {
        if (contentReaderOptions.skipItemsWithDuplicateHrefs) continue;
        throw EpubPackageException(
          'Incorrect EPUB manifest: item with href = "${ref.key}" is not '
          'unique.',
        );
      }
      if (localByFilePath.containsKey(ref.filePath)) {
        if (contentReaderOptions.skipItemsWithDuplicateFilePaths) continue;
        throw EpubPackageException(
          'Incorrect EPUB manifest: item with absolute file path = '
          '"${ref.filePath}" is not unique.',
        );
      }
      filteredLocal.add(ref);
      localByKey[ref.key] = ref;
      localByFilePath[ref.filePath] = ref;
    }
    final remoteByUrl = <String, TRemoteRef>{};
    final filteredRemote = <TRemoteRef>[];
    for (final ref in remote) {
      if (remoteByUrl.containsKey(ref.url)) {
        if (contentReaderOptions.skipItemsWithDuplicateUrls) continue;
        throw EpubPackageException(
          'Incorrect EPUB manifest: item with href = "${ref.url}" is not '
          'unique.',
        );
      }
      filteredRemote.add(ref);
      remoteByUrl[ref.url] = ref;
    }
    return EpubContentCollectionRef._(
      List<TLocalRef>.unmodifiable(filteredLocal),
      List<TRemoteRef>.unmodifiable(filteredRemote),
      localByKey,
      localByFilePath,
      remoteByUrl,
    );
  }

  EpubContentCollectionRef._(
    this.local,
    this.remote,
    this._localByKey,
    this._localByFilePath,
    this._remoteByUrl,
  );

  /// Local content file references.
  final List<TLocalRef> local;

  /// Remote content file references.
  final List<TRemoteRef> remote;

  final Map<String, TLocalRef> _localByKey;
  final Map<String, TLocalRef> _localByFilePath;
  final Map<String, TRemoteRef> _remoteByUrl;

  /// Whether a local file reference with [key] exists.
  bool containsLocalFileRefWithKey(String key) => _localByKey.containsKey(key);

  /// Returns the local file reference with [key] or throws.
  TLocalRef getLocalFileRefByKey(String key) {
    final ref = _localByKey[key];
    if (ref == null) {
      throw EpubContentCollectionRefException(
        'Local content file reference with key "$key" does not exist.',
      );
    }
    return ref;
  }

  /// Returns the local file reference with [key], or `null`.
  TLocalRef? findLocalFileRefByKey(String key) => _localByKey[key];

  /// Whether a local file reference with [filePath] exists.
  bool containsLocalFileRefWithFilePath(String filePath) =>
      _localByFilePath.containsKey(filePath);

  /// Returns the local file reference with [filePath] or throws.
  TLocalRef getLocalFileRefByFilePath(String filePath) {
    final ref = _localByFilePath[filePath];
    if (ref == null) {
      throw EpubContentCollectionRefException(
        'Local content file reference with path "$filePath" does not exist.',
      );
    }
    return ref;
  }

  /// Returns the local file reference with [filePath], or `null`.
  TLocalRef? findLocalFileRefByFilePath(String filePath) =>
      _localByFilePath[filePath];

  /// Whether a remote file reference with [url] exists.
  bool containsRemoteFileRefWithUrl(String url) =>
      _remoteByUrl.containsKey(url);

  /// Returns the remote file reference with [url] or throws.
  TRemoteRef getRemoteFileRefByUrl(String url) {
    final ref = _remoteByUrl[url];
    if (ref == null) {
      throw EpubContentCollectionRefException(
        'Remote content file reference with URL "$url" does not exist.',
      );
    }
    return ref;
  }

  /// Returns the remote file reference with [url], or `null`.
  TRemoteRef? findRemoteFileRefByUrl(String url) => _remoteByUrl[url];
}

/// All loaded content files of an EPUB book.
class EpubContent {
  /// Creates an eager content collection.
  EpubContent({
    this.cover,
    this.navigationHtmlFile,
    EpubContentCollection<EpubLocalTextContentFile, EpubRemoteTextContentFile>?
    html,
    EpubContentCollection<EpubLocalTextContentFile, EpubRemoteTextContentFile>?
    css,
    EpubContentCollection<EpubLocalByteContentFile, EpubRemoteByteContentFile>?
    images,
    EpubContentCollection<EpubLocalByteContentFile, EpubRemoteByteContentFile>?
    fonts,
    EpubContentCollection<EpubLocalByteContentFile, EpubRemoteByteContentFile>?
    audio,
    EpubContentCollection<EpubLocalContentFile, EpubRemoteContentFile>?
    allFiles,
  }) : html =
           html ??
           EpubContentCollection<
             EpubLocalTextContentFile,
             EpubRemoteTextContentFile
           >(),
       css =
           css ??
           EpubContentCollection<
             EpubLocalTextContentFile,
             EpubRemoteTextContentFile
           >(),
       images =
           images ??
           EpubContentCollection<
             EpubLocalByteContentFile,
             EpubRemoteByteContentFile
           >(),
       fonts =
           fonts ??
           EpubContentCollection<
             EpubLocalByteContentFile,
             EpubRemoteByteContentFile
           >(),
       audio =
           audio ??
           EpubContentCollection<
             EpubLocalByteContentFile,
             EpubRemoteByteContentFile
           >(),
       allFiles =
           allFiles ??
           EpubContentCollection<EpubLocalContentFile, EpubRemoteContentFile>();

  /// Cover image file, if any.
  final EpubLocalByteContentFile? cover;

  /// EPUB 3 navigation document file, if any.
  final EpubLocalTextContentFile? navigationHtmlFile;

  /// HTML/XHTML files.
  final EpubContentCollection<
    EpubLocalTextContentFile,
    EpubRemoteTextContentFile
  >
  html;

  /// CSS files.
  final EpubContentCollection<
    EpubLocalTextContentFile,
    EpubRemoteTextContentFile
  >
  css;

  /// Image files.
  final EpubContentCollection<
    EpubLocalByteContentFile,
    EpubRemoteByteContentFile
  >
  images;

  /// Font files.
  final EpubContentCollection<
    EpubLocalByteContentFile,
    EpubRemoteByteContentFile
  >
  fonts;

  /// Audio files.
  final EpubContentCollection<
    EpubLocalByteContentFile,
    EpubRemoteByteContentFile
  >
  audio;

  /// All content files.
  final EpubContentCollection<EpubLocalContentFile, EpubRemoteContentFile>
  allFiles;
}

/// All content file references of an EPUB book.
class EpubContentRef {
  /// Creates a lazy content reference collection.
  EpubContentRef({
    this.cover,
    this.navigationHtmlFile,
    EpubContentCollectionRef<
      EpubLocalTextContentFileRef,
      EpubRemoteTextContentFileRef
    >?
    html,
    EpubContentCollectionRef<
      EpubLocalTextContentFileRef,
      EpubRemoteTextContentFileRef
    >?
    css,
    EpubContentCollectionRef<
      EpubLocalByteContentFileRef,
      EpubRemoteByteContentFileRef
    >?
    images,
    EpubContentCollectionRef<
      EpubLocalByteContentFileRef,
      EpubRemoteByteContentFileRef
    >?
    fonts,
    EpubContentCollectionRef<
      EpubLocalByteContentFileRef,
      EpubRemoteByteContentFileRef
    >?
    audio,
    EpubContentCollectionRef<EpubLocalContentFileRef, EpubRemoteContentFileRef>?
    allFiles,
  }) : html =
           html ??
           EpubContentCollectionRef<
             EpubLocalTextContentFileRef,
             EpubRemoteTextContentFileRef
           >(),
       css =
           css ??
           EpubContentCollectionRef<
             EpubLocalTextContentFileRef,
             EpubRemoteTextContentFileRef
           >(),
       images =
           images ??
           EpubContentCollectionRef<
             EpubLocalByteContentFileRef,
             EpubRemoteByteContentFileRef
           >(),
       fonts =
           fonts ??
           EpubContentCollectionRef<
             EpubLocalByteContentFileRef,
             EpubRemoteByteContentFileRef
           >(),
       audio =
           audio ??
           EpubContentCollectionRef<
             EpubLocalByteContentFileRef,
             EpubRemoteByteContentFileRef
           >(),
       allFiles =
           allFiles ??
           EpubContentCollectionRef<
             EpubLocalContentFileRef,
             EpubRemoteContentFileRef
           >();

  /// Cover image reference, if any.
  final EpubLocalByteContentFileRef? cover;

  /// EPUB 3 navigation document reference, if any.
  final EpubLocalTextContentFileRef? navigationHtmlFile;

  /// HTML/XHTML references.
  final EpubContentCollectionRef<
    EpubLocalTextContentFileRef,
    EpubRemoteTextContentFileRef
  >
  html;

  /// CSS references.
  final EpubContentCollectionRef<
    EpubLocalTextContentFileRef,
    EpubRemoteTextContentFileRef
  >
  css;

  /// Image references.
  final EpubContentCollectionRef<
    EpubLocalByteContentFileRef,
    EpubRemoteByteContentFileRef
  >
  images;

  /// Font references.
  final EpubContentCollectionRef<
    EpubLocalByteContentFileRef,
    EpubRemoteByteContentFileRef
  >
  fonts;

  /// Audio references.
  final EpubContentCollectionRef<
    EpubLocalByteContentFileRef,
    EpubRemoteByteContentFileRef
  >
  audio;

  /// All content file references.
  final EpubContentCollectionRef<
    EpubLocalContentFileRef,
    EpubRemoteContentFileRef
  >
  allFiles;
}
