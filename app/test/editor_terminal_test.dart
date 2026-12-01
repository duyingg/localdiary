import 'dart:async';

import 'package:app/core/draft_saver.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('terminal commit drains only the accepted write and coalesces concurrent flushes', () async {
    final gate = Completer<void>();
    final calls = <String>[];
    var value = 'accepted';
    final saver = DraftSaver<String>(
      previouslySaved: true,
      dirty: true,
      snapshot: () => value,
      write: (v) async {
        calls.add(v);
        await gate.future;
      },
    );
    addTearDown(saver.dispose);
    final earlierFlush = saver.flush();
    value = 'discarded';
    saver.changed();
    final terminal = saver.discardAfter(() async => calls.add('delete'));
    expect(identical(terminal, saver.flush()), isTrue);
    expect(
      identical(
        terminal,
        saver.discardAfter(() async => calls.add('duplicate')),
      ),
      isTrue,
    );
    expect(() => saver.changed(), throwsA(isA<VaultException>()));
    gate.complete();
    await Future.wait([earlierFlush, terminal]);
    await saver.flush();
    expect(calls, ['accepted', 'delete']);
    expect(saver.dirty, isFalse);
  });
  test(
    'failed terminal command retains pending input for explicit retry',
    () async {
      final writes = <String>[];
      final saver = DraftSaver<String>(
        previouslySaved: true,
        dirty: true,
        snapshot: () => 'pending',
        write: (v) async => writes.add(v),
      );
      addTearDown(saver.dispose);
      await expectLater(
        saver.discardAfter(() async => throw StateError('delete denied')),
        throwsStateError,
      );
      expect(writes, isEmpty);
      expect(saver.dirty, isTrue);
      await saver.flush();
      expect(writes, ['pending']);
    },
  );
  test(
    'failed in-flight save is not retried over a successful deletion',
    () async {
      final gate = Completer<void>();
      var attempts = 0, deletes = 0;
      final saver = DraftSaver<String>(
        previouslySaved: true,
        dirty: true,
        snapshot: () => 'unsaved',
        write: (_) async {
          attempts++;
          await gate.future;
          throw StateError('save failed');
        },
      );
      addTearDown(saver.dispose);
      final flushing = saver.flush();
      final deleting = saver.discardAfter(() async => deletes++);
      gate.complete();
      await Future.wait([flushing, deleting]);
      expect(attempts, 1);
      expect(deletes, 1);
    },
  );
  test(
    'disposal before the terminal command starts prevents that command',
    () async {
      final gate = Completer<void>();
      var deletes = 0;
      final saver = DraftSaver<String>(
        previouslySaved: true,
        dirty: true,
        snapshot: () => 'one',
        write: (_) => gate.future,
      );
      final saving = saver.flush();
      final deleting = saver.discardAfter(() async => deletes++);
      final results = Future.wait([
        expectLater(saving, throwsA(isA<VaultException>())),
        expectLater(deleting, throwsA(isA<VaultException>())),
      ]);
      saver.dispose();
      gate.complete();
      await results;
      expect(deletes, 0);
    },
  );
  test('disposal after the terminal commit starts does not reverse its acknowledgement', () async {
    final entered = Completer<void>(), gate = Completer<void>();
    final saver = DraftSaver<String>(
      previouslySaved: true,
      dirty: true,
      snapshot: () => 'pending',
      write: (_) async {},
    );
    final deleting = saver.discardAfter(() async {
      entered.complete();
      await gate.future;
    });
    await entered.future;
    saver.dispose();
    gate.complete();
    await deleting;
    expect(saver.dirty, isFalse);
  });
}
