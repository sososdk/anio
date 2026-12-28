part of '../anepub.dart';

/// Version of the SMIL specification used by a media overlay document.
enum EpubSmilVersion {
  /// SMIL 3.0.
  smil3;

  /// Parses a SMIL version string.
  static EpubSmilVersion? tryParse(String? value) {
    switch (value?.trim()) {
      case '3.0':
        return EpubSmilVersion.smil3;
      default:
        return null;
    }
  }

  /// Version string written to `smil@version`.
  String get versionString => '3.0';
}

/// Metadata entries in a SMIL head.
class EpubSmilMetadata {
  /// Creates SMIL metadata.
  const EpubSmilMetadata({this.rawItems = const []});

  /// Serialized XML of arbitrary metadata elements.
  final List<String> rawItems;
}

/// The `head` element of a SMIL document.
class EpubSmilHead {
  /// Creates a SMIL head.
  const EpubSmilHead({this.metadata});

  /// Optional metadata.
  final EpubSmilMetadata? metadata;
}

/// A `text` element in a SMIL document.
class EpubSmilText {
  /// Creates a SMIL text reference.
  const EpubSmilText({this.id, required this.src});

  /// Optional ID.
  final String? id;

  /// Referenced content document src.
  final String src;
}

/// An `audio` element in a SMIL document.
class EpubSmilAudio {
  /// Creates a SMIL audio reference.
  const EpubSmilAudio({
    this.id,
    required this.src,
    this.clipBegin,
    this.clipEnd,
  });

  /// Optional ID.
  final String? id;

  /// Audio source src.
  final String src;

  /// Optional clip begin time.
  final String? clipBegin;

  /// Optional clip end time.
  final String? clipEnd;
}

/// A `par` element in a SMIL document.
class EpubSmilPar {
  /// Creates a SMIL par element.
  const EpubSmilPar({
    this.id,
    this.epubTypes = const [],
    this.text,
    this.audio,
  });

  /// Optional ID.
  final String? id;

  /// Optional `epub:type` values.
  final List<EpubStructuralSemanticsProperty> epubTypes;

  /// Optional text reference.
  final EpubSmilText? text;

  /// Optional audio reference.
  final EpubSmilAudio? audio;
}

/// A `seq` element in a SMIL document.
class EpubSmilSeq {
  /// Creates a SMIL seq element.
  const EpubSmilSeq({
    this.id,
    this.epubTypes = const [],
    this.epubTextRef,
    this.seqs = const [],
    this.pars = const [],
  });

  /// Optional ID.
  final String? id;

  /// Optional `epub:type` values.
  final List<EpubStructuralSemanticsProperty> epubTypes;

  /// Optional `epub:textref` attribute.
  final String? epubTextRef;

  /// Nested sequences.
  final List<EpubSmilSeq> seqs;

  /// Par elements.
  final List<EpubSmilPar> pars;
}

/// The `body` element of a SMIL document.
class EpubSmilBody {
  /// Creates a SMIL body.
  const EpubSmilBody({
    this.id,
    this.epubTypes = const [],
    this.epubTextRef,
    this.seqs = const [],
    this.pars = const [],
  });

  /// Optional ID.
  final String? id;

  /// Optional `epub:type` values.
  final List<EpubStructuralSemanticsProperty> epubTypes;

  /// Optional `epub:textref` attribute.
  final String? epubTextRef;

  /// Child sequences.
  final List<EpubSmilSeq> seqs;

  /// Child par elements.
  final List<EpubSmilPar> pars;
}

/// Parsed SMIL media overlay document.
class EpubSmil {
  /// Creates a SMIL document.
  const EpubSmil({
    this.id,
    this.version = EpubSmilVersion.smil3,
    this.epubPrefix,
    this.head,
    required this.body,
  });

  /// Optional SMIL document ID.
  final String? id;

  /// SMIL version.
  final EpubSmilVersion version;

  /// Optional `epub:prefix` attribute.
  final String? epubPrefix;

  /// Optional SMIL head.
  final EpubSmilHead? head;

  /// SMIL body.
  final EpubSmilBody body;
}
