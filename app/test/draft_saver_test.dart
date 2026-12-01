import 'dart:async';

import 'package:app/core/draft_saver.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('flush writes the latest edit after an in-flight write and coalesces intermediates', () async {
    var value = 'one';
    final gate = Completer<void>();
    final writes = <String>[];
    var concurrent = 0;
    var peak = 0;
    final saver = DraftSaver<String>(
      snapshot: () => value,
      previouslySaved: false,
      delay: const Duration(days: 1),
      write: (snapshot) async {
        concurrent++;
        if (concurrent > peak) peak = concurrent;
        writes.add(snapshot);
        if (writes.length == 1) await gate.future;
        concurrent--;
      },
    );
    addTearDown(saver.dispose);
    saver.changed();
    final flush = saver.flush();
    expect(identical(flush, saver.flush()), isTrue);
    value = 'two';
    saver.changed();
    value = 'three';
    saver.changed();
    gate.complete();
    await flush;
    expect(writes, ['one', 'three']);
    expect(peak, 1);
    expect(saver.phase, DraftSavePhase.saved);
    expect(saver.dirty, isFalse);
    expect(saver.hasPersisted, isTrue);
  });
  test(
    'closing retries a failed in-flight autosave once with the newest draft',
    () async {
      var value = 'old';
      final gate = Completer<void>();
      final started = Completer<void>();
      final writes = <String>[];
      var fail = true;
      final saver = DraftSaver<String>(
        snapshot: () => value,
        previouslySaved: false,
        delay: Duration.zero,
        write: (snapshot) async {
          writes.add(snapshot);
          if (writes.length == 1) {
            started.complete();
            await gate.future;
          }
          if (fail) throw VaultException('disk unavailable');
        },
      );
      addTearDown(saver.dispose);
      saver.changed();
      await started.future;
      value = 'new';
      saver.changed();
      final closing = saver.flush();
      final rejected = expectLater(closing, throwsA(isA<VaultException>()));
      gate.complete();
      await rejected;
      expect(writes, ['old', 'new']);
      expect(saver.dirty, isTrue);
      expect(saver.phase, DraftSavePhase.failed);
      fail = false;
      await saver.flush();
      expect(writes, ['old', 'new', 'new']);
      expect(saver.phase, DraftSavePhase.saved);
    },
  );
  test(
    'snapshot validation failure preserves dirty content for correction',
    () async {
      var invalid = true;
      final writes = <String>[];
      final saver = DraftSaver<String>(
        snapshot: () {
          if (invalid) throw VaultException('invalid draft');
          return 'corrected';
        },
        write: (value) async => writes.add(value),
        previouslySaved: true,
        dirty: true,
        delay: const Duration(days: 1),
      );
      addTearDown(saver.dispose);
      await expectLater(saver.flush(), throwsA(isA<VaultException>()));
      expect(saver.dirty, isTrue);
      expect(writes, isEmpty);
      invalid = false;
      saver.changed();
      await saver.flush();
      expect(writes, ['corrected']);
    },
  );
  test('disposal never snapshots or writes a later revision', () async {
    var value = 'one';
    var snapshots = 0;
    final gate = Completer<void>();
    final writes = <String>[];
    var notifications = 0;
    final saver = DraftSaver<String>(
      snapshot: () {
        snapshots++;
        return value;
      },
      write: (snapshot) async {
        writes.add(snapshot);
        await gate.future;
      },
      previouslySaved: false,
      dirty: true,
      delay: const Duration(days: 1),
      onChanged: () => notifications++,
    );
    final closing = saver.flush();
    final rejected = expectLater(closing, throwsA(isA<VaultException>()));
    value = 'two';
    saver.changed();
    saver.dispose();
    final before = notifications;
    gate.complete();
    await rejected;
    expect(writes, ['one']);
    expect(snapshots, 1);
    expect(notifications, before);
    expect(() => saver.changed(), throwsA(isA<VaultException>()));
  });
  test(
    'debounced edits write one latest snapshot without an explicit flush',
    () async {
      var value = 'a';
      final saved = Completer<void>();
      final writes = <String>[];
      final saver = DraftSaver<String>(
        snapshot: () => value,
        previouslySaved: false,
        delay: Duration.zero,
        write: (snapshot) async => writes.add(snapshot),
        onSaved: (_) => saved.complete(),
      );
      addTearDown(saver.dispose);
      saver.changed();
      value = 'b';
      saver.changed();
      value = 'c';
      saver.changed();
      await saved.future;
      await saver.flush();
      expect(writes, ['c']);
      expect(saver.phase, DraftSavePhase.saved);
    },
  );
  test(
    'an empty new draft can be skipped but clearing a saved one is written',
    () async {
      var value = '';
      final writes = <String>[];
      late DraftSaver<String> saver;
      saver = DraftSaver<String>(
        snapshot: () => !saver.hasPersisted && value.isEmpty ? null : value,
        write: (snapshot) async => writes.add(snapshot),
        previouslySaved: false,
        dirty: true,
        delay: const Duration(days: 1),
      );
      addTearDown(saver.dispose);
      await saver.flush();
      expect(writes, isEmpty);
      expect(saver.hasPersisted, isFalse);
      value = 'written';
      saver.changed();
      await saver.flush();
      value = '';
      saver.changed();
      await saver.flush();
      expect(writes, ['written', '']);
      expect(saver.hasPersisted, isTrue);
    },
  );
}
