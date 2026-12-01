import 'dart:typed_data';

import 'package:app/core/unreadable_records.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'negative result requires the same slot and every ciphertext byte',
    () async {
      final cache = UnreadableRecords(4);
      final bytes = Uint8List(8192);
      final first = await cache.probe(0, bytes);
      expect(first.matches, isFalse);
      cache.remember(first);
      expect((await cache.probe(0, bytes)).matches, isTrue);
      expect((await cache.probe(1, bytes)).matches, isFalse);
      for (final position in [0, 735, 736, 8191]) {
        final changed = Uint8List.fromList(bytes)..[position] = 1;
        expect((await cache.probe(0, changed)).matches, isFalse);
      }
      cache.forget(0);
      expect((await cache.probe(0, bytes)).matches, isFalse);
    },
  );

  test(
    'cache ownership, capacity and disposal prevent cross-login reuse',
    () async {
      final first = UnreadableRecords(2), second = UnreadableRecords(2);
      final probe = await first.probe(0, [1]);
      first.remember(probe);
      expect(() => second.remember(probe), throwsArgumentError);
      expect((await second.probe(0, [1])).matches, isFalse);
      await expectLater(first.probe(2, [1]), throwsRangeError);
      await expectLater(first.probe(-1, [1]), throwsRangeError);
      for (var i = 0; i < 20; i++) {
        first.remember(await first.probe(i % 2, [i]));
      }
      expect(first.length, 2);
      first.dispose();
      first.remember(probe);
      expect(first.length, 0);
      await expectLater(first.probe(0, [1]), throwsStateError);
    },
  );
}
