# anio_example

Example pure Dart package used to verify the Anio workspace setup.

## Usage

```dart
import 'package:anio_example/anio_example.dart';

void main() {
  print(greet('Anio')); // Hello, Anio!
}
```

## Development

Run from the workspace root:

```bash
dart pub get
dart run melos analyze
dart run melos test
```
