part of '../../anio.dart';

/// A [Source] that forwards all calls to another source.
///
/// Subclasses can override individual methods to add behavior.
class ForwardingSource implements Source {
  /// Creates a forwarding source that delegates to [delegate].
  ForwardingSource(this.delegate);

  /// The source this forwarding source delegates to.
  final Source delegate;

  @override
  int read(Buffer sink, int byteCount) => delegate.read(sink, byteCount);

  @override
  void close() => delegate.close();

  @override
  String toString() => 'ForwardingSource($delegate)';
}

/// A [Sink] that forwards all calls to another sink.
///
/// Subclasses can override individual methods to add behavior.
class ForwardingSink implements Sink {
  /// Creates a forwarding sink that delegates to [delegate].
  ForwardingSink(this.delegate);

  /// The sink this forwarding sink delegates to.
  final Sink delegate;

  @override
  void write(Buffer source, int byteCount) => delegate.write(source, byteCount);

  @override
  void flush() => delegate.flush();

  @override
  void close() => delegate.close();

  @override
  String toString() => 'ForwardingSink($delegate)';
}

/// An [AsyncSource] that forwards all calls to another source.
///
/// Subclasses can override individual methods to add behavior.
class AsyncForwardingSource implements AsyncSource {
  /// Creates a forwarding source that delegates to [delegate].
  AsyncForwardingSource(this.delegate);

  /// The source this forwarding source delegates to.
  final AsyncSource delegate;

  @override
  Future<int> read(Buffer sink, int byteCount) =>
      delegate.read(sink, byteCount);

  @override
  Future<void> close() => delegate.close();

  @override
  String toString() => 'AsyncForwardingSource($delegate)';
}

/// An [AsyncSink] that forwards all calls to another sink.
///
/// Subclasses can override individual methods to add behavior.
class AsyncForwardingSink implements AsyncSink {
  /// Creates a forwarding sink that delegates to [delegate].
  AsyncForwardingSink(this.delegate);

  /// The sink this forwarding sink delegates to.
  final AsyncSink delegate;

  @override
  Future<void> write(Buffer source, int byteCount) =>
      delegate.write(source, byteCount);

  @override
  Future<void> flush() => delegate.flush();

  @override
  Future<void> close() => delegate.close();

  @override
  String toString() => 'AsyncForwardingSink($delegate)';
}
