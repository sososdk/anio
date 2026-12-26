/// A pure Dart I/O library providing immutable byte strings, a segmented byte
/// buffer, synchronous and asynchronous sources and sinks, buffered reads and
/// writes, stream adapters, and incremental hashing.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert' as convert;
import 'dart:core';
import 'dart:core' as core;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:meta/meta.dart' show protected;

import 'src/buffer/segment.dart';
import 'src/buffer/segment_pool.dart';
import 'src/compress/deflate.dart';
import 'src/compress/inflate.dart';
import 'package:pointycastle/api.dart'
    show BlockCipher, KeyParameter, ParametersWithIV, StreamCipher;
import 'package:pointycastle/block/aes.dart' show AESEngine;
import 'package:pointycastle/block/modes/cbc.dart' show CBCBlockCipher;
import 'package:pointycastle/stream/chacha7539.dart' show ChaCha7539Engine;
import 'package:pointycastle/stream/sic.dart' show SICStreamCipher;

part 'src/buffer/buffer.dart';
part 'src/byte_string/byte_string.dart';
part 'src/byte_string/segmented_byte_string.dart';
part 'src/io/exceptions.dart';
part 'src/io/closeable.dart';
part 'src/io/close_guard.dart';
part 'src/io/options.dart';
part 'src/io/limit_source.dart';
part 'src/io/buffer_async_adapter.dart';
part 'src/io/source.dart';
part 'src/io/sink.dart';
part 'src/io/buffered_source.dart';
part 'src/io/buffered_sink.dart';
part 'src/io/real_buffered_source.dart';
part 'src/io/real_buffered_sink.dart';
part 'src/io/async_source.dart';
part 'src/io/async_sink.dart';
part 'src/io/async_buffered_source.dart';
part 'src/io/async_buffered_sink.dart';
part 'src/io/real_async_buffered_source.dart';
part 'src/io/operation_queue.dart';
part 'src/io/real_async_buffered_sink.dart';
part 'src/io/forwarding.dart';
part 'src/io/blackhole.dart';
part 'src/adapters/stream_adapters.dart';
part 'src/compress/compress_common.dart';
part 'src/compress/deflate_sink.dart';
part 'src/compress/gzip_sink.dart';
part 'src/compress/inflater_source.dart';
part 'src/compress/gzip_source.dart';
part 'src/hash/hash_function.dart';
part 'src/hash/hashing_source.dart';
part 'src/hash/hashing_sink.dart';
part 'src/cipher/cipher_engine.dart';
part 'src/cipher/cipher_source.dart';
part 'src/cipher/cipher_sink.dart';
