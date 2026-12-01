import 'dart:typed_data';

import 'package:app/core/unreadable_records.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'worker snapshots own their digests and cannot mutate the live cache',
    () async {
      final cache = UnreadableRecords(4);
      cache.remember(await cache.probe(1, [1, 2, 3]));
      final input = cache.snapshot();
      final worker = UnreadableRecords(4, fingerprints: input);
      input[1]!.fillRange(0, 32, 0);
      input.clear();
      expect((await worker.probe(1, [1, 2, 3])).matches, isTrue);
      expect((await cache.probe(1, [1, 2, 3])).matches, isTrue);
      worker.remember(await worker.probe(2, [4, 5]));
      expect(cache.length, 1);
      final output = worker.snapshot();
      cache.replace(output);
      output[2]!.fillRange(0, 32, 0);
      output.clear();
      expect((await cache.probe(2, [4, 5])).matches, isTrue);
      worker.dispose();
      expect(cache.length, 2);
    },
  );

  test(
    'invalid snapshots are rejected before replacing a valid cache',
    () async {
      final cache = UnreadableRecords(4);
      cache.remember(await cache.probe(0, [7]));
      for (final invalid in [
        {-1: Uint8List(32)},
        {4: Uint8List(32)},
        {1: Uint8List(31)},
        {1: Uint8List(33)},
      ]) {
        expect(() => cache.replace(invalid), throwsArgumentError);
        expect((await cache.probe(0, [7])).matches, isTrue);
        expect(
          () => UnreadableRecords(4, fingerprints: invalid),
          throwsArgumentError,
        );
      }
    },
  );

  test('a returned snapshot cannot reopen a disposed login cache', () async {
    final cache = UnreadableRecords(4);
    cache.remember(await cache.probe(0, [7]));
    final snapshot = cache.snapshot();
    cache.dispose();
    expect(() => cache.replace(snapshot), throwsStateError);
    expect(cache.snapshot, throwsStateError);
    expect(cache.length, 0);
  });
}
