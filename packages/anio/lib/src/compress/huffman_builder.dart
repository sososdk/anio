/// Length-limited Huffman code-length generation for DEFLATE encoders.
library;

/// Builds Huffman code lengths for [frequencies] with a maximum code length of
/// [maxBits].
///
/// Symbols with zero frequency receive length 0. When [forceAtLeastTwo] is
/// true, at least two symbols are given positive frequency so the resulting
/// tree is complete and accepted by strict DEFLATE decoders. If only one
/// symbol can be activated (for example an alphabet of size 1, or
/// `forceAtLeastTwo: false` with a single active symbol), that symbol receives
/// length 1 and the tree is incomplete; an empty alphabet returns all zeros.
List<int> buildLengthLimitedLengths(
  List<int> frequencies, {
  required int maxBits,
  bool forceAtLeastTwo = true,
}) {
  if (maxBits < 1) {
    throw ArgumentError.value(maxBits, 'maxBits', 'must be positive');
  }
  final count = frequencies.length;
  final lengths = List<int>.filled(count, 0);
  if (count == 0) return lengths;
  final freq = List<int>.from(frequencies);
  for (var index = 0; index < count; index++) {
    if (freq[index] < 0) {
      throw ArgumentError.value(
        freq[index],
        'frequencies',
        'must not contain negative values',
      );
    }
  }
  var active = <int>[
    for (var index = 0; index < count; index++)
      if (freq[index] > 0) index,
  ];
  if (forceAtLeastTwo) {
    while (active.length < 2) {
      var added = false;
      for (var index = 0; index < count; index++) {
        if (freq[index] == 0) {
          freq[index] = 1;
          active.add(index);
          added = true;
          break;
        }
      }
      if (!added) break;
    }
  }
  if (active.isEmpty) return lengths;
  if (active.length == 1) {
    lengths[active.single] = 1;
    return lengths;
  }
  active.sort((a, b) {
    final weight = freq[a].compareTo(freq[b]);
    return weight != 0 ? weight : a.compareTo(b);
  });
  final leafItems = <_PackageItem>[
    for (final symbol in active)
      _PackageItem(weight: freq[symbol], symbol: symbol, order: symbol),
  ];
  var current = leafItems;
  var order = count;
  for (var level = 1; level < maxBits; level++) {
    final packages = <_PackageItem>[];
    for (var index = 0; index + 1 < current.length; index += 2) {
      packages.add(
        _PackageItem(
          weight: current[index].weight + current[index + 1].weight,
          left: current[index],
          right: current[index + 1],
          order: order++,
        ),
      );
    }
    packages.sort(_compareItems);
    final merged = <_PackageItem>[];
    var leafIndex = 0;
    var packageIndex = 0;
    while (leafIndex < leafItems.length && packageIndex < packages.length) {
      if (_compareItems(leafItems[leafIndex], packages[packageIndex]) <= 0) {
        merged.add(leafItems[leafIndex++]);
      } else {
        merged.add(packages[packageIndex++]);
      }
    }
    while (leafIndex < leafItems.length) {
      merged.add(leafItems[leafIndex++]);
    }
    while (packageIndex < packages.length) {
      merged.add(packages[packageIndex++]);
    }
    current = merged;
  }
  final needed = active.length * 2 - 2;
  if (current.length < needed) {
    throw ArgumentError(
      'Too many active symbols (${active.length}) for maxBits=$maxBits',
    );
  }
  for (var index = 0; index < needed; index++) {
    _incrementLeaves(current[index], lengths);
  }
  var kraft = 0;
  for (final symbol in active) {
    final length = lengths[symbol];
    if (length < 1 || length > maxBits) {
      throw StateError('Invalid Huffman code length $length');
    }
    kraft += 1 << (maxBits - length);
  }
  if (kraft != 1 << maxBits) {
    throw StateError('Incomplete Huffman tree');
  }
  return lengths;
}

int _compareItems(_PackageItem a, _PackageItem b) {
  final weight = a.weight.compareTo(b.weight);
  return weight != 0 ? weight : a.order.compareTo(b.order);
}

void _incrementLeaves(_PackageItem item, List<int> lengths) {
  final symbol = item.symbol;
  if (symbol != null) {
    lengths[symbol]++;
    return;
  }
  _incrementLeaves(item.left!, lengths);
  _incrementLeaves(item.right!, lengths);
}

final class _PackageItem {
  _PackageItem({
    required this.weight,
    required this.order,
    this.symbol,
    this.left,
    this.right,
  });

  final int weight;
  final int order;
  final int? symbol;
  final _PackageItem? left;
  final _PackageItem? right;
}
