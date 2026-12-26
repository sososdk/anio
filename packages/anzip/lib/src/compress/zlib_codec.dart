import 'dart:io';
import 'dart:typed_data';

import 'package:anio/compression.dart'
    show CompressionCodec, DeflateEngine, InflateEngine;

/// Compression codec backed by `dart:io`'s [RawZLibFilter].
///
/// This codec is only available on platforms with `dart:io`; the web build
/// uses the pure Dart codec instead.
final class ZlibCompressionCodec implements CompressionCodec {
  /// Creates a VM codec backed by the platform zlib implementation.
  const ZlibCompressionCodec();

  @override
  InflateEngine createInflater() => _ZlibInflateEngine();

  @override
  DeflateEngine createDeflater(int level) {
    if (level < 0 || level > 9) {
      throw RangeError.range(level, 0, 9, 'level');
    }
    return _ZlibDeflateEngine(level);
  }
}

Uint8List _asBytes(List<int> data) {
  if (data is Uint8List) return data;
  return Uint8List.fromList(data);
}

final class _ZlibInflateEngine implements InflateEngine {
  final RawZLibFilter _filter = RawZLibFilter.inflateFilter(raw: true);
  final List<Uint8List> _inputs = <Uint8List>[];
  int _inputIndex = 0;
  bool _hasProcessedInput = false;
  bool _finishedInput = false;
  bool _endStarted = false;
  bool _finished = false;
  bool _closed = false;

  @override
  void addInput(Uint8List data, int start, int end) {
    if (_closed) throw StateError('inflater is closed');
    if (_finishedInput) throw StateError('input already finished');
    if (_finished) return;
    RangeError.checkValidRange(start, end, data.length);
    if (start == end) return;
    _inputs.add(
      start == 0 && end == data.length
          ? Uint8List.fromList(data)
          : Uint8List.fromList(data.sublist(start, end)),
    );
  }

  @override
  void finishInput() {
    if (_closed) throw StateError('inflater is closed');
    _finishedInput = true;
  }

  @override
  bool get isFinished => _finished;

  @override
  Uint8List? pump() {
    if (_closed) throw StateError('inflater is closed');
    if (_finished) return null;
    while (true) {
      if (_hasProcessedInput) {
        final output = _filter.processed(flush: false);
        if (output != null && output.isNotEmpty) return _asBytes(output);
        _hasProcessedInput = false;
      }
      if (_inputIndex < _inputs.length) {
        final chunk = _inputs[_inputIndex++];
        if (_inputIndex == _inputs.length) {
          _inputs.clear();
          _inputIndex = 0;
        }
        _filter.process(chunk, 0, chunk.length);
        _hasProcessedInput = true;
        continue;
      }
      if (_finishedInput) {
        if (!_endStarted) {
          _filter.process(const <int>[], 0, 0);
          _endStarted = true;
        }
        final output = _filter.processed(end: true);
        if (output != null && output.isNotEmpty) return _asBytes(output);
        if (output == null) {
          _finished = true;
          return null;
        }
        continue;
      }
      return null;
    }
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _finished = true;
    _inputs.clear();
    _inputIndex = 0;
    _hasProcessedInput = false;
  }
}

final class _ZlibDeflateEngine implements DeflateEngine {
  _ZlibDeflateEngine(int level)
    : _filter = RawZLibFilter.deflateFilter(raw: true, level: level);

  final RawZLibFilter _filter;
  final List<Uint8List> _inputs = <Uint8List>[];
  int _inputIndex = 0;
  bool _hasProcessedInput = false;
  bool _finishedInput = false;
  bool _endStarted = false;
  bool _finished = false;
  bool _closed = false;

  @override
  void addInput(Uint8List data, int start, int end) {
    if (_closed) throw StateError('deflater is closed');
    if (_finishedInput) throw StateError('input already finished');
    if (_finished) return;
    RangeError.checkValidRange(start, end, data.length);
    if (start == end) return;
    _inputs.add(
      start == 0 && end == data.length
          ? Uint8List.fromList(data)
          : Uint8List.fromList(data.sublist(start, end)),
    );
  }

  @override
  void finishInput() {
    if (_closed) throw StateError('deflater is closed');
    _finishedInput = true;
  }

  @override
  bool get isFinished => _finished;

  @override
  Uint8List? pump() {
    if (_closed) throw StateError('deflater is closed');
    if (_finished) return null;
    while (true) {
      if (_hasProcessedInput) {
        final output = _filter.processed(flush: false);
        if (output != null && output.isNotEmpty) return _asBytes(output);
        _hasProcessedInput = false;
      }
      if (_inputIndex < _inputs.length) {
        final chunk = _inputs[_inputIndex++];
        if (_inputIndex == _inputs.length) {
          _inputs.clear();
          _inputIndex = 0;
        }
        _filter.process(chunk, 0, chunk.length);
        _hasProcessedInput = true;
        continue;
      }
      if (_finishedInput) {
        if (!_endStarted) {
          _filter.process(const <int>[], 0, 0);
          _endStarted = true;
        }
        final output = _filter.processed(end: true);
        if (output != null && output.isNotEmpty) return _asBytes(output);
        if (output == null) {
          _finished = true;
          return null;
        }
        continue;
      }
      return null;
    }
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _finished = true;
    _inputs.clear();
    _inputIndex = 0;
    _hasProcessedInput = false;
  }
}
