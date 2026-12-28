@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anfs/anfs.dart';
import 'package:clock/clock.dart';
import 'package:disk_cache_manager/disk_cache_manager.dart';
import 'package:test/test.dart';

import 'src/fake_fetcher.dart';

const String _url = 'https://example.com/real';
const int _second = 1000;

String _httpDate(int millis) {
  final d = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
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
  return '${weekdays[d.weekday - 1]}, ${two(d.day)} ${months[d.month - 1]} '
      '${d.year} ${two(d.hour)}:${two(d.minute)}:${two(d.second)} GMT';
}

Future<List<int>> _readAll(Stream<List<int>> stream) async {
  final out = <int>[];
  await for (final chunk in stream) {
    out.addAll(chunk);
  }
  return out;
}

void main() {
  late Directory tempDir;
  late String cachePath;
  late int now;

  DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now, isUtc: true);

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('disk_cache_manager_test_');
    cachePath = '${tempDir.path}${Platform.pathSeparator}cache';
    now = DateTime.utc(2026, 1, 15, 12).millisecondsSinceEpoch;
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  void testClock(String description, Future<void> Function() body) {
    test(description, () => withClock(Clock(clock), body));
  }

  Future<DiskCacheManager> open(FakeFetcher fetcher) => DiskCacheManager.open(
    FileSystem.system(),
    directory: cachePath,
    maxSize: 4 << 20,
    fetcher: fetcher,
  );

  testClock('persists cached entries across manager reopens', () async {
    final fetcher = FakeFetcher.simple(
      body: 'persisted',
      headers: {
        'Cache-Control': ['max-age=3600'],
        'Date': [_httpDate(now)],
      },
    );
    final first = await open(fetcher);
    await first.cache(_url);
    expect(first.entryCount, 1);
    await first.close();

    final offline = FakeFetcher((url, options, index) async {
      throw StateError('should not fetch when cache hits');
    });
    final second = await open(offline);
    expect(
      await second.get<String>(_url, transformer: const TextTransformer()),
      'persisted',
    );
    expect(offline.callCount, 0);
    expect(second.hitCount, 1);
    expect(await second.urls(), [_url]);
    await second.close();
  });

  testClock(
    'persists conditional 304 metadata updates across reopens',
    () async {
      final firstFetcher = FakeFetcher(
        (url, options, index) async => fakeResponse(
          url,
          headers: {
            'Cache-Control': ['max-age=0'],
            'Date': [_httpDate(now)],
            'ETag': ['"v1"'],
          },
          bytes: 'v1'.codeUnits,
        ),
      );
      final first = await open(firstFetcher);
      await first.cache(_url);
      await first.close();

      now += 10 * _second;
      final requests = <Options>[];
      final secondFetcher = FakeFetcher((url, options, index) async {
        requests.add(options);
        return fakeResponse(
          url,
          code: 304,
          headers: {
            'Cache-Control': ['max-age=3600'],
            'Date': [_httpDate(now)],
            'ETag': ['"v1"'],
          },
        );
      });
      final second = await open(secondFetcher);
      final text = await second.get<String>(
        _url,
        transformer: const TextTransformer(),
      );
      expect(text, 'v1');
      expect(requests.single.headers['If-None-Match'], ['"v1"']);
      expect(second.writeCount, 1);
      await second.close();

      final thirdFetcher = FakeFetcher((url, options, index) async {
        throw StateError('should hit updated cache metadata');
      });
      final third = await open(thirdFetcher);
      expect(
        await third.get<String>(_url, transformer: const TextTransformer()),
        'v1',
      );
      expect(thirdFetcher.callCount, 0);
      expect(third.hitCount, 1);
      await third.close();
    },
  );

  testClock('streams large bodies to disk and reads them back', () async {
    final bytes = Uint8List(300000);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = i & 0xff;
    }
    final chunks = <List<int>>[];
    for (var offset = 0; offset < bytes.length; offset += 10000) {
      final end = (offset + 10000 < bytes.length)
          ? offset + 10000
          : bytes.length;
      chunks.add(bytes.sublist(offset, end));
    }
    final fetcher = FakeFetcher(
      (url, options, index) async => fakeResponse(
        url,
        headers: {
          'Cache-Control': ['max-age=3600'],
          'Date': [_httpDate(now)],
        },
        chunks: chunks,
        length: bytes.length,
      ),
    );
    final manager = await open(fetcher);
    final first = await manager.fetch(_url);
    expect(await _readAll(first.body), bytes);
    await first.close();
    expect(await manager.exists(_url), isTrue);
    final hit = await manager.fetch(_url);
    expect(hit.fromCache, isTrue);
    expect(hit.length, bytes.length);
    expect(await _readAll(hit.body), bytes);
    await hit.close();
    await manager.close();
  });

  testClock(
    'delete removes the cache directory including unknown files',
    () async {
      final fetcher = FakeFetcher.simple(
        body: 'x',
        headers: {
          'Cache-Control': ['max-age=3600'],
          'Date': [_httpDate(now)],
        },
      );
      final manager = await open(fetcher);
      await manager.cache(_url);
      File(
        '$cachePath${Platform.pathSeparator}notes.txt',
      ).writeAsStringSync('keep');
      await manager.delete();
      expect(manager.isClosed, isTrue);
      expect(Directory(cachePath).existsSync(), isFalse);
    },
  );

  testClock('urls returns persisted URLs', () async {
    final fetcher = FakeFetcher((url, options, index) async {
      return fakeResponse(
        url,
        headers: {
          'Cache-Control': ['max-age=3600'],
          'Date': [_httpDate(now)],
        },
        bytes: utf8.encode(url),
      );
    });
    final manager = await open(fetcher);
    await manager.cache('https://example.com/a');
    await manager.cache('https://example.com/b');
    expect((await manager.urls())..sort(), [
      'https://example.com/a',
      'https://example.com/b',
    ]);
    await manager.close();
  });
}
