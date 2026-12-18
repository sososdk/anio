import 'package:anio_example/anio_example.dart';
import 'package:test/test.dart';

void main() {
  group('greet', () {
    test('greets the given name', () {
      expect(greet('Anio'), 'Hello, Anio!');
    });

    test('trims surrounding whitespace', () {
      expect(greet('  Anio  '), 'Hello, Anio!');
    });

    test('throws when name is empty', () {
      expect(() => greet('   '), throwsArgumentError);
    });
  });
}
