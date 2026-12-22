part of '../../anio.dart';

final class _BlackholeSink implements Sink {
  @override
  void write(Buffer source, int byteCount) {
    if (byteCount < 0 || byteCount > source.length) {
      throw RangeError.range(byteCount, 0, source.length, 'byteCount');
    }
    source.skip(byteCount);
  }

  @override
  void flush() {}

  @override
  void close() {}
}

final class _AsyncBlackholeSink implements AsyncSink {
  @override
  Future<void> write(Buffer source, int byteCount) async {
    if (byteCount < 0 || byteCount > source.length) {
      throw RangeError.range(byteCount, 0, source.length, 'byteCount');
    }
    source.skip(byteCount);
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

/// Returns a synchronous sink that discards every byte written to it.
Sink blackholeSink() => _BlackholeSink();

/// Returns an asynchronous sink that discards every byte written to it.
AsyncSink asyncBlackholeSink() => _AsyncBlackholeSink();
