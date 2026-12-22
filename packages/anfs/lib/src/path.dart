part of '../../anfs.dart';

/// An immutable, normalized file system path bound to a path context.
final class Path {
  Path._(this._value, this._context);

  /// Parses [path] with [context] and returns a normalized path.
  ///
  /// When [context] is omitted, the platform path context is used. Use the
  /// file system's [FileSystem.path] context for paths passed to a
  /// [FileSystem].
  ///
  /// Throws an [ArgumentError] if [path] is empty.
  factory Path.parse(String path, {p.Context? context}) {
    if (path.isEmpty) {
      throw ArgumentError.value(path, 'path', 'must not be empty');
    }
    final ctx = context ?? p.context;
    return Path._(ctx.normalize(path), ctx);
  }

  final String _value;
  final p.Context _context;

  /// The path context that defines separators, roots, and case rules.
  p.Context get context => _context;

  /// Whether this path is absolute.
  bool get isAbsolute => _context.isAbsolute(_value);

  /// Whether this path is relative.
  bool get isRelative => !isAbsolute;

  /// The root prefix of this path, or `null` when the path is relative.
  String? get root {
    if (!isAbsolute) return null;
    final prefix = _context.rootPrefix(_value);
    return prefix.isEmpty ? null : prefix;
  }

  /// The last segment of this path, or an empty string for a root path.
  String get name {
    if (root == _value) return '';
    return _context.basename(_value);
  }

  /// The path segments after the root prefix.
  List<String> get segments {
    final parts = _context.split(_value);
    if (parts.isEmpty) return const <String>[];
    final prefix = root;
    if (prefix != null && parts.first == prefix) {
      return List<String>.unmodifiable(parts.skip(1));
    }
    return List<String>.unmodifiable(parts);
  }

  /// The parent directory, or `null` for a root path, a single-segment
  /// relative path, or `.`.
  Path? get parent {
    if (root == _value || _value == '.') return null;
    final parentValue = _context.dirname(_value);
    if (parentValue == _value) return null;
    if (parentValue == '.' && isRelative) return null;
    return Path._(parentValue, _context);
  }

  /// Returns this path; paths are always normalized.
  Path normalize() => this;

  /// Resolves [other] against this path and returns the normalized result.
  ///
  /// An absolute [other] replaces this path; a relative [other] is joined to
  /// this path. Throws an [ArgumentError] if [other] is empty.
  Path resolve(String other) {
    if (other.isEmpty) {
      throw ArgumentError.value(other, 'other', 'must not be empty');
    }
    final ctx = _context;
    if (ctx.isAbsolute(other)) return Path._(ctx.normalize(other), ctx);
    return Path._(ctx.normalize(ctx.join(_value, other)), ctx);
  }

  /// Resolves [other] against this path; same as [resolve].
  Path operator /(String other) => resolve(other);

  /// Returns the path of this path relative to [base].
  ///
  /// Both paths must use the same path style and both must be absolute or both
  /// relative, and they must share the same root. Relative paths are resolved
  /// against [context]'s current directory. Throws an [ArgumentError]
  /// otherwise.
  Path relativeTo(Path base) {
    if (_context.style != base._context.style) {
      throw ArgumentError.value(base, 'base', 'uses a different path style');
    }
    if (isAbsolute != base.isAbsolute) {
      throw ArgumentError.value(
        base,
        'base',
        'must have the same absoluteness as this path',
      );
    }
    final ctx = _context;
    final String relative;
    try {
      relative = ctx.relative(_value, from: base._value);
    } on p.PathException catch (error) {
      throw ArgumentError.value(base, 'base', error.message);
    }
    if (ctx.isAbsolute(relative)) {
      throw ArgumentError.value(base, 'base', 'has a different root');
    }
    return Path._(ctx.normalize(relative), ctx);
  }

  @override
  String toString() => _value;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! Path) return false;
    if (_context.style != other._context.style) return false;
    if (_value == other._value) return true;
    return _context.style == p.Style.windows &&
        _value.toLowerCase() == other._value.toLowerCase();
  }

  @override
  int get hashCode {
    final value = _context.style == p.Style.windows
        ? _value.toLowerCase()
        : _value;
    return Object.hash(_context.style, value);
  }
}
