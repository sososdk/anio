import 'package:anfs/anfs.dart';
import 'package:anio/anio.dart' hide Options;
import 'package:clock/clock.dart';
import 'package:fs_shim/fs_memory.dart' as fs_memory;
import 'package:fs_shim/fs_shim.dart' as fs_shim;
import 'package:test/test.dart';

import 'src/fake_fetcher.dart';
import 'src/js_location_stub.dart'
    if (dart.library.js_interop) 'src/js_location_stub_web.dart';
import 'src/test_helpers.dart';

const String _url = 'https://example.com/fault';

Future<List<int>> _readBytes(Stream<List<int>> stream) async {
  final out = <int>[];
  await for (final chunk in stream) {
    out.addAll(chunk);
  }
  return out;
}

String _httpDate(int millis) {
  final d = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  String two(int v) => v.toString().padLeft(2, '0');
  return 'Thu, ${two(d.day)} ${months[d.month - 1]} ${d.year} '
      '${two(d.hour)}:${two(d.minute)}:${two(d.second)} GMT';
}

final class _FailingSink implements AsyncSink {
  _FailingSink(this._inner, this._error);

  final AsyncSink _inner;
  final Object _error;

  @override
  Future<void> write(Buffer source, int byteCount) async {
    throw _error;
  }

  @override
  Future<void> flush() => _inner.flush();

  @override
  Future<void> close() => _inner.close();
}

final class _FaultFs extends ForwardingFileSystem {
  _FaultFs(super.delegate);

  TestFsException? Function(Path path)? sinkFault;
  TestFsException? Function(Path path)? sourceFault;

  @override
  Future<AsyncSink> sink(Path file, {bool mustCreate = false}) async {
    final inner = await super.sink(file, mustCreate: mustCreate);
    final error = sinkFault?.call(file);
    if (error != null) return _FailingSink(inner, error);
    return inner;
  }

  @override
  Future<AsyncSource> source(Path file) async {
    final error = sourceFault?.call(file);
    if (error != null) throw error;
    return super.source(file);
  }
}

void main() {
  ensureLocationStub();

  late fs_shim.FileSystem delegate;
  late FileSystem base;
  late _FaultFs fault;
  late int now;

  DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now, isUtc: true);

  setUp(() {
    delegate = fs_memory.newFileSystemMemory();
    base = FileSystem.of(delegate);
    fault = _FaultFs(base);
    now = DateTime.utc(2026, 1, 15, 12).millisecondsSinceEpoch;
  });

  void testClock(String description, Future<void> Function() body) {
    test(description, () => withClock(Clock(clock), body));
  }

  FakeFetcher fetcherWithBody(List<int> bytes) {
    return FakeFetcher((url, options, index) async {
      return fakeResponse(
        url,
        headers: {
          'Cache-Control': ['max-age=3600'],
          'Date': [_httpDate(now)],
        },
        bytes: bytes,
      );
    });
  }

  testClock('metadata write failure falls back to a plain response', () async {
    final fetcher = fetcherWithBody([1, 2]);
    final manager = await openManager(fault, fetcher: fetcher);
    addTearDown(() async {
      if (!manager.isClosed) await manager.close();
    });
    fault.sinkFault = (path) => path.name.endsWith('.0.tmp')
        ? TestFsException('metadata write failed')
        : null;
    final response = await manager.fetch(_url);
    expect(response.fromCache, isFalse);
    expect(await _readBytes(response.body), [1, 2]);
    await response.close();
    expect(manager.writeAbortCount, 1);
    expect(manager.writeCount, 0);
    expect(await manager.exists(_url), isFalse);

    fault.sinkFault = null;
    final retry = await manager.fetch(_url);
    expect(await _readBytes(retry.body), [1, 2]);
    await retry.close();
    expect(manager.writeCount, 1);
    expect(await manager.exists(_url), isTrue);
  });

  testClock(
    'body sink write failure still delivers bytes and aborts the write',
    () async {
      final fetcher = fetcherWithBody([1, 2, 3]);
      final manager = await openManager(fault, fetcher: fetcher);
      addTearDown(() async {
        if (!manager.isClosed) await manager.close();
      });
      fault.sinkFault = (path) => path.name.endsWith('.1.tmp')
          ? TestFsException('body write failed')
          : null;
      final response = await manager.fetch(_url);
      expect(await _readBytes(response.body), [1, 2, 3]);
      await response.close();
      expect(manager.writeAbortCount, 1);
      expect(manager.writeCount, 0);
      expect(await manager.exists(_url), isFalse);
      expect(manager.isClosed, isFalse);
    },
  );

  testClock('cache read failure falls back to the network', () async {
    final fetcher = fetcherWithBody([1, 2]);
    final manager = await openManager(fault, fetcher: fetcher);
    addTearDown(() async {
      if (!manager.isClosed) await manager.close();
    });
    await manager.cache(_url);
    expect(await manager.exists(_url), isTrue);
    fault.sourceFault = (path) => path.name.endsWith('.0')
        ? TestFsException('metadata source failed')
        : null;
    final response = await manager.fetch(_url);
    expect(response.fromCache, isFalse);
    expect(await _readBytes(response.body), [1, 2]);
    await response.close();
    expect(fetcher.callCount, 2);
    expect(manager.writeCount, 2);
  });
}
