import 'dart:io';
import 'dart:typed_data';

import 'package:anio/anio.dart';

void _run(String name, void Function() body, {int iterations = 1000}) {
  // Warm up.
  for (var i = 0; i < 10; i++) {
    body();
  }
  final stopwatch = Stopwatch()..start();
  for (var i = 0; i < iterations; i++) {
    body();
  }
  stopwatch.stop();
  final perIteration = stopwatch.elapsedMicroseconds / iterations;
  stdout.writeln(
    '${name.padRight(28)} ${perIteration.toStringAsFixed(2)} µs/iter',
  );
}

void main() {
  final payload = Uint8List.fromList(
    List<int>.generate(64 * 1024, (i) => i & 0xFF),
  );
  final text = 'anio ' * 2000;

  _run('buffer write/read bytes', () {
    final buffer = Buffer()..writeBytes(payload);
    buffer.readByteArray();
  }, iterations: 200);

  _run('buffer write/read string', () {
    final buffer = Buffer()..writeString(text);
    buffer.readString();
  }, iterations: 200);

  _run('buffer segment transfer', () {
    final source = Buffer()..writeBytes(payload);
    final sink = Buffer();
    sink.write(source, source.length);
    sink.readByteArray();
  }, iterations: 200);

  _run('buffer copy', () {
    final buffer = Buffer()..writeBytes(payload);
    buffer.copy().readByteArray();
  }, iterations: 200);

  _run('byte string encode/decode', () {
    final bytes = ByteString.encodeUtf8(text);
    bytes.utf8();
  }, iterations: 200);

  _run('byte string base64', () {
    final bytes = ByteString.encodeUtf8(text);
    ByteString.decodeBase64(bytes.base64());
  }, iterations: 100);

  _run('buffer sha256', () {
    final buffer = Buffer()..writeBytes(payload);
    buffer.sha256();
  }, iterations: 100);
}
