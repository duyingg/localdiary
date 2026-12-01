import 'package:app/core/space_metadata.dart';

import 'dart:async';
import 'dart:io';

import 'package:app/core/draft_saver.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/visible_package.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/ui/home_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';

void main() {
  late CommitFixture f;
  setUp(() async => f = await CommitFixture.create());
  tearDown(() => f.dispose());

  test(
    'consecutive edits acknowledge each write without scanning the archive',
    () async {
      final reads = f.store.reads;
      final replacements = f.io.replacements;
      f.store.failReads = true;
      for (var i = 0; i < 3; i++) {
        await f.vault.putEntry(commitEntry('edit $i'));
        expect(f.vault.canManage('record'), isTrue);
      }
      expect(f.store.reads, reads);
      expect(f.io.replacements, replacements + 3);
      f.store.failReads = false;
      final physical = (await f.store.listRecords(f.vault.session!)).single;
      expect(physical.content['version'], 4);
      expect((await f.vault.listEntries()).single.body, 'edit 2');
    },
  );

  test(
    'write failure preserves local version and a later retry increments once',
    () async {
      final before = await f.store.file.readAsBytes();
      f.io.fail = 'replace';
      await expectLater(
        f.vault.putEntry(commitEntry('retry')),
        throwsA(isA<FileSystemException>()),
      );
      expect(await f.store.file.readAsBytes(), before);
      expect(f.vault.canManage('record'), isTrue);
      f.io.fail = null;
      await f.vault.putEntry(commitEntry('retry'));
      expect(
        (await f.store.listRecords(f.vault.session!)).single.content['version'],
        2,
      );
    },
  );

  test('trash, restore and purge do not report a following read failure as failed writes', () async {
    final reads = f.store.reads;
    f.store.failReads = true;
    await f.vault.deleteEntry('record');
    await f.vault.restoreEntry('record');
    await f.vault.purgeEntry('record');
    expect(f.store.reads, reads);
    expect(f.vault.canManage('record'), isFalse);
    expect(f.vault.authorCodeFor('record'), isNull);
    f.store.failReads = false;
    expect(await f.vault.listEntries(), isEmpty);
    expect(f.vault.session!.remainingRecordCapacity, 4);
  });

  test(
    'self-exclusion immediately removes cached authority without readback',
    () async {
      const otherPassword = 'commit-other-password-987654321';
      await f.store.createSpace(
        'synthetic-creation-credential-v5',
        otherPassword,
        'other',
      );
      final other = (await f.store.open(otherPassword))!;
      final code = other.shareCode;
      other.dispose();
      final reads = f.store.reads;
      f.store.failReads = true;
      await f.vault.setAccess('record', [code], false);
      expect(f.store.reads, reads);
      expect(f.vault.canManage('record'), isFalse);
      expect(f.vault.recipients('record'), isEmpty);
      expect(f.vault.authorCodeFor('record'), isNull);
    },
  );

  test('encrypted package import returns its committed count without a second scan', () async {
    final file = File('${f.directory.path}/input.package');
    await f.store.writeVisiblePackage(
      file,
      VisiblePackage([commitEntry('imported', id: 'incoming')]),
      CommitFixture.password,
    );
    final reads = f.store.reads;
    final replacements = f.io.replacements;
    f.store.failReads = true;
    expect(await f.vault.importVisiblePackage(file, CommitFixture.password), 1);
    expect(f.store.reads, reads);
    expect(f.io.replacements, replacements + 1);
    f.store.failReads = false;
    expect(
      (await f.vault.listEntries()).map((e) => e.body),
      containsAll(['original', 'imported']),
    );
  });

  test(
    'a checkpoint after a local commit keeps the acknowledged version',
    () async {
      await f.vault.putEntry(commitEntry('saved'));
      await f.vault.checkpointDraft(
        RecoveryDraft(
          entry: commitEntry('unsaved draft'),
          base: f.vault.targetFor(commitEntry('saved')).base,
        ),
      );
      final draft = await f.vault.pendingRecoveryDraft();
      expect(draft!.conflict, isFalse);
      expect(draft.persisted, isTrue);
      expect(draft.entry.id, 'record');
      expect(draft.entry.body, 'unsaved draft');
    },
  );

  test(
    'locking before rename cancels the write and keeps original bytes',
    () async {
      final before = await f.store.file.readAsBytes();
      final entered = Completer<void>(), gate = Completer<void>();
      f.io.onFlush = () async {
        entered.complete();
        await gate.future;
      };
      final saving = f.vault.putEntry(commitEntry('cancel before rename'));
      final check = expectLater(saving, throwsA(isA<VaultException>()));
      await entered.future;
      f.vault.lock();
      gate.complete();
      await check;
      expect(await f.store.file.readAsBytes(), before);
      expect(f.vault.canManage('record'), isFalse);
    },
  );

  test('locking after rename preserves acknowledgement without republishing private state', () async {
    final entered = Completer<void>(), gate = Completer<void>();
    f.io.afterReplace = () async {
      entered.complete();
      await gate.future;
    };
    final saving = f.vault.putEntry(commitEntry('already committed'));
    await entered.future;
    f.vault.lock();
    final opening = f.vault.enterFree();
    gate.complete();
    await saving;
    await opening;
    expect(f.vault.isFree, isTrue);
    expect(f.vault.canManage('record'), isFalse);
    expect(await f.vault.listEntries(), isEmpty);
    await f.vault.unlock(CommitFixture.password);
    expect((await f.vault.listEntries()).single.body, 'already committed');
  });

  test('controller distinguishes committed refresh failure and retries only its read', () async {
    final home = HomeController(f.vault, startTimer: false);
    addTearDown(home.dispose);
    await home.start();
    final replacements = f.io.replacements;
    f.io.afterReplace = () async {
      f.store.failReads = true;
    };
    final result = await home.perform(
      () => f.vault.putEntry(commitEntry('committed')),
    );
    expect(result, HomeActionResult.refreshFailed);
    expect(home.view.failureStage, HomeFailureStage.afterCommit);
    expect(home.view.error, contains('更改已写入'));
    expect(home.view.entries, isEmpty);
    expect(f.io.replacements, replacements + 1);
    expect(await home.refresh(afterCommit: true), isFalse);
    expect(f.io.replacements, replacements + 1);
    f.store.failReads = false;
    expect(await home.refresh(afterCommit: true), isTrue);
    expect(home.view.entries.single.body, 'committed');
    expect(home.view.failureStage, isNull);
  });

  test(
    'controller rejects failed commit without marking a readback failure',
    () async {
      final notices = <String>[];
      final home = HomeController(
        f.vault,
        startTimer: false,
        notice: notices.add,
      );
      addTearDown(home.dispose);
      await home.start();
      f.io.fail = 'replace';
      expect(
        await home.perform(() => f.vault.putEntry(commitEntry('failed'))),
        HomeActionResult.rejected,
      );
      expect(home.view.entries.single.body, 'original');
      expect(home.view.failureStage, isNull);
      expect(notices.single, contains('rename denied'));
    },
  );

  test(
    'controller ignores UI completion from a commit overtaken by locking',
    () async {
      final home = HomeController(f.vault, startTimer: false);
      addTearDown(home.dispose);
      await home.start();
      final entered = Completer<void>(), gate = Completer<void>();
      f.io.afterReplace = () async {
        entered.complete();
        await gate.future;
      };
      final changing = home.perform(
        () => f.vault.putEntry(commitEntry('committed before locking')),
      );
      await entered.future;
      final locking = home.lock();
      gate.complete();
      expect(await changing, HomeActionResult.detached);
      await locking;
      expect(home.view.phase, HomePhase.ready);
      expect(home.view.entries, isEmpty);
    },
  );

  test('editor acknowledges one save and refresh failure creates no retry or draft', () async {
    final home = HomeController(f.vault, startTimer: false);
    addTearDown(home.dispose);
    await home.start();
    final binding = home.attachEditor(
      target: f.vault.targetFor(commitEntry('original')),
      flush: () async {},
      snapshot: () => EditorDraft(commitEntry('saved'), true),
    );
    var attempts = 0;
    final saver = DraftSaver<DiaryEntry>(
      snapshot: () => commitEntry('saved'),
      write: (entry) async {
        attempts++;
        await binding.save(entry);
      },
      previouslySaved: true,
    );
    addTearDown(saver.dispose);
    saver.changed();
    f.store.failReads = true;
    await saver.flush();
    expect(saver.phase, DraftSavePhase.saved);
    expect(saver.hasPersisted, isTrue);
    expect(await binding.refreshView(), isFalse);
    expect(home.view.failureStage, HomeFailureStage.afterCommit);
    await saver.flush();
    expect(attempts, 1);
    expect(f.store.recoveryDraft(f.vault.session!), isNull);
    binding.release();
  });

  test('source trust and its receipt commit atomically and publish without readback', () async {
    const password = 'commit-reader-password-987654321';
    await f.store.createSpace(
      'synthetic-creation-credential-v5',
      password,
      'reader',
    );
    final reader = IndependentVault(
      f.store,
      recoveryPolicy: f.vault.recoveryPolicy,
    );
    addTearDown(reader.lock);
    await reader.unlock(password);
    await f.vault.setAccess('record', [reader.shareCode], true);
    final displayed = (await reader.listEntries()).single;
    final verification = reader.verificationFor(displayed);
    final author = await f.vault.myAuthorCode;
    final before = await f.store.file.readAsBytes();
    f.io.fail = 'replace';
    await expectLater(
      verification.verify(author),
      throwsA(isA<FileSystemException>()),
    );
    expect(await f.store.file.readAsBytes(), before);
    expect(f.store.recordReceipts(reader.session!), isEmpty);
    expect(reader.isAuthorVerified('record'), isFalse);
    f.io.fail = null;
    final replacements = f.io.replacements;
    final reads = f.store.reads;
    f.io.afterReplace = () async {
      f.store.failReads = true;
    };
    await verification.verify(author);
    expect(f.io.replacements, replacements + 1);
    expect(
      f.store.reads,
      reads,
    ); // Captured blocks are checked inside the commit lock.
    expect(reader.isAuthorVerified('record'), isTrue);
    expect(f.store.recordReceipts(reader.session!)['record']!.author, author);
    f.store.failReads = false;
    await reader.unlock(password);
    await reader.listEntries();
    expect(reader.isAuthorVerified('record'), isTrue);
    final readsBeforeForget = f.store.reads;
    f.store.failReads = true;
    await reader
        .forgetReceiptFor(reader.receivedRecords.records.single)
        .forget();
    expect(f.store.reads, readsBeforeForget);
    expect(reader.integrityWarnings, isEmpty);
    expect(reader.isAuthorVerified('record'), isFalse);
    expect(f.store.recordReceipts(reader.session!), isEmpty);
  });
}
