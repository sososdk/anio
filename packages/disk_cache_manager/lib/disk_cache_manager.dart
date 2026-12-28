/// OkHttp-style HTTP cache manager built on `disk_cache`, `anfs`, and `anio`.
///
/// The manager stores each cached URL as a two-value `disk_cache` entry:
/// metadata JSON in value `0` and the response body in value `1`. Cache keys
/// are the SHA-256 hex digest of the requested URL.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart' hide Options;
import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:disk_cache/disk_cache.dart';

import 'src/api.dart';
import 'src/closeable_stream.dart';
import 'src/http_fetcher.dart';

export 'src/api.dart';
export 'src/http_fetcher.dart';

part 'src/internal_utils.dart';
part 'src/cache_control.dart';
part 'src/cache_metadata.dart';
part 'src/cache_strategy.dart';
part 'src/disk_cache_manager.dart';
