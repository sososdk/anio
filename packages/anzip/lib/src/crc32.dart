import 'dart:typed_data';

/// Incremental CRC-32 (IEEE 802.3) calculator.
///
/// The polynomial is `0xEDB88320`, matching the checksum used by ZIP files.
final class Crc32 {
  /// Creates a CRC-32 calculator with an initial value of zero.
  Crc32();

  static final Uint32List _table = _buildTable();

  int _crc = 0xFFFFFFFF;

  /// The current CRC-32 value as an unsigned 32-bit integer.
  int get value => (_crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;

  /// Resets the checksum to zero.
  void reset() {
    _crc = 0xFFFFFFFF;
  }

  /// Adds [data] in the range `[start, end)` to the checksum.
  void add(Uint8List data, [int start = 0, int? end]) {
    final stop = end ?? data.length;
    RangeError.checkValidRange(start, stop, data.length);
    var crc = _crc;
    for (var i = start; i < stop; i++) {
      crc = (_table[(crc ^ data[i]) & 0xFF] ^ (crc >>> 8)) & 0xFFFFFFFF;
    }
    _crc = crc;
  }

  /// Computes the CRC-32 of [data].
  static int compute(List<int> data) {
    final crc = Crc32();
    if (data is Uint8List) {
      crc.add(data);
    } else {
      for (final byte in data) {
        crc._addByte(byte);
      }
    }
    return crc.value;
  }

  void _addByte(int byte) {
    _crc = (_table[(_crc ^ byte) & 0xFF] ^ (_crc >>> 8)) & 0xFFFFFFFF;
  }

  static Uint32List _buildTable() {
    final table = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var value = i;
      for (var bit = 0; bit < 8; bit++) {
        value = (value & 1) != 0 ? (0xEDB88320 ^ (value >>> 1)) : (value >>> 1);
      }
      table[i] = value & 0xFFFFFFFF;
    }
    return table;
  }
}
