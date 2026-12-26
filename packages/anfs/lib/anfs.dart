/// Cross-platform asynchronous file system for Dart built on `fs_shim`.
///
/// Provides an Okio-style [FileSystem], [Path], [FileMetadata], and
/// [FileHandle] API integrated with the `anio` asynchronous source and sink
/// interfaces.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:anio/anio.dart';
import 'package:fs_shim/fs_shim.dart' as fs;
import 'package:path/path.dart' as p;

export 'package:fs_shim/fs_shim.dart'
    show FileSystemEntityType, FileSystemException, OSError;
export 'package:path/path.dart' show Context, Style;

part 'src/errors.dart';
part 'src/path.dart';
part 'src/file_metadata.dart';
part 'src/file_system.dart';
part 'src/forwarding_file_system.dart';
part 'src/file_source.dart';
part 'src/file_sink.dart';
part 'src/file_handle.dart';
part 'src/file_handle_stream.dart';
part 'src/scope.dart';
