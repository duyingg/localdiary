import 'package:app/core/space_metadata.dart';

import 'dart:convert';
import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late DeniableStore store;
  late IndependentVault vault;
  const password = 'draft-private-password-123456789';
  DiaryEntry entry(String id, String body) => DiaryEntry(
    id: id,

    type: '日记',
    title: '恢复测试',
    body: body,
    tags: '',
    date: '2026-10-13',
    pinned: false,
  );
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('encrypted_draft_');
    store = DeniableStore(
      File('${dir.path}/diary.spaces'),

      memoryPower: 12,
      spaceSlots: 4,
      recordSlots: 8,
      spaceBytes: 8192,
      recordBytes: 8192,
    );
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: password,
    );
    vault = IndependentVault(store, recoveryPolicy: RecoveryPolicy.unavailable);
    await vault.unlock(password);
  });
  tearDown(() async {
    vault.lock();
    await dir.delete(recursive: true);
  });

  test('full record quota can checkpoint a draft without exposing it or growing the file', () async {
    await vault.putEntry(entry('a', '原文'));
    await vault.putEntry(entry('b', '占满配额'));
    final draft = entry('c', 'unique-secret-draft-content-20261013');
    await expectLater(vault.putEntry(draft), throwsA(isA<VaultException>()));
    final length = await store.file.length();
    await vault.checkpointDraft(RecoveryDraft(entry: draft, base: null));
    expect(await store.file.length(), length);
    final bytes = await store.file.readAsBytes();
    expect(latin1.decode(bytes).contains(draft.body), isFalse);
    vault.lock();
    await vault.enterFree();
    expect(await vault.pendingRecoveryDraft(), isNull);
    await vault.unlock(password);
    final recovered = (await vault.pendingRecoveryDraft())!;
    expect(recovered.entry.body, draft.body);
    expect(recovered.conflict, isFalse);
    await expectLater(
      vault
          .edit(recovered.target, checkpointId: recovered.checkpointId)
          .save(recovered.entry),
      throwsA(isA<VaultException>()),
    );
    expect(store.recoveryDraft(vault.session!), isNotNull);
    await vault.purgeEntry('b');
    await vault
        .edit(recovered.target, checkpointId: recovered.checkpointId)
        .save(recovered.entry);
    expect(store.recoveryDraft(vault.session!), isNull);
    expect(
      (await vault.listEntries()).map((e) => e.body),
      contains(draft.body),
    );
  });

  test(
    'newer original is preserved by restoring the checkpoint as a new document',
    () async {
      await vault.putEntry(entry('a', '最初版本'));
      await vault.checkpointDraft(
        RecoveryDraft(
          entry: entry('a', '未保存草稿'),
          base: vault.targetFor(entry('a', '最初版本')).base,
        ),
      );
      await vault.putEntry(entry('a', '另一会话后来保存的版本'));
      vault.lock();
      await vault.unlock(password);
      final recovered = (await vault.pendingRecoveryDraft())!;
      expect(recovered.conflict, isTrue);
      expect(recovered.persisted, isFalse);
      expect(recovered.entry.id, isNot('a'));
      await vault
          .edit(recovered.target, checkpointId: recovered.checkpointId)
          .save(recovered.entry);
      final all = await vault.listEntries();
      expect(all.map((e) => e.body), containsAll(['未保存草稿', '另一会话后来保存的版本']));
      expect(store.recoveryDraft(vault.session!), isNull);
    },
  );

  test(
    'oversized checkpoint fails without replacing the prior recoverable draft',
    () async {
      await vault.checkpointDraft(
        RecoveryDraft(entry: entry('small', '小草稿'), base: null),
      );
      final before = await store.file.readAsBytes();
      await expectLater(
        vault.checkpointDraft(
          RecoveryDraft(entry: entry('large', '字' * 5000), base: null),
        ),
        throwsA(isA<VaultException>()),
      );
      expect(await store.file.readAsBytes(), before);
      expect((await vault.pendingRecoveryDraft())!.entry.body, '小草稿');
    },
  );
}
