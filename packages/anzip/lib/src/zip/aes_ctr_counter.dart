import 'dart:typed_data';

/// Increments a 128-bit little-endian AES-CTR counter block by one.
///
/// The counter wraps from all `0xFF` bytes to all zero bytes.
void incrementAesCtrCounter(Uint8List counter) {
  for (var i = 0; i < counter.length; i++) {
    final value = (counter[i] + 1) & 0xFF;
    counter[i] = value;
    if (value != 0) return;
  }
}
