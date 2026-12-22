import 'dart:js_interop';
import 'dart:js_interop_unsafe';

@JS('globalThis')
external JSObject get _globalThis;

/// Installs a minimal `globalThis.location` when it is missing.
///
/// On Node.js with dart2wasm, Dart SDK 3.14 asserts inside `Uri.base` when
/// `globalThis.location` is undefined. `fs_shim`'s in-memory file system
/// evaluates `package:path`'s platform style, which reads `Uri.base`. Setting
/// a `file:` location lets the tests run there.
void ensureLocationStub() {
  final location = _globalThis.getProperty('location'.toJS);
  if (location.isUndefinedOrNull) {
    _globalThis.setProperty('location'.toJS, {'href': 'file:///'}.jsify());
  }
}
