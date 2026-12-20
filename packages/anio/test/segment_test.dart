import 'dart:typed_data';

import 'package:anio/src/buffer/segment.dart';
import 'package:anio/src/buffer/segment_pool.dart';
import 'package:test/test.dart';

void main() {
  setUp(SegmentPool.resetForTesting);
  tearDown(SegmentPool.resetForTesting);

  group('SegmentPool', () {
    test('recycles and reuses segments', () {
      final segment = SegmentPool.take();
      expect(SegmentPool.byteCount, 0);
      segment.data[0] = 42;
      segment.pos = 1;
      segment.limit = 1;
      SegmentPool.recycle(segment);
      expect(SegmentPool.byteCount, Segment.size);
      final reused = SegmentPool.take();
      expect(SegmentPool.byteCount, 0);
      expect(reused.pos, 0);
      expect(reused.limit, 0);
      expect(identical(reused, segment), isTrue);
    });

    test('respects maximum pool size', () {
      for (var i = 0; i < 8; i++) {
        SegmentPool.recycle(Segment());
      }
      expect(SegmentPool.byteCount, SegmentPool.maxSize);
      SegmentPool.recycle(Segment());
      expect(SegmentPool.byteCount, SegmentPool.maxSize);
      for (var i = 0; i < 8; i++) {
        SegmentPool.take();
      }
      expect(SegmentPool.byteCount, 0);
    });

    test('does not recycle linked or shared segments', () {
      final first = SegmentPool.take();
      final second = SegmentPool.take();
      first.next = second;
      expect(() => SegmentPool.recycle(first), throwsStateError);
      first.next = null;
      final shared = first.sharedCopy();
      SegmentPool.recycle(first);
      expect(SegmentPool.byteCount, 0);
      final fresh = SegmentPool.take();
      SegmentPool.recycle(fresh);
      expect(SegmentPool.byteCount, Segment.size);
      SegmentPool.resetForTesting();
      SegmentPool.recycle(shared);
      expect(SegmentPool.byteCount, 0);
    });
  });

  group('Segment', () {
    test('split large prefix shares data', () {
      final segment = SegmentPool.take()
        ..prev = null
        ..next = null;
      segment.prev = segment;
      segment.next = segment;
      segment.data.setRange(
        0,
        2000,
        Uint8List.fromList(List.generate(2000, (i) => i % 256)),
      );
      segment.limit = 2000;
      final head = segment.split(1024);
      expect(identical(head, segment), isFalse);
      expect(head.limit - head.pos, 1024);
      expect(segment.available, 976);
      expect(head.shared, isTrue);
      expect(segment.shared, isTrue);
      expect(identical(head.data, segment.data), isTrue);
    });

    test('split small prefix copies into pooled segment', () {
      final segment = SegmentPool.take()
        ..prev = null
        ..next = null;
      segment.prev = segment;
      segment.next = segment;
      final data = Uint8List.fromList(List.generate(100, (i) => i));
      segment.data.setRange(0, 100, data);
      segment.limit = 100;
      final head = segment.split(10);
      expect(head.limit - head.pos, 10);
      expect(head.data.sublist(0, 10), data.sublist(0, 10));
      expect(segment.available, 90);
      expect(head.data.sublist(0, 10), isNot(same(data)));
    });

    test('compact merges tail into predecessor', () {
      final first = SegmentPool.take();
      final second = SegmentPool.take();
      first.data[0] = 1;
      first.limit = 1;
      second.data[0] = 2;
      second.limit = 1;
      first.prev = first;
      first.next = first;
      first.push(second);
      second.compact();
      expect(first.limit, 2);
      expect(first.data.sublist(0, 2), [1, 2]);
      expect(first.next, same(first));
      expect(first.prev, same(first));
      expect(second.next, isNull);
      expect(second.prev, isNull);
    });

    test('writeTo requires owner and handles compaction', () {
      final first = SegmentPool.take();
      final second = SegmentPool.take();
      first.data[0] = 1;
      first.limit = 1;
      second.data[0] = 2;
      second.limit = 1;
      first.writeTo(second, 1);
      expect(first.pos, 1);
      expect(second.limit, 2);
      expect(second.data.sublist(0, 2), [2, 1]);

      final shared = first.sharedCopy();
      expect(() => second.writeTo(shared, 0), throwsStateError);
      expect(() => first.writeTo(shared, 0), throwsStateError);
    });
  });
}
