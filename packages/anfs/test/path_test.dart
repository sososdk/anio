import 'package:anfs/anfs.dart';
import 'package:test/test.dart';

void main() {
  final posix = Context(style: Style.posix, current: '/');
  final windows = Context(style: Style.windows, current: r'C:\work');

  Path path(String value, [Context? context]) =>
      Path.parse(value, context: context ?? posix);

  group('Path', () {
    test('parse normalizes and rejects empty paths', () {
      expect(path('a/./b//c/..').toString(), 'a/b');
      expect(path('/a/b/../c/').toString(), '/a/c');
      expect(() => Path.parse(''), throwsArgumentError);
    });

    test('posix roots, names and segments', () {
      final path = Path.parse('/a/b/c.txt', context: posix);
      expect(path.isAbsolute, isTrue);
      expect(path.isRelative, isFalse);
      expect(path.root, '/');
      expect(path.name, 'c.txt');
      expect(path.segments, ['a', 'b', 'c.txt']);

      final root = Path.parse('/', context: posix);
      expect(root.isAbsolute, isTrue);
      expect(root.root, '/');
      expect(root.name, '');
      expect(root.segments, isEmpty);
      expect(root.parent, isNull);

      final relative = Path.parse('a/b', context: posix);
      expect(relative.isRelative, isTrue);
      expect(relative.root, isNull);
      expect(relative.segments, ['a', 'b']);
      expect(relative.name, 'b');
    });

    test('windows roots and case-insensitive equality', () {
      final path = Path.parse(r'C:\Users\Me\file.txt', context: windows);
      expect(path.root, r'C:\');
      expect(path.name, 'file.txt');
      expect(path.segments, ['Users', 'Me', 'file.txt']);
      final other = Path.parse(r'c:\users\me\FILE.TXT', context: windows);
      expect(other, path);
      expect(other.hashCode, path.hashCode);
      expect(Path.parse(r'C:\', context: windows).parent, isNull);
      expect(Path.parse(r'C:\', context: windows).name, '');
      expect(Path.parse('/a/b', context: posix) == path, isFalse);
    });

    test('parent', () {
      expect(path('/a/b').parent, path('/a'));
      expect(path('/a').parent, path('/'));
      expect(path('/').parent, isNull);
      expect(path('a/b').parent, path('a'));
      expect(path('a').parent, isNull);
      expect(path('.').parent, isNull);
      expect(path('a/..').parent, isNull);
    });

    test('resolve and slash operator', () {
      expect(path('/a/b') / 'c', path('/a/b/c'));
      expect(path('/a/b') / '/x/y', path('/x/y'));
      expect(path('a/b').resolve('../c'), path('a/c'));
      expect(() => path('/a').resolve(''), throwsArgumentError);
    });

    test('relativeTo', () {
      expect(path('/a/b/c').relativeTo(path('/a')), path('b/c'));
      expect(path('/a/b').relativeTo(path('/a/b')), path('.'));
      expect(path('/a').relativeTo(path('/a/b')), path('..'));
      expect(path('a/b/c').relativeTo(path('a')), path('b/c'));
      expect(() => path('/a').relativeTo(path('a')), throwsArgumentError);
      expect(
        () => Path.parse(
          r'C:\a',
          context: windows,
        ).relativeTo(Path.parse(r'D:\b', context: windows)),
        throwsArgumentError,
      );
      expect(
        () => path('/a').relativeTo(Path.parse(r'C:\a', context: windows)),
        throwsArgumentError,
      );
    });

    test('relativeTo resolves relative paths against context current', () {
      final posixWork = Context(style: Style.posix, current: '/work/x');
      expect(
        Path.parse(
          '..',
          context: posixWork,
        ).relativeTo(Path.parse('.', context: posixWork)),
        Path.parse('..', context: posixWork),
      );
      expect(
        Path.parse(
          '.',
          context: posixWork,
        ).relativeTo(Path.parse('..', context: posixWork)),
        Path.parse('x', context: posixWork),
      );
      expect(
        Path.parse(
          r'a',
          context: windows,
        ).relativeTo(Path.parse(r'..', context: windows)),
        Path.parse(r'work\a', context: windows),
      );
    });

    test('equality and hashing', () {
      expect(path('/a/b'), path('/a/./b/'));
      expect(path('/a/b').hashCode, path('/a/./b/').hashCode);
      expect(path('/a/b'), isNot(path('/a/c')));
      final map = {path('/a/b'): 1};
      expect(map[path('/a/./b')], 1);
    });
  });
}
