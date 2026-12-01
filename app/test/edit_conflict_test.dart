import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app/core/independent_vault.dart';
import 'package:app/core/record_codec.dart';
import 'package:app/core/record_version.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/space_metadata.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/ui/home_controller.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';

void main() {
  late CommitFixture f;
  final codec = RecordCodec(recordBytes: 8192, maxBlocks: 4);
  setUp(() async => f = await CommitFixture.create());
  tearDown(() async => f.dispose());
  VaultEdit edit() => f.vault.edit(f.vault.targetFor(commitEntry('original')));

  for (final mutation in ['update', 'delete', 'purge', 'reuse', 'revoke']) {
    test('stale edit cannot save or delete after $mutation', () async {
      final writer = edit();
      switch (mutation) {
        case 'update':
          await f.vault.putEntry(commitEntry('newer'));
        case 'delete':
          await f.vault.deleteEntry('record');
        case 'purge':
          await f.vault.purgeEntry('record');
        case 'reuse':
          await f.vault.purgeEntry('record');
          await f.vault.putEntry(commitEntry('new incarnation'));
          expect(
            f.vault.targetFor(commitEntry('new incarnation')).base!.number,
            1,
          );
        case 'revoke':
          final public = await f.store.open('');
          await f.vault.setAccess('record', [public!.shareCode], false);
          public.dispose();
      }
      final bytes = await f.store.file.readAsBytes();
      final commits = f.io.replacements;
      await expectLater(
        writer.save(commitEntry('stale')),
        throwsA(isA<EditConflict>()),
      );
      await expectLater(writer.delete(), throwsA(isA<EditConflict>()));
      expect(await f.store.file.readAsBytes(), bytes);
      expect(f.io.replacements, commits);
      final recovered = await f.vault.resolveRecoveryDraft(
        writer.capture(commitEntry('draft')),
      );
      expect(recovered.conflict, isTrue);
      expect(recovered.entry.id, isNot('record'));
      expect(recovered.target.persisted, isFalse);
    });
  }

  test(
    'concurrent accepted saves advance their own base without readback',
    () async {
      final writer = edit();
      final reads = f.store.reads, commits = f.io.replacements;
      await Future.wait([
        writer.save(commitEntry('one')),
        writer.save(commitEntry('two')),
        writer.save(commitEntry('three')),
      ]);
      expect(writer.target.base!.number, 4);
      expect(f.store.reads, reads);
      expect(f.io.replacements, commits + 3);
      final recovery = await f.vault.resolveRecoveryDraft(
        writer.capture(commitEntry('four')),
      );
      expect(recovery.conflict, isFalse);
      expect(recovery.target.base!.number, 4);
      expect((await f.vault.listEntries()).single.body, 'three');
    },
  );

  test(
    'a failed replace retains the old base and retry advances exactly once',
    () async {
      final writer = edit();
      final base = writer.target.base!;
      f.io.fail = 'replace';
      await expectLater(
        writer.save(commitEntry('retry')),
        throwsA(isA<FileSystemException>()),
      );
      expect(writer.target.base!.matches(base), isTrue);
      f.io.fail = null;
      await writer.save(commitEntry('retry'));
      expect(writer.target.base!.number, base.number + 1);
      expect((await f.vault.listEntries()).single.body, 'retry');
    },
  );

  test(
    'released queued edits cannot write, accepted commits keep acknowledgement',
    () async {
      final writer = edit();
      final entered = Completer<void>(), gate = Completer<void>();
      f.io.onFlush = () async {
        f.io.onFlush = null;
        entered.complete();
        await gate.future;
      };
      final accepted = writer.save(commitEntry('accepted'));
      await entered.future;
      final queued = writer.save(commitEntry('queued'));
      final rejection = expectLater(queued, throwsA(isA<VaultException>()));
      writer.release();
      gate.complete();
      await accepted;
      await rejection;
      expect((await f.vault.listEntries()).single.body, 'accepted');
      expect(writer.target.base!.number, 2);
    },
  );

  test('an editor cannot change identity or borrow a later login', () async {
    final writer = edit();
    expect(
      () => writer.save(commitEntry('wrong', id: 'other')),
      throwsA(isA<VaultException>()),
    );
    expect(
      () => writer.capture(commitEntry('wrong', id: 'other')),
      throwsA(isA<VaultException>()),
    );
    f.vault.lock();
    await f.vault.unlock(CommitFixture.password);
    final bytes = await f.store.file.readAsBytes();
    await expectLater(
      writer.save(commitEntry('late')),
      throwsA(isA<VaultException>()),
    );
    expect(await f.store.file.readAsBytes(), bytes);
  });

  test(
    'lock after rename preserves the committed edit acknowledgement',
    () async {
      final writer = edit();
      f.io.afterReplace = () async => f.vault.lock();
      await writer.save(commitEntry('committed'));
      expect(writer.target.base!.number, 2);
      expect(f.vault.unlocked, isFalse);
      await f.vault.unlock(CommitFixture.password);
      expect((await f.vault.listEntries()).single.body, 'committed');
    },
  );

  test(
    'same-session slot reuse cannot overwrite an unrelated document',
    () async {
      final writer = edit();
      final session = f.vault.session!;
      final indices = (await f.store.listRecords(session))
          .map((r) => r.index)
          .toList();
      // Bypass the app snapshot to reproduce a stale physical-index mapping.
      await f.store.replaceRecords(
        session,
        indices,
        await codec.encode(
          commitEntry('unrelated', id: 'other'),
          revision: 'reuse',
          version: 1,
        ),
      );
      final bytes = await f.store.file.readAsBytes();
      await expectLater(
        writer.save(commitEntry('stale')),
        throwsA(isA<EditConflict>()),
      );
      await expectLater(
        f.vault.purgeEntry('record'),
        throwsA(isA<EditConflict>()),
      );
      expect(await f.store.file.readAsBytes(), bytes);
      expect((await f.vault.listEntries()).single.id, 'other');
    },
  );

  test('insert-only checks owned slots even when the app snapshot misses a collision', () async {
    final writer = f.vault.edit(EditTarget.fresh('collision'));
    await f.store.replaceRecords(
      f.vault.session!,
      [],
      await codec.encode(
        commitEntry('existing', id: 'collision'),
        revision: 'hidden',
        version: 1,
      ),
    );
    final bytes = await f.store.file.readAsBytes();
    await expectLater(
      writer.save(commitEntry('stale', id: 'collision')),
      throwsA(isA<EditConflict>()),
    );
    expect(await f.store.file.readAsBytes(), bytes);
    expect(
      (await f.vault.listEntries())
          .singleWhere((e) => e.id == 'collision')
          .body,
      'existing',
    );
  });

  test(
    'a real base hash preserves accepted noncanonical JSON serialization',
    () async {
      final session = f.vault.session!;
      final index = (await f.store.listRecords(session)).single.index;
      final entry = commitEntry('reordered');
      final chunks = await codec.encode(
        entry,
        revision: 'raw-order',
        version: 2,
      );
      final bytes = utf8.encode(
        jsonEncode(Map.fromEntries(entry.toJson().entries.toList().reversed)),
      );
      final rawHash = base64UrlEncode((await Sha256().hash(bytes)).bytes);
      expect(rawHash, isNot(chunks.single['hash']));
      chunks.single['hash'] = rawHash;
      chunks.single['data'] = base64UrlEncode(bytes);
      await f.store.replaceRecords(session, [index], chunks);
      final stored = (await f.vault.listEntries()).single;
      final target = f.vault.targetFor(stored);
      expect(target.base!.hash, rawHash);
      await f.vault.edit(target).save(commitEntry('edited'));
      expect((await f.vault.listEntries()).single.body, 'edited');
    },
  );

  test(
    'partial multi-block preconditions are rejected before any patch',
    () async {
      await f.vault.putEntry(commitEntry('long' * 1800));
      final target = f.vault.targetFor(commitEntry('long' * 1800));
      final records = await f.store.listRecords(f.vault.session!);
      expect(records.length, greaterThan(1));
      final bytes = await f.store.file.readAsBytes();
      await expectLater(
        f.store.replaceRecords(
          f.vault.session!,
          [records.first.index],
          [],
          precondition: target,
        ),
        throwsA(isA<EditConflict>()),
      );
      expect(await f.store.file.readAsBytes(), bytes);
    },
  );

  for (final external in [false, true]) {
    test(
      '${external ? 'other session memory' : 'local durable'} conflict draft recovers as a copy',
      () async {
        final home = HomeController(f.vault, startTimer: false);
        addTearDown(home.dispose);
        await home.start();
        late HomeEditorBinding binding;
        binding = home.attachEditor(
          target: f.vault.targetFor(commitEntry('original')),
          flush: () => binding.save(commitEntry('unsaved draft')),
          snapshot: () => EditorDraft(commitEntry('unsaved draft'), true),
        );
        if (external) {
          final other = IndependentVault(
            f.store,
            recoveryPolicy: RecoveryPolicy.available,
          );
          await other.unlock(CommitFixture.password);
          await other.putEntry(commitEntry('newer original'));
          other.lock();
        } else {
          await f.vault.putEntry(commitEntry('newer original'));
        }
        final before = await f.store.file.readAsBytes();
        await home.lock();
        expect(f.vault.isFree, isTrue);
        expect(home.view.error, contains(external ? '仅保留在本次运行' : '草稿已加密暂存'));
        if (external) expect(await f.store.file.readAsBytes(), before);
        await home.login(CommitFixture.password);
        final recovered = (await home.recoveryDraft())!;
        expect(recovered.conflict, isTrue);
        expect(recovered.durable, !external);
        expect(recovered.draft.entry.id, isNot('record'));
        final resumed = home.attachEditor(
          target: recovered.target,
          checkpointId: recovered.checkpointId,
          flush: () async {},
          snapshot: () => null,
        );
        await resumed.save(recovered.draft.entry);
        resumed.release();
        expect(await home.recoveryDraft(), isNull);
        expect(
          (await f.vault.listEntries()).map((e) => e.body),
          containsAll(['newer original', 'unsaved draft']),
        );
      },
    );
  }

  test('recovery stamps reject partial or legacy formats and retain exact identity', () {
    final base = f.vault.targetFor(commitEntry('original')).base!;
    final draft = RecoveryDraft(entry: commitEntry('draft'), base: base);
    expect(RecoveryDraft.fromJson(draft.toJson()).base!.matches(base), isTrue);
    for (final changed in [
      {...base.toJson(), 'revision': 'other'},
      {...base.toJson(), 'number': base.number + 1},
      {...base.toJson(), 'hash': base64UrlEncode(List.filled(32, 1))},
    ]) {
      expect(RecordVersion.fromJson(changed).matches(base), isFalse);
    }
    for (final value in [
      {
        'id': 'record',
        'entry': commitEntry('draft').toJson(),
        'persisted': true,
        'baseVersion': 1,
      },
      {
        ...draft.toJson(),
        'base': {...base.toJson(), 'id': 'other'},
      },
      {
        ...draft.toJson(),
        'base': {...base.toJson()}..remove('revision'),
      },
    ]) {
      expect(
        () => RecoveryDraft.fromJson(value),
        throwsA(isA<VaultException>()),
      );
    }
  });

  test(
    'an unsaved draft ID collision and deleted base both restore as copies',
    () async {
      final fresh = RecoveryDraft(entry: commitEntry('new'), base: null);
      expect((await f.vault.resolveRecoveryDraft(fresh)).conflict, isTrue);
      final writer = edit();
      final draft = writer.capture(commitEntry('draft'));
      await f.vault.deleteEntry('record');
      await f.vault.checkpointDraft(draft);
      f.vault.lock();
      await f.vault.unlock(CommitFixture.password);
      final recovered = (await f.vault.pendingRecoveryDraft())!;
      expect(recovered.conflict, isTrue);
      await f.vault
          .edit(recovered.target, checkpointId: recovered.checkpointId)
          .save(recovered.entry);
      expect((await f.vault.listEntries(trash: true)).single.id, 'record');
      expect((await f.vault.listEntries()).single.id, recovered.entry.id);
    },
  );
}
