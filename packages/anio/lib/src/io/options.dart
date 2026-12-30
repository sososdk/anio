part of '../../anio.dart';

final class _OptionTrieNode {
  final Map<int, _OptionTrieNode> children = <int, _OptionTrieNode>{};
  int? terminalIndex;
  int minSubtreeIndex = -1;
}

/// An indexed set of byte strings for prefix selection.
///
/// Options are kept in caller order: the list index of an option is the value
/// returned by [BufferedSourceSelectExtension.select] and
/// [AsyncBufferedSourceSelectExtension.select]. The
/// list itself is an unmodifiable view backed by a defensive copy of the input
/// list.
final class Options extends ListBase<ByteString> {
  /// Creates options from [options] in caller order.
  ///
  /// An empty [options] list is allowed and always selects `-1`. Throws an
  /// [ArgumentError] if [options] contains an empty byte string or duplicate
  /// byte strings (compared by value).
  factory Options.of(List<ByteString> options) {
    final copy = List<ByteString>.unmodifiable(options);
    final seen = <ByteString>{};
    for (final option in copy) {
      if (option.isEmpty) {
        throw ArgumentError.value(
          option,
          'options',
          'the empty byte string is not a supported option',
        );
      }
      if (!seen.add(option)) {
        throw ArgumentError.value(option, 'options', 'duplicate option');
      }
    }

    final root = _OptionTrieNode();
    for (var i = 0; i < copy.length; i++) {
      final option = copy[i];
      var node = root;
      if (node.minSubtreeIndex == -1) node.minSubtreeIndex = i;
      for (var j = 0; j < option.length; j++) {
        node = node.children.putIfAbsent(
          option[j],
          _OptionTrieNode.new,
        );
        if (node.minSubtreeIndex == -1) node.minSubtreeIndex = i;
      }
      node.terminalIndex = i;
    }
    return Options._(copy, root);
  }

  Options._(this._values, this._root);

  final List<ByteString> _values;
  final _OptionTrieNode _root;

  @override
  int get length => _values.length;

  @override
  set length(int value) {
    throw UnsupportedError('Options is unmodifiable');
  }

  @override
  ByteString operator [](int index) => _values[index];

  @override
  void operator []=(int index, ByteString value) {
    throw UnsupportedError('Options is unmodifiable');
  }
}

/// A list of typed values associated with byte-string prefixes.
///
/// Used with [BufferedSourceSelectExtension.selectTyped] and
/// [AsyncBufferedSourceSelectExtension.selectTyped].
final class TypedOptions<T> extends ListBase<T> {
  /// Creates typed options from [values], encoding each value once with
  /// [encode] in iteration order.
  ///
  /// Throws an [ArgumentError] if [values] contains `null`, or if two encoded
  /// values are equal or encode to an empty byte string. Rejecting `null` keeps
  /// a selected value distinguishable from a `null` returned on a miss.
  factory TypedOptions.of(
    Iterable<T> values,
    ByteString Function(T value) encode,
  ) {
    final copiedValues = List<T>.unmodifiable(values);
    final encoded = <ByteString>[
      for (final value in copiedValues)
        if (value == null)
          throw ArgumentError.value(value, 'values', 'must not contain null')
        else
          encode(value),
    ];
    return TypedOptions._(copiedValues, Options.of(encoded));
  }

  TypedOptions._(this._values, this._options);

  final List<T> _values;
  final Options _options;

  /// The encoded byte-string options backing this typed collection.
  Options get options => _options;

  @override
  int get length => _values.length;

  @override
  set length(int value) {
    throw UnsupportedError('TypedOptions is unmodifiable');
  }

  @override
  T operator [](int index) => _values[index];

  @override
  void operator []=(int index, T value) {
    throw UnsupportedError('TypedOptions is unmodifiable');
  }
}

int _walkOptionsSync(
  _OptionTrieNode root,
  bool Function(int byteCount) ensure,
  int Function(int index) byteAt,
) {
  final rootMin = root.minSubtreeIndex;
  if (rootMin == -1) return -1;

  var node = root;
  var bestIndex = -1;
  var pos = 0;
  while (true) {
    final minSubtree = node.minSubtreeIndex;
    if (minSubtree != -1 && bestIndex != -1 && minSubtree >= bestIndex) {
      break;
    }
    if (!ensure(pos + 1)) break;
    final next = node.children[byteAt(pos)];
    if (next == null) break;
    node = next;
    pos++;
    final terminal = node.terminalIndex;
    if (terminal != null && (bestIndex == -1 || terminal < bestIndex)) {
      bestIndex = terminal;
    }
  }
  return bestIndex;
}

Future<int> _walkOptionsAsync(
  _OptionTrieNode root,
  Future<bool> Function(int byteCount) ensure,
  int Function(int index) byteAt,
) async {
  final rootMin = root.minSubtreeIndex;
  if (rootMin == -1) return -1;

  var node = root;
  var bestIndex = -1;
  var pos = 0;
  while (true) {
    final minSubtree = node.minSubtreeIndex;
    if (minSubtree != -1 && bestIndex != -1 && minSubtree >= bestIndex) {
      break;
    }
    if (!await ensure(pos + 1)) break;
    final next = node.children[byteAt(pos)];
    if (next == null) break;
    node = next;
    pos++;
    final terminal = node.terminalIndex;
    if (terminal != null && (bestIndex == -1 || terminal < bestIndex)) {
      bestIndex = terminal;
    }
  }
  return bestIndex;
}

int _selectBufferedFallback(
  BufferedSource source,
  Options options,
) {
  if (options.isEmpty) {
    source.request(0);
    return -1;
  }
  final index = _walkOptionsSync(
    options._root,
    source.request,
    (pos) => source.buffer[pos],
  );
  if (index != -1) source.skip(options[index].length);
  return index;
}

Future<int> _selectAsyncBufferedFallback(
  AsyncBufferedSource source,
  Options options,
) async {
  if (options.isEmpty) {
    await source.request(0);
    return -1;
  }
  final index = await _walkOptionsAsync(
    options._root,
    source.request,
    (pos) => source.buffer[pos],
  );
  if (index != -1) await source.skip(options[index].length);
  return index;
}

/// Adds [Options] prefix selection to any [BufferedSource].
///
/// Built-in buffered sources and [Buffer] implement `select` and `selectTyped`
/// as atomic instance methods, which take precedence over these extensions.
/// When called through this extension on a built-in type, calls are forwarded
/// to those instance methods.
///
/// For custom [BufferedSource] implementations this extension uses `request`
/// and `skip` in several steps; do not run concurrent reads or skips on the
/// same source while calling `select` through a custom implementation.
extension BufferedSourceSelectExtension on BufferedSource {
  /// Selects and consumes the highest-priority option that is a prefix of
  /// this source, returning its index in [options], or `-1` if none matches.
  ///
  /// When multiple options match as prefixes, the one with the smallest
  /// caller-supplied index in [options] wins (not necessarily the shortest or
  /// longest match). On a match, exactly `options[index].length` bytes are
  /// consumed. When returning `-1`, no bytes are consumed from the logical
  /// source (bytes read ahead while probing remain in the internal buffer).
  ///
  /// An empty [options] list returns `-1` without reading from the source.
  /// Throws a [StateError] if this source is closed.
  int select(Options options) {
    final self = this;
    if (self is RealBufferedSource) return self.select(options);
    if (self is Buffer) return self.select(options);
    return _selectBufferedFallback(self, options);
  }

  /// Like [BufferedSourceSelectExtension.select], returning the typed value
  /// from [options] at the selected index, or `null` when nothing matches.
  T? selectTyped<T>(TypedOptions<T> options) {
    final index = select(options.options);
    return index == -1 ? null : options[index];
  }
}

/// Asynchronous counterpart to [BufferedSourceSelectExtension].
///
/// `RealAsyncBufferedSource` overrides `select` and `selectTyped` with atomic
/// single-queue-task implementations.
extension AsyncBufferedSourceSelectExtension on AsyncBufferedSource {
  /// Selects and consumes the highest-priority option that is a prefix of
  /// this source.
  ///
  /// On a match, consumes `options[index].length` bytes and returns the index
  /// into [options] with the smallest caller-supplied index among matching
  /// prefixes. When returning `-1` or when [options] is empty, consumes nothing
  /// from the logical source (read-ahead bytes stay buffered). Throws a
  /// [StateError] if this source is closed.
  Future<int> select(Options options) {
    final self = this;
    if (self is RealAsyncBufferedSource) return self.select(options);
    return _selectAsyncBufferedFallback(self, options);
  }

  /// Like [AsyncBufferedSourceSelectExtension.select], returning the typed
  /// value from [options] at the selected index, or `null` when nothing
  /// matches.
  Future<T?> selectTyped<T>(TypedOptions<T> options) async {
    final index = await select(options.options);
    return index == -1 ? null : options[index];
  }
}
