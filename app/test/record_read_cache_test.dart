import 'dart:async';

import 'package:app/core/independent_vault.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';
import 'support/receipt_fixture.dart';

void main() {
  late CommitFixture f;
  late IndependentVault reader;
  setUp(() async {
    f = await CommitFixture.create();
    await f.store.createSpace(
      'synthetic-creation-credential-v5',
      ReceiptFixture.password,
      'reader',
    );
    reader = IndependentVault(f.store, recoveryPolicy: f.vault.recoveryPolicy);
    await reader.unlock(ReceiptFixture.password);
  });
  tearDown(() async {
    reader.lock();
    await f.dispose();
  });

  test('cached unreadable slots become visible on grant, disappear on revoke and reappear on a later grant', () async {
    expect(await reader.listEntries(), isEmpty);
    expect(await reader.listEntries(), isEmpty);
    await f.vault.setAccess('record', [reader.shareCode], true);
    expect((await reader.listEntries()).single.body, 'original');
    await f.vault.setAccess('record', [], true);
    expect(await reader.listEntries(), isEmpty);
    expect(await reader.listEntries(), isEmpty);
    await f.vault.setAccess('record', [reader.shareCode], true);
    expect((await reader.listEntries()).single.body, 'original');
  });

  test(
    'a new record in a formerly empty slot is found after a warm read',
    () async {
      expect(await reader.listEntries(), isEmpty);
      await f.vault.putEntry(commitEntry('new', id: 'new-record'));
      await f.vault.setAccess('new-record', [reader.shareCode], true);
      expect((await reader.listEntries()).single.id, 'new-record');
    },
  );

  test(
    'warm and cold reads agree without writing; caches never cross login keys',
    () async {
      await f.vault.setAccess('record', [reader.shareCode], true);
      final bytes = await f.store.file.readAsBytes();
      final cold = (await reader.listEntries()).map((e) => e.toJson()).toList();
      final warm = (await reader.listEntries()).map((e) => e.toJson()).toList();
      expect(warm, cold);
      expect(await f.store.file.readAsBytes(), bytes);
      await reader.enterFree();
      expect(await reader.listEntries(), isEmpty);
      expect(await reader.listEntries(), isEmpty);
      await reader.unlock(ReceiptFixture.password);
      expect((await reader.listEntries()).single.body, 'original');
      expect((await f.vault.listEntries()).single.body, 'original');
    },
  );

  test('repairing a previously unreadable corrupt payload is detected without changing envelopes', () async {
    await f.vault.setAccess('record', [reader.shareCode], true);
    final index = (await f.store.listRecords(f.vault.session!)).single.index;
    final original = await f.store.file.readAsBytes();
    final corrupted = original.toList();
    corrupted[f.store.layout.recordOffset(index) + 800] ^= 1;
    await f.store.file.writeAsBytes(corrupted, flush: true);
    expect(await reader.listEntries(), isEmpty);
    expect(await reader.listEntries(), isEmpty);
    await f.store.file.writeAsBytes(original, flush: true);
    expect((await reader.listEntries()).single.body, 'original');
  });

  test('new owned records bypass prior negative results and damage is never silently cached', () async {
    await f.vault.listEntries();
    await f.vault.putEntry(commitEntry('second', id: 'second'));
    final records = await f.store.listRecords(f.vault.session!);
    final index = records
        .firstWhere((r) => r.content['document'] == 'second')
        .index;
    final original = await f.store.file.readAsBytes();
    final corrupted = original.toList();
    corrupted[f.store.layout.recordOffset(index) + 800] ^= 1;
    await f.store.file.writeAsBytes(corrupted, flush: true);
    for (var i = 0; i < 2; i++) {
      await expectLater(f.vault.listEntries(), throwsA(isA<VaultException>()));
    }
    await f.store.file.writeAsBytes(original, flush: true);
    expect(await f.vault.listEntries(), hasLength(2));
  });

  test(
    'locking a warm read does not republish or reuse the old session result',
    () async {
      await reader.listEntries();
      final reading = reader.listEntries();
      scheduleMicrotask(reader.lock);
      await expectLater(reading, throwsA(isA<VaultException>()));
      expect(reader.unlocked, isFalse);
      await reader.unlock(ReceiptFixture.password);
      expect(await reader.listEntries(), isEmpty);
    },
  );
}
