/// Pure Dart EPUB 2/3 reader and writer built on `anzip`, `anio`, and `xml`.
///
/// Reading follows VersOne.Epub concepts: lazy [EpubBookRef] via
/// [EpubReader.openBook] and eager [EpubBook] via [EpubReader.readBook], with
/// parsed OPF/NCX/EPUB3 navigation/SMIL schema, content collections, cover
/// detection, reading order, and navigation trees.
///
/// Writing is provided by [EpubWriter] and [EpubBookBuilder] for creating or
/// repacking EPUB 2 and EPUB 3 archives.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:anzip/anzip.dart';
import 'package:xml/xml.dart';

part 'src/exceptions.dart';
part 'src/options.dart';
part 'src/schema_opf.dart';
part 'src/schema_ncx.dart';
part 'src/schema_nav.dart';
part 'src/schema_smil.dart';
part 'src/schema.dart';
part 'src/utils.dart';
part 'src/content.dart';
part 'src/entities.dart';
part 'src/readers.dart';
part 'src/builder.dart';
part 'src/writer.dart';
