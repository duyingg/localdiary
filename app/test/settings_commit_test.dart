import 'dart:async';

import 'package:app/core/vault_exception.dart';
import 'package:app/ui/home_controller.dart';
import 'package:app/ui/settings_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';

void main() {
  test(
    'metadata commits publish the same record view without any follow-up read',
    () async {
      final f = await CommitFixture.create();
      final home = HomeController(f.vault);
      addTearDown(() async {
        home.dispose();
        await f.dispose();
      });
      await home.start();
      final before = f.io.replacements, reads = f.store.reads;
      final view = home.view, token = home.capture();
      final publications = <HomeView>[];
      home.addListener(() => publications.add(home.view));
      f.store.failReads = true;
      expect(await home.renameSpace(' 新名称 ', token), HomeActionResult.applied);
      expect(await home.setAppearance(true, token), HomeActionResult.applied);
      expect(await home.setIdleMinutes(15, token), HomeActionResult.applied);
      expect(f.io.replacements, before + 3);
      expect(f.store.reads, reads);
      expect(publications, hasLength(3));
      expect(publications.every((value) => identical(value, view)), isTrue);
      expect(home.view.phase, HomePhase.ready);
      f.store.failReads = false;
      final reopened = f.vault.reopen();
      await reopened.unlock(CommitFixture.password);
      expect(reopened.spaceName, '新名称');
      expect(reopened.darkAppearance, isTrue);
      expect(reopened.idleMinutes, 15);
      expect((await reopened.listEntries()).single.body, 'original');
      reopened.lock();
    },
  );

  test('queued duplicate settings use the latest session state and avoid extra writes', () async {
    final f = await CommitFixture.create();
    addTearDown(f.dispose);
    final before = f.io.replacements;
    await Future.wait([
      f.vault.renameSpace('新名称'),
      f.vault.renameSpace(' 新名称 '),
      f.vault.setDarkAppearance(true),
      f.vault.setDarkAppearance(true),
      f.vault.setIdleMinutes(30),
      f.vault.setIdleMinutes(30),
    ]);
    expect(f.io.replacements, before + 3);
    final bytes = await f.store.file.readAsBytes();
    await expectLater(f.vault.renameSpace(''), throwsA(isA<VaultException>()));
    await expectLater(
      f.vault.setIdleMinutes(0),
      throwsA(isA<VaultException>()),
    );
    expect(await f.store.file.readAsBytes(), bytes);
  });

  test(
    'failed settings keep disk and view unchanged, then retry once',
    () async {
      final f = await CommitFixture.create();
      final errors = <String>[];
      final home = HomeController(f.vault, notice: errors.add);
      addTearDown(() async {
        f.io.fail = null;
        home.dispose();
        await f.dispose();
      });
      await home.start();
      final token = home.capture(), view = home.view;
      final before = await f.store.file.readAsBytes();
      final writes = f.io.replacements;
      f.io.fail = 'replace';
      expect(await home.setAppearance(true, token), HomeActionResult.rejected);
      expect(f.vault.darkAppearance, isFalse);
      expect(identical(home.view, view), isTrue);
      expect(await f.store.file.readAsBytes(), before);
      expect(errors, hasLength(1));
      f.io.fail = null;
      expect(await home.setAppearance(true, token), HomeActionResult.applied);
      expect(f.io.replacements, writes + 1);
      expect(f.vault.darkAppearance, isTrue);
    },
  );

  test(
    'a stale settings intent cannot mutate or notify the next space',
    () async {
      final f = await CommitFixture.create();
      final notices = <String>[];
      final home = HomeController(f.vault, notice: notices.add);
      addTearDown(() async {
        home.dispose();
        await f.dispose();
      });
      await home.start();
      final token = home.capture();
      await home.lock();
      final before = await f.store.file.readAsBytes();
      expect(
        await home.renameSpace('private name', token),
        HomeActionResult.rejected,
      );
      expect(await home.setAppearance(true, token), HomeActionResult.rejected);
      expect(await home.setIdleMinutes(30, token), HomeActionResult.rejected);
      expect(await f.store.file.readAsBytes(), before);
      expect(notices, isEmpty);
      expect(f.vault.isFree, isTrue);
    },
  );

  test('locking after a settings replacement preserves the committed value without publishing it in the free space', () async {
    final f = await CommitFixture.create();
    final notices = <String>[];
    final home = HomeController(f.vault, notice: notices.add);
    addTearDown(() async {
      home.dispose();
      await f.dispose();
    });
    await home.start();
    final token = home.capture();
    Future<void>? locking;
    f.io.afterReplace = () async {
      locking = home.lock();
    };
    expect(await home.renameSpace('已经保存', token), HomeActionResult.detached);
    await locking;
    expect(f.vault.isFree, isTrue);
    expect(f.vault.spaceName, isNot('已经保存'));
    expect(notices, isEmpty);
    final reopened = f.vault.reopen();
    await reopened.unlock(CommitFixture.password);
    expect(reopened.spaceName, '已经保存');
    reopened.lock();
  });

  test(
    'metadata publication preserves an existing record-read failure',
    () async {
      final f = await CommitFixture.create();
      final home = HomeController(f.vault);
      addTearDown(() async {
        home.dispose();
        await f.dispose();
      });
      await home.start();
      f.store.failReads = true;
      await home.refresh(afterCommit: true);
      final view = home.view, reads = f.store.reads;
      expect(
        await home.setIdleMinutes(15, home.capture()),
        HomeActionResult.applied,
      );
      expect(identical(home.view, view), isTrue);
      expect(view.failureStage, HomeFailureStage.afterCommit);
      expect(f.store.reads, reads);
    },
  );

  test('one settings interaction at a time; reset ignores an old completion and dispose is safe', () async {
    final state = SettingsController();
    final first = Completer<void>(), second = Completer<void>();
    var calls = 0;
    state.show(SettingsSection.advanced);
    final old = state.run(() {
      calls++;
      return first.future;
    });
    await state.run(() async {
      calls++;
    });
    expect(calls, 1);
    state.reset();
    expect(state.section, SettingsSection.root);
    final next = state.run(() => second.future);
    first.complete();
    await old;
    expect(state.busy, isTrue);
    state.dispose();
    second.complete();
    await next;
  });
}
