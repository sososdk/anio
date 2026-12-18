/// Returns a friendly greeting for [name].
///
/// Leading and trailing whitespace in [name] is ignored.
/// Throws an [ArgumentError] if [name] is empty or contains only whitespace.
String greet(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) {
    throw ArgumentError.value(name, 'name', 'must not be empty');
  }
  return 'Hello, $trimmed!';
}
