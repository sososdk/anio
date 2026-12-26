part of '../../anio.dart';

// Best-effort cleanup: wipes the drained copy and releases queued references.
// Underlying pooled segment bytes are not guaranteed to be zeroed.
void _wipeCipherBuffer(Buffer buffer) {
  if (buffer.isEmpty) return;
  final bytes = buffer.readByteArray();
  bytes.fillRange(0, bytes.length, 0);
  buffer.clear();
}

/// A source that decrypts (or transforms) bytes using a [CipherEngine].
///
/// Reads upstream until upstream end-of-input (`read` returns `-1`), then
/// calls [CipherEngine.finish] once to flush/verify final blocks and
/// authentication tags before returning `-1` itself.
///
/// **Security warning (streaming decryption):** block and AEAD modes may
/// return earlier plaintext blocks before `finish()` verifies the final
/// padding or authentication tag. If an error is thrown, **discard all
/// plaintext already returned by this source** and do not use it.
///
/// This source consumes the entire upstream source to EOF (ciphertext after
/// EOF cannot exist by definition; if ciphertext is embedded inside a larger
/// stream, bound it first with `source.limit(ciphertextLength)`). Early
/// [close] closes the upstream source and disposes the engine **without**
/// calling `finish()`, so tag/padding is not verified on early close.
///
/// After any error during `read` (upstream failure, [CipherException],
/// malformed input) this source enters a failed state and subsequent `read`
/// calls throw [StateError]. Do not call methods concurrently or drive [engine]
/// directly while the wrapper is in use.
final class CipherSource with CloseGuard implements Source {
  /// Creates a cipher source reading from [source] using [engine].
  CipherSource(Source source, this.engine) : _upstream = source.buffer();

  /// The transformation engine used by this source.
  ///
  /// Do not call `update`, `finish`, or `dispose` on it directly while this
  /// wrapper is in use.
  final CipherEngine engine;

  final Source _upstream;
  final Buffer _out = Buffer();
  bool _streamDone = false;
  bool _failed = false;

  void _refill() {
    while (_out.isEmpty && !_streamDone) {
      final scratch = Buffer();
      final n = _upstream.read(scratch, 8192);
      if (n == -1) {
        final tail = engine.finish();
        if (tail.isNotEmpty) _out.writeBytes(tail);
        _streamDone = true;
        break;
      }
      if (n == 0) throw StateError('Source returned 0 bytes');
      final chunk = scratch.readByteArray();
      final produced = engine.update(chunk, 0, chunk.length);
      if (produced.isNotEmpty) _out.writeBytes(produced);
    }
  }

  @override
  int read(Buffer sink, int byteCount) {
    checkOpen();
    if (_failed) throw StateError('cipher source failed');
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;
    try {
      _refill();
    } catch (error, stackTrace) {
      _wipeCipherBuffer(_out);
      _failed = true;
      Error.throwWithStackTrace(error, stackTrace);
    }
    if (_out.isNotEmpty) return _out.read(sink, byteCount);
    return -1;
  }

  @override
  void close() {
    if (!beginClose()) return;
    _wipeCipherBuffer(_out);
    Object? firstError;
    StackTrace? firstStack;
    try {
      _upstream.close();
    } catch (error, stackTrace) {
      firstError = error;
      firstStack = stackTrace;
    }
    try {
      engine.dispose();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStack ??= stackTrace;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }
}

/// Asynchronous counterpart to [CipherSource].
///
/// Shares all security and failure-state rules of [CipherSource]: stream
/// plaintext is not trusted until `read` reaches `-1` after final tag/padding
/// verification, and failed reads poison the wrapper with [StateError] on
/// subsequent calls. Do not call methods concurrently.
final class AsyncCipherSource with CloseGuard implements AsyncSource {
  /// Creates an asynchronous cipher source reading from [source] with
  /// [engine].
  AsyncCipherSource(AsyncSource source, this.engine)
      : _upstream = source.buffer();

  /// The transformation engine used by this source (do not drive directly).
  final CipherEngine engine;

  final AsyncSource _upstream;
  final Buffer _out = Buffer();
  bool _streamDone = false;
  bool _failed = false;

  Future<void> _refill() async {
    while (_out.isEmpty && !_streamDone) {
      final scratch = Buffer();
      final n = await _upstream.read(scratch, 8192);
      if (n == -1) {
        final tail = engine.finish();
        if (tail.isNotEmpty) _out.writeBytes(tail);
        _streamDone = true;
        break;
      }
      if (n == 0) throw StateError('Source returned 0 bytes');
      final chunk = scratch.readByteArray();
      final produced = engine.update(chunk, 0, chunk.length);
      if (produced.isNotEmpty) _out.writeBytes(produced);
    }
  }

  @override
  Future<int> read(Buffer sink, int byteCount) async {
    checkOpen();
    if (_failed) throw StateError('cipher source failed');
    RangeError.checkNotNegative(byteCount, 'byteCount');
    if (byteCount == 0) return 0;
    try {
      await _refill();
    } catch (error, stackTrace) {
      _wipeCipherBuffer(_out);
      _failed = true;
      Error.throwWithStackTrace(error, stackTrace);
    }
    if (_out.isNotEmpty) return _out.read(sink, byteCount);
    return -1;
  }

  @override
  Future<void> close() => closeOnce(() async {
        _wipeCipherBuffer(_out);
        Object? firstError;
        StackTrace? firstStack;
        try {
          await _upstream.close();
        } catch (error, stackTrace) {
          firstError = error;
          firstStack = stackTrace;
        }
        try {
          engine.dispose();
        } catch (error, stackTrace) {
          firstError ??= error;
          firstStack ??= stackTrace;
        }
        if (firstError != null) {
          Error.throwWithStackTrace(firstError, firstStack!);
        }
      });
}

/// `cipherSource` conversion extension for [Source].
extension CipherSourceExtension on Source {
  /// Wraps this source in a [CipherSource] using [engine].
  CipherSource cipherSource(CipherEngine engine) => CipherSource(this, engine);
}

/// `cipherSource` conversion extension for [AsyncSource].
extension AsyncCipherSourceExtension on AsyncSource {
  /// Wraps this source in an [AsyncCipherSource] using [engine].
  AsyncCipherSource cipherSource(CipherEngine engine) =>
      AsyncCipherSource(this, engine);
}
