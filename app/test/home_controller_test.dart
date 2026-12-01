import 'dart:async';
import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/holiday_ics.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/record_version.dart';
import 'package:app/core/space_metadata.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/ui/home_controller.dart';
import 'package:flutter_test/flutter_test.dart';

class ControlledStore extends DeniableStore {
  ControlledStore(super.file)
    : super(
        memoryPower: 12,
        spaceSlots: 4,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 8192,
      );
  Future<void> Function()? afterOpen;
  final opened = <SpaceSession>[];
  @override
  Future<SpaceSession?> open(
    String password, {
    void Function()? ensureCurrent,
  }) async {
    final result = await super.open(password, ensureCurrent: ensureCurrent);
    if (result != null) opened.add(result);
    final hook = afterOpen;
    afterOpen = null;
    await hook?.call();
    return result;
  }
}

class ControlledVault extends IndependentVault {
  ControlledVault(super.store)
    : super(recoveryPolicy: RecoveryPolicy.available);
  Future<void> Function()? afterSnapshot;
  bool failRead = false;
  bool failCheckpoint = false;
  @override
  Future<({List<DiaryEntry> visible, List<DiaryEntry> trash})>
  listEntrySnapshot() async {
    if (failRead) throw VaultException('injected read failure');
    final result = await super.listEntrySnapshot();
    final hook = afterSnapshot;
    afterSnapshot = null;
    await hook?.call();
    return result;
  }

  @override
  Future<void> checkpointDraft(RecoveryDraft draft) async {
    if (failCheckpoint) throw VaultException('injected checkpoint failure');
    await super.checkpointDraft(draft);
  }
}

void main() {
  const password = 'controller-private-password-123456789';
  late Directory directory;
  late ControlledStore store;
  late ControlledVault vault;
  late HomeController home;
  late DateTime now;
  late int closedRoutes;
  DiaryEntry record(String body, {String id = 'a'}) => DiaryEntry(
    id: id,
    type: '日记',
    title: 'private',
    body: body,
    tags: '',
    date: '2026-11-12',
    pinned: false,
  );
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('home_controller_');
    store = ControlledStore(File('${directory.path}/diary.spaces'));
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: password,
    );
    vault = ControlledVault(store);
    await vault.load();
    await vault.unlock(password);
    await vault.putEntry(record('original'));
    now = DateTime(2026, 11, 12, 12);
    closedRoutes = 0;
    home = HomeController(
      vault,
      now: () => now,
      startTimer: false,
      closeOverlays: () => closedRoutes++,
    );
    expect(await home.start(), isTrue);
  });
  tearDown(() async {
    home.dispose();
    for (final session in store.opened) {
      session.dispose();
    }
    await directory.delete(recursive: true);
  });

  test(
    'published lists are immutable and failed reads clear all visible data',
    () async {
      expect(home.view.entries.single.body, 'original');
      expect(() => home.view.entries.clear(), throwsUnsupportedError);
      vault.failRead = true;
      expect(await home.refresh(), isFalse);
      expect(home.view.phase, HomePhase.failed);
      expect(home.view.entries, isEmpty);
      expect(home.view.trash, isEmpty);
    },
  );
  test(
    'a delayed private read cannot publish into the public session',
    () async {
      final started = Completer<void>();
      final gate = Completer<void>();
      vault.afterSnapshot = () async {
        started.complete();
        await gate.future;
      };
      final read = home.refresh();
      await started.future;
      await home.lock();
      expect(vault.isFree, isTrue);
      gate.complete();
      expect(await read, isFalse);
      expect(home.view.entries, isEmpty);
      expect(home.view.phase, HomePhase.ready);
    },
  );
  test(
    'the latest refresh wins even when both reads use the same session',
    () async {
      final started = Completer<void>();
      final gate = Completer<void>();
      vault.afterSnapshot = () async {
        started.complete();
        await gate.future;
      };
      final old = home.refresh();
      await started.future;
      await vault.putEntry(record('new'));
      expect(await home.refresh(), isTrue);
      gate.complete();
      expect(await old, isFalse);
      expect(home.view.entries.single.body, 'new');
    },
  );
  test(
    'lock masks immediately, drains one editor, then revokes its writer',
    () async {
      final started = Completer<void>();
      final gate = Completer<void>();
      final intent = home.capture();
      late HomeEditorBinding binding;
      binding = home.attachEditor(
        target: vault.targetFor(record('original')),
        flush: () async {
          started.complete();
          await gate.future;
          await binding.save(record('flushed'));
        },
        snapshot: () => EditorDraft(record('flushed'), true),
      );
      final lock = home.lock();
      expect(identical(lock, home.lock()), isTrue);
      expect(home.privacyMasked, isTrue);
      expect(home.view.entries, isEmpty);
      expect(intent.isCurrent, isFalse);
      await started.future;
      gate.complete();
      await lock;
      expect(closedRoutes, 1);
      expect(vault.isFree, isTrue);
      await expectLater(
        binding.save(record('late')),
        throwsA(isA<VaultException>()),
      );
      expect(await home.login(password), isTrue);
      expect(home.view.entries.single.body, 'flushed');
    },
  );
  test(
    'snapshot exceptions cannot prevent masking and private session revocation',
    () async {
      final original = home.capture();
      home.attachEditor(
        target: vault.targetFor(record('original')),
        flush: () async => throw VaultException('save failed'),
        snapshot: () {
          expect(home.privacyMasked, isTrue);
          throw VaultException('invalid draft');
        },
      );
      await home.lock();
      expect(vault.isFree, isTrue);
      expect(original.isCurrent, isFalse);
      expect(closedRoutes, 1);
      expect(home.view.error, contains('未能取得可恢复草稿'));
    },
  );

  test(
    'an earlier snapshot remains recoverable when the latest snapshot fails',
    () async {
      var reads = 0;
      home.attachEditor(
        target: EditTarget.fresh('draft'),
        flush: () async => throw VaultException('save failed'),
        snapshot: () {
          if (++reads > 1) throw VaultException('latest snapshot failed');
          return EditorDraft(record('earlier', id: 'draft'), false);
        },
      );
      await home.lock();
      expect(vault.isFree, isTrue);
      expect(home.view.error, contains('可能不包含最后改动'));
      await home.login(password);
      expect((await home.recoveryDraft())!.draft.entry.body, 'earlier');
    },
  );

  test('failed lock checkpoints the original space and recovers only after its login', () async {
    home.attachEditor(
      target: EditTarget.fresh('new'),
      flush: () async {
        throw VaultException('save failed');
      },
      snapshot: () => EditorDraft(record('draft', id: 'new'), false),
    );
    await home.lock();
    expect(vault.isFree, isTrue);
    expect(home.view.error, contains('草稿已加密暂存'));
    expect(await home.recoveryDraft(), isNull);
    expect(await home.login(password), isTrue);
    final draft = (await home.recoveryDraft())!;
    expect(draft.durable, isTrue);
    expect(draft.draft.entry.body, 'draft');
  });
  test(
    'memory draft survives unrelated edits when durable checkpoint fails',
    () async {
      vault.failCheckpoint = true;
      home.attachEditor(
        target: EditTarget.fresh('draft'),
        flush: () async {
          throw VaultException('save failed');
        },
        snapshot: () => EditorDraft(record('memory', id: 'draft'), false),
      );
      await home.lock();
      expect(home.view.error, contains('仅保留在本次运行'));
      await home.login(password);
      final unrelated = home.attachEditor(
        target: EditTarget.fresh('other'),
        flush: () async {},
        snapshot: () => null,
      );
      await unrelated.save(record('unrelated', id: 'other'));
      unrelated.release();
      final draft = (await home.recoveryDraft())!;
      expect(draft.draft.entry.body, 'memory');
      expect(draft.durable, isFalse);
      final recovery = home.attachEditor(
        target: draft.target,
        flush: () async {},
        snapshot: () => null,
        checkpointId: draft.checkpointId,
      );
      await recovery.save(draft.draft.entry);
      recovery.release();
      expect(await home.recoveryDraft(), isNull);
    },
  );
  test(
    'disposal while draining an editor cannot reopen a space or close routes',
    () async {
      final gate = Completer<void>();
      home.attachEditor(
        target: vault.targetFor(record('original')),
        flush: () => gate.future,
        snapshot: () => EditorDraft(record('draft'), true),
      );
      final lock = home.lock();
      home.dispose();
      gate.complete();
      await lock;
      expect(vault.unlocked, isFalse);
      expect(closedRoutes, 0);
    },
  );
  test(
    'a late login result is disposed after its controller is disposed',
    () async {
      await home.lock();
      final started = Completer<void>();
      final gate = Completer<void>();
      store.afterOpen = () async {
        started.complete();
        await gate.future;
      };
      final login = home.login(password);
      await started.future;
      final opened = store.opened.last;
      home.dispose();
      gate.complete();
      expect(await login, isFalse);
      expect(vault.unlocked, isFalse);
      expect(() => opened.name, throwsA(isA<VaultException>()));
    },
  );
  test(
    'nested pickers defer idle lock without resetting the idle deadline',
    () async {
      await vault.setIdleMinutes(1);
      final first = home.beginPicker();
      final second = home.beginPicker();
      now = now.add(const Duration(minutes: 2));
      await home.checkIdle();
      expect(vault.isFree, isFalse);
      await first.finish();
      await first.finish();
      expect(vault.isFree, isFalse);
      await expectLater(second.finish(), throwsA(isA<VaultException>()));
      expect(vault.isFree, isTrue);
    },
  );
  test('late picker completion cannot alter or lock a newer session', () async {
    final picker = home.beginPicker();
    await home.lock();
    await home.login(password);
    await expectLater(picker.finish(), throwsA(isA<VaultException>()));
    expect(vault.isFree, isFalse);
    expect(home.view.phase, HomePhase.ready);
  });
  test(
    'an abandoned picker cannot suppress idle locking in a newer session',
    () async {
      final picker = home.beginPicker();
      await home.lock();
      await home.login(password);
      now = now.add(const Duration(minutes: 10));
      await home.checkIdle();
      expect(vault.isFree, isTrue);
      await expectLater(picker.finish(), throwsA(isA<VaultException>()));
    },
  );
  test(
    'calendar sources and imported holidays stay isolated after reopening',
    () async {
      await vault.setHolidayCalendarIds([42]);
      await vault.importHolidays([
        ImportedHoliday(
          date: DateTime(2026, 1, 1),
          title: 'private event',
          yearly: true,
        ),
      ]);
      await home.lock();
      expect(vault.holidayCalendarIds, isEmpty);
      expect(await vault.importedHolidays(), isEmpty);
      await vault.setHolidayCalendarIds([7]);
      await vault.importHolidays([
        ImportedHoliday(
          date: DateTime(2026, 2, 1),
          title: 'public event',
          yearly: true,
        ),
      ]);
      await home.login(password);
      expect(vault.holidayCalendarIds, [42]);
      expect((await vault.importedHolidays()).single.title, 'private event');
      final reopened = ControlledVault(store);
      try {
        await reopened.load();
        await reopened.enterFree();
        expect(reopened.holidayCalendarIds, [7]);
        expect(
          (await reopened.importedHolidays()).single.title,
          'public event',
        );
        await reopened.unlock(password);
        expect(reopened.holidayCalendarIds, [42]);
      } finally {
        reopened.lock();
      }
    },
  );
  test('each space retains its own name and inactivity setting', () async {
    await vault.renameSpace('private name');
    await vault.setIdleMinutes(30);
    await home.lock();
    expect(vault.spaceName, '日常记录');
    expect(vault.idleMinutes, 5);
    await vault.renameSpace('public name');
    await vault.setIdleMinutes(1);
    await home.login(password);
    expect(vault.spaceName, 'private name');
    expect(vault.idleMinutes, 30);
    await home.lock();
    expect(vault.spaceName, 'public name');
    expect(vault.idleMinutes, 1);
  });
  test('public idle cover clears rows and reloads them when resumed', () async {
    await home.lock();
    await vault.putEntry(record('public content'));
    await home.refresh();
    await home.coverFree();
    expect(home.view.phase, HomePhase.covered);
    expect(home.view.entries, isEmpty);
    expect(vault.isFree, isTrue);
    await home.uncoverFree();
    expect(home.view.entries.single.body, 'public content');
  });
  test('a dialog intent cannot run its write after switching spaces', () async {
    final intent = home.capture();
    await home.lock();
    var invoked = false;
    expect(
      await home.perform(() async {
        invoked = true;
      }, token: intent),
      HomeActionResult.rejected,
    );
    expect(invoked, isFalse);
    expect(home.view.entries, isEmpty);
  });
  test(
    'failed login clears the former private view and remains recoverable',
    () async {
      expect(await home.login('wrong-password'), isFalse);
      expect(home.view.phase, HomePhase.failed);
      expect(home.view.entries, isEmpty);
      expect(vault.unlocked, isFalse);
      await home.lock();
      expect(home.view.phase, HomePhase.ready);
      expect(vault.isFree, isTrue);
    },
  );
}
